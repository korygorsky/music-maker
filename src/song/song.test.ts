import { describe, expect, it } from "vitest";
import { emptySong, loopBars, trackLyrics } from "./model";
import { applyOps, attachTake, makeTrack } from "./ops";
import { chordAt, eventsAt, type NoteEvent } from "./patterns";
import { makeOp, type MelodyTake, type Song } from "./schema";
import { hzToMidi, midiName, midiToHz, chordMover, parseChord, parseKey, voiceChord } from "./theory";

const op = makeOp;

const discoSong = (): Song => ({
  ...emptySong(),
  bpm: 122,
  key: "D minor",
  progression: [
    { chord: "Dm7", bars: 2 },
    { chord: "Fmaj7", bars: 1 },
    { chord: "G", bars: 1 },
  ],
});

describe("theory", () => {
  it("parses the chords from the video", () => {
    expect(parseChord("Dm7")).toMatchObject({ root: 2, intervals: [0, 3, 7, 10] });
    expect(parseChord("Fmaj7")).toMatchObject({ root: 5, intervals: [0, 4, 7, 11] });
    expect(parseChord("G")).toMatchObject({ root: 7, intervals: [0, 4, 7] });
  });

  it("parses slash chords, flats and suspensions", () => {
    expect(parseChord("C/E")).toMatchObject({ root: 0, bass: 4 });
    expect(parseChord("Bbsus2")).toMatchObject({ root: 10, intervals: [0, 2, 7] });
    expect(parseChord("F#m7b5")).toMatchObject({ root: 6, intervals: [0, 3, 6, 10] });
    expect(parseChord("H7")).toBeNull();
    expect(parseChord("Cfoo")).toBeNull();
  });

  it("reads keys", () => {
    expect(parseKey("D minor")).toMatchObject({ tonic: 2, mode: "minor" });
    expect(parseKey("Eb major")).toMatchObject({ tonic: 3, mode: "major" });
    expect(parseKey("Am")).toMatchObject({ tonic: 9, mode: "minor" });
  });

  it("converts between Hz, MIDI and names", () => {
    expect(midiToHz(69)).toBeCloseTo(440);
    expect(Math.round(hzToMidi(132.3))).toBe(48); // the C3 on the HUD in the video
    expect(midiName(48)).toBe("C3");
  });

  it("voice-leads chords instead of jumping to root position", () => {
    const dm7 = voiceChord(parseChord("Dm7")!, 64, null);
    const fmaj7 = voiceChord(parseChord("Fmaj7")!, 64, dm7);
    const movement = fmaj7.reduce((sum, n, i) => sum + Math.abs(n - dm7[i]), 0);
    expect(movement).toBeLessThanOrEqual(4); // Dm7 -> Fmaj7 is one note moving a step
    expect(new Set(fmaj7.map((n) => n % 12))).toEqual(new Set([5, 9, 0, 4]));
  });
});

describe("moving chords to another key", () => {
  it.each([
    ["Dm7", "D minor", "E minor", "Em7"],
    ["Fmaj7", "D minor", "E minor", "Gmaj7"],
    ["C/E", "C major", "D major", "D/F#"],
    ["G", "D minor", "G minor", "C"],
    ["Bbmaj7", "D minor", "G minor", "Ebmaj7"], // flats in a flat key
    ["Dm7", "D minor", "D major", "Dmaj7"], // into another mode: the tonic seventh of D major
    ["Fmaj7", "D minor", "D major", "F#m7"],
    ["Bb", "D minor", "D major", "Bm"],
    ["Gsus4", "D minor", "D major", "Gsus4"], // colour chords keep their colour
    ["A7", "D minor", "E minor", "B7"], // a chord outside the key moves by the distance between them
    ["E7", "C major", "C minor", "E7"], // borrowed chords keep their quality into another mode
    ["G7", "C major", "C minor", "G7"], // the V stays major in a minor key
    ["G", "C major", "C minor", "G"],
    ["Dm7", "D minor", "F major", "Dm7"], // same notes: the relative key keeps its chords
    ["Bb", "D minor", "D dorian", "Bb"], // other modes just move by the distance between the tonics
    ["C#dim", "D minor", "G minor", "F#dim"], // the leading tone is sharp, even in a flat key
    ["C/E", "C major", "C minor", "Cm/Eb"],
    ["G/B", "C major", "C minor", "G/B"], // the major V keeps its leading tone in the bass too
    ["G7/B", "C major", "C minor", "G7/B"],
    ["Dm7", "C major", "F# major", "G#m7"], // a sharp key spells sharp
  ])("%s in %s becomes %s in %s", (chord, from, to, want) => {
    expect(chordMover(parseKey(from), parseKey(to))(chord)).toBe(want);
  });

  it("moves the chords on a key change, unless the same request sets the chords", () => {
    const moved = applyOps(discoSong(), [op({ action: "set_key", key: "E minor" })], { takes: [] }).song;
    expect(moved.key).toBe("E minor");
    expect(moved.progression.map((s) => s.chord)).toEqual(["Em7", "Gmaj7", "A"]);
    const chosen = applyOps(
      discoSong(),
      [op({ action: "set_progression", progression: [{ chord: "Am", bars: 4 }] }), op({ action: "set_key", key: "A minor" })],
      { takes: [] },
    ).song;
    expect(chosen.progression.map((s) => s.chord)).toEqual(["Am"]);
    // Keys are named the way they're written: Eb major, not D# major.
    expect(applyOps(discoSong(), [op({ action: "set_key", key: "Eb major" })], { takes: [] }).song.key).toBe("Eb major");
    expect(applyOps(discoSong(), [op({ action: "set_key", key: "F# major" })], { takes: [] }).song.key).toBe("F# major");
    // Chords that couldn't be read set nothing, so the key change still moves the old ones.
    const rejected = applyOps(
      discoSong(),
      [op({ action: "set_progression", progression: [{ chord: "Xyz", bars: 4 }] }), op({ action: "set_key", key: "E minor" })],
      { takes: [] },
    );
    expect(rejected.song.progression.map((s) => s.chord)).toEqual(["Em7", "Gmaj7", "A"]);
    expect(rejected.warnings).toContain("couldn't read chord 'Xyz'");
  });
});

