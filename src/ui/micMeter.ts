// A small live waveform of what the mic hears, so you can see at a glance whether it's picking you up:
// flat means silence (or a dead mic), a moving green line means it hears a voice, NO MIC means the
// browser wouldn't open it.
import { MIN_VOICE_LEVEL, rms } from "../input/pitch";

export class MicMeter {
  private readonly canvas: HTMLCanvasElement;
  private readonly label: HTMLElement;
  private analyser: AnalyserNode | null = null;
  private buf = new Float32Array(0);

  constructor(private readonly el: HTMLElement) {
    this.canvas = el.querySelector("canvas")!;
    this.label = el.querySelector(".mic-label")!;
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

  /** The browser wouldn't open the mic. */
  blocked(reason: string) {
    this.el.dataset.state = "blocked";
    this.label.textContent = "NO MIC";
    this.el.title = `The microphone isn't available: ${reason}`;
  }

  private draw() {
    requestAnimationFrame(() => this.draw());
    const analyser = this.analyser;
    if (!analyser) return;
    analyser.getFloatTimeDomainData(this.buf);
    const hearing = rms(this.buf) >= MIN_VOICE_LEVEL;
    this.el.dataset.state = hearing ? "hearing" : "quiet";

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
