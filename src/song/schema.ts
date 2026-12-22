// The song model and the edit operations the AI returns.
// Shared by the browser and the server (the server hands IntentSchema to Claude as its output format),
// so keep it free of browser-only imports.
import { z } from "zod";
import { midiName } from "./theory.ts";

export const ROLES = ["chords", "keys", "pad", "bass", "arp", "lead", "vocal", "drums", "perc"] as const;
export type Role = (typeof ROLES)[number];

/** Instruments each role may use. The first one is the role's default. */
export const ROLE_INSTRUMENTS = {
  chords: ["synth", "organ", "house_piano", "electric_piano", "strings", "pad", "pluck", "brass"],
  keys: ["house_piano", "electric_piano", "organ", "synth", "pluck", "strings", "brass"],
  pad: ["pad", "strings", "synth", "organ"],
  bass: ["synth_bass", "live_bass", "sub_bass", "acid_bass", "slap_bass"],
  arp: ["sparkle", "pluck", "bell", "synth"],
  lead: ["saw_lead", "square_lead", "flute", "whistle", "synth"],
  vocal: ["female_vocal", "male_vocal", "choir"],
  drums: ["kit_909", "kit_808", "kit_live", "kit_disco"],
  perc: ["tambourine", "shaker", "clap", "cowbell", "conga", "rimshot", "open_hat"],
} as const satisfies Record<Role, readonly string[]>;

export type Instrument = (typeof ROLE_INSTRUMENTS)[Role][number];
export type RoleInstrument<R extends Role> = (typeof ROLE_INSTRUMENTS)[R][number];
// z.enum needs a non-empty tuple; the cast only restates that, the element type stays the literal union.
export const INSTRUMENTS = [...new Set(Object.values(ROLE_INSTRUMENTS).flat())] as [Instrument, ...Instrument[]];

/** Patterns each role may use. The first one is the role's default. */
export const ROLE_PATTERNS = {
  chords: ["sustained", "stabs", "offbeat", "pulse", "syncopated", "house_stabs", "melody"],
  keys: ["house_stabs", "stabs", "offbeat", "syncopated", "sustained", "pulse", "melody"],
  pad: ["sustained", "pulse", "melody"],
  bass: ["root", "disco_octaves", "live", "walking", "syncopated", "offbeat", "melody"],
  arp: ["up", "down", "updown", "random", "melody"],
  lead: ["melody"],
  vocal: ["melody"],
  drums: ["four_on_floor", "disco", "house", "live_groove", "breakbeat", "halftime"],
  perc: ["eighths", "sixteenths", "offbeats", "backbeat", "quarters"],
} as const satisfies Record<Role, readonly string[]>;

export type Pattern = (typeof ROLE_PATTERNS)[Role][number];
export type RolePattern<R extends Role> = (typeof ROLE_PATTERNS)[R][number];
export const PATTERNS = [...new Set(Object.values(ROLE_PATTERNS).flat())] as [Pattern, ...Pattern[]];

/**
 * What kind of part a role is. Code that treats several roles alike (chords, keys and pad all play the
 * progression; lead and vocal both play a sung take) asks the family, never a list of roles.
 */
export type Family = "harmony" | "bass" | "arp" | "melody" | "drums" | "perc";
export const ROLE_FAMILY: Record<Role, Family> = {
  chords: "harmony",
  keys: "harmony",
  pad: "harmony",
  bass: "bass",
  arp: "arp",
  lead: "melody",
  vocal: "melody",
  drums: "drums",
  perc: "perc",
};
export const familyOf = (role: Role): Family => ROLE_FAMILY[role];
/** Drums and percussion: tracks that play hits, not pitches. */
export const isRhythmic = (role: Role): boolean => ROLE_FAMILY[role] === "drums" || ROLE_FAMILY[role] === "perc";
/** The parts with a "melody" pattern, which plays a sung take: every pitched part (a sung bassline, a line
 * for the strings), and lead and vocal always. Drums and percussion have none. */
export const canPlayTake = (role: Role): boolean => (ROLE_PATTERNS[role] as readonly string[]).includes("melody");
/** The part that gets a line sung for this role: the role itself, or a lead for drums and percussion. */
export const takeRole = (role: Role): Role => (canPlayTake(role) ? role : "lead");
export const playsTake = (track: Pick<Track, "pattern">): boolean => track.pattern === "melody";

