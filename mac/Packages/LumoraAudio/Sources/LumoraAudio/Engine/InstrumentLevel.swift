// How loud each instrument comes, so the engine can bring them all to one loudness before the mix places them.
import Foundation
import LumoraCore

/// Each instrument's loudness alone, measured: one part at volume 0.8 with no effects, playing its role's usual
/// pattern through the master, as its synth patch and as its recordings. LumoraStudio's `Calibration` measures
/// it and `lumora-measure --calibrate` prints this table; run it again after changing a patch, a sample set or
/// the master.
public enum InstrumentLevel {
    /// Where every instrument is brought to, in LUFS, for a part at volume 0.8.
    public static let reference = -20.0
    /// The volume the levels were measured at.
    public static let volume = 0.8

    /// What a part's volume (0-1) does to its level: a curve that gives the lower half of the range more room
    /// than a straight line would.
    static func gain(ofVolume volume: Double) -> Double { pow(max(0, volume), 1.6) }

    /// How far a part at this volume sits from one at the measured volume, in dB.
    public static func turned(_ volume: Double) -> Double {
        20 * log10(max(gain(ofVolume: volume), 1e-6) / gain(ofVolume: Self.volume))
    }
    /// As far as a level is moved: past this the measurement is more likely wrong than the instrument.
    static let most = 18.0
    /// Drums and percussion are measured by their peak, less this: how far a full kit's peak sits over its
    /// loudness. A clap on two and four is then as loud as a clap on every beat.
    public static let peakToLoudness = 16.0

    public static let measured: [Instrument: (synth: Double, sampled: Double?)] = [
        .synth: (-25.5, nil),
        .organ: (-17.5, -14.6),
        .housePiano: (-19.9, -21.3),
        .electricPiano: (-18.7, -23.0),
        .strings: (-24.6, -23.8),
        .pad: (-19.0, nil),
        .pluck: (-25.5, nil),
        .brass: (-19.8, -16.8),
        .synthBass: (-20.9, nil),
        .liveBass: (-18.2, -16.5),
        .subBass: (-15.4, nil),
        .acidBass: (-16.9, nil),
        .slapBass: (-22.0, -27.0),
        .sparkle: (-25.3, nil),
        .bell: (-23.0, -28.1),
        .sawLead: (-29.9, nil),
        .squareLead: (-22.9, nil),
        .flute: (-18.0, -20.9),
        .whistle: (-17.8, -18.2),
        .femaleVocal: (-29.7, nil),
        .maleVocal: (-27.7, nil),
        .choir: (-25.3, nil),
        .kit909: (-24.4, -24.2),
        .kit808: (-24.3, -23.2),
        .kitLive: (-24.5, -25.6),
        .kitDisco: (-24.4, -24.1),
        .tambourine: (-24.5, -28.2),
        .shaker: (-30.0, -31.6),
        .clap: (-36.0, -36.6),
        .cowbell: (-31.8, -37.7),
        .conga: (-25.4, -25.0),
        .rimshot: (-21.9, -31.6),
        .openHat: (-28.0, -29.1),
    ]

    /// What to add to an instrument, in dB, to bring its synth patch to the reference.
    static func trim(_ instrument: Instrument) -> Double {
        guard let levels = measured[instrument] else { return 0 }
        return min(most, max(-most, reference - levels.synth))
    }

    /// What to add to an instrument's recordings, in dB, so they are as loud as its synth patch: the two then
    /// share one trim, and the change from one to the other is a change of sound alone.
    static func recordingsToSynth(_ instrument: Instrument) -> Double {
        guard let levels = measured[instrument], let sampled = levels.sampled else { return 0 }
        return min(most, max(-most, levels.synth - sampled))
    }
}
