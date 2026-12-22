// The TAP button: tap on the beat, and the tempo follows the average of the last 10 taps (tapTempo.ts).
// While a run of taps is going it shows the estimate settling; afterwards, the song's tempo.
import { TAP_RESET_MS, TAP_WINDOW, TapTempo, type TapReading } from "../input/tapTempo";

export interface TapButtonEvents {
  /** May the button take taps right now (the session has started)? */
  enabled(): boolean;
  /** A new estimate, from the second tap of a run on. */
  onTempo(bpm: number): void;
  /** The run ended (a pause): the last estimate. */
  onRunEnd(reading: TapReading): void;
}

export class TapButton {
  private readonly tapper = new TapTempo();
  private readonly bpm: HTMLElement;
  private readonly count: HTMLElement;
  private run: TapReading | null = null;
  private songBpm: number | null = null;
  private idle: number | undefined;

  constructor(
    private readonly el: HTMLElement,
    private readonly events: TapButtonEvents,
  ) {
    this.bpm = el.querySelector<HTMLElement>("#tap-bpm")!;
    this.count = el.querySelector<HTMLElement>("#tap-count")!;
    // pointerdown, not click: it fires on the press, which is when the beat is, and keeps focus off the button.
    el.addEventListener("pointerdown", (e) => {
      e.preventDefault();
      this.tap(e.timeStamp);
    });
  }

  /** One tap, at a page timestamp (ms). */
  tap(time: number) {
    if (!this.events.enabled()) return;
    this.el.classList.remove("beat");
    void this.el.offsetWidth; // restart the flash
    this.el.classList.add("beat");

    const reading = this.tapper.tap(time);
    if (reading) {
      this.run = reading;
      this.bpm.textContent = reading.bpm.toFixed(1);
      this.count.textContent = `· ${reading.taps}/${TAP_WINDOW}`;
      this.events.onTempo(reading.bpm);
    } else {
      this.count.textContent = "· 1";
    }
    window.clearTimeout(this.idle);
    // The same pause that makes TapTempo start a new run ends this one.
    this.idle = window.setTimeout(() => this.endRun(), TAP_RESET_MS);
  }

  /** The song's tempo, shown whenever a run of taps isn't showing its own estimate. */
  showTempo(bpm: number) {
    this.songBpm = bpm;
    if (!this.run) this.render();
  }

  /** Drops a run in progress without reporting it (another song was opened). */
  reset() {
    window.clearTimeout(this.idle);
    this.tapper.reset();
    this.run = null;
    this.render();
  }

  private render() {
    this.bpm.textContent = this.songBpm === null ? "" : String(this.songBpm);
    this.count.textContent = "";
  }

  private endRun() {
    const run = this.run;
    this.reset();
    if (run) this.events.onRunEnd(run);
  }
}
