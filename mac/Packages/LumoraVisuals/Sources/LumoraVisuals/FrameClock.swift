import Foundation

/// Turns display-link timestamps into simulation steps.
///
/// The web version leaned on `requestAnimationFrame` running at 60 Hz: a few of its effects shrank or eased by a
/// fixed fraction per frame. Here every step is scaled by real elapsed time, so 60 Hz, 120 Hz and a dropped frame
/// all look the same.
struct FrameClock {
    /// A step never covers more than this, so a hitch doesn't throw everything across the screen (tunnel.ts: 0.05).
    static let maxStep: Double = 0.05

    private var last: Double?
    /// Seconds of animation so far (the sum of the steps, so a pause doesn't jump it).
    private(set) var elapsed: Double = 0

    /// The step from the previous tick to `now`. The first tick after creation or `restart()` is 0.
    mutating func advance(to now: Double) -> Double {
        defer { last = now }
        guard let last else { return 0 }
        let dt = min(max(now - last, 0), Self.maxStep)
        elapsed += dt
        return dt
    }

    /// After a pause: the next tick starts fresh instead of covering the time away.
    mutating func restart() {
        last = nil
    }
}