export const RATES = ["1/4", "1/8", "1/16", "1/32"] as const;

/** Register guidance, shared by the output schema and the system prompt so the model hears one rule. */
export const OCTAVE_GUIDE = "register: bass 1-2, chords/keys/pad 3-4, arp 5-6, lead 4-5";

export const FxSchema = z.object({
  reverb: z.number().describe("0-1 send to the room reverb"),
  delay: z.number().describe("0-1 send to the tempo-synced dotted-eighth delay"),
  phaser: z.number().describe("0-1 phaser mix"),
  leslie: z.number().describe("0-1 rotary speaker (Leslie) amount: tremolo + vibrato + pan"),
  chorus: z.number().describe("0-1 chorus mix"),
  distortion: z.number().describe("0-1 drive"),
  filter: z.number().describe("low-pass cutoff, 1 = fully open, 0 = very dark"),
});
export type Fx = z.infer<typeof FxSchema>;

export const TrackSchema = z.object({
  id: z.string().describe("short unique id, e.g. 'chords', 'bass', 'arp2'"),
  role: z.enum(ROLES),
  instrument: z.enum(INSTRUMENTS),
  pattern: z.enum(PATTERNS),
  steps: z
    .string()
    .nullable()
    .describe(
      "optional rhythm override for chords, keys, bass and perc: 16 characters per bar, 'x' = accented hit, 'o' = normal hit, 'g' = ghost note, '.' = rest, '-' = keep holding the note before (\"x-------\" rings for half a bar; holds stop at a chord change). Null uses the pattern.",
    ),
  octave: z.number().int().describe(OCTAVE_GUIDE),
  transpose: z.number().int().describe("semitones added to a recorded melody (lead/vocal), else 0"),
  volume: z.number().describe("0-1"),
  muted: z.boolean(),
  rate: z.enum(RATES).describe("note rate for arp tracks"),
  humanize: z.number().describe("0-1 timing and velocity looseness; 'live' feel is 0.4-0.7"),
  swing: z.number().describe("0-1 swing of the off 16ths"),
  fx: FxSchema,
  melody_id: z
    .string()
    .nullable()
    .describe("id of a sung take this track plays: lead and vocal tracks, or any pitched track with pattern melody"),
  lyrics: z
    .string()
    .nullable()
    .describe("words the vocal sings, for vocal tracks; null sings the words of its take (melody_id)"),
});
export type Track = z.infer<typeof TrackSchema>;

export const ChordSlotSchema = z.object({
  chord: z.string().describe("chord symbol, e.g. 'Dm7', 'Fmaj7', 'G', 'C/E', 'Bbsus2'"),
  bars: z.number().int().describe("bars this chord lasts, 1-8"),
});
export type ChordSlot = z.infer<typeof ChordSlotSchema>;

export const SongSchema = z.object({
  bpm: z.number(),
  key: z.string(),
  style: z.string(),
  progression: z.array(ChordSlotSchema),
  tracks: z.array(TrackSchema),
  playing: z.boolean(),
});
export type Song = z.infer<typeof SongSchema>;

export const ACTIONS = [
  "set_tempo",
  "set_key",
  "set_style",
  "set_progression",
  "add_track",
  "update_track",
  "remove_track",
  "record_melody",
  "play",
  "stop",
] as const;
export type Action = (typeof ACTIONS)[number];

// One flat object with nullable fields rather than a discriminated union: structured outputs handle a single
// object shape most reliably, and the system prompt spells out which fields each action uses. Build ops with
// makeOp(); consumers must still treat a missing field as "not given".
export const OpSchema = z.object({
  action: z.enum(ACTIONS),
  bpm: z.number().nullable().describe("set_tempo"),
  key: z.string().nullable().describe("set_key, e.g. 'D minor'"),
  style: z.string().nullable().describe("set_style, e.g. 'disco', 'house', 'lofi'"),
  progression: z.array(ChordSlotSchema).nullable().describe("set_progression: the whole loop, in order"),
  track: TrackSchema.nullable().describe("add_track / update_track: the complete track after the change"),
  track_id: z.string().nullable().describe("remove_track; record_melody: the lead or vocal track that gets the take"),
  bars: z.number().int().nullable().describe("record_melody: how many bars to record (default: loop length)"),
});
export type Op = z.infer<typeof OpSchema>;

