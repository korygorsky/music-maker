// How loud each instrument comes, so the engine can bring them all to one loudness before the mix places them.
import LumoraCore

/// Each instrument's loudness alone, measured: one part playing its role's usual pattern at the default volume
/// through the master, as its synth patch and as its recordings. `lumora-measure --calibrate` prints this
/// table; run it again after changing a patch, a sample set or the master.
public enum InstrumentLevel {
    /// Where every instrument is brought to, in LUFS.
    static let reference = -20.0
    /// As far as a level is moved: past this the measurement is more likely wrong than the instrument.
    static let most = 18.0
    /// Drums and percussion are measured by their peak, less this: how far a full kit's peak sits over its
    /// loudness.
    public static let peakToLoudness = 16.0

    static let measured: [Instrument: (synth: Double, sampled: Double?)] = [
        .synth: (-29.4, nil),
        .organ: (-21.4, -17.8),
        .housePiano: (-31.8, -28.8),
        .electricPiano: (-26.2, -31.6),
        .strings: (-28.7, -27.9),
        .pad: (-23.0, nil),
        .pluck: (-31.3, nil),
        .brass: (-23.8, -20.8),
        .synthBass: (-19.9, nil),
        .liveBass: (-17.2, -15.5),
        .subBass: (-14.4, nil),
        .acidBass: (-15.9, nil),
        .slapBass: (-21.0, -26.0),
        .sparkle: (-35.4, nil),
        .bell: (-33.0, -38.1),
        .sawLead: (-33.7, nil),
        .squareLead: (-26.7, nil),
        .flute: (-21.6, -24.9),
        .whistle: (-21.6, -22.0),
        .femaleVocal: (-29.3, nil),
        .maleVocal: (-27.2, nil),
        .choir: (-24.9, nil),
        .kit909: (-22.9, -22.7),
        .kit808: (-22.8, -21.7),
        .kitLive: (-22.9, -23.8),
        .kitDisco: (-22.9, -22.4),
        .tambourine: (-33.1, -36.8),
        .shaker: (-38.6, -40.1),
        .clap: (-44.6, -45.1),
        .cowbell: (-40.3, -46.2),
        .conga: (-33.1, -32.3),
        .rimshot: (-30.5, -40.1),
        .openHat: (-36.6, -37.8),
    ]

    /// What to add to an instrument, in dB, to bring it to the reference.
    static func trim(_ instrument: Instrument, sampled: Bool) -> Double {
        guard let levels = measured[instrument] else { return 0 }
        let level = sampled ? levels.sampled ?? levels.synth : levels.synth
        return min(most, max(-most, reference - level))
    }
}
