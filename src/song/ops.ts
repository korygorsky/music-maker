// Applies edit operations to the song. Ops arrive already shape-checked by zod; what is left to guard
// is musical sense: values are clamped to usable ranges, and an instrument or pattern must belong to the
// role it is used with (zod only knows it is *some* instrument).
import { loopBars } from "./model";
import {
  canPlayTake,
  isRhythmic,
  playsTake,
  ROLES,
  ROLE_INSTRUMENTS,
  ROLE_PATTERNS,
  type ChordSlot,
  type Fx,
  type MelodyTake,
  type Op,
  type Role,
  type Song,
  type Track,
} from "./schema";
import { chordMover, keyName, parseChord, parseKey } from "./theory";

const ROLE_DEFAULTS: Record<Role, { octave: number; volume: number; rate: Track["rate"]; fx: Partial<Fx> }> = {
  chords: { octave: 4, volume: 0.55, rate: "1/8", fx: { reverb: 0.25 } },
  keys: { octave: 4, volume: 0.5, rate: "1/8", fx: { reverb: 0.2 } },
  pad: { octave: 4, volume: 0.4, rate: "1/8", fx: { reverb: 0.5, chorus: 0.3 } },
  bass: { octave: 2, volume: 0.8, rate: "1/8", fx: {} },
  arp: { octave: 5, volume: 0.35, rate: "1/16", fx: { delay: 0.35, reverb: 0.4 } },
  lead: { octave: 4, volume: 0.55, rate: "1/8", fx: { delay: 0.25, reverb: 0.3 } },
  vocal: { octave: 4, volume: 0.75, rate: "1/8", fx: { delay: 0.2, reverb: 0.35 } },
  drums: { octave: 3, volume: 0.85, rate: "1/16", fx: {} },
  perc: { octave: 4, volume: 0.4, rate: "1/8", fx: { reverb: 0.15 } },
};

export function defaultFx(overrides: Partial<Fx> = {}): Fx {
  return { reverb: 0, delay: 0, phaser: 0, leslie: 0, chorus: 0, distortion: 0, filter: 1, ...overrides };
}

export function makeTrack(role: Role, overrides: Partial<Track> = {}): Track {
  const d = ROLE_DEFAULTS[role];
  return {
    id: role,
    role,
    instrument: ROLE_INSTRUMENTS[role][0],
    pattern: ROLE_PATTERNS[role][0],
    steps: null,
    octave: d.octave,
    transpose: 0,
    volume: d.volume,
    muted: false,
    rate: d.rate,
    humanize: isRhythmic(role) ? 0.1 : 0.05,
    swing: 0,
    melody_id: null,
    lyrics: null,
    ...overrides,
    fx: defaultFx({ ...d.fx, ...overrides.fx }),
  };
}

export interface ApplyContext {
  takes: readonly MelodyTake[];
}

export interface RecordRequest {
  trackId: string;
  bars: number;
}

export interface ApplyResult {
  song: Song;
  record: RecordRequest | null;
  warnings: string[];
}

