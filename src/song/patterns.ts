// Turns a track + the song into the notes for one 16th-note step. Pure and deterministic:
// the same step always gives the same notes, so the loop is stable but edits apply on the next step.
import { loopBars } from "./model";
import { familyOf, playsTake, type ChordSlot, type MelodyTake, type Pattern, type RolePattern, type Song, type Track } from "./schema";
import { mod, parseChord, voiceChord, type Chord } from "./theory";

export const STEPS_PER_BAR = 16;

export type DrumHit =
  | "kick"
  | "snare"
  | "clap"
  | "chh"
  | "ohh"
  | "tom_low"
  | "tom_mid"
  | "tom_high"
  | "perc";

export interface NoteEvent {
  kind: "note";
  midis: number[];
  len: number; // in 16th steps
  velocity: number; // 0-1
  offset: number; // in 16th steps, for swing and humanize (may be negative)
  index?: number; // position of the note in a recorded take
}

export interface HitEvent {
  kind: "hit";
  hit: DrumHit;
  velocity: number;
  offset: number;
}

export type StepEvent = NoteEvent | HitEvent;

export interface StepContext {
  song: Song;
  absStep: number; // steps since the transport started
  takes: ReadonlyMap<string, MelodyTake>;
}

export interface ChordAtStep {
  slot: ChordSlot;
  chord: Chord;
  slotIndex: number;
  barInSlot: number; // 0-based bar within the chord's slot
  next: Chord;
}

const VELOCITY: Record<string, number> = { x: 1, o: 0.7, g: 0.25 };

type HarmonyPattern = RolePattern<"chords" | "keys" | "pad">;

// Each table covers every pattern of its roles: adding a pattern to ROLE_PATTERNS without a rhythm here
// is a type error. "melody" has none: a part on it plays a sung take instead (see rawEvents).
type Own<P extends string> = Exclude<P, "melody">;
const CHORD_RHYTHMS: Record<Own<HarmonyPattern>, string> = {
  sustained: "x...............",
  stabs: "x.....x...x.....",
  offbeat: "..x...x...x...x.",
  pulse: "x.o.x.o.x.o.x.o.",
  syncopated: "x..x..x.....x...",
  house_stabs: "..x..x..x...x..x",
};

const BASS_RHYTHMS: Record<Own<RolePattern<"bass">>, string> = {
  root: "x...x...x...x...",
  disco_octaves: "x.o.x.o.x.o.x.o.",
  live: "x..o..x.o.g.x.og",
  walking: "x...o...o...o...",
  syncopated: "x..o..x...o..x..",
  offbeat: "..x...x...x...x.",
};

const DRUM_PATTERNS: Record<RolePattern<"drums">, Partial<Record<DrumHit, string>>> = {
  four_on_floor: { kick: "x...x...x...x...", clap: "....x.......x...", chh: "..o...o...o...o." },
  disco: { kick: "x...x...x...x...", snare: "....x.......x...", ohh: "..x...x...x...x.", chh: "o..oo..oo..oo..o" },
  house: { kick: "x...x...x...x...", clap: "....x.......x...", ohh: "..x...x...x...x.", chh: "o..o.o.oo..o.o.o" },
  live_groove: { kick: "x...x...x...x...", snare: "....x..g.g..x..g", chh: "xoooxoooxoooxooo", ohh: "..............o." },
  breakbeat: { kick: "x.x.......x.....", snare: "....x..g.g..x...", chh: "x.o.x.o.x.o.x.o." },
  halftime: { kick: "x.........x.....", snare: "........x.......", chh: "x.o.x.o.x.o.x.o." },
};

/** Fill played on the last bar of the loop by the live drummer. */
const LIVE_FILL: Partial<Record<DrumHit, string>> = {
  kick: "x...x...x.......",
  snare: "....x.......xxx.",
  tom_high: "............x...",
  tom_mid: ".............x..",
  tom_low: "..............xx",
  chh: "xoooxoooxooo....",
};

