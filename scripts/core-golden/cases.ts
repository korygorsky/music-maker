// The cases behind the LumoraCore goldens (see ../core-golden.ts). Every value here goes through the web app's
// own code; nothing is computed twice. Random cases use a fixed seed, so the files only change when the
// TypeScript does.
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { SongLibrary, type StoredSong } from "../../src/app/library";
import { TapTempo } from "../../src/input/tapTempo";
import { extractProgression, parseLocally, parseSongCommand } from "../../src/intent/localParser";
import { emptySong, loopBars, trackLyrics } from "../../src/song/model";
import { applyOps, attachTake, defaultFx, findTrack, makeTrack, toggleMuted, togglePlaying, uniqueId } from "../../src/song/ops";
import { chordAt, eventsAt, hash, registerShift } from "../../src/song/patterns";
import {
  ChordSlotSchema,
  ExchangeSchema,
  FxSchema,
  INSTRUMENTS,
  IntentRequestSchema,
  IntentResponseSchema,
  IntentSchema,
  LibraryViewSchema,
  makeOp,
  MelodyNoteSchema,
  MelodyTakeSchema,
  OpSchema,
  PATTERNS,
  RATES,
  ROLE_PATTERNS,
  ROLES,
  SongCommandSchema,
  songName,
  SongSchema,
  summarizeTake,
  TakeSummarySchema,
  TrackSchema,
  type ChordSlot,
  type LibraryView,
  type MelodyTake,
  type Op,
  type Role,
  type Song,
  type Track,
} from "../../src/song/schema";
import {
  chordMover,
  chordNotes,
  hzToMidi,
  keyName,
  midiName,
  midiToHz,
  parseChord,
  parseKey,
  parsePitchClass,
  pitchClassName,
  spellPitchClass,
  voiceChord,
} from "../../src/song/theory";
import { describeOp } from "../../src/ui/describe";
import { memoryStore } from "../../src/testing/memoryStore";
import type { ZodType } from "zod";

type Golden = Record<string, unknown>;

export function buildGoldens(root: string): Record<string, Golden> {
  return {
    theory: theoryGolden(),
    ops: opsGolden(),
    patterns: patternsGolden(),
    parser: parserGolden(root),
    validation: validationGolden(),
    misc: miscGolden(),
  };
}

// --- shared fixtures ---------------------------------------------------------------------------------

