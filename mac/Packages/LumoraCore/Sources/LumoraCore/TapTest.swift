// Finding how late the sound really is, by tapping along to the beat.

/// Some outputs, wireless ones above all, are heard later than they say, so the picture runs ahead of the ear.
/// Tap on every beat as you hear it: each tap is taken at the place the picture believes the song has reached,
/// and how far past the beat those places sit is how much later the sound is than the picture thought.
public struct TapTest: Equatable, Sendable {
    /// The taps a reading is made from: the latest this many.
    public static let tapsNeeded = 8
    /// How far the middle half of those taps may spread, in seconds, for the reading to be trusted. Steady
    /// tapping holds well inside this; taps on the wrong beat or a dropped one don't.
    public static let steadiness = 0.06
    /// The corrections it will make, in seconds. Nothing reports itself this far wrong.
    public static let range = -0.1...0.5

    /// How far past its beat each tap was, in seconds; before it is negative.
    public private(set) var offsets: [Double] = []

    public init() {}

    /// A tap, at the place the picture believes is being heard, in steps, at the song's tempo.
    public mutating func tap(position: Double, bpm: Double) {
        guard bpm > 0 else { return }
        let beat = Double(stepsPerBar / 4)
        // Sound that's late puts a tap after its beat; a tap a little before is an eager hand. So a tap belongs
        // to the beat it follows, unless it's in the last quarter before the next.
        var past = position - (position / beat).rounded(.down) * beat
        if past > beat * 0.75 { past -= beat }
        offsets.append(past * 60 / bpm / beat)
    }

    /// How much later the sound is than the picture thought, in seconds, once there are enough steady taps.
    public var lateness: Double? {
        guard offsets.count >= Self.tapsNeeded else { return nil }
        let latest = offsets.suffix(Self.tapsNeeded).sorted()
        let quarter = Self.tapsNeeded / 4
        guard latest[latest.count - 1 - quarter] - latest[quarter] <= Self.steadiness else { return nil }
        return (latest[latest.count / 2 - 1] + latest[latest.count / 2]) / 2
    }

    /// The correction to use after this reading, given the one in use while tapping.
    public static func corrected(_ trim: Double, by lateness: Double) -> Double {
        min(max(trim + lateness, range.lowerBound), range.upperBound)
    }
}