const PERC_RHYTHMS: Record<RolePattern<"perc">, string> = {
  eighths: "x.o.x.o.x.o.x.o.",
  sixteenths: "xoooxoooxoooxooo",
  offbeats: "..x...x...x...x.",
  backbeat: "....x.......x...",
  quarters: "x...x...x...x...",
};

const RATE_STEPS: Record<Track["rate"], number> = { "1/4": 4, "1/8": 2, "1/16": 1, "1/32": 0.5 };

/**
 * A track's pattern, read from the table for its role. sanitizeTrack guarantees the pattern belongs to the
 * role, but the Track type can't say so, hence the default for the impossible miss.
 */
function lookup<P extends Pattern, V>(table: Record<P, V>, pattern: Pattern, fallback: P): V {
  return pattern in table ? table[pattern as P] : table[fallback];
}

/** What every step needs to know about the song, worked out once per song rather than once per 16th. */
interface CompiledSong {
  loopBars: number;
  loopSteps: number;
  slots: { slot: ChordSlot; chord: Chord; startBar: number }[];
  voicings: Map<number, number[][]>; // by register center, one voicing per slot, voice-led in order
}

const compiled = new WeakMap<Song, CompiledSong>();

function compile(song: Song): CompiledSong {
  let c = compiled.get(song);
  if (!c) {
    const bars = loopBars(song);
    let startBar = 0;
    const slots = song.progression.flatMap((slot) => {
      const chord = parseChord(slot.chord);
      if (!chord) return [];
      const entry = { slot, chord, startBar };
      startBar += slot.bars;
      return [entry];
    });
    c = { loopBars: bars, loopSteps: bars * STEPS_PER_BAR, slots, voicings: new Map() };
    compiled.set(song, c);
  }
  return c;
}

function voicingFor(song: Song, slotIndex: number, centerNote: number): number[] {
  const c = compile(song);
  let voicings = c.voicings.get(centerNote);
  if (!voicings) {
    voicings = [];
    let previous: number[] | null = null;
    for (const { chord } of c.slots) {
      previous = voiceChord(chord, centerNote, previous);
      voicings.push(previous);
    }
    c.voicings.set(centerNote, voicings);
  }
  return voicings[slotIndex] ?? [];
}

export function chordAt(song: Song, absStep: number): ChordAtStep | null {
  const { slots, loopSteps } = compile(song);
  if (!slots.length) return null;
  const bar = Math.floor(mod(absStep, loopSteps) / STEPS_PER_BAR);
  const i = slots.findIndex((s) => bar < s.startBar + s.slot.bars);
  if (i < 0) return null;
  const { slot, chord, startBar } = slots[i];
  return { slot, chord, slotIndex: i, barInSlot: bar - startBar, next: slots[(i + 1) % slots.length].chord };
}

export function eventsAt(track: Track, ctx: StepContext): StepEvent[] {
  if (track.muted) return [];
  const step = mod(ctx.absStep, STEPS_PER_BAR);
  const raw = rawEvents(track, ctx, step);
  return raw.map((e) => feel(e, track, ctx.absStep, step));
}

function rawEvents(track: Track, ctx: StepContext, step: number): StepEvent[] {
  if (playsTake(track)) return melodyEvents(track, ctx);
  switch (familyOf(track.role)) {
    case "harmony":
      return chordEvents(track, ctx, step);
    case "bass":
      return bassEvents(track, ctx, step);
    case "arp":
      return arpEvents(track, ctx, step);
    case "melody":
      return []; // lead and vocal always play a take (above)
    case "drums":
      return drumEvents(track, ctx, step);
    case "perc":
      return percEvents(track, ctx.absStep);
  }
}