export function applyOps(song: Song, ops: Op[], ctx: ApplyContext): ApplyResult {
  let next: Song = { ...song, tracks: [...song.tracks], progression: [...song.progression] };
  let record: RecordRequest | null = null;
  const warnings: string[] = [];
  // Once new chords are set, a key change in the same request names their key rather than moving them.
  let chordsSet = false;

  for (const op of ops) {
    switch (op.action) {
      case "set_tempo":
        if (op.bpm !== null) next.bpm = Math.round(clamp(op.bpm, 60, 200));
        break;
      case "set_key":
        if (op.key) {
          const from = parseKey(next.key);
          const to = parseKey(op.key);
          if (!chordsSet) {
            const move = chordMover(from, to);
            next.progression = next.progression.map((slot) => ({ ...slot, chord: move(slot.chord) }));
          }
          next.key = keyName(to);
        }
        break;
      case "set_style":
        if (op.style) next.style = op.style.trim().toLowerCase().slice(0, 40);
        break;
      case "set_progression": {
        const slots = sanitizeProgression(op.progression ?? [], warnings);
        if (slots.length) {
          next.progression = slots;
          chordsSet = true;
        }
        break;
      }
      case "add_track":
      case "update_track": {
        if (!op.track) {
          warnings.push(`${op.action} without a track`);
          break;
        }
        next = upsertTrack(next, op.track, op.action, ctx).song;
        break;
      }
      case "remove_track": {
        const target = findTrack(next, op.track_id ?? op.track?.id ?? "");
        if (target) next.tracks = next.tracks.filter((t) => t !== target);
        else warnings.push(`no track '${op.track_id}' to remove`);
        break;
      }
      case "record_melody": {
        const target = recordTarget(next, op, ctx);
        next = target.song;
        if (target.warning) warnings.push(target.warning);
        const trackId = target.trackId;
        const bars = op.bars ?? loopBars(next);
        record = { trackId, bars: Math.round(clamp(bars, 1, 8)) };
        break;
      }
      case "play":
        next.playing = true;
        break;
      case "stop":
        next.playing = false;
        break;
    }
  }
  return { song: next, record, warnings };
}

/**
 * The part a sung line goes on. Any pitched part can take one: the lead, a vocal, or the bass, keys,
 * strings... playing it. A part that isn't there yet is added; drums and percussion hand it to a lead.
 */
function recordTarget(song: Song, op: Op, ctx: ApplyContext): { song: Song; trackId: string; warning: string | null } {
  const wanted = op.track_id ?? op.track?.id ?? "lead";
  const existing = findTrack(song, wanted);
  if (existing && canPlayTake(existing.role)) return { song, trackId: existing.id, warning: null };
  const named = ROLES.find((r) => r === wanted.toLowerCase().trim());
  const role: Role = /voc|sing|voice/i.test(wanted) ? "vocal" : named && canPlayTake(named) ? named : "lead";
  const raw = op.track && canPlayTake(op.track.role) ? op.track : makeTrack(role, { id: uniqueId(song, role) });
  const added = upsertTrack(song, raw, "add_track", ctx);
  const warning = existing ? `can't sing a ${existing.role} part, so it goes on a lead` : null;
  return { song: added.song, trackId: added.id, warning };
}

/** The tracks as the user would refer to them: by id, else by role ("the bass"). */
export function findTrack(song: Song, idOrRole: string): Track | undefined {
  const key = idOrRole.trim().toLowerCase();
  return song.tracks.find((t) => t.id === key) ?? song.tracks.find((t) => t.role === key);
}

/** Adds or replaces a track; returns the song and the id the track ended up with. */
function upsertTrack(song: Song, raw: Track, action: "add_track" | "update_track", ctx: ApplyContext): { song: Song; id: string } {
  const existing = song.tracks.find((t) => t.id === slug(raw.id));
  const sameRole = action === "update_track" && !existing ? song.tracks.find((t) => t.role === raw.role) : undefined;
  const target = existing ?? sameRole;
  if (target) {
    const merged = sanitizeTrack({ ...raw, id: target.id }, ctx);
    return { song: { ...song, tracks: song.tracks.map((t) => (t === target ? merged : t)) }, id: target.id };
  }
  const track = sanitizeTrack(raw, ctx);
  track.id = song.tracks.some((t) => t.id === track.id) ? uniqueId(song, track.id) : track.id;
  return { song: { ...song, tracks: [...song.tracks, track] }, id: track.id };
}

/** Points a track at a newly recorded take and unmutes it. A bass, keys, strings... part switches to
 * playing the take (pattern melody) instead of its own pattern. */
export function attachTake(song: Song, trackId: string, takeId: string): Song {
  return {
    ...song,
    tracks: song.tracks.map((t) =>
      t.id === trackId && canPlayTake(t.role) ? { ...t, melody_id: takeId, muted: false, pattern: "melody" } : t,
    ),
  };
}

