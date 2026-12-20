import { describe, expect, it } from "vitest";
import { lyricsToVowels } from "../audio/vowels";
import { beatLabel, detectPitch, NoteSegmenter, quantize, type SungNote } from "./pitch";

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
