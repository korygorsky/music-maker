import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { makeTrack } from "../song/ops";
import { SongLibrary } from "./library";
import { memoryStore } from "../testing/memoryStore";
import { Session } from "./session";
import { SongDocument } from "./songDocument";

function setup(store = memoryStore()) {
  const library = new SongLibrary(store);
  const session = new Session();
  const switches: string[] = [];
  const doc = new SongDocument(library, session, { onSwitch: (d) => switches.push(d.name), onStorageProblem: () => {} });
  const addBass = () => session.replaceSong({ ...session.song, tracks: [...session.song.tracks, makeTrack("bass", { id: "bass" })] });
  return { store, library, session, doc, switches, addBass };
}

describe("song document", () => {
  beforeEach(() => vi.useFakeTimers());
  afterEach(() => vi.useRealTimers());

  it("saves a new song as a draft shortly after it changes", () => {
    const { library, doc, addBass } = setup();
    addBass();
    expect(library.list()).toEqual([]);
    vi.advanceTimersByTime(500);
    expect(library.list()).toMatchObject([{ id: doc.openId, draft: true, song: { tracks: [{ id: "bass" }] } }]);
    expect(doc.name).toMatch(/^Draft · /);
  });

  it("doesn't keep an empty song", () => {
    const { library, doc } = setup();
    doc.flush();
    expect(library.list()).toEqual([]);
  });

  it("starting a new song keeps the old one", () => {
    const { library, session, doc, addBass } = setup();
    addBass();
    const first = doc.openId;
    doc.startNew(); // no wait for the autosave: switching saves first
    expect(session.song.tracks).toEqual([]);
    expect(library.get(first)?.song.tracks).toHaveLength(1);
  });

  it("naming a draft makes it a saved song, in place", () => {
    const { library, doc, addBass } = setup();
    addBass();
    vi.advanceTimersByTime(500);
    expect(doc.save("  Night Drive ")).toEqual({ ok: true, name: "Night Drive" });
    expect(library.list()).toMatchObject([{ id: doc.openId, name: "Night Drive", draft: false }]);
  });

  it("reopens the song that was open, after a reload", () => {
    const first = setup();
    first.addBass();
    first.doc.save("Night Drive");
    const again = setup(first.store);
    expect(again.doc.resume()?.name).toBe("Night Drive");
    expect(again.session.song.tracks).toHaveLength(1);
    expect(again.doc.openId).toBe(first.doc.openId);
  });

  it("opening another song saves to the right one afterwards", () => {
    const { library, session, doc, addBass } = setup();
    addBass();
    doc.save("A");
    const a = doc.openId;
    doc.startNew();
    addBass();
    doc.save("B");
    doc.open(a);
    session.setTempo(90);
    vi.advanceTimersByTime(500);
    expect(library.get(a)?.song.bpm).toBe(90);
    expect(library.findByName("B")?.song.bpm).toBe(120);
  });

  it("won't delete the open song", () => {
    const { doc, addBass } = setup();
    addBass();
    doc.flush();
    expect(doc.delete(doc.openId).ok).toBe(false);
  });

  it("won't take a name another song has, so saving never deletes a song", () => {
    const { library, doc, addBass } = setup();
    addBass();
    doc.save("Night Drive");
    doc.startNew();
    addBass();
    expect(doc.save("night drive")).toEqual({ ok: false, error: "There's already a song called “Night Drive”" });
    doc.flush();
    expect(library.list().map((s) => s.name).sort()).toEqual([doc.name, "Night Drive"].sort());
  });

  it("'save it' keeps a named song, and asks a draft for a name", () => {
    const { doc, addBass } = setup();
    addBass();
    expect(doc.save(null).ok).toBe(false);
    doc.save("Night Drive");
    expect(doc.save(null)).toEqual({ ok: true, name: "Night Drive" });
  });

  it("cuts long names to fit", () => {
    const { doc, addBass } = setup();
    addBass();
    const result = doc.save("x".repeat(500));
    expect(result.ok && result.name.length).toBe(60);
  });

  it("opens a song as it's stored now, and refuses one that's gone", () => {
    const { library, doc, addBass } = setup();
    addBass();
    doc.save("A");
    const a = doc.openId;
    doc.startNew();
    addBass();
    doc.flush();
    const b = doc.openId;
    doc.open(a);
    library.delete(b);
    expect(doc.open(b)).toEqual({ ok: false, error: "That song isn't kept any more" });
    expect(doc.openId).toBe(a);
  });

  it("opening a song doesn't count as changing it", () => {
    const { library, doc, addBass } = setup();
    addBass();
    doc.save("A");
    const a = doc.openId;
    const savedAt = library.get(a)!.savedAt;
    doc.startNew();
    vi.advanceTimersByTime(5000);
    doc.open(a);
    vi.advanceTimersByTime(5000);
    doc.flush(); // the tab is hidden, or the page closes
    doc.startNew(); // and leaving it
    expect(library.get(a)!.savedAt).toBe(savedAt);
  });

  it("after starting a new song, a reload opens the new one, not the old", () => {
    const first = setup();
    first.addBass();
    first.doc.save("Old");
    first.doc.startNew();
    expect(setup(first.store).doc.resume()).toBeNull();
  });
});
