// The on-screen overlays from the video: the JSON_STREAM log, the LIVE_NOTE_TRANSCRIPTION HUD,
// plus track chips and a status line with the live caption.
import type { LiveReading } from "../input/recorder";
import type { Song, Track } from "../song/schema";
import { midiName } from "../song/theory";

export type Json = string | number | boolean | null | Json[] | { [k: string]: Json } | Raw;

/** A value printed as-is (e.g. `3.00s`), the way the video's stream prints times. */
export class Raw {
  constructor(readonly text: string) {}
}

const MAX_ENTRIES = 18;

export class StreamPanel {
  private readonly body: HTMLElement;
  private readonly header: HTMLElement;
  private entries: HTMLElement[] = [];

  constructor(root: HTMLElement) {
    root.innerHTML = `<div class="stream-title">JSON_STREAM</div><pre class="stream-header"></pre><div class="stream-body"></div>`;
    this.header = root.querySelector(".stream-header")!;
    this.body = root.querySelector(".stream-body")!;
  }

  session(song: Song, elapsed: number) {
    this.header.innerHTML = renderInline({
      session: song.key,
      bpm: song.bpm,
      style: song.style,
      window: `${clock(Math.max(0, elapsed - 8))}-${clock(elapsed)}`,
      stream: "live",
    });
  }

  /** Adds an entry and returns a handle to fill in once the intent arrives. */
  push(entry: Record<string, Json>): (more: Record<string, Json>) => void {
    const el = document.createElement("pre");
    el.className = "stream-entry fresh";
    let data = entry;
    el.innerHTML = renderBlock(data);
    this.body.appendChild(el);
    this.entries.push(el);
    while (this.entries.length > MAX_ENTRIES) this.entries.shift()?.remove();
    this.body.scrollTop = this.body.scrollHeight;
    window.setTimeout(() => el.classList.remove("fresh"), 1200);
    return (more) => {
      data = { ...data, ...more };
      el.innerHTML = renderBlock(data);
      el.classList.add("fresh");
      window.setTimeout(() => el.classList.remove("fresh"), 1200);
      this.body.scrollTop = this.body.scrollHeight;
    };
  }
}

function renderBlock(obj: Record<string, Json>): string {
  const keys = Object.keys(obj);
  const lines = keys.map((k, i) => {
    const v = obj[k];
    const sep = i < keys.length - 1 ? "," : "";
    if (Array.isArray(v) && v.length && typeof v[0] === "object" && !(v[0] instanceof Raw)) {
      const items = v.map((item, j) => `    ${renderInline(item)}${j < v.length - 1 ? "," : ""}`).join("\n");
      return `  ${key(k)}: [\n${items}\n  ]${sep}`;
    }
    return `  ${key(k)}: ${renderInline(v)}${sep}`;
  });
  return `{\n${lines.join("\n")}\n}`;
}

function renderInline(v: Json): string {
  if (v instanceof Raw) return `<span class="j-num">${esc(v.text)}</span>`;
  if (v === null) return `<span class="j-num">null</span>`;
  if (typeof v === "string") return `<span class="j-str">"${esc(v)}"</span>`;
  if (typeof v === "number" || typeof v === "boolean") return `<span class="j-num">${v}</span>`;
  if (Array.isArray(v)) return `[${v.map(renderInline).join(", ")}]`;
  const parts = Object.entries(v).map(([k, val]) => `${key(k)}: ${renderInline(val)}`);
  return `{ ${parts.join(", ")} }`;
}

function key(k: string): string {
  return `<span class="j-key">"${esc(k)}"</span>`;
}

function esc(s: string): string {
  return s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
}

function clock(seconds: number): string {
  const m = Math.floor(seconds / 60);
  const s = Math.floor(seconds % 60);
  return `00:${String(m).padStart(2, "0")}:${String(s).padStart(2, "0")}`;
}

export class NoteHud {
  private readonly root: HTMLElement;
  private readonly el: Record<string, HTMLElement> = {};

  constructor(root: HTMLElement) {
    this.root = root;
    root.innerHTML = `
      <div class="hud-top"><span><b class="hud-num">03</b> / LIVE_NOTE_TRANSCRIPTION</span><span class="hud-live">● SUNG_VOCAL // <i data-el="phase">LIVE</i></span></div>
      <div class="hud-frame">
        <div class="hud-note"><span data-el="letter">–</span><sub data-el="octave"></sub></div>
        <div class="hud-dur">
          <div class="hud-label">DURATION</div>
          <div class="hud-big" data-el="dur">0.00s</div>
          <div class="hud-sub" data-el="durSub">0 ms · – BEAT</div>
          <div class="hud-bar"><div data-el="bar"></div></div>
        </div>
      </div>
      <div class="hud-foot">
        <span>FREQ <b data-el="freq">–</b></span><span>MIDI <b data-el="midi">–</b></span><span>LEVEL <b data-el="vel">–</b></span>
        <span class="hud-cents"><span class="hud-meter"><i data-el="needle"></i></span><b data-el="cents">0¢</b></span>
      </div>`;
    root.querySelectorAll<HTMLElement>("[data-el]").forEach((n) => (this.el[n.dataset.el!] = n));
  }

