// Notes, chords, keys and voicings. Pure functions, no audio.

const SHARP_NAMES = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"];
const LETTER_PC: Record<string, number> = { C: 0, D: 2, E: 4, F: 5, G: 7, A: 9, B: 11 };

export function midiName(midi: number): string {
  return `${SHARP_NAMES[mod(midi, 12)]}${Math.floor(midi / 12) - 1}`;
}

export function pitchClassName(pc: number): string {
  return SHARP_NAMES[mod(pc, 12)];
}

export function midiToHz(midi: number): number {
  return 440 * 2 ** ((midi - 69) / 12);
}

export function hzToMidi(hz: number): number {
  return 69 + 12 * Math.log2(hz / 440);
}

/** "C#", "Db", "Bb" -> pitch class. Returns null if not a note name. */
export function parsePitchClass(name: string): number | null {
  const m = /^([A-Ga-g])([#b♯♭]?)$/.exec(name.trim());
  if (!m) return null;
  const base = LETTER_PC[m[1].toUpperCase()];
  const acc = m[2] === "#" || m[2] === "♯" ? 1 : m[2] === "b" || m[2] === "♭" ? -1 : 0;
  return mod(base + acc, 12);
}

// Longest suffixes first so "maj7" wins over "m".
const CHORD_QUALITIES: [string, number[]][] = [
  ["maj13", [0, 4, 7, 11, 14, 21]],
  ["maj11", [0, 4, 7, 11, 14, 17]],
  ["maj9", [0, 4, 7, 11, 14]],
  ["maj7", [0, 4, 7, 11]],
  ["madd9", [0, 3, 7, 14]],
  ["m7b5", [0, 3, 6, 10]],
  ["dim7", [0, 3, 6, 9]],
  ["sus2", [0, 2, 7]],
  ["sus4", [0, 5, 7]],
  ["add9", [0, 4, 7, 14]],
  ["7sus4", [0, 5, 7, 10]],
  ["m13", [0, 3, 7, 10, 14, 21]],
  ["m11", [0, 3, 7, 10, 14, 17]],
  ["m9", [0, 3, 7, 10, 14]],
  ["m7", [0, 3, 7, 10]],
  ["m6", [0, 3, 7, 9]],
  ["M7", [0, 4, 7, 11]],
  ["dim", [0, 3, 6]],
  ["aug", [0, 4, 8]],
  ["sus", [0, 5, 7]],
  ["min", [0, 3, 7]],
  ["maj", [0, 4, 7]],
  ["13", [0, 4, 7, 10, 14, 21]],
  ["11", [0, 4, 7, 10, 14, 17]],
  ["9", [0, 4, 7, 10, 14]],
  ["7", [0, 4, 7, 10]],
  ["6", [0, 4, 7, 9]],
  ["5", [0, 7]],
  ["m", [0, 3, 7]],
  ["-", [0, 3, 7]],
  ["+", [0, 4, 8]],
  ["°", [0, 3, 6]],
  ["", [0, 4, 7]],
];

export interface Chord {
  symbol: string;
  root: number; // pitch class
  intervals: number[];
  bass: number; // pitch class of the lowest note (differs from root for slash chords)
}

/** Parse "Dm7", "Fmaj7", "G", "C/E", "Bbsus2". Returns null for anything it doesn't understand. */
export function parseChord(symbol: string): Chord | null {
  const s = symbol.trim().replace(/\s+/g, "");
  const m = /^([A-G][#b♯♭]?)([^/]*)(?:\/([A-G][#b♯♭]?))?$/.exec(s);
  if (!m) return null;
  const root = parsePitchClass(m[1]);
  if (root === null) return null;
  const quality = CHORD_QUALITIES.find(([suffix]) => suffix === m[2]);
  if (!quality) return null;
  const bass = m[3] ? parsePitchClass(m[3]) : root;
  if (bass === null) return null;
  return { symbol: s, root, intervals: quality[1], bass };
}

export const SCALES: Record<string, number[]> = {
  major: [0, 2, 4, 5, 7, 9, 11],
  minor: [0, 2, 3, 5, 7, 8, 10],
  dorian: [0, 2, 3, 5, 7, 9, 10],
  mixolydian: [0, 2, 4, 5, 7, 9, 10],
  phrygian: [0, 1, 3, 5, 7, 8, 10],
  lydian: [0, 2, 4, 6, 7, 9, 11],
};

export interface Key {
  tonic: number;
  mode: string;
  scale: number[];
}

/** "D minor", "F# major", "Eb dorian", "Am". Defaults to C minor when unreadable. */
export function parseKey(text: string): Key {
  const m = /^\s*([A-Ga-g][#b♯♭]?)\s*(m(?![a-z])|[a-z]+)?/.exec(text);
  const tonic = m ? parsePitchClass(m[1]) : null;
  if (!m || tonic === null) return { tonic: 0, mode: "minor", scale: SCALES.minor };
  const word = (m[2] ?? "major").toLowerCase();
  const mode = word === "m" || word === "min" ? "minor" : word === "maj" ? "major" : word in SCALES ? word : "major";
  return { tonic, mode, scale: SCALES[mode] };
}

/** Chord pitch classes as MIDI notes in root position, starting at the given octave. */
export function chordNotes(chord: Chord, octave: number): number[] {
  const base = 12 * (octave + 1) + chord.root;
  return chord.intervals.map((i) => base + i);
}

/**
 * Close voicing near `center` that moves as little as possible from `previous`.
 * Tries every inversion in the two octaves around center and keeps the one with the least total movement
 * (or, with no previous chord, the one whose middle sits closest to center).
 */
export function voiceChord(chord: Chord, center: number, previous: number[] | null): number[] {
  const pcs = [...new Set(chord.intervals.map((i) => mod(chord.root + i, 12)))];
  // Keep four voices at most: drop the fifth first, then upper extensions.
  const fifth = mod(chord.root + 7, 12);
  while (pcs.length > 4) {
    const drop = pcs.includes(fifth) && pcs.indexOf(fifth) !== 0 ? fifth : pcs[pcs.length - 1];
    pcs.splice(pcs.indexOf(drop), 1);
  }
  const candidates: number[][] = [];
  for (let start = center - 12; start <= center + 6; start++) {
    if (!pcs.includes(mod(start, 12))) continue;
    const voicing = [start];
    for (let n = start + 1; voicing.length < pcs.length; n++) {
      if (pcs.includes(mod(n, 12)) && !voicing.some((v) => mod(v, 12) === mod(n, 12))) voicing.push(n);
    }
    candidates.push(voicing);
  }
  const score = (v: number[]) => {
    if (previous && previous.length) {
      const a = [...v].sort((x, y) => x - y);
      const b = [...previous].sort((x, y) => x - y);
      let total = 0;
      for (let i = 0; i < a.length; i++) total += Math.abs(a[i] - b[Math.min(i, b.length - 1)]);
      return total + Math.abs(average(v) - center) * 0.25;
    }
    return Math.abs(average(v) - center);
  };
  candidates.sort((a, b) => score(a) - score(b));
  return candidates[0] ?? chordNotes(chord, Math.floor(center / 12) - 1);
}

export function mod(n: number, m: number): number {
  return ((n % m) + m) % m;
}

function average(xs: number[]): number {
  return xs.reduce((a, b) => a + b, 0) / xs.length;
}
