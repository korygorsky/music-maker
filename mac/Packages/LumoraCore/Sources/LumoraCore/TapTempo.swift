// Tap tempo (src/input/tapTempo.ts): tap a button on the beat and the tempo is the average gap between the
// last taps.

import Foundation

public struct TapTempo: Sendable {
    /// Taps averaged: the gaps between the last 10 taps.
    public static let window = 10
    /// A pause this long (slower than 30 BPM) starts a new tempo instead of averaging with the old one.
    public static let resetMilliseconds: Double = 2000
    /// Taps closer than this (faster than 400 BPM) are a double press or key bounce, not a beat.
    public static let minGapMilliseconds: Double = 150

    public struct Reading: Equatable, Sendable {
        public var bpm: Double // unrounded, so the display can show it settling
        public var taps: Int // taps in the average, up to the window
    }

    private var times: [Double] = []

    public init() {}

    /// Records a tap at `now` (milliseconds). Returns the tempo from the second tap on, else nil.
    public mutating func tap(at now: Double) -> Reading? {
        if let last = times.last, now - last < Self.minGapMilliseconds { return reading() }
        if let last = times.last, now - last > Self.resetMilliseconds { times = [] }
        times.append(now)
        if times.count > Self.window { times.removeFirst() }
        return reading()
    }

    /// Forgets the taps so far: the next tap starts a new run.
    public mutating func reset() { times = [] }

    /// The average gap between the kept taps, as beats per minute.
    private func reading() -> Reading? {
        let n = times.count
        guard n >= 2 else { return nil }
        let averageGap = (times[n - 1] - times[0]) / Double(n - 1)
        return Reading(bpm: 60_000 / averageGap, taps: n)
    }
}
