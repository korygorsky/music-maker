// Read-only facts about a song, used by playback, the editor and the visuals alike.
import type { MelodyTake, RolePattern, Song, Track } from "./schema";

export const DEFAULT_BPM = 120;
export const DEFAULT_LOOP_BARS = 4;

export function emptySong(): Song {
  return { bpm: DEFAULT_BPM, key: "C minor", style: "none", progression: [], tracks: [], playing: true };
}

export function loopBars(song: Song): number {
  const bars = song.progression.reduce((sum, slot) => sum + slot.bars, 0);
  return bars > 0 ? bars : DEFAULT_LOOP_BARS;
}

/** The words a vocal track sings: its own lyrics if it has any, else the words of the take it plays. */
export function trackLyrics(track: Track, takes: Iterable<MelodyTake>): string | null {
  if (track.lyrics !== null) return track.lyrics;
  if (!track.melody_id) return null;
  for (const take of takes) if (take.id === track.melody_id) return take.lyrics || null;
  return null;
}

/**
 * Styles both interpreters know. The offline rules use the numbers; the system prompt is rendered from the
 * same table, so Claude and the rules agree on what "disco" means.
 */
export interface StyleSpec {
  bpm: number;
  drums: RolePattern<"drums">;
  feel: string;
}

export const STYLES = {
  disco: { bpm: 122, drums: "disco", feel: "pulse or offbeat chords, disco_octaves bass" },
  house: { bpm: 124, drums: "house", feel: "house_stabs piano" },
  techno: { bpm: 130, drums: "four_on_floor", feel: "dark, filtered, repetitive" },
  funk: { bpm: 108, drums: "breakbeat", feel: "live bass" },
  lofi: { bpm: 82, drums: "halftime", feel: "filter ~0.5, swing ~0.3" },
  pop: { bpm: 118, drums: "four_on_floor", feel: "sustained chords" },
  hiphop: { bpm: 92, drums: "halftime", feel: "swing ~0.2" },
  jazz: { bpm: 110, drums: "live_groove", feel: "walking bass, electric piano" },
} as const satisfies Record<string, StyleSpec>;

export type StyleName = keyof typeof STYLES;
export const STYLE_NAMES = Object.keys(STYLES) as StyleName[];