/** mulberry32: a small seeded generator, so "random" cases are the same on every run. */
function random(seed: number) {
  let a = seed;
  const next = () => {
    a = (a + 0x6d2b79f5) | 0;
    let t = Math.imul(a ^ (a >>> 15), 1 | a);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
  const pick = <T>(xs: readonly T[]): T => xs[Math.floor(next() * xs.length)];
  const int = (lo: number, hi: number) => lo + Math.floor(next() * (hi - lo + 1));
  const chance = (p: number) => next() < p;
  return { next, pick, int, chance };
}

const ROOTS = ["C", "C#", "Db", "D", "D#", "Eb", "E", "F", "F#", "Gb", "G", "G#", "Ab", "A", "A#", "Bb", "B", "B♭", "F♯", "Cb", "E#"];
// The suffixes parseChord knows, plus spellings it doesn't.
const SUFFIXES = [
  "maj13", "maj11", "maj9", "maj7", "madd9", "m7b5", "dim7", "sus2", "sus4", "add9", "7sus4", "m13", "m11", "m9", "m7", "m6", "M7",
  "dim", "aug", "sus", "min", "maj", "13", "11", "9", "7", "6", "5", "m", "-", "+", "°", "",
  "M", "mM7", "7b9", "min7", "Maj7", "foo",
];
const ODD_CHORDS = [
  "H7", "Cfoo", "c", "cm", "", " ", "  D m7 ", "C/E/G", "C/H", "Dm7/", "/E", "C/e", "Dm7 / F", "Bbsus2", "F#m7b5", "C♯m", "D♭maj7",
  "G/B", "G7/B", "C/E", "Am/G", "F/A", "D/F#", "Eb/Bb", "Cmaj7/B", "C\tmaj7", "C7♯9", "Bb°", "A+", "E-", "Gsus",
];

const KEY_TEXTS = [
  "D minor", "Eb major", "Am", "F# major", "eb minor", "D Minor", "c dorian", "G mixolydian", "Bb phrygian", "E lydian",
  "A locrian", "Gm", "Gmaj", "Dmin7", "C", "", "xyz", "  F  minor", "B♭ major", "C# minor", "Db major", "F major", "A# minor",
  "Cb major", "D m", "dm", "E MAJOR", "g", "F#", "Bb", "Ab minor", "e♭ major", "C minor", "c major", "Gb major", "D# minor",
  "H minor", "minor", "Dmajor", "Dminor", "Em7", "Fdorian", "C mixolydian", "E phrygian", "F lydian", "A dorian",
];
const MODES = ["major", "minor", "dorian", "phrygian", "lydian", "mixolydian"];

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

const take = (id: string, notes: [number, number, number, number][], extra: Partial<MelodyTake> = {}): MelodyTake => ({
  id,
  bars: 2,
  startBar: 0,
  notes: notes.map(([step, len, midi, velocity]) => ({ step, len, midi, velocity })),
  lyrics: "",
  ...extra,
});

const TAKES: MelodyTake[] = [
  take("take1", [[0, 4, 55, 0.8], [4, 2, 57, 0.7], [8, 4, 60, 0.9], [16, 2, 62, 0.6], [20, 6, 59, 1]], { startBar: 1, lyrics: "a secret of getting on the moon" }),
  take("take2", [[0, 2, 72, 0.5], [3, 1, 74, 0.55], [6, 2, 76, 0.65], [12, 4, 79, 0.75]], { bars: 1, lyrics: "high line" }),
  take("take3", [], { bars: 4, lyrics: "" }),
];

// --- theory ------------------------------------------------------------------------------------------

function theoryGolden(): Golden {
  const chordSymbols = [...new Set([...ROOTS.flatMap((r) => SUFFIXES.map((s) => r + s)), ...ODD_CHORDS])];
  const chords = chordSymbols.map((symbol) => ({ symbol, chord: parseChord(symbol) }));

  const keyTexts = [...new Set([...KEY_TEXTS, ...ROOTS.flatMap((r) => MODES.map((m) => `${r} ${m}`))])];
  const keys = keyTexts.map((text) => {
    const key = parseKey(text);
    return { text, key, name: keyName(key) };
  });

  const pitchClasses = ["C", "c", "C#", "Db", "db", "E#", "Fb", "B♭", "F♯", "H", "", " G ", "Cb", "C##", "Bb7"].map((name) => ({
    name,
    pc: parsePitchClass(name),
  }));

  // Every key change between these keys, for every chord in the list.
  const moveKeys = [
    "C major", "C minor", "D minor", "D major", "E minor", "F major", "G minor", "G major", "F# major", "Eb major", "Bb minor",
    "A dorian", "G mixolydian", "E phrygian", "F lydian", "C# minor", "Ab major", "B major",
  ];
  const moveChords = [
    "Dm7", "Fmaj7", "G", "C/E", "Bbmaj7", "Bb", "Gsus4", "A7", "E7", "G7", "C#dim", "G/B", "G7/B", "Am", "Em7", "F", "C", "Dm",
    "Bdim", "Bm7b5", "Cmaj7", "Ebmaj7", "Ab", "D7", "Fm", "Cm7", "E", "A", "Gm7", "Dmin", "C°", "C+", "Caug", "Csus2", "Am/G",
    "Dm9", "Fmaj9", "G13", "F#m7", "Bb/D", "xyz", "C5",
  ];
  const moves = moveKeys.flatMap((from) =>
    moveKeys.map((to) => {
      const move = chordMover(parseKey(from), parseKey(to));
      return { from, to, out: moveChords.map((c) => move(c)) };
    }),
  );

  // Voice leading: progressions voiced in order at several registers, and every chord alone.
  const progressions = [
    ["Dm7", "Fmaj7", "G"],
    ["C", "G/B", "Am", "F/A", "Dm7", "G7"],
    ["Am", "F", "C", "G"],
    ["Cmaj13", "Fmaj11", "Dm9", "G13", "Em11", "A7sus4"],
    ["Bbmaj7", "Ebmaj7", "Am7b5", "D7", "Gm7", "C7", "Fmaj7"],
    ["C5", "F5", "G5"],
    ["Cdim7", "C#dim", "Daug", "Ebsus2", "Esus4", "F6", "Fm6", "Gadd9", "Abmadd9"],
    ["E", "B", "C#m", "A", "F#m", "G#m", "D#dim"],
  ];
  const centers = [28, 31, 40, 44, 52, 56, 60, 64, 67, 72, 76, 80, 88, 100];
  const voicings = progressions.flatMap((names) =>
    centers.map((center) => {
      let previous: number[] | null = null;
      const out = names.map((name) => (previous = voiceChord(parseChord(name)!, center, previous)));
      const alone = names.map((name) => voiceChord(parseChord(name)!, center, null));
      return { chords: names, center, led: out, alone };
    }),
  );
  const chordNoteCases = ["C", "Dm7", "G13", "F#m7b5", "Bb/D"].flatMap((name) =>
    [0, 2, 4, 6].map((octave) => ({ chord: name, octave, notes: chordNotes(parseChord(name)!, octave) })),
  );

  const midiNames = Array.from({ length: 160 }, (_, i) => i - 16).map((midi) => ({ midi, name: midiName(midi) }));
  const pitchClassNames = Array.from({ length: 40 }, (_, i) => i - 14).map((pc) => ({ pc, name: pitchClassName(pc) }));
  const spellings = moveKeys.map((k) => ({ key: k, names: Array.from({ length: 12 }, (_, pc) => spellPitchClass(pc, parseKey(k))) }));
  // Compared to within a millionth of a cent: Math.pow and Math.log2 round differently from Darwin's.
  const hz = Array.from({ length: 128 }, (_, midi) => ({ midi, hz: midiToHz(midi) }));
  const toMidi = [27.5, 55, 110, 132.3, 220, 261.63, 440, 466.16, 880, 1760, 4186].map((h) => ({ hz: h, midi: hzToMidi(h) }));

  return { chords, keys, pitchClasses, moveChords: [moveChords], moves, voicings, chordNotes: chordNoteCases, midiNames, pitchClassNames, spellings, hz, toMidi };
}

// --- ops ---------------------------------------------------------------------------------------------

const TRACK_IDS = ["chords", "bass", "Bass Line!", "  ", "", "lead", "drums", "x".repeat(30), "arp2", "perc", "__a__", "keys", "vocal", "pad", "Ünï", "tambourine"];
const STEPS = [
  null, "", "x.x.x.x.x.x.x.x.", "x.x", "x-------x-------", "-x..............", "X.O.G.x.o.g.....", "x... o... x... o...", "x...|o...|x...|o...",
  `x${"-".repeat(63)}`, "x".repeat(144), "abc.............", "x...............x...............", "..x-..x-..x-..x-",
];
const STYLES_SAID = ["disco", "  DISCO ", "House", "lofi", "jazz", "", "a very long style name that keeps going and going and going", "Ünicode Style", "techno", "funk", "none"];
const LYRICS = [null, "", "la la la", "w".repeat(400), "that's inside there's a secret"];

function randomTrack(r: ReturnType<typeof random>, takes: MelodyTake[]): Track {
  const role = r.pick(ROLES);
  return {
    id: r.chance(0.3) ? role : r.pick(TRACK_IDS),
    role,
    instrument: r.chance(0.6) ? (r.pick(INSTRUMENTS) as Track["instrument"]) : makeTrack(role).instrument,
    pattern: r.chance(0.6) ? (r.pick(PATTERNS) as Track["pattern"]) : r.pick(ROLE_PATTERNS[role] as readonly Track["pattern"][]),
    steps: r.pick(STEPS),
    octave: r.int(-3, 10),
    transpose: r.int(-30, 30),
    volume: r.pick([-1, 0, 0.25, 0.5, 0.8, 1, 1.5]),
    muted: r.chance(0.2),
    rate: r.pick(RATES),
    humanize: r.pick([-0.5, 0, 0.1, 0.45, 0.6, 1, 2]),
    swing: r.pick([-1, 0, 0.3, 0.5, 1, 1.2]),
    fx: {
      reverb: r.pick([-0.5, 0, 0.25, 0.7, 1, 1.5]),
      delay: r.pick([0, 0.35, 2]),
      phaser: r.pick([0, 0.6, -1]),
      leslie: r.pick([0, 0.75, 1.1]),
      chorus: r.pick([0, 0.3, 1]),
      distortion: r.pick([0, 0.5, 3]),
      filter: r.pick([0, 0.35, 1, 1.4]),
    },
    melody_id: r.pick([null, null, "nope", ...takes.map((t) => t.id)]),
    lyrics: r.pick(LYRICS),
  };
}

const CHORD_POOL = ["Dm7", "Fmaj7", "G", "C/E", "Am", "Bbsus2", "F#m7b5", "banana", "Xyz", "Ebmaj9", "G7/B", "C5", "  D m7 ", "H7"];

function randomOp(r: ReturnType<typeof random>, takes: MelodyTake[]): Op {
  const action = r.pick(["set_tempo", "set_key", "set_style", "set_progression", "add_track", "update_track", "remove_track", "record_melody", "play", "stop", "add_track", "update_track"] as const);
  const track = () => (r.chance(0.85) ? randomTrack(r, takes) : null);
  switch (action) {
    case "set_tempo":
      return makeOp({ action, bpm: r.pick([null, -10, 0, 59.4, 60, 120.5, 128, 199.5, 200.4, 999, 1e9, 87.49]) });
    case "set_key":
      return makeOp({ action, key: r.chance(0.1) ? null : r.pick(KEY_TEXTS) });
    case "set_style":
      return makeOp({ action, style: r.chance(0.1) ? null : r.pick(STYLES_SAID) });
    case "set_progression": {
      if (r.chance(0.1)) return makeOp({ action, progression: null });
      const n = r.pick([0, 1, 2, 3, 4, 17]);
      const progression: ChordSlot[] = Array.from({ length: n }, () => ({ chord: r.pick(CHORD_POOL), bars: r.pick([-3, 0, 1, 2, 4, 8, 9, 100]) }));
      return makeOp({ action, progression });
    }
    case "add_track":
    case "update_track":
      return makeOp({ action, track: track() });
    case "remove_track":
      return makeOp({ action, track_id: r.pick([null, "bass", "drums", "Bass", " lead ", "nope", "chords"]), track: r.chance(0.3) ? track() : null });
    case "record_melody":
      return makeOp({
        action,
        track_id: r.pick([null, "lead", "bass", "drums", "pad", "vocals", "singer", "Voice", "melody", "perc", "keys", "unknown", " Bass "]),
        track: r.chance(0.3) ? track() : null,
        bars: r.pick([null, 0, 3, 9, 100, -2]),
      });
    default:
      return makeOp({ action });
  }
}

function baseSongs(): Record<string, Song> {
  const disco = discoSong();
  const full: Song = {
    ...disco,
    style: "disco",
    tracks: [
      makeTrack("chords", { instrument: "organ", fx: { ...defaultFx(), leslie: 0.75 } }),
      makeTrack("bass", { pattern: "disco_octaves" }),
      makeTrack("drums", { instrument: "kit_disco", pattern: "disco" }),
      makeTrack("lead", { melody_id: "take1" }),
      makeTrack("perc", { id: "tambourine", instrument: "tambourine", pattern: "sixteenths" }),
    ],
  };
  const odd: Song = { ...emptySong(), bpm: 87.5, key: "F# major", style: "jazz", progression: [{ chord: "F#maj7", bars: 3 }, { chord: "D#m7", bars: 1 }, { chord: "G#m7/C#", bars: 2 }], playing: false };
  return { empty: emptySong(), disco, full, odd };
}

function opsGolden(): Golden {
  const songs = baseSongs();
  const takeSets: Record<string, MelodyTake[]> = { none: [], one: [TAKES[0]], all: TAKES };
  const cases: unknown[] = [];
  const add = (name: string, song: string, takes: string, ops: Op[]) => {
    for (const o of ops) OpSchema.parse(o); // only ops Claude could actually send
    const before = songs[song];
    const result = applyOps(before, ops, { takes: takeSets[takes] });
    const described = ops.map((o) => describeOp(o, before, result.song));
    cases.push({ name, song, takes, ops, result, described });
  };

  // The scenarios the TypeScript tests describe.
  const organ = makeTrack("chords", { instrument: "organ" });
  organ.fx.leslie = 0.8;
  organ.fx.phaser = 0.5;
  add("key change moves the chords", "disco", "none", [makeOp({ action: "set_key", key: "E minor" })]);
  add("chords set in the same request keep their key", "disco", "none", [makeOp({ action: "set_progression", progression: [{ chord: "Am", bars: 4 }] }), makeOp({ action: "set_key", key: "A minor" })]);
  add("unreadable chords don't count as set", "disco", "none", [makeOp({ action: "set_progression", progression: [{ chord: "Xyz", bars: 4 }] }), makeOp({ action: "set_key", key: "E minor" })]);
  add("disco progression and clamped tempo", "empty", "none", [makeOp({ action: "set_progression", progression: discoSong().progression }), makeOp({ action: "set_tempo", bpm: 999 })]);
  add("organ with a Leslie and phaser", "disco", "none", [makeOp({ action: "add_track", track: makeTrack("chords") }), makeOp({ action: "update_track", track: organ })]);
  add("instrument that doesn't fit the role", "disco", "none", [makeOp({ action: "add_track", track: makeTrack("bass", { instrument: "organ" as never, pattern: "four_on_floor" as never }) })]);
  add("update by role", "disco", "none", [makeOp({ action: "add_track", track: makeTrack("bass") }), makeOp({ action: "update_track", track: makeTrack("bass", { id: "bassline", instrument: "live_bass", pattern: "live", humanize: 0.6 }) })]);
  add("record creates a lead", "disco", "none", [makeOp({ action: "record_melody", track_id: "lead" })]);
  add("record on drums goes to a lead", "full", "one", [makeOp({ action: "record_melody", track_id: "drums" })]);
  add("vocal points at the latest take", "disco", "all", [makeOp({ action: "add_track", track: makeTrack("vocal", { instrument: "female_vocal" }) })]);
  add("play and stop", "full", "none", [makeOp({ action: "stop" }), makeOp({ action: "play" }), makeOp({ action: "stop" })]);

  const r = random(20261220);
  for (let i = 0; i < 400; i++) {
    const song = r.pick(Object.keys(songs));
    const takes = r.pick(Object.keys(takeSets));
    const ops = Array.from({ length: r.int(1, 5) }, () => randomOp(r, takeSets[takes]));
    add(`random ${i}`, song, takes, ops);
  }

  // The smaller helpers, on the same songs.
  const helpers = Object.entries(songs).map(([name, song]) => ({
    song: name,
    loopBars: loopBars(song),
    attach: song.tracks.map((t) => attachTake(song, t.id, "take9").tracks),
    attachMissing: attachTake(song, "nope", "take9").tracks,
    toggleMuted: song.tracks.map((t) => toggleMuted(song, t.id).tracks.map((x) => x.muted)),
    togglePlaying: togglePlaying(song).playing,
    find: ["bass", "BASS", " drums ", "tambourine", "perc", "lead", "nope", ""].map((q) => findTrack(song, q)?.id ?? null),
    uniqueIds: ["bass", "drums", "Lead!", "", "tambourine", "chords"].map((base) => uniqueId(song, base)),
  }));
  const madeTracks = ROLES.map((role) => makeTrack(role));
  const madeWith = [
    makeTrack("arp", { fx: { reverb: 0.9 } as never }),
    makeTrack("pad", { id: "strings", instrument: "strings", volume: 0.2 }),
    makeTrack("vocal", { melody_id: "take1", lyrics: "hey", transpose: 12 }),
  ];
  const lyrics = [
    makeTrack("vocal", { melody_id: "take1" }),
    makeTrack("vocal", { melody_id: "take1", lyrics: "own words" }),
    makeTrack("vocal", { melody_id: "take3" }),
    makeTrack("vocal", { melody_id: "nope" }),
    makeTrack("vocal"),
    makeTrack("vocal", { lyrics: "" }),
  ].map((t) => trackLyrics(t, TAKES));
  return { songs, cases, helpers, madeTracks, madeWith, lyrics, takes: TAKES, summaries: [...TAKES.map(summarizeTake)] };
}

// --- patterns ----------------------------------------------------------------------------------------

function patternsGolden(): Golden {
  const songs: Record<string, Song> = {
    disco: discoSong(),
    long: { ...discoSong(), progression: [{ chord: "Am7", bars: 3 }, { chord: "D7", bars: 1 }, { chord: "Gmaj7/B", bars: 2 }, { chord: "C5", bars: 1 }, { chord: "Fsus4", bars: 1 }] },
    one: { ...discoSong(), progression: [{ chord: "C", bars: 1 }] },
    slash: { ...discoSong(), progression: [{ chord: "C/E", bars: 1 }, { chord: "G/B", bars: 1 }, { chord: "Am", bars: 1 }, { chord: "F/A", bars: 1 }] },
    rich: { ...discoSong(), progression: [{ chord: "Dm9", bars: 2 }, { chord: "G13", bars: 2 }, { chord: "Cmaj13", bars: 1 }, { chord: "A7sus4", bars: 1 }] },
    unreadable: { ...discoSong(), progression: [{ chord: "Dm7", bars: 1 }, { chord: "banana", bars: 2 }, { chord: "G", bars: 1 }] },
    empty: emptySong(),
  };
  const takes = new Map(TAKES.map((t) => [t.id, t]));
  const steps = (song: Song) => {
    const loop = loopBars(song) * 16;
    return [...Array.from({ length: loop * 2 }, (_, i) => i), ...Array.from({ length: 24 }, (_, i) => 10000 + i), ...Array.from({ length: 20 }, (_, i) => 123456 + i), -1, -17];
  };

  const tracks: { song: string; track: Track }[] = [];
  for (const role of ROLES) {
    for (const pattern of ROLE_PATTERNS[role] as readonly Track["pattern"][]) {
      const base = makeTrack(role, { pattern });
      tracks.push({ song: "disco", track: base });
      tracks.push({ song: "disco", track: { ...base, id: `${role}_x`, humanize: 0, swing: 0.5 } });
      for (const song of ["long", "slash", "rich", "empty"]) tracks.push({ song, track: base });
    }
  }
  for (const rate of RATES) for (const pattern of ROLE_PATTERNS.arp) tracks.push({ song: "long", track: makeTrack("arp", { pattern, rate, id: `arp_${rate}` }) });
  for (const octave of [0, 2, 3, 5, 7]) {
    for (const role of ["chords", "pad", "bass", "arp"] as const) tracks.push({ song: "rich", track: makeTrack(role, { octave, humanize: 0.3 }) });
  }
  // Only rhythms sanitizeTrack lets through ("x...|o..." comes out as "x...o..."): the app never plays others.
  const playable = STEPS.map((steps) => applyOps(emptySong(), [makeOp({ action: "add_track", track: makeTrack("perc", { steps }) })], { takes: [] }).song.tracks[0].steps);
  for (const steps of new Set(playable)) {
    if (steps === null) continue;
    for (const role of ["chords", "keys", "pad", "bass", "perc"] as const) {
      tracks.push({ song: "disco", track: makeTrack(role, { steps, id: `${role}_steps` }) });
      tracks.push({ song: "long", track: makeTrack(role, { steps, pattern: role === "chords" ? "sustained" : makeTrack(role).pattern }) });
    }
  }
  // Sung takes on every part that can play one, moved into its register, plus takes that can't play.
  for (const role of ["lead", "vocal", "bass", "keys", "arp", "chords", "pad"] as const) {
    for (const t of TAKES) tracks.push({ song: "disco", track: makeTrack(role, { pattern: "melody", melody_id: t.id, transpose: role === "vocal" ? 12 : 0 }) });
    tracks.push({ song: "disco", track: makeTrack(role, { pattern: "melody", melody_id: null }) });
    tracks.push({ song: "one", track: makeTrack(role, { pattern: "melody", melody_id: "take2", transpose: -5, humanize: 0 }) });
  }
  tracks.push({ song: "disco", track: makeTrack("drums", { muted: true }) });
  tracks.push({ song: "one", track: makeTrack("drums", { pattern: "live_groove" }) }); // no fill in a one-bar loop
  tracks.push({ song: "unreadable", track: makeTrack("chords") });
  tracks.push({ song: "unreadable", track: makeTrack("drums", { pattern: "live_groove" }) });

  const playback = tracks.map(({ song, track }) => {
    const s = songs[song];
    const events = steps(s).flatMap((absStep) => {
      const evs = eventsAt(track, { song: s, absStep, takes });
      return evs.length ? [[absStep, evs]] : [];
    });
    return { song, track, events };
  });

  const chords = Object.entries(songs).map(([name, song]) => ({
    song: name,
    at: steps(song).map((absStep) => {
      const at = chordAt(song, absStep);
      return at && { step: absStep, chord: at.slot.chord, bars: at.slot.bars, slotIndex: at.slotIndex, barInSlot: at.barInSlot, next: at.next.symbol };
    }),
  }));

  const shifts = ROLES.flatMap((role) => [1, 3, 5].flatMap((octave) => TAKES.map((t) => ({ role, octave, take: t.id, shift: registerShift(makeTrack(role, { octave }), t) }))));
  const hashes = [0, 1, 7, 15, 16, 31, 1000, 65535, 1e6, -3].flatMap((n) => [3, 7, 11, 23, 34, 1020].map((salt) => [n, salt, hash(n, salt)]));
  return { songs, playback, chords, shifts, hashes };
}

// --- the offline rules -------------------------------------------------------------------------------

const LIBRARY: LibraryView = { current: "Draft", saved: ["Disco jam", "Night Drive", "Lofi sketch", "Bass song", "Drum jam", "Chorus idea", "Piano thing"] };

/** Replays sentences through the rules and applyOps, like the app does (and localParser.test.ts). */
function replay(lines: string[], takes: MelodyTake[], start: Song = emptySong()) {
  let song = start;
  let lastTrackId: string | null = null;
  const steps: unknown[] = [];
  for (const line of lines) {
    const before = song;
    const intent = parseLocally(line, song, { takes, lastTrackId, library: LIBRARY });
    const result = applyOps(song, intent.ops, { takes });
    song = result.song;
    const touched = intent.ops.map((o) => o.track?.id).filter(Boolean);
    lastTrackId = (touched.at(-1) as string | undefined) ?? lastTrackId;
    steps.push({ line, intent, result, described: intent.ops.map((o) => describeOp(o, before, result.song)) });
  }
  return { song, lastTrackId, steps };
}

const VIDEO = [
  "We're producing a music track using only our voice. We want some chords.",
  "We want them to be kind of disco-y.",
  "D minor 7, 2 bars, into F major 7, into G. Synth.",
  "Can you change it to more like an organ sound, but like with a Leslie and a kind of phaser on it",
  "Yeah, that's sick. Let's bring in a bass line.",
  "Make the bassline more live.",
  "All right, how about like a housey piano, classic kind of house piano sound",
  "Nice. That's sick.",
  "Arpeggiator type thing, like a kind of sparkling on top of everything",
  "Perfect. Bring in a tambourine.",
  "I want to put in a lead line. I'll sing it to you.",
];

/** The commands spoken to the Mac app's spike (mac/Lumora/Spikes.swift). */
const SPIKE = [
  "bring in a tambourine",
  "make the bassline more live",
  "more reverb on the keys",
  "change the key to E minor",
  "D minor 7, two bars, into F major 7, into G",
  "make it an organ with a Leslie and a phaser",
  "128 BPM",
  "sparkly arpeggiator on top",
  "disco chords D minor 7 two bars into F major 7 into G",
  "bring in a bass line",
  "disco drums",
];

const EXTRA = [
  "make it faster", "slow it down", "speed up", "00 bpm", "make it 95 beats per minute", "lofi please", "hip hop beat", "hip-hop", "lo-fi",
  "house piano", "housey kind of piano", "techno", "make it funky", "funk bass", "acid bass", "sub bass please", "slap bass", "add a rhodes",
  "electric piano", "brass section", "horns", "add strings", "a pad", "pluck synth", "bell arp", "add an 808 kit", "909 drums", "real drums",
  "acoustic drums", "add a cowbell", "conga", "shaker and a clap", "rimshot", "open hat", "add a male vocal", "a choir", "a baritone voice",
  "a woman singing", "add a singer", "my own voice", "more chorus", "less reverb", "dry it up, no reverb", "no delay", "add some echo",
  "make it dirty", "crunchy bass", "darker", "muffled pads", "brighter", "open it up", "louder", "turn it down", "softer", "more of the bass",
  "less of the drums", "swing it", "put a rotary on it", "phaser on the keys", "stop", "pause", "play", "start", "play it", "stop the music",
  "remove the bass", "drop the drums", "get rid of the pad", "cut the arp", "mute the perc", "lose the lead", "in E flat minor",
  "key of B flat", "key to F sharp", "change the key to G", "switch to D major", "in c sharp minor", "take it to A flat major",
  "E flat major 7 into A flat", "F sharp minor seven, 2 bars, into B", "C sus 4 into C", "G diminished then A augmented", "D add 9 chord",
  "E minor add nine into C", "A minor nine into D nine", "C major sixth into A minor 6", "a chord of C", "C chord", "A into D",
  "a minor into f", "play A for 2 bars then D", "chords: Am, F, C, G", "Dm7 Fmaj7 G", "Gm9 C9", "B♭ into F", "save", "save the song",
  "Save it as “Sunset Disco”", "save this called 'Night Ride'", "please save it as named Late Show", "load the night one", "open Bass song",
  "open the bass song", "open the piano thing", "go back to the disco one", "load something", "new song please", "okay, new song",
  "clear everything", "blank slate", "start fresh", "start over", "let's start a new song", "can we start a new song please",
  "sing", "hum", "humming", "singing the strings", "let me record the keys", "record the arp", "record the pad please",
  "i'll record a vocal", "record a vocal take", "don't record", "stop recording", "can you record the lead and make it louder",
  "sing a line, then add drums", "hum the bass but louder", "Let me sing the bass, with delay", "record on the strings with reverb",
  "make the drumline louder", "the drumbeat is too loud, turn it down", "more swing on the drumkit", "add a drum kit",
  "Ünïcode chords", "C’est la vie", "  ", "", "?", "D", "A", "Bb", "B flat", "128", "make it 300 bpm", "40 bpm", "120bpm",
];

function parserGolden(root: string): Golden {
  // Every string in the rules' tests is said to the rules (some are expected values, not sentences: harmless).
  const testFile = readFileSync(join(root, "src/intent/localParser.test.ts"), "utf8");
  const quoted = [...testFile.matchAll(/"((?:[^"\\\n]|\\.)*)"/g)].map((m) => JSON.parse(`"${m[1]}"`) as string);
  const transcripts = [...new Set([...VIDEO, ...SPIKE, ...quoted, ...EXTRA])];

  const sungTake = take("take1", [[0, 4, 55, 0.8]], { bars: 4, lyrics: "that's inside there's a secret of getting on the moon" });
  const base = replay(["we want some disco chords", "add a bassline"], []);
  const video = replay(VIDEO, [sungTake]);
  const everything = replay(["disco chords D minor 7 two bars into F major 7 into G", "bring in a bass line", "disco drums", "sparkly arpeggiator on top", "add a tambourine", "add a pad", "add a piano", "add a lead", "add a female vocal"], TAKES);
  const contexts = {
    empty: { song: emptySong(), takes: [] as MelodyTake[], lastTrackId: null as string | null },
    base: { song: base.song, takes: [] as MelodyTake[], lastTrackId: null },
    video: { song: video.song, takes: [sungTake], lastTrackId: video.lastTrackId },
    everything: { song: everything.song, takes: TAKES, lastTrackId: "keys" },
    jazz: { song: { ...everything.song, style: "jazz", key: "Bb major", bpm: 110.5 }, takes: TAKES.slice(1), lastTrackId: "nope" },
  };

  const cases = transcripts.flatMap((transcript) =>
    Object.entries(contexts).map(([context, c]) => {
      const intent = parseLocally(transcript, c.song, { takes: c.takes, lastTrackId: c.lastTrackId, library: LIBRARY });
      const result = applyOps(c.song, intent.ops, { takes: c.takes });
      // The whole song after each sentence is in the sessions below; here, what applying the intent reported.
      const applied = { record: result.record, warnings: result.warnings, tracks: result.song.tracks.map((t) => t.id) };
      return { context, transcript, intent, applied, described: intent.ops.map((o) => describeOp(o, c.song, result.song)) };
    }),
  );

  const sessions = [
    { takes: [] as MelodyTake[], lines: VIDEO },
    { takes: [sungTake], lines: [...VIDEO, "Go live drums", "Change it to like a female vocal"] },
    { takes: [], lines: SPIKE },
    { takes: [], lines: ["Bring in some drums", "Make it 128 bpm", "Kill the drums"] },
    { takes: [], lines: ["Bring in a bass line", "Some chords please", "put a lot of distortion on the bass"] },
    { takes: [], lines: ["play D minor 7 two bars into F major 7 into G", "change the key to E minor", "key of G", "take it to F sharp major"] },
    { takes: TAKES, lines: ["we want some disco chords", "add some live drums", "four on the flour", "let me sing the bass and make it louder", "add a choir", "make it brighter"] },
    { takes: [], lines: ["C major to A minor to F to G", "make it lofi", "add a pad", "mute the drumbeat", "more of the pad", "swing"] },
  ].map((s) => ({ takes: s.takes.map((t) => t.id), lines: s.lines, steps: replay(s.lines, s.takes).steps }));

  const progressions = transcripts.map((t) => [t, extractProgression(t)]);
  const songCommands = transcripts.map((t) => [t, parseSongCommand(t, LIBRARY)]);
  return { library: LIBRARY, contexts, cases, sessions, progressions, songCommands };
}

