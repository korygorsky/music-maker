// The session's state: the song, the sung takes, and the conversation so far. Every change goes
// through here, so whoever listens (audio, visuals, panels) hears about all of them.
import type { Interpretation } from "../intent/client";
import type { RecordedMelody } from "../input/recorder";
import { emptySong } from "../song/model";
import { applyOps, attachTake, togglePlaying, type ApplyResult } from "../song/ops";
import type { Exchange, MelodyTake, Song } from "../song/schema";

const MEMORY = 12; // exchanges kept for "it", "more of that", etc.

export class Session {
  private current: Song = emptySong();
  private readonly takeList: MelodyTake[] = [];
  private readonly exchanges: Exchange[] = [];
  private lastTrack: string | null = null;

  constructor(private readonly onChange: () => void) {}

  get song(): Song {
    return this.current;
  }

  get takes(): readonly MelodyTake[] {
    return this.takeList;
  }

  get recent(): readonly Exchange[] {
    return this.exchanges;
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
    const take: MelodyTake = { ...melody, id: `take${this.takeList.length + 1}`, lyrics: "" };
    this.takeList.push(take);
    this.current = attachTake(this.current, trackId, take.id);
    this.onChange();
    return take;
  }

  /** The words for a take arrive a little after the notes (speech recognition lags). */
  setLyrics(takeId: string, lyrics: string) {
    const i = this.takeList.findIndex((t) => t.id === takeId);
    if (i < 0) return;
    this.takeList[i] = { ...this.takeList[i], lyrics };
    this.onChange();
  }

  togglePlaying() {
    this.current = togglePlaying(this.current);
    this.onChange();
  }

  /** Dev tools only: put a track in place without going through a sentence. */
  replaceSong(song: Song) {
    this.current = song;
    this.onChange();
  }
}