function chordEvents(track: Track, ctx: StepContext, step: number): StepEvent[] {
  const at = chordAt(ctx.song, ctx.absStep);
  if (!at) return [];
  const rhythm = track.steps ?? lookup(CHORD_RHYTHMS, track.pattern, "sustained");
  const note = strike(rhythm, ctx.absStep, at, step);
  if (!note) return [];
  const voicing = voicingFor(ctx.song, at.slotIndex, center(track));
  const sustained = !track.steps && track.pattern === "sustained";
  // A sustained chord rings for its whole slot, except on a pad, which re-swells every bar.
  if (sustained && at.barInSlot > 0 && track.role !== "pad") return [];
  const len = sustained ? toChordChange(at, step) : (note.held ?? Math.min(note.hit.gap, track.pattern === "pulse" ? 1 : 3));
  return [{ kind: "note", midis: voicing, len, velocity: note.hit.velocity, offset: 0 }];
}

function bassEvents(track: Track, ctx: StepContext, step: number): StepEvent[] {
  const at = chordAt(ctx.song, ctx.absStep);
  if (!at) return [];
  const rhythm = track.steps ?? lookup(BASS_RHYTHMS, track.pattern, "root");
  const note = strike(rhythm, ctx.absStep, at, step);
  if (!note) return [];
  const { hit } = note;
  const root = bassRoot(at.chord.bass, track.octave);
  const lastBarOfSlot = at.barInSlot === at.slot.bars - 1;
  const hitIndex = hit.index;
  let midi = root;
  let len = Math.min(hit.gap, 3);
  const third = root + (at.chord.intervals[1] ?? 4);
  const fifth = root + (at.chord.intervals.includes(7) ? 7 : (at.chord.intervals[2] ?? 7));
  const nextRoot = bassRoot(at.next.bass, track.octave);
  const approach = nextRoot - 1 >= root - 5 ? nextRoot - 1 : nextRoot + 1;

  switch (track.pattern) {
    case "disco_octaves":
      midi = hitIndex % 2 === 1 ? root + 12 : root;
      len = 1;
      break;
    case "walking":
      midi = [root, third, fifth, lastBarOfSlot ? approach : fifth][Math.floor(step / 4)];
      len = 3;
      break;
    case "syncopated":
      midi = hitIndex % 2 === 1 ? fifth : root;
      break;
    case "live": {
      const choices = [root, root, fifth, root + 12, root + (at.chord.intervals[3] ?? 12), root];
      const r = hash(ctx.absStep % (STEPS_PER_BAR * 2), 7);
      midi = step === 0 ? root : choices[Math.floor(r * choices.length)];
      if (lastBarOfSlot && step >= 14) midi = approach;
      if (hit.ghost) len = 0.5;
      break;
    }
  }
  // A note the rhythm holds ("x---") rings for its hold, whatever length the pattern gives its notes.
  return [{ kind: "note", midis: [midi], len: note.held ?? len, velocity: hit.velocity, offset: 0 }];
}

function arpEvents(track: Track, ctx: StepContext, step: number): StepEvent[] {
  const at = chordAt(ctx.song, ctx.absStep);
  if (!at) return [];
  const per = RATE_STEPS[track.rate];
  const loopStep = mod(ctx.absStep, compile(ctx.song).loopSteps);
  if (per > 1 && step % per !== 0) return [];
  const base = voicingFor(ctx.song, at.slotIndex, center(track));
  const pool = [...base, ...base.map((n) => n + 12)].sort((a, b) => a - b);
  const notesThisStep = per < 1 ? Math.round(1 / per) : 1;
  const out: StepEvent[] = [];
  for (let k = 0; k < notesThisStep; k++) {
    const n = Math.floor(loopStep / Math.max(per, 1)) * notesThisStep + k;
    out.push({
      kind: "note",
      midis: [pool[arpIndex(track.pattern, n, pool.length, ctx.absStep + k)]],
      len: Math.max(per, 0.5) * 0.9,
      velocity: n % 4 === 0 ? 0.9 : 0.65,
      offset: k * per,
    });
  }
  return out;
}