describe("applyOps", () => {
  it("sets the disco progression and clamps tempo", () => {
    const { song } = applyOps(
      emptySong(),
      [op({ action: "set_progression", progression: discoSong().progression }), op({ action: "set_tempo", bpm: 999 })],
      { takes: [] },
    );
    expect(song.progression.map((s) => s.chord)).toEqual(["Dm7", "Fmaj7", "G"]);
    expect(loopBars(song)).toBe(4);
    expect(song.bpm).toBe(200);
  });

  it("drops unreadable chords but keeps the rest", () => {
    const { song, warnings } = applyOps(
      emptySong(),
      [op({ action: "set_progression", progression: [{ chord: "Dm7", bars: 2 }, { chord: "banana", bars: 1 }] })],
      { takes: [] },
    );
    expect(song.progression).toEqual([{ chord: "Dm7", bars: 2 }]);
    expect(warnings[0]).toMatch(/banana/);
  });

  it("swaps the chord synth for an organ with a Leslie and phaser", () => {
    const start = applyOps(discoSong(), [op({ action: "add_track", track: makeTrack("chords") })], { takes: [] }).song;
    const organ = makeTrack("chords", { instrument: "organ" });
    organ.fx.leslie = 0.8;
    organ.fx.phaser = 0.5;
    const { song } = applyOps(start, [op({ action: "update_track", track: organ })], { takes: [] });
    expect(song.tracks).toHaveLength(1);
    expect(song.tracks[0]).toMatchObject({ instrument: "organ", fx: { leslie: 0.8, phaser: 0.5 } });
  });

  it("falls back to the role's default when the instrument doesn't fit the role", () => {
    const wrong = makeTrack("bass", { instrument: "organ" as never, pattern: "four_on_floor" as never });
    const { song } = applyOps(discoSong(), [op({ action: "add_track", track: wrong })], { takes: [] });
    expect(song.tracks[0]).toMatchObject({ instrument: "synth_bass", pattern: "root" });
  });

  it("updates by role when the id is new ('make the bassline more live')", () => {
    const withBass = applyOps(discoSong(), [op({ action: "add_track", track: makeTrack("bass") })], { takes: [] }).song;
    const live = makeTrack("bass", { id: "bassline", instrument: "live_bass", pattern: "live", humanize: 0.6 });
    const { song } = applyOps(withBass, [op({ action: "update_track", track: live })], { takes: [] });
    expect(song.tracks).toHaveLength(1);
    expect(song.tracks[0]).toMatchObject({ id: "bass", instrument: "live_bass", pattern: "live" });
  });

  it("asks for a recording and creates the lead track it will land on", () => {
    const { song, record } = applyOps(discoSong(), [op({ action: "record_melody", track_id: "lead" })], { takes: [] });
    expect(record).toEqual({ trackId: "lead", bars: 4 });
    expect(song.tracks.find((t) => t.id === "lead")?.role).toBe("lead");
  });

  it("points a new vocal at the latest take and its words", () => {
    const take: MelodyTake = { id: "take1", bars: 4, startBar: 0, notes: [], lyrics: "a secret of getting on the moon" };
    const { song } = applyOps(
      discoSong(),
      [op({ action: "add_track", track: makeTrack("vocal", { instrument: "female_vocal" }) })],
      { takes: [take] },
    );
    expect(song.tracks[0].melody_id).toBe("take1");
    expect(trackLyrics(song.tracks[0], [take])).toBe("a secret of getting on the moon");
  });

  it("sings the words of the take it plays, not the newest take's", () => {
    const first: MelodyTake = { id: "take1", bars: 4, startBar: 0, notes: [], lyrics: "first words" };
    const second: MelodyTake = { id: "take2", bars: 4, startBar: 0, notes: [], lyrics: "second words" };
    const vocal = makeTrack("vocal", { instrument: "female_vocal", melody_id: "take1" });
    const { song } = applyOps(discoSong(), [op({ action: "add_track", track: vocal })], { takes: [first, second] });
    expect(song.tracks[0].melody_id).toBe("take1");
    expect(trackLyrics(song.tracks[0], [first, second])).toBe("first words");
  });

  it("records onto the track the op names even when that id already exists", () => {
    const withLead = applyOps(discoSong(), [op({ action: "add_track", track: makeTrack("lead") }), op({ action: "add_track", track: makeTrack("bass") })], { takes: [] }).song;
    const { record } = applyOps(withLead, [op({ action: "record_melody", track: makeTrack("lead"), track_id: "melody" })], { takes: [] });
    expect(record?.trackId).toBe("lead");
  });

  it("records onto any pitched part, adding it if needed, and a sung take makes it play that line", () => {
    const withBass = applyOps(discoSong(), [op({ action: "add_track", track: makeTrack("bass") })], { takes: [] }).song;
    expect(applyOps(withBass, [op({ action: "record_melody", track_id: "bass" })], { takes: [] }).record?.trackId).toBe("bass");
    const { song, record } = applyOps(discoSong(), [op({ action: "record_melody", track_id: "pad" })], { takes: [] });
    expect(record?.trackId).toBe("pad");
    expect(song.tracks[0].role).toBe("pad");

    const sung = attachTake(withBass, "bass", "take1").tracks[0];
    expect(sung).toMatchObject({ pattern: "melody", melody_id: "take1" });
    // A part that became drums while the take was recorded keeps its groove.
    const drums = { ...discoSong(), tracks: [makeTrack("drums", { id: "bass" })] };
    expect(attachTake(drums, "bass", "take1").tracks[0]).toMatchObject({ pattern: "four_on_floor", melody_id: null });
  });

  it("puts a take meant for the drums on a lead instead", () => {
    const withDrums = applyOps(discoSong(), [op({ action: "add_track", track: makeTrack("drums") })], { takes: [] }).song;
    const { song, record, warnings } = applyOps(withDrums, [op({ action: "record_melody", track_id: "drums" })], { takes: [] });
    expect(song.tracks.find((t) => t.id === record?.trackId)?.role).toBe("lead");
    expect(warnings[0]).toMatch(/can't sing a drums part/);
  });

  it("gives a part its own pattern back, and keeps it when nothing has been sung", () => {
    const take: MelodyTake = { id: "take1", bars: 4, startBar: 0, notes: [], lyrics: "" };
    const singing = makeTrack("bass", { pattern: "melody", melody_id: "take1" });
    const back = applyOps(discoSong(), [op({ action: "add_track", track: { ...singing, pattern: "walking" } })], { takes: [take] });
    expect(back.song.tracks[0]).toMatchObject({ pattern: "walking", melody_id: null });
    const nothingSung = applyOps(discoSong(), [op({ action: "add_track", track: singing })], { takes: [] });
    expect(nothingSung.song.tracks[0]).toMatchObject({ pattern: "root", melody_id: null });
  });

  it("rejects malformed rhythm overrides", () => {
    const { song } = applyOps(
      discoSong(),
      [
        op({ action: "add_track", track: makeTrack("perc", { id: "a", steps: "x.x.x.x.x.x.x.x." }) }),
        op({ action: "add_track", track: makeTrack("perc", { id: "b", steps: "x.x" }) }),
      ],
      { takes: [] },
    );
    expect(song.tracks.map((t) => t.steps)).toEqual(["x.x.x.x.x.x.x.x.", null]);
  });
});

describe("patterns", () => {
  const ctx = (song: Song, absStep: number, takes: MelodyTake[] = []) => ({
    song,
    absStep,
    takes: new Map(takes.map((t) => [t.id, t])),
  });

  it("walks the progression bar by bar and loops", () => {
    const song = discoSong();
    expect(chordAt(song, 0)?.slot.chord).toBe("Dm7");
    expect(chordAt(song, 16)?.slot.chord).toBe("Dm7");
    expect(chordAt(song, 32)?.slot.chord).toBe("Fmaj7");
    expect(chordAt(song, 48)?.slot.chord).toBe("G");
    expect(chordAt(song, 64)?.slot.chord).toBe("Dm7");
  });

  it("plays four on the floor", () => {
    const drums = makeTrack("drums");
    const kicks = Array.from({ length: 16 }, (_, s) => eventsAt(drums, ctx(discoSong(), s))).map((evs) =>
      evs.some((e) => e.kind === "hit" && e.hit === "kick"),
    );
    expect(kicks.map((k) => (k ? "x" : ".")).join("")).toBe("x...x...x...x...");
  });

  it("plays disco octaves on the chord root", () => {
    const bass = makeTrack("bass", { pattern: "disco_octaves", humanize: 0 });
    const notes = [0, 2, 4, 6].map((s) => (eventsAt(bass, ctx(discoSong(), s))[0] as NoteEvent).midis[0]);
    expect(notes).toEqual([38, 50, 38, 50]); // D2 / D3
  });

  it("repeats the same notes every loop, with humanized timing that varies pass to pass", () => {
    const bass = makeTrack("bass", { pattern: "live", humanize: 0.6 });
    const notes = (step: number) => eventsAt(bass, ctx(discoSong(), step)).map((e) => (e as NoteEvent).midis);
    for (const step of [0, 3, 6, 8, 10, 12, 14, 15]) expect(notes(step)).toEqual(notes(step + 64));
    expect(eventsAt(bass, ctx(discoSong(), 6))).toEqual(eventsAt(bass, ctx(discoSong(), 6)));
  });

  it("plays a recorded take in time with the bar it was sung over", () => {
    const take: MelodyTake = {
      id: "take1",
      bars: 2,
      startBar: 1,
      notes: [{ step: 0, len: 2, midi: 62, velocity: 0.8 }],
      lyrics: "",
    };
    const lead = makeTrack("lead", { melody_id: "take1", transpose: 12, humanize: 0 });
    expect(eventsAt(lead, ctx(discoSong(), 16, [take]))).toHaveLength(1);
    expect((eventsAt(lead, ctx(discoSong(), 48, [take]))[0] as NoteEvent).midis).toEqual([74]);
    expect(eventsAt(lead, ctx(discoSong(), 0, [take]))).toHaveLength(0);
  });

  it("plays a sung line on the bass two octaves down, and on the lead where it was sung", () => {
    const take: MelodyTake = {
      id: "take1",
      bars: 1,
      startBar: 0,
      notes: [
        { step: 0, len: 2, midi: 57, velocity: 0.8 }, // A3, sung
        { step: 4, len: 2, midi: 60, velocity: 0.8 },
      ],
      lyrics: "",
    };
    const at = (track: ReturnType<typeof makeTrack>) => (eventsAt(track, ctx(discoSong(), 0, [take]))[0] as NoteEvent).midis;
    expect(at(makeTrack("bass", { pattern: "melody", melody_id: "take1", humanize: 0 }))).toEqual([33]); // A1
    expect(at(makeTrack("lead", { melody_id: "take1", humanize: 0 }))).toEqual([57]);
    expect(at(makeTrack("arp", { pattern: "melody", melody_id: "take1", humanize: 0 }))).toEqual([69]); // an octave up, to the arp
    // Off its melody pattern, the bass plays its own line again.
    expect(at(makeTrack("bass", { pattern: "root", melody_id: "take1", humanize: 0 }))).not.toEqual([33]);
  });

  it("holds a note for the steps marked '-', up to the chord change", () => {
    const organ = makeTrack("chords", { instrument: "organ", pattern: "stabs", steps: "x-------x-------", humanize: 0 });
    const first = eventsAt(organ, ctx(discoSong(), 0))[0] as NoteEvent;
    expect(first.len).toBe(8);
    expect(eventsAt(organ, ctx(discoSong(), 1))).toEqual([]); // a hold doesn't strike again

    // Without holds, a stab stays short.
    expect((eventsAt(makeTrack("chords", { pattern: "stabs", humanize: 0 }), ctx(discoSong(), 0))[0] as NoteEvent).len).toBe(3);
  });

  it("stops a held note at a chord change and strikes the new chord", () => {
    // Dm7 for two bars, Fmaj7 and G one bar each, under one note held for all four bars.
    const held = makeTrack("chords", { steps: `x${"-".repeat(63)}`, humanize: 0 });
    const lens = [0, 16, 32, 48].map((s) => (eventsAt(held, ctx(discoSong(), s)) as NoteEvent[]).map((e) => e.len));
    expect(lens).toEqual([[32], [], [16], [16]]);
    // The bass follows the same rule.
    const bass = makeTrack("bass", { steps: `x${"-".repeat(63)}`, humanize: 0 });
    expect((eventsAt(bass, ctx(discoSong(), 32)) as NoteEvent[]).map((e) => e.len)).toEqual([16]);
  });

  it("stays silent with no progression", () => {
    expect(eventsAt(makeTrack("chords"), ctx(emptySong(), 0))).toEqual([]);
  });
});
