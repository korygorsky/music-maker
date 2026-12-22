import { describe, expect, it } from "vitest";
import { lyricsToVowels } from "../audio/vowels";
import { beatLabel, detectPitch, NoteSegmenter, quantize, voicedPitch, type SungNote } from "./pitch";

const SR = 48000;

function tone(hz: number, length = 2048, harmonics = [1, 0.5, 0.25]): Float32Array {
  const buf = new Float32Array(length);
  for (let i = 0; i < length; i++) {
    buf[i] = harmonics.reduce((s, a, k) => s + a * Math.sin((2 * Math.PI * hz * (k + 1) * i) / SR), 0) * 0.3;
  }
  return buf;
}

describe("detectPitch", () => {
  it.each([110, 132.3, 196, 293.7, 440, 784])("finds %d Hz in a voice-like tone", (hz) => {
    const r = detectPitch(tone(hz), SR);
    expect(r).not.toBeNull();
    expect(Math.abs(1200 * Math.log2(r!.hz / hz))).toBeLessThan(10); // within 10 cents
  });

  it("returns null for noise", () => {
    let seed = 1;
    const noise = new Float32Array(2048).map(() => ((seed = (seed * 16807) % 2147483647) / 2147483647 - 0.5) * 0.5);
    expect(detectPitch(noise, SR)).toBeNull();
  });
});

describe("NoteSegmenter", () => {
  it("splits a sung phrase into notes at pitch changes and silence", () => {
    const seg = new NoteSegmenter();
    const frames = (hz: number | null, from: number, to: number) => {
      for (let t = from; t < to; t += 0.012) seg.push({ time: t, hz, level: hz ? 0.1 : 0 });
    };
    frames(293.7, 0, 0.3); // D4
    frames(293.7 * 2 ** (3 / 12), 0.3, 0.5); // F4
    frames(null, 0.5, 0.6);
    frames(440, 0.6, 0.9); // A4
    seg.flush(0.9);
    expect(seg.notes().map((n) => Math.round(n.midi))).toEqual([62, 65, 69]);
  });

  it("ignores short blips", () => {
    const seg = new NoteSegmenter();
    seg.push({ time: 0, hz: 300, level: 0.1 });
    seg.push({ time: 0.012, hz: 300, level: 0.1 });
    seg.flush(0.03);
    expect(seg.notes()).toEqual([]);
  });
});

describe("quantize", () => {
  const note = (start: number, end: number, midi: number): SungNote => ({ start, end, midi, hz: 0, level: 0.1 });

  it("snaps to the 16th grid at 122 BPM", () => {
    const step = 60 / 122 / 4;
    const out = quantize([note(10 + step * 0.1, 10 + step * 2.1, 62.2), note(10 + step * 4.2, 10 + step * 5, 64.6)], 10, 122, 64);
    expect(out.map(({ step, len, midi }) => ({ step, len, midi }))).toEqual([
      { step: 0, len: 2, midi: 62 },
      { step: 4, len: 1, midi: 65 },
    ]);
  });

  it("drops notes outside the take and trims overlaps", () => {
    const step = 60 / 120 / 4;
    const out = quantize([note(-1, -0.5, 60), note(0, step * 4, 60), note(step * 2, step * 3, 62), note(100, 101, 64)], 0, 120, 16);
    expect(out.map(({ step, len }) => [step, len])).toEqual([
      [0, 2],
      [2, 1],
    ]);
  });
});

describe("labels and lyrics", () => {
  it("labels note lengths like the HUD in the video", () => {
    expect(beatLabel(1)).toBe("1/16");
    expect(beatLabel(2)).toBe("1/8");
    expect(beatLabel(3)).toBe("1/8.");
    expect(beatLabel(8)).toBe("1/2");
  });

  it("turns sung words into one vowel per syllable", () => {
    expect(lyricsToVowels("getting on the moon")).toEqual(["e", "i", "o", "e", "u"]);
    expect(lyricsToVowels("")).toEqual(["a"]);
  });
});

describe("voicedPitch on a voice the mic hears over the music", () => {
  // A sung note with vibrato and harmonics, plus chords bleeding from the speakers, plus noise.
  function sung(t0: number, hz: number, voice: number, music: number) {
    const buf = new Float32Array(2048);
    let seed = Math.floor(t0 * 1e6) || 1;
    for (let i = 0; i < buf.length; i++) {
      const t = t0 + i / SR;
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
  /** Shares of 100 frames read as the sung note (within `tolerance` semitones), and an octave off. */
  function readings(hz: number, voice: number, music: number, tolerance: number) {
    const off = Array.from({ length: 100 }, (_, k) => voicedPitch(sung(k * 0.012, hz, voice, music), SR)).map((r) =>
      r === null ? null : 12 * Math.log2(r / hz),
    );
    return {
      right: off.filter((d) => d !== null && Math.abs(d) < tolerance).length / 100,
      octaveOff: off.filter((d) => d !== null && Math.abs(Math.abs(d) - 12) < 0.5).length / 100,
    };
  }

  it.each([
    // Low notes read less precisely (fewer periods per frame); each note's median still lands right.
    ["a quiet G3", 196, 0.02, 0.005, 0.5, 0.85],
    ["a quiet E4", 329.6, 0.02, 0.005, 0.5, 0.85],
    ["a quiet A2", 110, 0.02, 0.005, 1, 0.75],
    ["a high A4", 440, 0.03, 0.01, 0.5, 0.85],
    ["G3 through heavy music bleed", 196, 0.05, 0.04, 0.5, 0.85],
  ])("hears %s, without octave errors", (_, hz, voice, music, tolerance, share) => {
    const { right, octaveOff } = readings(hz, voice, music, tolerance);
    expect(right).toBeGreaterThan(share);
    expect(octaveOff).toBeLessThan(0.05);
  });

  it("hears nothing in silence or breath", () => {
    let seed = 7;
    const breath = (amp: number) => new Float32Array(2048).map(() => ((seed = (seed * 16807) % 2147483647) / 2147483647 - 0.5) * amp);
    expect(voicedPitch(new Float32Array(2048), SR)).toBeNull();
    for (const amp of [0.012, 0.034]) expect(voicedPitch(breath(amp), SR)).toBeNull(); // RMS ~0.0035 and ~0.01
  });
});

describe("quantize", () => {
  it("drops notes far quieter than the singer (speaker bleed)", () => {
    const note = (start: number, midi: number, level: number): SungNote => ({ start, end: start + 0.4, midi, hz: 0, level });
    const out = quantize([note(0, 67, 0.05), note(0.5, 40, 0.004), note(1, 69, 0.03)], 0, 120, 16);
    expect(out.map((n) => n.midi)).toEqual([67, 69]);
  });
});
