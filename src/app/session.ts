// The session's state: the song, the sung takes, and the conversation so far. Every change goes
// through here, so whoever listens (audio, visuals, panels) hears about all of them.
import type { Interpretation } from "../intent/client";
import type { RecordedMelody } from "../input/recorder";
import { emptySong } from "../song/model";
import { applyOps, attachTake, toggleMuted, togglePlaying, type ApplyResult } from "../song/ops";
import { makeOp, type Exchange, type MelodyTake, type Song } from "../song/schema";

const MEMORY = 12; // exchanges kept for "it", "more of that", etc.

/** An edit changes the open song; a load swaps in another one (not an edit to it). */
export type SessionChange = "edit" | "load";

export class Session {
  private current: Song = emptySong();
  private readonly takeList: MelodyTake[] = [];
  private readonly exchanges: Exchange[] = [];
  private lastTrack: string | null = null;
  private loads = 0;
  private readonly listeners = new Set<(change: SessionChange) => void>();

  /** Hear about every change. Returns a function that stops listening. */
  subscribe(listener: (change: SessionChange) => void): () => void {
    this.listeners.add(listener);
    return () => this.listeners.delete(listener);
  }

  private onChange(change: SessionChange = "edit") {
    for (const listener of this.listeners) listener(change);
  }

  get song(): Song {
    return this.current;
  }

  get takes(): readonly MelodyTake[] {
    return this.takeList;
  }

  get recent(): readonly Exchange[] {
    return this.exchanges;
  }

  /** Changes whenever another song is loaded, so work started on the old song (a sentence still being
   * interpreted) can tell it no longer applies. */
  get generation(): number {
    return this.loads;
  }

  /** The track the last sentence changed, so "make it darker" knows what "it" is. */
  get lastTrackId(): string | null {
    return this.lastTrack;
  }

  /** Applies what a sentence meant and remembers the exchange. */
  apply(said: string, result: Interpretation): ApplyResult & { before: Song } {
    const before = this.current;
    const applied = applyOps(before, result.intent.ops, { takes: this.takeList });
    this.current = applied.song;

    this.exchanges.push({ said, reply: result.intent.reply });
    if (this.exchanges.length > MEMORY) this.exchanges.shift();
    const touched = result.intent.ops.map((o) => o.track?.id ?? o.track_id).filter((id): id is string => !!id);
    this.lastTrack = touched.at(-1) ?? this.lastTrack;

    this.onChange();
    return { ...applied, before };
  }

  /** Stores a sung melody as a new take and puts it on the track it was recorded for. */
  addTake(melody: RecordedMelody, trackId: string): MelodyTake {
    const take: MelodyTake = { ...melody, id: nextTakeId(this.takeList), lyrics: "" };
    this.takeList.push(take);
    this.current = attachTake(this.current, trackId, take.id);
    this.onChange();
    return take;
  }

  /** The words for a take arrive a little after the notes (speech recognition lags). Found by identity, not
   * id: if another song was loaded meanwhile, its take with the same id must not get these words. Words that
   * arrive after a switch are dropped (the take was already saved without them). */
  setLyrics(take: MelodyTake, lyrics: string) {
    const i = this.takeList.indexOf(take);
    if (i < 0) return;
    this.takeList[i] = { ...this.takeList[i], lyrics };
    this.onChange();
  }

  /** Sets the tempo directly (tap tempo), with the same limits and rounding as a spoken tempo change. */
  setTempo(bpm: number) {
    const next = applyOps(this.current, [makeOp({ action: "set_tempo", bpm })], { takes: this.takeList }).song;
    if (next.bpm === this.current.bpm) return;
    this.current = next;
    this.onChange();
  }

  togglePlaying() {
    this.current = togglePlaying(this.current);
    this.onChange();
  }

  /** Mutes or unmutes one track. Returns whether it's now muted, or null if there's no such track. */
  toggleTrack(trackId: string): boolean | null {
    if (!this.current.tracks.some((t) => t.id === trackId)) return null;
    this.current = toggleMuted(this.current, trackId);
    this.onChange();
    return this.current.tracks.find((t) => t.id === trackId)!.muted;
  }

  /** Swaps in a whole song (a saved one, or a blank one to start over). Its takes come with it; the
   * conversation starts fresh, since "it" and "that" meant the old song. It starts playing. */
  load(song: Song, takes: readonly MelodyTake[]) {
    this.loads++;
    this.current = { ...song, playing: true };
    this.takeList.splice(0, this.takeList.length, ...takes);
    this.exchanges.length = 0;
    this.lastTrack = null;
    this.onChange("load");
  }

  /** Dev tools only: put a track in place without going through a sentence. */
  replaceSong(song: Song) {
    this.current = song;
    this.onChange();
  }
}

/** take1, take2, ...: one past the highest number in use, so ids stay unique after a song is loaded. */
function nextTakeId(takes: readonly MelodyTake[]): string {
  const used = takes.map((t) => Number(/^take(\d+)$/.exec(t.id)?.[1] ?? 0));
  return `take${Math.max(0, ...used) + 1}`;
}