export function togglePlaying(song: Song): Song {
  return { ...song, playing: !song.playing };
}

/** Mutes a track, or brings it back (clicking its chip). */
export function toggleMuted(song: Song, trackId: string): Song {
  return { ...song, tracks: song.tracks.map((t) => (t.id === trackId ? { ...t, muted: !t.muted } : t)) };
}

export function sanitizeTrack(raw: Track, ctx: ApplyContext): Track {
  const { role, fx } = raw;
  const d = makeTrack(role);
  const instruments: readonly string[] = ROLE_INSTRUMENTS[role];
  const patterns: readonly string[] = ROLE_PATTERNS[role];
  let pattern = patterns.includes(raw.pattern) ? raw.pattern : d.pattern;
  // A bass or keys part asked to play a sung line when nothing has been sung keeps its own pattern.
  if (pattern === "melody" && ctx.takes.length === 0) pattern = d.pattern;
  const wantsTake = playsTake({ pattern });
  const knownTake = raw.melody_id !== null && ctx.takes.some((t) => t.id === raw.melody_id);
  const melodyId = !wantsTake ? null : knownTake ? raw.melody_id : (ctx.takes.at(-1)?.id ?? null);
  return {
    id: slug(raw.id) || role,
    role,
    instrument: instruments.includes(raw.instrument) ? raw.instrument : d.instrument,
    pattern,
    steps: sanitizeSteps(raw.steps),
    octave: Math.round(clamp(raw.octave, 0, 7)),
    transpose: Math.round(clamp(raw.transpose, -24, 24)),
    volume: clamp(raw.volume, 0, 1),
    muted: raw.muted,
    rate: raw.rate,
    humanize: clamp(raw.humanize, 0, 1),
    swing: clamp(raw.swing, 0, 1),
    fx: {
      reverb: clamp(fx.reverb, 0, 1),
      delay: clamp(fx.delay, 0, 1),
      phaser: clamp(fx.phaser, 0, 1),
      leslie: clamp(fx.leslie, 0, 1),
      chorus: clamp(fx.chorus, 0, 1),
      distortion: clamp(fx.distortion, 0, 1),
      filter: clamp(fx.filter, 0, 1),
    },
    melody_id: melodyId,
    // Null means "sing the take's own words" (see trackLyrics), so a vocal follows whichever take it plays.
    lyrics: role === "vocal" ? (raw.lyrics?.slice(0, 300) || null) : null,
  };
}

function sanitizeProgression(slots: ChordSlot[], warnings: string[]): ChordSlot[] {
  const out: ChordSlot[] = [];
  for (const slot of slots.slice(0, 16)) {
    const chord = parseChord(slot.chord);
    if (!chord) {
      warnings.push(`couldn't read chord '${slot.chord}'`);
      continue;
    }
    out.push({ chord: chord.symbol, bars: Math.round(clamp(slot.bars, 1, 8)) });
  }
  return out;
}

function sanitizeSteps(steps: string | null): string | null {
  if (!steps) return null;
  const s = steps.replace(/\s|\|/g, "").toLowerCase();
  if (!/^[xog.-]+$/.test(s) || /^-/.test(s) || s.length < 16 || s.length > 128 || s.length % 16 !== 0) return null;
  return s;
}

export function uniqueId(song: Song, base: string): string {
  const b = slug(base) || "track";
  if (!song.tracks.some((t) => t.id === b)) return b;
  for (let i = 2; ; i++) if (!song.tracks.some((t) => t.id === `${b}${i}`)) return `${b}${i}`;
}

function slug(s: string): string {
  return (s ?? "")
    .toLowerCase()
    .replace(/[^a-z0-9_]+/g, "_")
    .replace(/^_+|_+$/g, "")
    .slice(0, 24);
}

/** Clamps to [lo, hi]; NaN (which zod lets through as a number) lands on lo. */
export function clamp(v: number, lo: number, hi: number): number {
  return Number.isNaN(v) ? lo : Math.min(hi, Math.max(lo, v));
}