function arpIndex(pattern: Pattern, n: number, size: number, seed: number): number {
  switch (pattern) {
    case "down":
      return size - 1 - (n % size);
    case "updown": {
      const cycle = Math.max(1, size * 2 - 2);
      const i = n % cycle;
      return i < size ? i : cycle - i;
    }
    case "random":
      return Math.floor(hash(seed, 3) * size);
    default:
      return n % size;
  }
}

function melodyEvents(track: Track, ctx: StepContext): StepEvent[] {
  const take = track.melody_id ? ctx.takes.get(track.melody_id) : undefined;
  if (!take || !take.notes.length) return [];
  const pos = mod(ctx.absStep - take.startBar * STEPS_PER_BAR, take.bars * STEPS_PER_BAR);
  const shift = track.transpose + registerShift(track, take);
  const out: StepEvent[] = [];
  take.notes.forEach((n, index) => {
    if (n.step === pos) out.push({ kind: "note", midis: [n.midi + shift], len: n.len, velocity: n.velocity, offset: 0, index });
  });
  return out;
}

/**
 * Whole octaves that move a sung line into the part's register: a bassline hummed at voice pitch plays an
 * octave or two down on the bass, a line for the arp goes up. Lead and vocal play it where it was sung.
 */
export function registerShift(track: Track, take: MelodyTake): number {
  if (familyOf(track.role) === "melody" || !take.notes.length) return 0;
  return 12 * Math.round((center(track) - middleNote(take)) / 12);
}

const MIDDLE_NOTES = new WeakMap<MelodyTake, number>();
/** The take's middle note (upper median), worked out once per take. */
function middleNote(take: MelodyTake): number {
  let middle = MIDDLE_NOTES.get(take);
  if (middle === undefined) {
    const sorted = take.notes.map((n) => n.midi).sort((a, b) => a - b);
    middle = sorted[Math.floor(sorted.length / 2)];
    MIDDLE_NOTES.set(take, middle);
  }
  return middle;
}

function drumEvents(track: Track, ctx: StepContext, step: number): StepEvent[] {
  const { loopBars: bars, loopSteps } = compile(ctx.song);
  const lastBar = Math.floor(mod(ctx.absStep, loopSteps) / STEPS_PER_BAR) === bars - 1;
  const fill = track.pattern === "live_groove" && lastBar && bars >= 2;
  const pattern = fill ? LIVE_FILL : lookup(DRUM_PATTERNS, track.pattern, "four_on_floor");
  const out: HitEvent[] = [];
  for (const [hit, line] of Object.entries(pattern) as [DrumHit, string][]) {
    const ch = line[step];
    if (isHit(ch)) out.push({ kind: "hit", hit, velocity: VELOCITY[ch] ?? 0.7, offset: 0 });
  }
  // An open hat chokes the closed hat on the same step.
  return out.some((e) => e.hit === "ohh") ? out.filter((e) => e.hit !== "chh") : out;
}

function percEvents(track: Track, absStep: number): StepEvent[] {
  const rhythm = track.steps ?? lookup(PERC_RHYTHMS, track.pattern, "eighths");
  const ch = charAt(rhythm, absStep);
  return isHit(ch) ? [{ kind: "hit", hit: "perc", velocity: VELOCITY[ch] ?? 0.7, offset: 0 }] : [];
}

/** Swing pushes the off 16ths late; humanize nudges timing and velocity by a fixed pseudo-random amount. */
function feel(e: StepEvent, track: Track, absStep: number, step: number): StepEvent {
  let offset = e.offset;
  if (step % 2 === 1) offset += track.swing * 0.33;
  const h = track.humanize;
  const salt = stringHash(track.id); // so two tracks don't drift in lockstep
  if (h > 0) offset += (hash(absStep, salt + 11) - 0.5) * h * 0.3;
  const velocity = clamp01(e.velocity * (1 - h * 0.35 * hash(absStep, salt + 23)));
  return { ...e, offset, velocity };
}

function center(track: Track): number {
  return 12 * (track.octave + 1) + 4;
}

function bassRoot(pc: number, octave: number): number {
  const midi = 12 * (octave + 1) + pc;
  return midi > 12 * (octave + 1) + 7 ? midi - 12 : midi;
}

