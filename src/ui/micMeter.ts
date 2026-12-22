// A small live waveform of what the mic hears, so you can see at a glance whether it's picking you up:
// flat means silence (or the wrong input), a moving green line means it hears a voice, NO MIC means the
// browser wouldn't open it. Its menu picks which input to use. It follows the Microphone, so it's right
// however the mic was opened, switched or muted.
import { DEFAULT_INPUT, type MicInput, type MicStatus, type Microphone } from "../input/microphone";
import { MIN_VOICE_LEVEL, rms } from "../input/pitch";

type MeterState = "off" | "quiet" | "hearing" | "muted" | "blocked";

/** A voice at a normal level is quiet in full-scale terms, so the trace is magnified to be visible. */
const TRACE_GAIN = 6;

export class MicMeter {
  private readonly canvas: HTMLCanvasElement;
  private readonly draw2d: CanvasRenderingContext2D;
  private readonly label: HTMLElement;
  private readonly select: HTMLSelectElement;
  private analyser: AnalyserNode | null = null;
  private buf = new Float32Array(0);
  private muted = false;
  private state: MeterState = "off";
  private frame = 0; // the pending animation frame, 0 when not drawing

  constructor(
    private readonly el: HTMLElement,
    mic: Microphone,
    onError: (message: string) => void,
  ) {
    this.canvas = el.querySelector("canvas")!;
    this.draw2d = this.canvas.getContext("2d")!;
    this.label = el.querySelector(".mic-label")!;
    this.select = el.querySelector(".mic-select")!;
    // Sharp on high-density screens: the canvas gets as many pixels as it shows.
    const box = this.canvas.getBoundingClientRect();
    this.canvas.width = Math.round((box.width || 64) * devicePixelRatio);
    this.canvas.height = Math.round((box.height || 20) * devicePixelRatio);

    this.select.addEventListener("change", () => {
      // On failure the mic keeps the input it had, and the menu shows that one again.
      mic.use(this.select.value).catch((err) => onError(`Couldn't open that microphone: ${err instanceof Error ? err.message : err}`));
    });
    // Keys typed while the menu has focus are for the menu, not the app's shortcuts.
    this.select.addEventListener("keydown", (e) => e.stopPropagation());
    mic.subscribe((status) => this.show(status));
  }

  private show(status: MicStatus) {
    this.muted = status.muted;
    if (status.state === "open") {
      this.analyser = status.analyser;
      if (this.buf.length !== status.analyser.fftSize) this.buf = new Float32Array(status.analyser.fftSize);
      this.showInputs(status.inputs, status.deviceId);
      this.label.hidden = true;
      this.select.hidden = false;
      if (!this.frame) this.frame = requestAnimationFrame(() => this.draw());
      if (this.muted) this.setState("muted");
      return;
    }
    // Nothing to draw: closed (before Start) or blocked.
    cancelAnimationFrame(this.frame);
    this.frame = 0;
    this.analyser = null;
    this.select.hidden = true;
    this.label.hidden = false;
    if (status.state === "blocked") {
      this.label.textContent = "NO MIC";
      this.el.title = `The microphone isn't available: ${status.reason}`;
      this.setState("blocked");
    } else {
      this.label.textContent = "MIC";
      this.setState("off");
    }
  }

  private showInputs(inputs: readonly MicInput[], current: string) {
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
    this.el.title =
      `Microphone for singing: ${using?.label ?? "system default"}. Pick another from the menu.` +
      (current === DEFAULT_INPUT ? "" : " Voice commands always use the system's default input.");
  }

  /** Writes the state to the page (CSS colours the pill by it) only when it changes. */
  private setState(state: MeterState) {
    if (state === this.state) return;
    this.state = state;
    this.el.dataset.state = state;
    this.draw2d.strokeStyle = getComputedStyle(this.el).color;
  }

  private draw() {
    const analyser = this.analyser;
    if (!analyser) {
      this.frame = 0;
      return;
    }
    this.frame = requestAnimationFrame(() => this.draw());
    analyser.getFloatTimeDomainData(this.buf);
    this.setState(this.muted ? "muted" : rms(this.buf) >= MIN_VOICE_LEVEL ? "hearing" : "quiet");

    const { width: w, height: h } = this.canvas;
    const ctx = this.draw2d;
    ctx.clearRect(0, 0, w, h);
    ctx.lineWidth = 1.5 * devicePixelRatio;
    ctx.beginPath();
    for (let x = 0; x < w; x++) {
      const v = this.buf[Math.floor((x / w) * this.buf.length)] * TRACE_GAIN;
      const y = h / 2 - Math.max(-1, Math.min(1, v)) * (h / 2 - 1);
      if (x === 0) ctx.moveTo(x, y);
      else ctx.lineTo(x, y);
    }
    ctx.stroke();
  }
}
