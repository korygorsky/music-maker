// A small live waveform of what the mic hears, so you can see at a glance whether it's picking you up:
// flat means silence (or the wrong input), a moving green line means it hears a voice, NO MIC means the
// browser wouldn't open it. Its menu picks which input to use.
import { MIN_VOICE_LEVEL, rms } from "../input/pitch";

export interface MicInput {
  id: string;
  label: string;
}

export class MicMeter {
  private readonly canvas: HTMLCanvasElement;
  private readonly label: HTMLElement;
  private readonly select: HTMLSelectElement;
  private analyser: AnalyserNode | null = null;
  private buf = new Float32Array(0);
  private muted = false;

  constructor(
    private readonly el: HTMLElement,
    onPick: (deviceId: string) => void,
  ) {
    this.canvas = el.querySelector("canvas")!;
    this.label = el.querySelector(".mic-label")!;
    this.select = el.querySelector(".mic-select")!;
    this.select.addEventListener("change", () => onPick(this.select.value));
    // Keys typed while the menu has focus are for the menu, not the app's shortcuts.
    this.select.addEventListener("keydown", (e) => e.stopPropagation());
  }

  /** Starts drawing what this analyser hears. */
  attach(analyser: AnalyserNode) {
    const first = !this.analyser;
    this.analyser = analyser;
    this.buf = new Float32Array(analyser.fftSize);
    this.el.dataset.state = "quiet";
    this.label.textContent = "MIC";
    if (first) requestAnimationFrame(() => this.draw());
  }

  /** The inputs to choose from, and the one in use. */
  showInputs(inputs: readonly MicInput[], current: string | null) {
    this.select.replaceChildren(
      ...inputs.map((input) => {
        const option = document.createElement("option");
        option.value = input.id;
        option.textContent = input.label;
        option.selected = input.id === current;
        return option;
      }),
    );
    const using = inputs.find((i) => i.id === current);
    this.el.title = using ? `Microphone: ${using.label}. Pick another from the menu.` : "What the microphone hears";
    this.select.hidden = inputs.length === 0;
    this.label.hidden = inputs.length > 0;
  }

  /** Muted: the trace goes flat and the label says so. */
  setMuted(muted: boolean) {
    this.muted = muted;
  }

  /** The browser wouldn't open the mic. */
  blocked(reason: string) {
    this.el.dataset.state = "blocked";
    this.label.hidden = false;
    this.label.textContent = "NO MIC";
    this.select.hidden = true;
    this.el.title = `The microphone isn't available: ${reason}`;
  }

  private draw() {
    requestAnimationFrame(() => this.draw());
    const analyser = this.analyser;
    if (!analyser || this.el.dataset.state === "blocked") return;
    analyser.getFloatTimeDomainData(this.buf);
    const hearing = rms(this.buf) >= MIN_VOICE_LEVEL;
    this.el.dataset.state = this.muted ? "muted" : hearing ? "hearing" : "quiet";

    const { canvas } = this;
    const ctx = canvas.getContext("2d")!;
    const w = canvas.width;
    const h = canvas.height;
    ctx.clearRect(0, 0, w, h);
    ctx.strokeStyle = getComputedStyle(this.el).color;
    ctx.lineWidth = 1.5 * devicePixelRatio;
    ctx.beginPath();
    // A voice at a normal level is quiet in full-scale terms, so the trace is magnified to be visible.
    const gain = 6;
    for (let x = 0; x < w; x++) {
      const v = this.buf[Math.floor((x / w) * this.buf.length)] * gain;
      const y = h / 2 - Math.max(-1, Math.min(1, v)) * (h / 2 - 1);
      if (x === 0) ctx.moveTo(x, y);
      else ctx.lineTo(x, y);
    }
    ctx.stroke();
  }
}

/** The browser's audio inputs, with readable names ("MacBook Pro Microphone", not "... (05ac:8103)"). */
export async function listMicInputs(): Promise<MicInput[]> {
  const devices = await navigator.mediaDevices.enumerateDevices();
  return devices
    .filter((d) => d.kind === "audioinput" && d.deviceId !== "default" && d.deviceId !== "communications")
    .map((d, i) => ({ id: d.deviceId, label: d.label.replace(/\s*\([0-9a-f]{4}:[0-9a-f]{4}\)$/i, "") || `Microphone ${i + 1}` }));
}
