import { describe, expect, it } from "vitest";
import { emptySong } from "../song/model";
import type { MelodyTake } from "../song/schema";
import { MAX_DRAFTS, SongLibrary, type KeyValueStore, type StoredSong } from "./library";
import { memoryStore } from "../testing/memoryStore";

const take: MelodyTake = { id: "take1", bars: 2, startBar: 4, notes: [{ step: 0, len: 2, midi: 62, velocity: 0.8 }], lyrics: "hey" };

function entry(id: string, name: string, savedAt: number, draft = false, bpm = 120): StoredSong {
  return { id, name, draft, savedAt, song: { ...emptySong(), bpm }, takes: [] };
}

describe("song library", () => {
  it("keeps songs, newest first, and replaces by id", () => {
    const library = new SongLibrary(memoryStore());
    library.put(entry("a", "Disco jam", 1));
    library.put(entry("b", "Lofi", 2));
    library.put(entry("a", "Disco jam", 3, false, 124));
    expect(library.list().map((s) => [s.id, s.song.bpm])).toEqual([
      ["a", 124],
      ["b", 120],
    ]);
  });

  it("remembers the open song with its takes", () => {
    const store = memoryStore();
    const song = { ...entry("a", "Draft", 1, true), takes: [take] };
    new SongLibrary(store).put(song);
    new SongLibrary(store).setOpen("a");
    expect(new SongLibrary(store).open()).toEqual(song);
  });

  it("never removes a song because another has its name", () => {
    const library = new SongLibrary(memoryStore());
    library.put(entry("a", "Disco jam", 1));
    library.put(entry("b", "Disco jam", 2));
    expect(library.list().map((s) => s.id)).toEqual(["b", "a"]);
    expect(library.findByName(" disco JAM")?.id).toBe("b");
  });

  it("refuses a name that isn't tidied", () => {
    const library = new SongLibrary(memoryStore());
    expect(library.put(entry("a", " padded ", 1)).ok).toBe(false);
    expect(library.put(entry("b", "x".repeat(61), 1)).ok).toBe(false);
  });

  it("shows the AI named songs first, within the limit", () => {
    const library = new SongLibrary(memoryStore());
    library.put(entry("n", "Named", 1));
    for (let i = 0; i < 5; i++) library.put(entry(`d${i}`, `Draft ${i}`, 10 + i, true));
    expect(library.view("Draft 4")).toEqual({ current: "Draft 4", saved: ["Named", "Draft 4", "Draft 3", "Draft 2", "Draft 1", "Draft 0"] });
  });

  it(`keeps only the newest ${MAX_DRAFTS} drafts, and every named song`, () => {
    const library = new SongLibrary(memoryStore());
    library.put(entry("named", "Keeper", 0));
    for (let i = 1; i <= MAX_DRAFTS + 3; i++) library.put(entry(`d${i}`, `Draft ${i}`, i, true));
    const kept = library.list();
    expect(kept.filter((s) => s.draft)).toHaveLength(MAX_DRAFTS);
    expect(kept.some((s) => s.id === "d1")).toBe(false);
    expect(kept.some((s) => s.id === "named")).toBe(true);
  });

  it("deletes by id", () => {
    const library = new SongLibrary(memoryStore());
    library.put(entry("a", "A", 1));
    library.put(entry("b", "B", 2));
    library.delete("a");
    expect(library.list().map((s) => s.name)).toEqual(["B"]);
  });

  it("skips anything stored that isn't a song", () => {
    const store = memoryStore();
    const library = new SongLibrary(store);
    library.put(entry("a", "Good", 1));
    const good = JSON.parse(store.data.get("music-maker.songs")!);
    store.data.set("music-maker.songs", JSON.stringify([...good, { id: "x", name: "Bad", song: { bpm: "fast" } }]));
    store.data.set("music-maker.open", "{not json");
    expect(library.list().map((s) => s.name)).toEqual(["Good"]);
    expect(library.open()).toBeNull();
  });

  it("reports a full store instead of throwing", () => {
    const full: KeyValueStore = {
      getItem: () => null,
      setItem: () => {
        throw Object.assign(new Error("full"), { name: "QuotaExceededError" });
      },
    };
    expect(new SongLibrary(full).put(entry("a", "A", 1))).toEqual({ ok: false, error: "Browser storage is full" });
  });
});