// --- validation: what the schemas accept, as zod decides ----------------------------------------------

function mutations(value: unknown, r: ReturnType<typeof random>, depth = 0): unknown[] {
  const out: unknown[] = [];
  if (value === null || typeof value !== "object") return out;
  if (Array.isArray(value)) {
    if (value.length) {
      out.push(value.slice(1));
      for (const m of mutations(value[0], r, depth + 1)) out.push([m, ...value.slice(1)]);
    }
    out.push([...value, 42]);
    return out;
  }
  const obj = value as Record<string, unknown>;
  for (const key of Object.keys(obj)) {
    const v = obj[key];
    const swap = (nv: unknown) => out.push({ ...obj, [key]: nv });
    const { [key]: _, ...without } = obj;
    out.push(without);
    swap(null);
    if (typeof v === "number") {
      swap(String(v));
      swap(true);
      if (!STRICTER_NUMBERS.has(key)) swap(v + 0.5);
      swap(-v - 1);
    } else if (typeof v === "string") {
      swap(7);
      swap("not_a_real_value");
      swap("");
      swap("y".repeat(70));
      if (key === "said" || key === "reply" || key === "transcript") swap("z".repeat(2001));
    } else if (typeof v === "boolean") {
      swap(1);
      swap("true");
    } else if (v !== null && typeof v === "object" && depth < 2) {
      for (const m of mutations(v, r, depth + 1)) swap(m);
      swap("{}");
      swap(Array.isArray(v) ? {} : []);
    }
  }
  out.push({ ...obj, extra_key: "ignored" });
  return out;
}

