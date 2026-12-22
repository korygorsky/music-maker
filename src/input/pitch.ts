// Sung pitch -> notes. YIN finds the pitch of each audio frame; the segmenter groups frames into
// notes; the quantizer snaps them to the song's 16th-note grid. All pure, so it's tested without a mic.
import { hzToMidi, midiToHz } from "../song/theory";
import type { MelodyNote } from "../song/schema";

/** Quietest frame treated as singing (RMS, about -48 dBFS). Low, since mics differ a lot and auto gain is off. */
export const MIN_VOICE_LEVEL = 0.004;
/** How low a YIN dip must go to count as a pitch. A clean voice dips far lower; one sung over music
 * bleeding from the speakers often only gets to 0.2-0.35. */
const DIP_LIMIT = 0.4;
/** Notes this much quieter than the loudest one in a take are bleed from the speakers, not the singer. */
const BLEED_RATIO = 1 / 8; // about -18 dB

export interface PitchReading {
  hz: number;
}

/** The sung pitch of one frame (Hz), or null when it isn't singing: too quiet, or not periodic enough. */
export function voicedPitch(buf: Float32Array, sampleRate: number, level = rms(buf)): number | null {
  if (level < MIN_VOICE_LEVEL) return null;
  return detectPitch(buf, sampleRate)?.hz ?? null;
}

/**
 * YIN pitch detection (de Cheveigné & Kawahara): the bottom of the first dip under DIP_LIMIT. Always the
 * first dip, never the deepest: the dip at twice the period is often deeper, and would read an octave low.
 * Returns null for unvoiced or silent frames.
 */
export function detectPitch(buf: Float32Array, sampleRate: number, minHz = 70, maxHz = 1100): PitchReading | null {
  const maxTau = Math.min(Math.floor(sampleRate / minHz), Math.floor(buf.length / 2));
  const minTau = Math.max(2, Math.floor(sampleRate / maxHz));
  if (maxTau <= minTau) return null;

  const diff = new Float32Array(maxTau + 1);
  const window = buf.length - maxTau;
  for (let tau = 1; tau <= maxTau; tau++) {
    let sum = 0;
    for (let i = 0; i < window; i++) {
      const d = buf[i] - buf[i + tau];
      sum += d * d;
    }
    diff[tau] = sum;
  }
  // Cumulative mean normalized difference.
  const cmnd = new Float32Array(maxTau + 1);
  cmnd[0] = 1;
  let running = 0;
  for (let tau = 1; tau <= maxTau; tau++) {
    running += diff[tau];
    cmnd[tau] = running === 0 ? 1 : (diff[tau] * tau) / running;
  }
  const tau = firstDip(cmnd, minTau, maxTau, DIP_LIMIT);
  if (tau === null) return null;
  // Parabolic interpolation for sub-sample accuracy.
  const a = cmnd[tau - 1] ?? cmnd[tau];
  const b = cmnd[tau];
  const c = cmnd[tau + 1] ?? cmnd[tau];
  const denom = a - 2 * b + c;
  const refined = denom !== 0 ? tau + (a - c) / (2 * denom) : tau;
  return { hz: sampleRate / refined };
}

/** The bottom of the first dip under `limit`, or null if there is none. */
function firstDip(cmnd: Float32Array, minTau: number, maxTau: number, limit: number): number | null {
  for (let t = minTau; t <= maxTau; t++) {
    if (cmnd[t] < limit) {
      while (t + 1 <= maxTau && cmnd[t + 1] < cmnd[t]) t++;
      return t;
    }
  }
  return null;
}

const dbfs = (level: number) => 20 * Math.log10(Math.max(level, 1e-6));
const METER_FLOOR = dbfs(MIN_VOICE_LEVEL); // about -48 dBFS: where singing starts to count
const METER_TOP = -12; // dBFS: a loud voice close to the mic

/** A level (RMS) as 0-1 for a meter, from the quietest singing that counts to a loud voice. */
export function levelMeter(level: number): number {
  return Math.min(1, Math.max(0, (dbfs(level) - METER_FLOOR) / (METER_TOP - METER_FLOOR)));
}

export function rms(buf: Float32Array): number {
  let sum = 0;
  for (let i = 0; i < buf.length; i++) sum += buf[i] * buf[i];
  return Math.sqrt(sum / buf.length);
}

