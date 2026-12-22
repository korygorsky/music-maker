// The open song as a document: which kept song it is, its name, and saving it as you go. Every song is
// kept (a song nobody has named is a draft), so switching songs, reloading or closing the tab loses nothing.
import { emptySong } from "../song/model";
import { songName } from "../song/schema";
import { draftName, newSongId, type SaveResult, type SongLibrary, type StoredSong } from "./library";
import type { Session } from "./session";

const AUTOSAVE_MS = 400;

export type NameResult = { ok: true; name: string } | { ok: false; error: string };

export interface SongDocumentEvents {
  /** Another song (or a new one) is now open. */
  onSwitch(doc: SongDocument): void;
  /** Saving failed; said once, since it will keep failing. */
  onStorageProblem(message: string): void;
}

export class SongDocument {
  private id = newSongId();
  private songName = draftName(Date.now());
  private isDraft = true;
  private timer: ReturnType<typeof setTimeout> | undefined;
  private dirty = false; // edited since it was last kept
  private warned = false;

  constructor(
    private readonly library: SongLibrary,
    private readonly session: Session,
    private readonly events: SongDocumentEvents,
  ) {
    // Every edit is saved shortly after (edits come in bursts: one sentence can be several). Opening a song
    // isn't an edit, so it's never saved just for being opened or left.
    session.subscribe((change) => {
      if (change !== "edit") return;
      this.dirty = true;
      this.scheduleSave();
    });
  }

  get name(): string {
    return this.songName;
  }

  get draft(): boolean {
    return this.isDraft;
  }

  get openId(): string {
    return this.id;
  }

  /** Opens the song that was open last visit. Returns it, or null when there was none worth reopening. */
  resume(): StoredSong | null {
    const last = this.library.open();
    if (!last || !last.song.tracks.length) return null;
    this.show(last);
    return last;
  }

  /** Saves now, if anything changed (also what the autosave does). An empty song that was never kept isn't
   * worth a draft. */
  flush() {
    clearTimeout(this.timer);
    this.timer = undefined;
    if (!this.dirty) return;
    this.dirty = false;
    const { song, takes } = this.session;
    if (!song.tracks.length && !takes.length && !this.library.get(this.id)) return;
    this.report(this.library.put({ id: this.id, name: this.songName, draft: this.isDraft, savedAt: Date.now(), song, takes: [...takes] }));
    this.report(this.library.setOpen(this.id));
  }

  /** Saves the open song, under a new name if one is given (a draft becomes a named song). A name another
   * song already has is refused rather than replacing that song. */
  save(raw: string | null): NameResult {
    if (raw === null) {
      if (this.isDraft) return { ok: false, error: "Kept as a draft. Say “save this as …” to name it." };
      this.flush();
      return { ok: true, name: this.songName };
    }
    const name = songName(raw);
    if (!name) return { ok: false, error: "Give the song a name" };
    const taken = this.library.findByName(name);
    if (taken && taken.id !== this.id) return { ok: false, error: `There's already a song called “${taken.name}”` };
    this.songName = name;
    this.isDraft = false;
    this.dirty = true; // a new name is a change
    this.flush();
    return { ok: true, name };
  }

  /** Opens a kept song by id, as it is stored now. The one that was open stays kept as it was. */
  open(id: string): NameResult {
    if (id === this.id) return { ok: true, name: this.songName };
    this.flush();
    const stored = this.library.get(id);
    if (!stored) return { ok: false, error: "That song isn't kept any more" };
    this.show(stored);
    return { ok: true, name: stored.name };
  }

  /** Starts an empty song. The one that was open stays kept, and a reload now opens the new one. */
  startNew() {
    this.flush();
    this.id = newSongId();
    this.songName = draftName(Date.now());
    this.isDraft = true;
    this.session.load(emptySong(), []);
    this.report(this.library.setOpen(this.id));
    this.events.onSwitch(this);
  }

  /** Deletes a kept song; not the open one, which would just be saved again. */
  delete(id: string): SaveResult {
    if (id === this.id) return { ok: false, error: "That song is open. Open another one first." };
    return this.library.delete(id);
  }

  private scheduleSave() {
    clearTimeout(this.timer);
    this.timer = setTimeout(() => this.flush(), AUTOSAVE_MS);
  }

  private show(stored: StoredSong) {
    this.id = stored.id;
    this.songName = stored.name;
    this.isDraft = stored.draft;
    this.session.load(stored.song, stored.takes);
    this.report(this.library.setOpen(this.id));
    this.events.onSwitch(this);
  }

  private report(result: SaveResult) {
    if (result.ok || this.warned) return;
    this.warned = true;
    this.events.onStorageProblem(`${result.error}: songs won't be kept after a reload.`);
  }
}
