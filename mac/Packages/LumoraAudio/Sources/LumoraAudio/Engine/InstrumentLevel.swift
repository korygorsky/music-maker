// How loud each instrument comes, so the engine can bring them all to one loudness before the mix places them.
import Foundation
import LumoraCore

/// How loud every instrument is alone in every role that offers it, measured: one part at `volume` with no
/// effects, through the master, playing each of the role's patterns, as its synth patch and as its recordings.
/// LumoraStudio's `Calibration` measures it and `lumora-measure --calibrate` prints the table (in
/// `InstrumentLevel+Measured.swift`); run it again after changing a patch, a sample set, a pattern or the master.
public enum InstrumentLevel {
    /// One sound of an instrument in a role.
    public struct Sound: Sendable {
        /// How loud it is, in LUFS: playing the pattern it is loudest in (a piano held for a bar dies away, a
        /// pad struck every eighth never opens up), or for drums and percussion by how hard it hits.
        public var level: Double
        /// How far each pattern sits from that, in dB.
        public var patterns: [Pattern: Double]

        public init(_ level: Double, _ patterns: [Pattern: Double]) {
            self.level = level
            self.patterns = patterns
        }
    }

    /// Where every instrument is brought to, in LUFS, for a part at `volume`.
    public static let reference = -20.0
    /// The volume the levels were measured at.
    public static let volume = 0.8
    /// As far as a level is moved: past this the measurement is more likely wrong than the instrument.
    static let most = 18.0

    /// What a part's volume (0-1) does to its level: a curve that gives the lower half of the range more room
    /// than a straight line would.
    static func gain(ofVolume volume: Double) -> Double { pow(max(0, volume), 1.6) }

    /// How far a part at this volume sits from one at the measured volume, in dB.
    public static func turned(_ volume: Double) -> Double {
        20 * log10(max(gain(ofVolume: volume), 1e-6) / gain(ofVolume: Self.volume))
    }

    /// What to add to an instrument in this role, in dB, to bring its synth patch to the reference.
    static func trim(_ instrument: Instrument, as role: Role) -> Double {
        guard let sounds = measured[role]?[instrument] else { return 0 }
        return min(most, max(-most, reference - sounds.synth.level))
    }

    /// What to add to an instrument's recordings, in dB, so they are as loud as its synth patch: the two then
    /// share one trim, and the change from one to the other is a change of sound alone.
    static func recordingsToSynth(_ instrument: Instrument, as role: Role) -> Double {
        guard let sounds = measured[role]?[instrument], let sampled = sounds.sampled else { return 0 }
        return min(most, max(-most, sounds.synth.level - sampled.level))
    }

    /// How far a part playing this pattern sits from the reference once it is levelled, in dB: a busy beat is
    /// louder than a sparse one that hits as hard. Zero for anything not measured.
    /// - Parameter recorded: whether its recordings play, if it has any.
    public static func fill(_ pattern: Pattern, on instrument: Instrument, as role: Role, recorded: Bool) -> Double {
        guard let sounds = measured[role]?[instrument] else { return 0 }
        return ((recorded ? sounds.sampled : nil) ?? sounds.synth).patterns[pattern] ?? 0
    }
}
