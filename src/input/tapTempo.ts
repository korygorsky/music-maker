// Tap tempo: tap a button on the beat and the tempo is the average gap between the last taps.

/** Taps averaged: the gaps between the last 10 taps. */
export const TAP_WINDOW = 10;
/** A pause this long (slower than 30 BPM) starts a new tempo instead of averaging with the old one. */
export const TAP_RESET_MS = 2000;
/** Taps closer than this (faster than 400 BPM) are a double press or key bounce, not a beat. */
export const TAP_MIN_GAP_MS = 150;

export interface TapReading {
  bpm: number; // unrounded, so the display can show it settling
  taps: number; // taps in the average, up to TAP_WINDOW
}

export class TapTempo {
  private times: number[] = [];

  /** Records a tap at `now` (milliseconds). Returns the tempo from the second tap on, else null. */
  tap(now: number): TapReading | null {
    const last = this.times.at(-1);
    if (last !== undefined && now - last < TAP_MIN_GAP_MS) return this.reading();
    if (last !== undefined && now - last > TAP_RESET_MS) this.times = [];
    this.times.push(now);
    if (this.times.length > TAP_WINDOW) this.times.shift();
    return this.reading();
  }

  /** Forgets the taps so far: the next tap starts a new run. */
  reset() {
    this.times = [];
  }

  /** The average gap between the kept taps, as beats per minute. */
  private reading(): TapReading | null {
    const n = this.times.length;
    if (n < 2) return null;
    const averageGap = (this.times[n - 1] - this.times[0]) / (n - 1);
    return { bpm: 60_000 / averageGap, taps: n };
  }
}
