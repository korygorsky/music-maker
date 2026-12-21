// The cases behind the LumoraInput pitch goldens (see ../input-golden.ts). Every expected value comes from the
// web app's own src/input/pitch.ts; nothing is computed twice. The signals are made here and saved with the
// goldens (raw Float32 frames, and 16-bit WAV phrases), so the Swift side reads exactly the samples the
// TypeScript saw and never has to reproduce JavaScript's Math.sin.
import {
  beatLabel,
  detectPitch,
  levelMeter,
  NoteSegmenter,
  quantize,
  rms,
  voicedPitch,
  type Frame,
  type SungNote,
} from "../../src/input/pitch";

/** How the recorder reads the mic: the latest WINDOW samples, every HOP seconds (the web polls every 12 ms). */
export const WINDOW = 2048;
export const HOP_SECONDS = 0.012;

export interface InputGoldens {
  pitch: Record<string, unknown>;
  /** Raw little-endian Float32 samples, the frame cases one after another. */
  frames: Float32Array;
  /** 16-bit mono WAV files, by name. */
  wavs: Record<string, Buffer>;
}

/** mulberry32: a small seeded generator, so "random" cases are the same on every run. */
function random(seed: number) {
  let a = seed;
  const next = () => {
    a = (a + 0x6d2b79f5) | 0;
    let t = Math.imul(a ^ (a >>> 15), 1 | a);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
  const int = (lo: number, hi: number) => lo + Math.floor(next() * (hi - lo + 1));
  const range = (lo: number, hi: number) => lo + next() * (hi - lo);
  const chance = (p: number) => next() < p;
  return { next, int, range, chance };
}

// --- signals -------------------------------------------------------------------------------------------

/** A voice-like tone: a few harmonics (pitch.test.ts's `tone`). */
function tone(hz: number, sr: number, length = WINDOW, harmonics = [1, 0.5, 0.25], gain = 0.3): Float32Array {
  const buf = new Float32Array(length);
  for (let i = 0; i < length; i++) {
    buf[i] = harmonics.reduce((s, a, k) => s + a * Math.sin((2 * Math.PI * hz * (k + 1) * i) / sr), 0) * gain;
  }
  return buf;
}

/** Uniform noise from the Park-Miller generator the web tests use. */
function noise(seed: number, amp: number, length = WINDOW): Float32Array {
  let s = seed;
  return new Float32Array(length).map(() => ((s = (s * 16807) % 2147483647) / 2147483647 - 0.5) * amp);
}

/** A pitch that slides from `from` to `to` Hz across the buffer. */
function glide(from: number, to: number, sr: number, length = WINDOW): Float32Array {
  const buf = new Float32Array(length);
  let phase = 0;
  for (let i = 0; i < length; i++) {
    const hz = from + ((to - from) * i) / length;
    phase += (2 * Math.PI * hz) / sr;
    buf[i] = (Math.sin(phase) + 0.4 * Math.sin(2 * phase)) * 0.25;
  }
  return buf;
}

/** A sung note with vibrato and harmonics, chords bleeding from the speakers, and noise (pitch.test.ts's `sung`). */
function sungFrame(t0: number, hz: number, voice: number, music: number, sr: number): Float32Array {
  const buf = new Float32Array(WINDOW);
  let seed = Math.floor(t0 * 1e6) || 1;
  for (let i = 0; i < buf.length; i++) {
    const t = t0 + i / sr;
    const phase = 2 * Math.PI * hz * (t - (0.0175 * Math.cos(2 * Math.PI * 5.5 * t)) / (2 * Math.PI * 5.5));
    let v = 0;
    for (let h = 1; h <= 8; h++) v += Math.sin(phase * h + h) / (h * 1.3);
    let m = 0;
    for (const f of [110, 130.8, 164.8, 261.6, 329.6]) m += Math.sin(2 * Math.PI * f * t) * 0.3 + Math.sin(4 * Math.PI * f * t) * 0.1;
    seed = (seed * 16807) % 2147483647;
    buf[i] = voice * v * 0.4 + music * m * 0.3 + 0.008 * (seed / 2147483647 - 0.5);
  }
  return buf;
}

interface PhraseNote {
  from: number; // seconds
  to: number;
  midi: number;
  /** Slide to this note by the end. */
  glideTo?: number;
  gain: number;
}

/**
 * A sung phrase as a mic would hear it: notes with vibrato, a soft attack and release, breath between them,
 * and optionally a chord loop bleeding from the speakers.
 */
function phrase(sr: number, seconds: number, notes: PhraseNote[], music: number, seed: number): Float32Array {
  const n = Math.round(sr * seconds);
  const buf = new Float32Array(n);
  const rnd = random(seed);
  let phase = 0;
  for (let i = 0; i < n; i++) {
    const t = i / sr;
    let v = 0;
    const note = notes.find((x) => t >= x.from && t < x.to);
    if (note) {
      const along = (t - note.from) / (note.to - note.from);
      const midi = note.glideTo === undefined ? note.midi : note.midi + (note.glideTo - note.midi) * along;
      const hz = 440 * 2 ** ((midi - 69) / 12) * (1 + 0.006 * Math.sin(2 * Math.PI * 5.2 * t));
      phase += (2 * Math.PI * hz) / sr;
      const env = Math.min(1, (t - note.from) / 0.02, (note.to - t) / 0.03);
      for (let h = 1; h <= 6; h++) v += Math.sin(phase * h + h * 0.7) / (h * 1.4);
      v *= note.gain * env;
    } else phase = 0;
    let m = 0;
    if (music > 0) {
      const chord = Math.floor(t / 0.6) % 2 ? [146.8, 174.6, 220] : [130.8, 164.8, 196];
      for (const f of chord) m += Math.sin(2 * Math.PI * f * t) * 0.3 + Math.sin(4 * Math.PI * f * t) * 0.08;
    }
    buf[i] = 0.4 * v + music * m + 0.003 * (rnd.next() - 0.5);
  }
  return buf;
}

/** 16-bit PCM, mono. Returns the file and the samples as a reader decodes them (value / 32768). */
function wav16(samples: Float32Array, sr: number): { file: Buffer; decoded: Float32Array } {
  const ints = new Int16Array(samples.length);
  const decoded = new Float32Array(samples.length);
  for (let i = 0; i < samples.length; i++) {
    ints[i] = Math.max(-32768, Math.min(32767, Math.round(samples[i] * 32768)));
    decoded[i] = ints[i] / 32768;
  }
  const data = Buffer.from(ints.buffer);
  const head = Buffer.alloc(44);
  head.write("RIFF", 0);
  head.writeUInt32LE(36 + data.length, 4);
  head.write("WAVE", 8);
  head.write("fmt ", 12);
  head.writeUInt32LE(16, 16);
  head.writeUInt16LE(1, 20); // PCM
  head.writeUInt16LE(1, 22); // mono
  head.writeUInt32LE(sr, 24);
  head.writeUInt32LE(sr * 2, 28);
  head.writeUInt16LE(2, 32);
  head.writeUInt16LE(16, 34);
  head.write("data", 36);
  head.writeUInt32LE(data.length, 40);
  return { file: Buffer.concat([head, data]), decoded };
}

// --- cases ---------------------------------------------------------------------------------------------

const nullable = (x: number | null | undefined) => (x === undefined ? null : x);

export function buildInputGoldens(): InputGoldens {
  const chunks: Float32Array[] = [];
  let offset = 0;
  const frameCases: unknown[] = [];
  const addFrame = (name: string, sr: number, buf: Float32Array, ranges: Array<[number, number]> = []) => {
    chunks.push(buf);
    const level = rms(buf);
    frameCases.push({
      name,
      sampleRate: sr,
      offset,
      length: buf.length,
      rms: level,
      detect: nullable(detectPitch(buf, sr)?.hz),
      voiced: voicedPitch(buf, sr, level),
      meter: levelMeter(level),
      ranges: ranges.map(([minHz, maxHz]) => ({ minHz, maxHz, hz: nullable(detectPitch(buf, sr, minHz, maxHz)?.hz) })),
    });
    offset += buf.length;
  };

  for (const hz of [82.4, 110, 196, 440, 880, 1046.5]) addFrame(`sine ${hz} Hz`, 48000, tone(hz, 48000, WINDOW, [1]));
  for (const hz of [110, 132.3, 196, 293.7, 440, 784]) addFrame(`voice-like ${hz} Hz`, 48000, tone(hz, 48000));
  for (const hz of [220, 329.6]) addFrame(`voice-like ${hz} Hz at 44.1 kHz`, 44100, tone(hz, 44100), [[200, 500], [70, 250]]);
  addFrame("voice-like 440 Hz, narrowed ranges", 48000, tone(440, 48000), [[200, 500], [500, 1100], [70, 300], [400, 450]]);
  addFrame("voice-like 110 Hz above minHz", 48000, tone(110, 48000), [[150, 1100], [100, 120]]);
  addFrame("noise", 48000, noise(1, 0.5));
  addFrame("breath, RMS ~0.0035", 48000, noise(7, 0.012));
  addFrame("breath, RMS ~0.01", 48000, noise(11, 0.034));
  addFrame("silence", 48000, new Float32Array(WINDOW));
  addFrame("a tone too quiet to count", 48000, tone(220, 48000, WINDOW, [1, 0.5], 0.004));
  addFrame("glide 200 to 260 Hz", 48000, glide(200, 260, 48000));
  addFrame("glide 600 to 400 Hz", 48000, glide(600, 400, 48000));
  addFrame("below the range, 50 Hz", 48000, tone(50, 48000));
  addFrame("above the range, 1500 Hz", 48000, tone(1500, 48000, WINDOW, [1]));
  addFrame("a short buffer, 512 samples", 48000, tone(440, 48000, 512));
  addFrame("a buffer too short to read, 64 samples", 48000, tone(440, 48000, 64));
  addFrame("DC offset", 48000, new Float32Array(WINDOW).fill(0.2));
  for (const [hz, voice, music] of [
    [196, 0.02, 0.005],
    [329.6, 0.02, 0.005],
    [110, 0.02, 0.005],
    [440, 0.03, 0.01],
    [196, 0.05, 0.04],
  ]) {
    for (const t0 of [0, 0.348, 0.744]) addFrame(`sung ${hz} Hz over music ${music} at ${t0}s`, 48000, sungFrame(t0, hz, voice, music, 48000));
  }

  const frames = new Float32Array(offset);
  let at = 0;
  for (const c of chunks) {
    frames.set(c, at);
    at += c.length;
  }

  // Phrases: the whole pipeline, frame by frame, the way the recorder runs it.
  const wavs: Record<string, Buffer> = {};
  const phrases: unknown[] = [];
  const addPhrase = (
    file: string,
    sr: number,
    samples: Float32Array,
    takes: Array<{ start: number; bpm: number; totalSteps: number }>,
  ) => {
    const { file: bytes, decoded } = wav16(samples, sr);
    wavs[file] = bytes;
    const hop = Math.round(sr * HOP_SECONDS);
    const seg = new NoteSegmenter();
    const frameOut: Array<[number, number | null, number]> = [];
    const finished: unknown[] = [];
    let last = 0;
    for (let k = 0; k * hop + WINDOW <= decoded.length; k++) {
      const win = decoded.subarray(k * hop, k * hop + WINDOW);
      const time = (k * hop + WINDOW) / sr;
      const level = rms(win);
      const hz = voicedPitch(win, sr, level);
      frameOut.push([time, hz, level]);
      const note = seg.push({ time, hz, level });
      if (note) finished.push(note);
      last = time;
    }
    seg.flush(last);
    const notes = seg.notes();
    phrases.push({
      file,
      sampleRate: sr,
      hop,
      window: WINDOW,
      frames: frameOut,
      notes,
      takes: takes.map((t) => ({ ...t, out: quantize(notes, t.start, t.bpm, t.totalSteps) })),
    });
  };

  addPhrase(
    "sung-phrase.wav",
    48000,
    phrase(
      48000,
      2.6,
      [
        { from: 0.1, to: 0.5, midi: 62, gain: 0.5 },
        { from: 0.5, to: 0.8, midi: 65, gain: 0.45 },
        { from: 0.95, to: 1.4, midi: 69, gain: 0.55 },
        { from: 1.4, to: 1.75, midi: 67, glideTo: 64, gain: 0.4 },
        { from: 1.9, to: 2.45, midi: 60, gain: 0.35 },
      ],
      0,
      3,
    ),
    [
      { start: 0, bpm: 120, totalSteps: 32 },
      { start: 0.05, bpm: 100, totalSteps: 16 },
      { start: 0.3, bpm: 140, totalSteps: 64 },
    ],
  );
  addPhrase(
    "sung-over-music.wav",
    44100,
    phrase(
      44100,
      2.4,
      [
        { from: 0.05, to: 0.45, midi: 52, gain: 0.3 },
        { from: 0.5, to: 0.9, midi: 55, gain: 0.3 },
        { from: 0.9, to: 1.2, midi: 59, gain: 0.28 },
        { from: 1.35, to: 2.1, midi: 62, gain: 0.32 },
      ],
      0.05,
      5,
    ),
    [
      { start: 0, bpm: 122, totalSteps: 64 },
      { start: 0.5, bpm: 90, totalSteps: 8 },
    ],
  );

  return {
    pitch: {
      window: WINDOW,
      hopSeconds: HOP_SECONDS,
      frames: frameCases,
      levelMeter: [0, 1e-7, 1e-6, 0.001, 0.004, 0.0041, 0.01, 0.1, 0.2511886, 0.25, 0.5, 1, 2].map((l) => [l, levelMeter(l)]),
      beatLabel: Array.from({ length: 25 }, (_, s) => [s, beatLabel(s)]),
      segmenter: segmenterCases(),
      quantize: quantizeCases(),
      phrases,
    },
    frames,
    wavs,
  };
}

function segmenterCases(): unknown[] {
  const cases: unknown[] = [];
  const run = (name: string, frames: Frame[], flushAt: number, jump?: number, minDuration?: number) => {
    const seg = jump === undefined ? new NoteSegmenter() : new NoteSegmenter(jump, minDuration);
    const pushed = frames.map((f) => {
      const note = seg.push(f);
      return { note, current: seg.current() };
    });
    const flushed = seg.flush(flushAt);
    cases.push({
      name,
      jump: jump ?? null,
      minDuration: minDuration ?? null,
      frames: frames.map((f) => [f.time, f.hz, f.level]),
      flushAt,
      pushed,
      flushed,
      notes: seg.notes(),
    });
  };

  const steady = (hz: number | null, from: number, to: number, level = 0.1): Frame[] => {
    const out: Frame[] = [];
    for (let t = from; t < to; t += 0.012) out.push({ time: t, hz, level: hz ? level : 0 });
    return out;
  };
  run("a phrase split at pitch changes and silence", [...steady(293.7, 0, 0.3), ...steady(293.7 * 2 ** (3 / 12), 0.3, 0.5), ...steady(null, 0.5, 0.6), ...steady(440, 0.6, 0.9)], 0.9);
  run("a short blip", [{ time: 0, hz: 300, level: 0.1 }, { time: 0.012, hz: 300, level: 0.1 }], 0.03);
  run("one frame, then silence", [{ time: 0, hz: 300, level: 0.1 }, { time: 0.012, hz: null, level: 0 }], 0.024);
  run("nothing at all", [], 1);
  run("an even number of frames (median of two middles)", steady(220, 0, 0.048).map((f, i) => ({ ...f, hz: 220 + i * 3 })), 0.06);
  run("a wide jump setting", [...steady(220, 0, 0.2), ...steady(246.9, 0.2, 0.4)], 0.4, 2.5, 0.06);
  run("a long minimum duration", [...steady(220, 0, 0.1), ...steady(null, 0.1, 0.15), ...steady(330, 0.15, 0.4)], 0.4, 0.75, 0.2);

  const rnd = random(20261220);
  for (let c = 0; c < 40; c++) {
    const frames: Frame[] = [];
    let t = rnd.range(0, 2);
    let midi = rnd.range(45, 75);
    const count = rnd.int(5, 160);
    for (let i = 0; i < count; i++) {
      if (rnd.chance(0.06)) midi += rnd.range(-7, 7); // a new note
      else midi += rnd.range(-0.25, 0.25); // wobble
      const silent = rnd.chance(0.08);
      frames.push({ time: t, hz: silent ? null : 440 * 2 ** ((midi - 69) / 12), level: silent ? rnd.range(0, 0.003) : rnd.range(0.005, 0.3) });
      t += rnd.chance(0.1) ? rnd.range(0.005, 0.05) : 0.012;
    }
    const jump = rnd.chance(0.3) ? rnd.range(0.3, 2) : undefined;
    run(`random ${c}`, frames, t + rnd.range(-0.02, 0.05), jump, jump === undefined ? undefined : rnd.range(0.02, 0.15));
  }
  return cases;
}

function quantizeCases(): unknown[] {
  const cases: unknown[] = [];
  const note = (start: number, end: number, midi: number, level = 0.1): SungNote => ({ start, end, midi, hz: 0, level });
  const run = (name: string, notes: SungNote[], start: number, bpm: number, totalSteps: number) =>
    cases.push({ name, notes, start, bpm, totalSteps, out: quantize(notes, start, bpm, totalSteps) });

  const step122 = 60 / 122 / 4;
  run("snaps to the 16th grid at 122 BPM", [note(10 + step122 * 0.1, 10 + step122 * 2.1, 62.2), note(10 + step122 * 4.2, 10 + step122 * 5, 64.6)], 10, 122, 64);
  const step = 60 / 120 / 4;
  run("drops notes outside the take and trims overlaps", [note(-1, -0.5, 60), note(0, step * 4, 60), note(step * 2, step * 3, 62), note(100, 101, 64)], 0, 120, 16);
  run("drops speaker bleed", [note(0, 0.4, 67, 0.05), note(0.5, 0.9, 40, 0.004), note(1, 1.4, 69, 0.03)], 0, 120, 16);
  run("nothing sung", [], 0, 120, 16);
  run("half a step early rounds onto the first step", [note(-0.0625, 0.25, 60)], 0, 120, 16); // JS rounds -0.5 up, to 0
  run("halves round up", [note(0.0625, 0.25, 60.5), note(0.3125, 0.5, 61.5), note(0.5625, 0.6, 62.49)], 0, 120, 16);
  run("two notes on one step keep the longer", [note(0, 0.1, 60), note(0.03, 0.5, 64), note(0.05, 0.2, 67)], 0, 120, 16);
  run("a note running past the end is cut at the end", [note(1.5, 4, 60)], 0, 120, 16);
  run("the last step", [note(step * 15, step * 15 + 0.01, 72)], 0, 120, 16);
  run("very quiet singer, no peak", [note(0, 0.2, 60, 0), note(0.25, 0.5, 62, 0)], 0, 120, 16);

  const rnd = random(42);
  for (let c = 0; c < 60; c++) {
    const bpm = rnd.int(60, 180);
    const totalSteps = [8, 16, 32, 64][rnd.int(0, 3)];
    const start = rnd.chance(0.3) ? 0 : rnd.range(0, 20);
    const stepSeconds = 60 / bpm / 4;
    let t = start + rnd.range(-0.3, 0.2);
    const notes: SungNote[] = [];
    for (let i = rnd.int(0, 14); i > 0; i--) {
      const len = rnd.range(0.02, stepSeconds * 6);
      notes.push(note(t, t + len, rnd.range(40, 84), rnd.chance(0.15) ? rnd.range(0.0005, 0.01) : rnd.range(0.02, 0.3)));
      t += rnd.chance(0.25) ? len * rnd.range(0.2, 0.9) : len + rnd.range(0, stepSeconds * 3);
    }
    run(`random ${c}`, notes, start, bpm, totalSteps);
  }
  return cases;
}
