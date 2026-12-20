import { describe, expect, it } from "vitest";
import { TAP_RESET_MS, TAP_WINDOW, TapTempo } from "./tapTempo";

/** Taps `count` times, `gap` ms apart, starting at `from`; returns the last reading and the last tap's time. */
function tapRun(tapper: TapTempo, count: number, gap: number, from = 0) {
  let reading = null;
  for (let i = 0; i < count; i++) reading = tapper.tap(from + i * gap);
  return { reading, last: from + (count - 1) * gap };
}

describe("tap tempo", () => {
  it("needs two taps for a tempo", () => {
    const tapper = new TapTempo();
    expect(tapper.tap(0)).toBeNull();
    expect(tapper.tap(500)).toEqual({ bpm: 120, taps: 2 });
  });

  it("averages uneven taps", () => {
    const tapper = new TapTempo();
    // Gaps of 480, 520, 500: average 500 ms, 120 BPM.
    for (const t of [0, 480, 1000]) tapper.tap(t);
    expect(tapper.tap(1500)?.bpm).toBeCloseTo(120);
  });

  it("keeps only the last 10 taps", () => {
    const tapper = new TapTempo();
    tapRun(tapper, 6, 600); // 100 BPM: taps at 0 ... 3000
    const { reading } = tapRun(tapper, TAP_WINDOW, 500, 3500); // then 120 BPM: the slow taps drop out
    expect(reading).toEqual({ bpm: 120, taps: TAP_WINDOW });
  });

  it("starts over after a pause", () => {
    const tapper = new TapTempo();
    const first = tapRun(tapper, 5, 400); // 150 BPM
    const after = first.last + TAP_RESET_MS + 1;
    expect(tapper.tap(after)).toBeNull();
    expect(tapper.tap(after + 1000)).toEqual({ bpm: 60, taps: 2 });
  });

  it("ignores a double press", () => {
    const tapper = new TapTempo();
    tapper.tap(0);
    tapper.tap(500);
    expect(tapper.tap(520)).toEqual({ bpm: 120, taps: 2 });
    expect(tapper.tap(1000)).toEqual({ bpm: 120, taps: 3 });
  });
});