/** Numbers zod takes as any number but LumoraCore keeps as whole numbers: the recorder only ever writes
 * whole steps, lengths, MIDI notes and bars (see the package README). Not mutated into fractions. */
const STRICTER_NUMBERS = new Set(["step", "len", "midi", "startBar", "bars", "notes"]);

function validationGolden(): Golden {
  const r = random(7);
  const track = makeTrack("vocal", { melody_id: "take1", lyrics: "hey", steps: "x...o...g...x---" });
  const song: Song = { ...discoSong(), tracks: [track, makeTrack("bass")] };
  const intent = {
    reply: "Disco chords, coming up",
    ops: [makeOp({ action: "set_progression", progression: discoSong().progression }), makeOp({ action: "add_track", track }), makeOp({ action: "record_melody", track_id: "lead", bars: 4 })],
    song_command: { action: "save", name: "Disco jam" },
  };
  const { playing: _playing, ...songView } = song;
  const request = { transcript: "make it disco", song: songView, takes: TAKES.map(summarizeTake), recent: [{ said: "hi", reply: "hey" }], library: LIBRARY };
  const samples: [string, ZodType, unknown][] = [
    ["Fx", FxSchema, track.fx],
    ["ChordSlot", ChordSlotSchema, { chord: "Dm7", bars: 2 }],
    ["Track", TrackSchema, track],
    ["Song", SongSchema, song],
    ["Op", OpSchema, intent.ops[1]],
    ["Op", OpSchema, intent.ops[0]],
    ["SongCommand", SongCommandSchema, intent.song_command],
    ["Intent", IntentSchema, intent],
    ["Intent", IntentSchema, { reply: "", ops: [], song_command: null }],
    ["MelodyNote", MelodyNoteSchema, TAKES[0].notes[0]],
    ["MelodyTake", MelodyTakeSchema, TAKES[0]],
    ["TakeSummary", TakeSummarySchema, summarizeTake(TAKES[0])],
    ["Exchange", ExchangeSchema, { said: "make it faster", reply: "128 BPM" }],
    ["LibraryView", LibraryViewSchema, LIBRARY],
    ["IntentRequest", IntentRequestSchema, request],
    ["IntentResponse", IntentResponseSchema, { intent, model: "claude-opus-5-5", ms: 812 }],
  ];
  const cases = samples.flatMap(([schema, zod, sample]) =>
    [sample, ...mutations(sample, r)].map((input) => {
      const parsed = zod.safeParse(input);
      return { schema, input, ok: parsed.success, output: parsed.success ? parsed.data : null };
    }),
  );
  // Edge lengths. zod's max() counts code points, not JavaScript's UTF-16 length: 1001 🎹 fit in 2000.
  const lengths = [
    ["Exchange", ExchangeSchema, { said: "x".repeat(2000), reply: "y".repeat(500) }],
    ["Exchange", ExchangeSchema, { said: "x".repeat(2001), reply: "" }],
    ["Exchange", ExchangeSchema, { said: "🎹".repeat(1000), reply: "" }],
    ["Exchange", ExchangeSchema, { said: "🎹".repeat(1001), reply: "" }],
    ["LibraryView", LibraryViewSchema, { current: "x".repeat(60), saved: Array.from({ length: 100 }, (_, i) => `song ${i}`) }],
    ["LibraryView", LibraryViewSchema, { current: "x", saved: Array.from({ length: 101 }, (_, i) => `song ${i}`) }],
    ["LibraryView", LibraryViewSchema, { current: "é".repeat(61), saved: [] }],
    ["IntentRequest", IntentRequestSchema, { ...request, transcript: "" }],
    ["IntentRequest", IntentRequestSchema, { ...request, recent: Array.from({ length: 13 }, () => ({ said: "a", reply: "b" })) }],
    ["IntentRequest", IntentRequestSchema, { ...request, takes: Array.from({ length: 51 }, () => summarizeTake(TAKES[1])) }],
    ["Track", TrackSchema, { ...track, octave: 4.0000001 }],
    ["Track", TrackSchema, { ...track, octave: 2 ** 53 }],
    ["Track", TrackSchema, { ...track, transpose: -(2 ** 53 - 1) }],
  ] as [string, ZodType, unknown][];
  for (const [schema, zod, input] of lengths) {
    const parsed = zod.safeParse(input);
    cases.push({ schema, input, ok: parsed.success, output: parsed.success ? parsed.data : null });
  }

  // Stored songs, as the library reads them back: the ones that don't fit are skipped.
  const stored: StoredSong = { id: "a", name: "Disco jam", draft: false, savedAt: 1766246400000, song, takes: TAKES };
  const storedCases = [stored, ...mutations(stored, r), { ...stored, name: "x".repeat(60) }, { ...stored, name: "x".repeat(61) }, { ...stored, id: "" }, { ...stored, name: " padded " }]
    .map((input) => {
      const store = memoryStore();
      store.data.set("music-maker.songs", JSON.stringify([input]));
      const kept = new SongLibrary(store).list();
      return { input, kept: kept.length === 1, output: kept[0] ?? null };
    });
  return { cases, stored: storedCases };
}

// --- the rest: tap tempo, song names -------------------------------------------------------------------

function miscGolden(): Golden {
  const r = random(42);
  const taps = Array.from({ length: 40 }, () => {
    const tapper = new TapTempo();
    let now = r.int(0, 5000);
    const times: number[] = [];
    const readings: unknown[] = [];
    for (let i = 0; i < r.int(1, 30); i++) {
      if (r.chance(0.05)) {
        tapper.reset();
        times.push(-1);
        readings.push("reset");
        continue;
      }
      now += r.pick([80, 120, 149, 150, 151, 333, 400, 480, 500, 520, 600, 1000, 1999, 2000, 2001, 3000]) + r.next() * 7;
      times.push(now);
      readings.push(tapper.tap(now));
    }
    return { times, readings };
  });
  const names = ["", "  ", "Night Drive", "  Night Drive ", "x".repeat(70), `${" ".repeat(10)}${"y".repeat(55)}  `, `${"z".repeat(59)} tail`, "🎹".repeat(40), "\tTabbed\n", "\u00a0nbsp\u00a0", "\ufeffbom"].map(
    (raw) => [raw, songName(raw)],
  );
  return { taps, names };
}
