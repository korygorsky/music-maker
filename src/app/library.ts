// Songs kept in the browser (localStorage). Every song is kept, named or not: the open one is saved as you
// go, so a reload, a closed tab or switching to another song never loses anything. A song nobody has named
// yet is a draft; naming it makes it a saved song. Old drafts beyond the newest few are let go.
// Everything read back is checked against the schema; anything that doesn't fit is skipped, not trusted.
import { z } from "zod";
import { LIBRARY_VIEW_MAX, MelodyTakeSchema, SONG_NAME_MAX, SongSchema, type LibraryView } from "../song/schema";

const SONGS_KEY = "music-maker.songs";
const OPEN_KEY = "music-maker.open"; // id of the song that was open
export const MAX_DRAFTS = 20;

const StoredSongSchema = z.object({
  id: z.string().min(1),
  name: z.string().min(1).max(SONG_NAME_MAX),
  draft: z.boolean(),
  savedAt: z.number(), // ms since the epoch
  song: SongSchema,
  takes: z.array(MelodyTakeSchema),
});
export type StoredSong = z.infer<typeof StoredSongSchema>;

/** The part of Web Storage this needs, so tests can pass an in-memory one. */
export type KeyValueStore = Pick<Storage, "getItem" | "setItem">;

export type SaveResult = { ok: true } | { ok: false; error: string };

/** localStorage, or a stand-in that keeps nothing when the browser blocks it (some private windows). */
export function browserStore(): KeyValueStore {
  try {
    return window.localStorage;
  } catch {
    return { getItem: () => null, setItem: () => {} };
  }
}

export class SongLibrary {
  constructor(private readonly store: KeyValueStore) {}

  /** Every kept song, most recently changed first. */
  list(): StoredSong[] {
    const raw = this.read(SONGS_KEY);
    return (Array.isArray(raw) ? raw : [])
      .flatMap((e) => {
        const parsed = StoredSongSchema.safeParse(e);
        return parsed.success ? [parsed.data] : [];
      })
      .sort((a, b) => b.savedAt - a.savedAt);
  }

  get(id: string): StoredSong | null {
    return this.list().find((s) => s.id === id) ?? null;
  }

  /** A kept song by name, ignoring case and surrounding spaces. */
  findByName(name: string): StoredSong | null {
    return this.list().find((s) => sameName(s.name, name)) ?? null;
  }

  /** What the AI is shown to save or open songs by voice: the open song's name and the kept songs' names,
   * named songs first, at most LIBRARY_VIEW_MAX of them. */
  view(current: string): LibraryView {
    const songs = this.list();
    const names = [...songs.filter((s) => !s.draft), ...songs.filter((s) => s.draft)].map((s) => s.name);
    return { current, saved: names.slice(0, LIBRARY_VIEW_MAX) };
  }

  /** The song that was open last time, if it's still kept. */
  open(): StoredSong | null {
    const id = this.read(OPEN_KEY);
    return typeof id === "string" ? this.get(id) : null;
  }

  /** Keeps a song: adds it, or replaces the copy with the same id. Only the newest MAX_DRAFTS drafts are
   * kept; named songs are kept until deleted. Never removes another song because of its name. */
  put(entry: StoredSong): SaveResult {
    if (songName(entry.name) !== entry.name) return { ok: false, error: "Give the song a name" };
    const others = this.list().filter((s) => s.id !== entry.id);
    let drafts = entry.draft ? 1 : 0;
    const pruned = others.filter((s) => !s.draft || ++drafts <= MAX_DRAFTS);
    return this.write(SONGS_KEY, [entry, ...pruned]);
  }

  /** Remembers which song is open, so the next visit opens it again. */
  setOpen(id: string): SaveResult {
    return this.write(OPEN_KEY, id);
  }

  delete(id: string): SaveResult {
    return this.write(
      SONGS_KEY,
      this.list().filter((s) => s.id !== id),
    );
  }

  private read(key: string): unknown {
    try {
      const text = this.store.getItem(key);
      return text === null ? null : JSON.parse(text);
    } catch {
      return null; // unreadable JSON, or storage blocked: treat as empty
    }
  }

  private write(key: string, value: unknown): SaveResult {
    try {
      this.store.setItem(key, JSON.stringify(value));
      return { ok: true };
    } catch (err) {
      // Quota exceeded, or storage disabled (some private windows).
      return { ok: false, error: err instanceof Error && err.name === "QuotaExceededError" ? "Browser storage is full" : "Can't save in this browser" };
    }
  }
}

/** A song name as typed or said, tidied: trimmed and cut to SONG_NAME_MAX. Null when nothing is left. */
export function songName(raw: string): string | null {
  const name = raw.trim().slice(0, SONG_NAME_MAX).trim();
  return name || null;
}

/** A name for a song nobody has named yet: "Draft · Dec 20, 2:14 PM". */
export function draftName(at: number): string {
  const when = new Date(at).toLocaleString(undefined, { month: "short", day: "numeric", hour: "numeric", minute: "2-digit" });
  return `Draft · ${when}`;
}

export function newSongId(): string {
  return crypto.randomUUID();
}

function sameName(a: string, b: string): boolean {
  return a.trim().toLowerCase() === b.trim().toLowerCase();
}