  show(visible: boolean) {
    this.root.classList.toggle("visible", visible);
  }

  phase(text: string) {
    this.el.phase.textContent = text;
  }

  update(r: LiveReading | null) {
    this.root.classList.toggle("silent", !r);
    if (!r) return;
    const name = midiName(r.midi);
    this.el.letter.textContent = name.replace(/-?\d+$/, "");
    this.el.octave.textContent = name.match(/-?\d+$/)?.[0] ?? "";
    this.el.dur.textContent = `${r.noteSeconds.toFixed(2)}s`;
    this.el.durSub.textContent = `${Math.round(r.noteSeconds * 1000)} ms · ${r.beat} BEAT`;
    this.el.bar.style.width = `${Math.min(100, r.noteSeconds * 100)}%`;
    this.el.freq.textContent = `${r.hz.toFixed(1)} Hz`;
    this.el.midi.textContent = `#${r.midi}`;
    this.el.vel.textContent = `${Math.round(r.level * 100)}%`;
    this.el.cents.textContent = `${r.cents > 0 ? "+" : ""}${r.cents}¢`;
    this.el.needle.style.left = `${50 + r.cents}%`;
  }
}

/** The tracks, bottom right. Clicking one mutes it or brings it back. */
export class TrackChips {
  private readonly chips = new Map<string, HTMLElement>();

  constructor(
    private readonly root: HTMLElement,
    onToggle: (trackId: string) => void,
  ) {
    root.addEventListener("click", (e) => {
      const chip = (e.target as HTMLElement).closest<HTMLElement>(".chip");
      if (!chip?.dataset.track) return;
      // A mouse click leaves no focus behind, so Space stays push-to-talk instead of clicking it again.
      if (e.detail > 0) chip.blur();
      onToggle(chip.dataset.track);
    });
  }

  render(song: Song) {
    const ids = new Set(song.tracks.map((t) => t.id));
    for (const [id, chip] of this.chips) {
      if (!ids.has(id)) {
        chip.remove();
        this.chips.delete(id);
      }
    }
    for (const track of song.tracks) {
      let chip = this.chips.get(track.id);
      if (!chip) {
        const button = document.createElement("button");
        button.type = "button";
        chip = button;
        chip.className = "chip enter";
        chip.dataset.track = track.id;
        this.root.appendChild(chip);
        this.chips.set(track.id, chip);
        const c = chip;
        window.setTimeout(() => c.classList.remove("enter"), 400);
      }
      chip.dataset.role = track.role;
      chip.classList.toggle("muted", track.muted);
      chip.setAttribute("aria-pressed", String(!track.muted));
      chip.title = track.muted ? `Bring back the ${track.id}` : `Mute the ${track.id}`;
      chip.innerHTML = `<span class="chip-role">${track.id}</span><span class="chip-inst">${track.instrument.replace(/_/g, " ")}</span>${fxBadges(track)}`;
    }
  }

  flash(trackId: string) {
    const chip = this.chips.get(trackId);
    if (!chip) return;
    chip.classList.remove("hit");
    void chip.offsetWidth;
    chip.classList.add("hit");
  }
}

function fxBadges(track: Track): string {
  const fx = Object.entries(track.fx)
    .filter(([k, v]) => (k === "filter" ? v < 0.95 : v > 0.05) && k !== "reverb" && k !== "delay")
    .map(([k]) => `<i>${k}</i>`);
  if (track.humanize >= 0.35) fx.push("<i>live</i>");
  return fx.join("");
}

export type StatusKind = "idle" | "listening" | "thinking" | "recording" | "warn";

export class StatusLine {
  constructor(
    private readonly pill: HTMLElement,
    private readonly caption: HTMLElement,
    private readonly reply: HTMLElement,
  ) {}

  set(text: string, kind: StatusKind) {
    this.pill.textContent = text;
    this.pill.dataset.kind = kind;
  }

  live(text: string) {
    this.caption.textContent = text;
    this.caption.classList.toggle("visible", text.length > 0);
  }

  answer(text: string) {
    if (!text) return;
    this.reply.textContent = text;
    this.reply.classList.remove("visible");
    void this.reply.offsetWidth;
    this.reply.classList.add("visible");
  }
}
