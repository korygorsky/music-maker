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

enum Easing {
    /// The kick's glow dies away at e^-6 per second (tunnel.ts).
    static let kickDecayPerSecond: Double = 6
    /// tunnel.ts eased energy 15% of the way per 60 Hz frame; as a rate, -ln(0.85) × 60 per second.
    static let energyFollowPerSecond: Double = -log(0.85) * 60
    /// Blocks far down the lane shrank 3% per 60 Hz frame.
    static let farBlockShrinkPerFrame60: Double = 0.97

    static func decay(_ value: Float, dt: Double, ratePerSecond: Double) -> Float {
        value * Float(exp(-dt * ratePerSecond))
    }

    /// Move `value` toward `target`, covering the same share of the gap per second whatever the frame rate.
    static func follow(_ value: Float, toward target: Float, dt: Double, ratePerSecond: Double) -> Float {
        value + (target - value) * Float(1 - exp(-dt * ratePerSecond))
    }

    static func shrink(dt: Double) -> Float {
        Float(pow(farBlockShrinkPerFrame60, dt * 60))
    }
}

/// How the incoming notes are released to frames.
enum NoteRelease {
    /// A note this late is dropped instead of drawn: after a pause, a minute of queued notes would otherwise all
    /// launch at once.
    static let staleAfter: Double = 0.25
    /// The most notes held between frames (a few seconds of a busy song); the oldest go first.
    static let capacity = 1024

    /// Removes from `pending` every note due by `frameTime` and returns the ones still fresh, in time order.
    static func takeDue(from pending: inout [PlayedNote], by frameTime: Double) -> [PlayedNote] {
        var due: [PlayedNote] = []
        pending.removeAll { note in
            guard note.time <= frameTime else { return false }
            if note.time >= frameTime - staleAfter { due.append(note) }
            return true
        }
        due.sort { $0.time < $1.time }
        return due
    }
}

enum RenderScale {
    /// The scene is drawn at no more than this many pixels and scaled up; the tunnel is soft and bloomed, so a
    /// 6K window doesn't need 20 million shaded pixels a frame. (A 4K frame's worth.)
    static let scenePixelBudget = 3840 * 2160

    /// The scene's size for a drawable of `width` × `height` pixels: the same aspect, within the budget.
    static func sceneSize(width: Int, height: Int, budget: Int = scenePixelBudget) -> (width: Int, height: Int) {
        let pixels = width * height
        guard pixels > budget, pixels > 0 else { return (max(width, 1), max(height, 1)) }
        let scale = (Double(budget) / Double(pixels)).squareRoot()
        return (max(1, Int((Double(width) * scale).rounded(.down))), max(1, Int((Double(height) * scale).rounded(.down))))
    }
}