function charAt(rhythm: string, absStep: number): string {
  return rhythm[mod(absStep, rhythm.length)] ?? ".";
}

/** x, o and g start a note; "." is a rest and "-" holds the note before it. */
function isHit(ch: string | undefined): boolean {
  return ch === "x" || ch === "o" || ch === "g";
}

/** A note in a rhythm. ring: steps it lasts with the "-" after it, null when none follow (the part's
 * pattern decides). gap: steps to the next note, wrapping round the rhythm. index: notes before it. */
interface RhythmHit {
  velocity: number;
  ghost: boolean;
  index: number;
  ring: number | null;
  gap: number;
}

/** One step of a rhythm: a rest, a note, or a "-" still ringing the note before it, with the steps of it
 * left counting this one. A rhythm never starts with "-" (sanitizeSteps), so a hold never wraps. */
type RhythmStep = { kind: "rest" } | { kind: "hit"; hit: RhythmHit } | { kind: "hold"; hit: RhythmHit; left: number };

const RHYTHMS = new Map<string, RhythmStep[]>();

function compileRhythm(rhythm: string): RhythmStep[] {
  const cached = RHYTHMS.get(rhythm);
  if (cached) return cached;
  const n = rhythm.length;
  const steps: RhythmStep[] = [];
  let index = 0;
  let current: { hit: RhythmHit; at: number } | null = null;
  for (let i = 0; i < n; i++) {
    const ch = rhythm[i];
    if (isHit(ch)) {
      let ring = 1;
      while (i + ring < n && rhythm[i + ring] === "-") ring++;
      let gap = 1;
      while (gap < n && !isHit(rhythm[(i + gap) % n])) gap++;
      const hit: RhythmHit = { velocity: VELOCITY[ch] ?? 0.7, ghost: ch === "g", index: index++, ring: ring > 1 ? ring : null, gap };
      current = { hit, at: i };
      steps.push({ kind: "hit", hit });
    } else if (ch === "-" && current?.hit.ring) {
      steps.push({ kind: "hold", hit: current.hit, left: current.hit.ring - (i - current.at) });
    } else {
      current = null;
      steps.push({ kind: "rest" });
    }
  }
  // Rhythms come from patterns and from the model's steps: keep the cache from growing without end.
  if (RHYTHMS.size > 500) RHYTHMS.clear();
  RHYTHMS.set(rhythm, steps);
  return steps;
}

/** Steps from here to the next chord change. */
function toChordChange(at: ChordAtStep, step: number): number {
  return (at.slot.bars - at.barInSlot) * STEPS_PER_BAR - step;
}

/**
 * The note a pitched part's rhythm plays at this step, or null. A held note stops at a chord change, and a
 * hold that runs on into the new chord strikes it, so the change is heard. held is how long the rhythm
 * holds it, null when the part's pattern decides.
 */
function strike(rhythm: string, absStep: number, at: ChordAtStep, step: number): { hit: RhythmHit; held: number | null } | null {
  const s = compileRhythm(rhythm)[mod(absStep, rhythm.length)];
  if (s.kind === "rest") return null;
  if (s.kind === "hold" && !(at.barInSlot === 0 && step === 0)) return null;
  const ring = s.kind === "hit" ? s.hit.ring : s.left;
  return { hit: s.hit, held: ring === null ? null : Math.min(ring, toChordChange(at, step)) };
}

/** Deterministic 0-1 value for a step, so "random" parts repeat identically every loop. */
export function hash(n: number, salt: number): number {
  const x = Math.sin(n * 12.9898 + salt * 78.233) * 43758.5453;
  return x - Math.floor(x);
}

function stringHash(s: string): number {
  let h = 0;
  for (let i = 0; i < s.length; i++) h = (h * 31 + s.charCodeAt(i)) % 997;
  return h;
}

function clamp01(v: number): number {
  return Math.min(1, Math.max(0, v));
}
