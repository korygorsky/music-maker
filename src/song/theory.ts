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
  quality: string; // the suffix as written: "m7", "maj7", ""
  intervals: number[];
  bass: number; // pitch class of the lowest note (differs from root for slash chords)
  slash: boolean; // written with a bass note: "C/E"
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
  return { symbol: s, root, quality: quality[0], intervals: quality[1], bass, slash: Boolean(m[3]) };
}

/** How far each mode's tonic sits above the major key that shares its notes. */
const MODE_OFFSET: Record<string, number> = { major: 0, minor: 9, dorian: 2, phrygian: 4, lydian: 5, mixolydian: 7 };
const FLAT_MAJORS = new Set([5, 10, 3, 8, 1, 6]); // F Bb Eb Ab Db Gb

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
  /** Spell notes with flats or sharps: as the tonic was written ("Eb", "F#"), else by the key signature. */
  flats: boolean;
}

/** "D minor", "F# major", "Eb dorian", "Am". Defaults to C minor when unreadable. */
export function parseKey(text: string): Key {
  const m = /^\s*([A-Ga-g][#b♯♭]?)\s*(m(?![a-z])|[a-z]+)?/.exec(text);
  const tonic = m ? parsePitchClass(m[1]) : null;
  if (!m || tonic === null) return { tonic: 0, mode: "minor", scale: SCALES.minor, flats: true };
  const word = (m[2] ?? "major").toLowerCase();
  const mode = word === "m" || word === "min" ? "minor" : word === "maj" ? "major" : word in SCALES ? word : "major";
  const acc = m[1].slice(1).replace("♯", "#").replace("♭", "b");
  const flats = acc === "b" || (acc === "" && FLAT_MAJORS.has(mod(tonic - (MODE_OFFSET[mode] ?? 0), 12)));
  return { tonic, mode, scale: SCALES[mode], flats };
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

// --- moving chords to another key ---------------------------------------------------------------------

const FLAT_NAMES = ["C", "Db", "D", "Eb", "E", "F", "Gb", "G", "Ab", "A", "Bb", "B"];

/** A pitch class named the way the key writes it: Bb in F major or G minor, A# in B major, F# in G minor. */
export function spellPitchClass(pc: number, key: Key): string {
  const n = mod(pc, 12);
  // The leading tone is a raised note: F# in G minor, not Gb.
  if (n === mod(key.tonic - 1, 12)) return SHARP_NAMES[n];
  return (key.flats ? FLAT_NAMES : SHARP_NAMES)[n];
}

/** A key's name, spelled as it was written: "F# major" stays F#, "eb minor" becomes "Eb minor". */
export function keyName(key: Key): string {
  return `${spellPitchClass(key.tonic, key)} ${key.mode}`;
}

/** The pitch classes a key uses. D minor and F major share theirs. */
function notesOf(key: Key): Set<number> {
  return new Set(key.scale.map((i) => mod(key.tonic + i, 12)));
}

/**
 * How a key change treats chords, which depends only on the two keys:
 * - same-notes: they share their notes (D minor and F major), so the chords stay;
 * - mode-change: major to minor or back, so the key's own chords take the new key's quality;
 * - transpose: everything else moves by the distance between the tonics.
 */
function keyChange(from: Key, to: Key): "same-notes" | "mode-change" | "transpose" {
  const a = notesOf(from);
  const b = notesOf(to);
  if (a.size === b.size && [...a].every((n) => b.has(n))) return "same-notes";
  const majorMinor = [from.mode, to.mode].every((m) => m === "major" || m === "minor");
  return from.mode !== to.mode && majorMinor ? "mode-change" : "transpose";
}

// The chord a key builds on each degree, as a chord-symbol suffix.
const TRIADS: Record<string, string> = { "4,7": "", "3,7": "m", "3,6": "dim", "4,8": "aug" };
const SEVENTHS: Record<string, string> = { "4,7,11": "maj7", "4,7,10": "7", "3,7,10": "m7", "3,6,10": "m7b5", "3,6,9": "dim7" };
// Other spellings of the same plain chords, so "Dmin" counts as the key's Dm.
const SAME_AS: Record<string, string> = { min: "m", "-": "m", maj: "", "°": "dim", M7: "maj7", "+": "aug" };

function diatonicSuffix(key: Key, degree: number, seventh: boolean): string | undefined {
  const step = (n: number) => mod(key.scale[(degree + n) % 7] - key.scale[degree], 12);
  const triad = `${step(2)},${step(4)}`;
  return seventh ? SEVENTHS[`${triad},${step(6)}`] : TRIADS[triad];
}

/**
 * Moves chord symbols from one key to another (see keyChange). In a mode change, a chord that belongs to the
 * old key becomes the new key's chord on the same degree (Dm7 in D minor is Dmaj7 in D major); borrowed
 * chords, and the major V going into a minor key, keep their quality and move by the tonics.
 */
export function chordMover(from: Key, to: Key): (symbol: string) => string {
  const change = keyChange(from, to);
  const shift = to.tonic - from.tonic;
  return (symbol) => {
    const chord = parseChord(symbol);
    if (!chord) return symbol;
    if (change === "same-notes") return chord.symbol;
    const plain = SAME_AS[chord.quality] ?? chord.quality;
    const seventh = chord.intervals.length > 3;
    const degree = change === "mode-change" ? from.scale.indexOf(mod(chord.root - from.tonic, 12)) : -1;
    const majorFive = to.mode === "minor" && degree === 4 && (plain === "" || plain === "7");
    const belongs = degree >= 0 && !majorFive && diatonicSuffix(from, degree, seventh) === plain;
    // A chord that doesn't move stays exactly as written (G/B, C major to C minor).
    if (!belongs && mod(shift, 12) === 0) return chord.symbol;

    // A chord of the key moves its notes by scale degree; any other moves them all by the same distance.
    const move = (pc: number) => {
      const d = belongs ? from.scale.indexOf(mod(pc - from.tonic, 12)) : -1;
      return d < 0 ? pc + shift : to.tonic + to.scale[d];
    };
    const quality = belongs ? (diatonicSuffix(to, degree, seventh) ?? chord.quality) : chord.quality;
    const bass = chord.slash ? `/${spellPitchClass(move(chord.bass), to)}` : "";
    return `${spellPitchClass(move(chord.root), to)}${quality}${bass}`;
  };
}

export function moveChord(symbol: string, from: Key, to: Key): string {
  return chordMover(from, to)(symbol);
}