export interface SungNote {
  start: number; // seconds
  end: number;
  midi: number; // fractional, median of the note's frames
  hz: number;
  level: number; // peak RMS
}

export interface Frame {
  time: number;
  hz: number | null;
  level: number;
}

/**
 * Groups pitch frames into notes. A frame with no pitch (voicedPitch said it isn't singing) is silence. A
 * note ends on silence or when the pitch moves more than `jump` semitones away from where the note
 * settled; very short blips are dropped.
 */
export class NoteSegmenter {
  private frames: Frame[] = [];
  private readonly done: SungNote[] = [];

  constructor(
    private readonly jump = 0.75,
    private readonly minDuration = 0.06,
  ) {}

  push(frame: Frame): SungNote | null {
    if (frame.hz === null) return this.flush(frame.time);
    const midi = hzToMidi(frame.hz);
    if (this.frames.length >= 3) {
      const settled = median(this.frames.map((f) => hzToMidi(f.hz!)));
      if (Math.abs(midi - settled) > this.jump) {
        const finished = this.flush(frame.time);
        this.frames.push(frame);
        return finished;
      }
    }
    this.frames.push(frame);
    return null;
  }

  /** Ends the note in progress, if any. */
  flush(time: number): SungNote | null {
    const frames = this.frames;
    this.frames = [];
    if (frames.length < 2) return null;
    const start = frames[0].time;
    const end = Math.max(time, frames[frames.length - 1].time);
    if (end - start < this.minDuration) return null;
    const midi = median(frames.map((f) => hzToMidi(f.hz!)));
    const note: SungNote = {
      start,
      end,
      midi,
      hz: midiToHz(midi),
      level: Math.max(...frames.map((f) => f.level)),
    };
    this.done.push(note);
    return note;
  }

  /** The note being sung right now (for the live HUD). */
  current(): { midi: number; start: number } | null {
    if (this.frames.length < 2) return null;
    return { midi: median(this.frames.map((f) => hzToMidi(f.hz!))), start: this.frames[0].time };
  }

  notes(): SungNote[] {
    return [...this.done];
  }
}

/**
 * Snaps sung notes onto a 16th grid that starts at `start` (seconds), keeps those inside `totalSteps`,
 * drops ones far quieter than the singer (bleed), and resolves overlaps so the result is a playable
 * monophonic line.
 */
export function quantize(notes: SungNote[], start: number, bpm: number, totalSteps: number): MelodyNote[] {
  const stepSeconds = 60 / bpm / 4;
  const out: MelodyNote[] = [];
  const peak = Math.max(0.0001, ...notes.map((n) => n.level));
  for (const n of notes) {
    if (n.level < peak * BLEED_RATIO) continue;
    const step = Math.round((n.start - start) / stepSeconds);
    if (step < 0 || step >= totalSteps) continue;
    const len = Math.max(1, Math.round((n.end - n.start) / stepSeconds));
    const velocity = Math.min(1, 0.45 + 0.55 * (n.level / peak));
    const prev = out[out.length - 1];
    if (prev && prev.step === step) {
      // Two notes landed on one step: keep the longer one.
      if (len > prev.len) out[out.length - 1] = { step, len, midi: Math.round(n.midi), velocity };
      continue;
    }
    if (prev && prev.step + prev.len > step) prev.len = step - prev.step;
    out.push({ step, len: Math.min(len, totalSteps - step), midi: Math.round(n.midi), velocity });
  }
  return out;
}

/** "1/16", "1/8", "1/8.", "1/4"… for the HUD. */
export function beatLabel(steps: number): string {
  const table: [number, string][] = [
    [1, "1/16"],
    [2, "1/8"],
    [3, "1/8."],
    [4, "1/4"],
    [6, "1/4."],
    [8, "1/2"],
    [12, "1/2."],
    [16, "1/1"],
  ];
  let best = table[0];
  for (const entry of table) if (Math.abs(entry[0] - steps) < Math.abs(best[0] - steps)) best = entry;
  return best[1];
}

function median(xs: number[]): number {
  const s = [...xs].sort((a, b) => a - b);
  const mid = Math.floor(s.length / 2);
  return s.length % 2 ? s[mid] : (s[mid - 1] + s[mid]) / 2;
}