export function makeOp(o: Partial<Op> & Pick<Op, "action">): Op {
  return { bpm: null, key: null, style: null, progression: null, track: null, track_id: null, bars: null, ...o };
}

/** Longest song name kept; longer ones are cut. */
export const SONG_NAME_MAX = 60;

/** A song name as typed or said, tidied: trimmed and cut to SONG_NAME_MAX. Null when nothing is left. */
export function songName(raw: string): string | null {
  const name = raw.trim().slice(0, SONG_NAME_MAX).trim();
  return name || null;
}

// Saving, opening and starting songs: not edits to the song, so not ops. The app carries it out after the edits.
export const SongCommandSchema = z.object({
  action: z.enum(["save", "load", "new"]),
  name: z.string().nullable().describe("save: the name to save under (null: keep the current name); load: a song's name from library.saved"),
});
export type SongCommand = z.infer<typeof SongCommandSchema>;

export const IntentSchema = z.object({
  reply: z.string().describe("a few words shown on screen, like a producer answering ('Disco chords, coming up')"),
  ops: z.array(OpSchema).describe("edits to apply in order; empty when the speaker is just reacting ('nice', 'that's sick')"),
  song_command: SongCommandSchema.nullable().describe("save, open or start a song; null for anything else"),
});
export type Intent = z.infer<typeof IntentSchema>;

/** One note of a sung melody, quantized to the song grid. */
export const MelodyNoteSchema = z.object({
  step: z.number(), // 16th-note step from the start of the take
  len: z.number(), // length in 16th steps
  midi: z.number(),
  velocity: z.number(), // 0-1
});
export type MelodyNote = z.infer<typeof MelodyNoteSchema>;

/** A sung melody and the words heard while it was sung. */
export const MelodyTakeSchema = z.object({
  id: z.string(),
  bars: z.number(),
  startBar: z.number(), // transport bar the take was recorded on, so playback lines up with the chords it was sung over
  notes: z.array(MelodyNoteSchema),
  lyrics: z.string(),
});
export type MelodyTake = z.infer<typeof MelodyTakeSchema>;

export const TakeSummarySchema = z.object({
  id: z.string(),
  bars: z.number(),
  notes: z.number(),
  range: z.string(),
  lyrics: z.string(),
});
export type TakeSummary = z.infer<typeof TakeSummarySchema>;

/** What the AI sees of a take: enough to choose a range and words, not every note. */
export function summarizeTake(take: MelodyTake): TakeSummary {
  const midis = take.notes.map((n) => n.midi);
  const range = midis.length ? `${midiName(Math.min(...midis))}-${midiName(Math.max(...midis))}` : "empty";
  return { id: take.id, bars: take.bars, notes: take.notes.length, range, lyrics: take.lyrics };
}

// --- the /api/intent contract, shared by the browser and the dev server ---------------------------------

export const ExchangeSchema = z.object({ said: z.string().max(2000), reply: z.string().max(500) });
export type Exchange = z.infer<typeof ExchangeSchema>;

/** How many song names the AI is shown at most. */
export const LIBRARY_VIEW_MAX = 100;

/** The songs kept in the browser, as the AI sees them: enough to save under a name or find one to load. */
export const LibraryViewSchema = z.object({
  current: z.string().max(SONG_NAME_MAX), // the open song's name
  saved: z.array(z.string().max(SONG_NAME_MAX)).max(LIBRARY_VIEW_MAX), // kept songs' names: named ones, then drafts
});
export type LibraryView = z.infer<typeof LibraryViewSchema>;

export const IntentRequestSchema = z.object({
  transcript: z.string().min(1).max(2000),
  song: SongSchema.omit({ playing: true }),
  takes: z.array(TakeSummarySchema).max(50),
  recent: z.array(ExchangeSchema).max(12),
  library: LibraryViewSchema,
});
export type IntentRequest = z.infer<typeof IntentRequestSchema>;

export const IntentResponseSchema = z.object({ intent: IntentSchema, model: z.string(), ms: z.number() });
export type IntentResponse = z.infer<typeof IntentResponseSchema>;

export const IntentErrorSchema = z.object({ error: z.string() });
