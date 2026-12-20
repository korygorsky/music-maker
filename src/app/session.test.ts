import { describe, expect, it } from "vitest";
import { emptySong } from "../song/model";
import type { MelodyTake } from "../song/schema";
import { makeTrack } from "../song/ops";
import { Session } from "./session";

describe("session tempo", () => {
  it("rounds a tapped tempo and only reports real changes", () => {
    let changes = 0;
    const session = new Session();
    session.subscribe(() => changes++);
    session.setTempo(123.6);
    expect(session.song.bpm).toBe(124);
    session.setTempo(124.2); // still 124
    expect(changes).toBe(1);
  });

  it("keeps a tapped tempo within the same limits as a spoken one", () => {
    const session = new Session();
    session.setTempo(30);
    expect(session.song.bpm).toBe(60);
    session.setTempo(400);
    expect(session.song.bpm).toBe(200);
  });
});

describe("loading a song", () => {
  const take = (id: string): MelodyTake => ({ id, bars: 1, startBar: 0, notes: [], lyrics: "" });

  it("brings its takes, forgets the old conversation, and plays", () => {
    const session = new Session();
    session.apply("faster", { engine: "rules", model: null, ms: 0, problem: null, intent: { reply: "ok", ops: [], song_command: null } });
    session.load({ ...emptySong(), bpm: 90, playing: false }, [take("take1"), take("take3")]);
    expect(session.song).toMatchObject({ bpm: 90, playing: true });
    expect(session.takes.map((t) => t.id)).toEqual(["take1", "take3"]);
    expect(session.recent).toEqual([]);
    expect(session.lastTrackId).toBeNull();
  });

  it("numbers new takes after the loaded ones", () => {
    const session = new Session();
    session.load(emptySong(), [take("take1"), take("take3")]);
    const added = session.addTake({ bars: 1, startBar: 0, notes: [] }, "lead");
    expect(added.id).toBe("take4");
  });
});

describe("muting a track from its chip", () => {
  it("mutes and brings back one track, as an edit, and ignores tracks that aren't there", () => {
    const session = new Session();
    session.replaceSong({ ...emptySong(), tracks: [makeTrack("drums", { id: "drums" }), makeTrack("bass", { id: "bass" })] });
    const changes: string[] = [];
    session.subscribe((c) => changes.push(c));
    expect(session.toggleTrack("drums")).toBe(true);
    expect(session.song.tracks.map((t) => t.muted)).toEqual([true, false]);
    expect(session.toggleTrack("drums")).toBe(false);
    expect(session.toggleTrack("lead")).toBeNull();
    expect(changes).toEqual(["edit", "edit"]);
  });
});
