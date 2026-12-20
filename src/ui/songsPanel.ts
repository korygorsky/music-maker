// The Songs panel: name the open song, open or delete a kept one (named songs and drafts), or start a new one.
import type { SaveResult, StoredSong } from "../app/library";
import type { NameResult } from "../app/songDocument";

export interface SongsPanelActions {
  /** Every kept song, newest first. */
  list(): StoredSong[];
  /** The id of the song that's open. */
  openId(): string;
  /** The open song's name, to prefill the name box ("" for a draft). */
  currentName(): string;
  save(name: string): NameResult;
  open(id: string): NameResult;
  remove(id: string): SaveResult;
  startNew(): void;
}

export class SongsPanel {
  private readonly nameInput: HTMLInputElement;
  private readonly list: HTMLElement;
  private readonly note: HTMLElement;

  constructor(
    private readonly dialog: HTMLDialogElement,
    private readonly actions: SongsPanelActions,
  ) {
    this.nameInput = dialog.querySelector<HTMLInputElement>("#song-name")!;
    this.list = dialog.querySelector<HTMLElement>("#song-list")!;
    this.note = dialog.querySelector<HTMLElement>("#songs-note")!;

    dialog.querySelector("#save-song")!.addEventListener("submit", (e) => {
      e.preventDefault();
      const result = actions.save(this.nameInput.value);
      this.say(result.ok ? `Saved “${result.name}”` : result.error);
      if (result.ok) this.render();
    });
    dialog.querySelector("#new-song")!.addEventListener("click", () => {
      actions.startNew();
      this.close();
    });
    dialog.querySelector("#close-songs")!.addEventListener("click", () => this.close());
    // A click on the backdrop (outside the card) closes it too.
    dialog.addEventListener("click", (e) => {
      if (e.target === dialog) this.close();
    });
  }

  get isOpen(): boolean {
    return this.dialog.open;
  }

  open() {
    this.nameInput.value = this.actions.currentName();
    this.say("");
    this.render();
    this.dialog.showModal();
    this.nameInput.select();
  }

  close() {
    this.dialog.close();
  }

  private render() {
    const songs = this.actions.list();
    this.list.replaceChildren(
      ...songs.map((song) => this.row(song)),
    );
    if (!songs.length) {
      const empty = document.createElement("li");
      empty.className = "song-empty";
      empty.textContent = "No songs yet. Make some music: it's kept as a draft until you name it.";
      this.list.append(empty);
    }
  }

  private row(saved: StoredSong): HTMLElement {
    const li = document.createElement("li");
    li.className = "song-row";

    const info = document.createElement("div");
    const name = document.createElement("div");
    name.className = "song-name";
    name.textContent = saved.name;
    const meta = document.createElement("div");
    meta.className = "song-meta";
    meta.textContent = describeSaved(saved);
    info.append(name, meta);

    if (saved.draft) name.append(tag("Draft"));
    if (saved.id === this.actions.openId()) {
      li.classList.add("open");
      li.append(info, tag("Open"));
      return li;
    }

    const load = button("Open", () => {
      const result = this.actions.open(saved.id);
      if (result.ok) this.close();
      else {
        this.say(result.error);
        this.render();
      }
    });
    const remove = button("Delete", () => {
      if (!window.confirm(`Delete “${saved.name}”? This can't be undone.`)) return;
      const result = this.actions.remove(saved.id);
      this.say(result.ok ? `Deleted “${saved.name}”` : result.error);
      this.render();
    });
    remove.classList.add("danger");

    li.append(info, load, remove);
    return li;
  }

  private say(text: string) {
    this.note.textContent = text;
  }
}

/** "D minor · 122 BPM · 5 tracks · saved 3 min ago" */
export function describeSaved(saved: StoredSong, now = Date.now()): string {
  const { song } = saved;
  const tracks = `${song.tracks.length} ${song.tracks.length === 1 ? "track" : "tracks"}`;
  return [song.key, `${song.bpm} BPM`, tracks, `saved ${ago(now - saved.savedAt)}`].join(" · ");
}

function ago(ms: number): string {
  const minutes = Math.round(ms / 60_000);
  if (minutes < 1) return "just now";
  if (minutes < 60) return `${minutes} min ago`;
  const hours = Math.round(minutes / 60);
  if (hours < 24) return `${hours} h ago`;
  const days = Math.round(hours / 24);
  return days === 1 ? "yesterday" : `${days} days ago`;
}

function tag(text: string): HTMLElement {
  const span = document.createElement("span");
  span.className = "song-tag";
  span.textContent = text;
  return span;
}

function button(label: string, onClick: () => void): HTMLButtonElement {
  const b = document.createElement("button");
  b.type = "button";
  b.textContent = label;
  b.addEventListener("click", onClick);
  return b;
}
