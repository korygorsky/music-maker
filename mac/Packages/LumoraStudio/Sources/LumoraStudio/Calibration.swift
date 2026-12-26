// Measuring how loud each instrument comes, for the engine's level table.
import AVFoundation
import LumoraAudio
import LumoraCore

/// Each instrument alone, as it comes: one part at the measured volume with no effects, playing each of its
/// role's patterns over three chords, unlevelled and unplaced. What it reads is `InstrumentLevel.measured`.
@MainActor
public enum Calibration {
    public enum Failure: Error, CustomStringConvertible {
        case noRecordings(Instrument)

        public var description: String {
            switch self {
            case .noRecordings(let instrument):
                "\(instrument) has recordings, but they aren't on this Mac: its level can't be measured. Play it once in the app, then run this again."
            }
        }
    }

    /// Drums and percussion are levelled by their peak, less this: how far a full kit's peak sits over its
    /// loudness. Hits are placed by how hard they hit, not by how much of the bar they fill: a clap on two and
    /// four is as loud as a clap on every beat.
    static let peakToLoudness = 16.0

    /// How loud the instrument is alone in this role, as `InstrumentLevel.measured` holds it; nil if it made
    /// no sound.
    /// - Parameter library: nil measures the synth patch. With a library the recordings are measured, and it
    ///   is an error if they didn't play.
    public static func sound(of instrument: Instrument, as role: Role, library: SampleLibrary? = nil) async throws -> InstrumentLevel.Sound? {
        var heard: [(pattern: Pattern, measured: MixMeasurement)] = []
        // Only a tune plays a take; any other part asked to has nothing of its own to measure.
        for pattern in role.patterns where pattern != .melody || role.patterns == [.melody] {
            heard.append((pattern, try await measure(Track(role).with { $0.instrument = instrument; $0.pattern = pattern }, library: library)))
        }
        let level = role.isRhythmic
            ? heard[0].measured.truePeak.map { $0 - peakToLoudness }
            : heard.compactMap(\.measured.loudness).max()
        guard let level else { return nil }
        let patterns = heard.compactMap { part in part.measured.loudness.map { (part.pattern, $0 - level) } }
        return InstrumentLevel.Sound(level, Dictionary(uniqueKeysWithValues: patterns))
    }

    /// One part alone, as it comes: at the measured volume with no effects, unlevelled and unplaced, over
    /// three chords at 110 bpm.
    private static func measure(_ part: Track, library: SampleLibrary?) async throws -> MixMeasurement {
        var song = Song.empty()
        song.bpm = Mix.measuredBpm
        song.progression = [ChordSlot(chord: "Dm7", bars: 2), ChordSlot(chord: "Fmaj7", bars: 1), ChordSlot(chord: "G", bars: 1)]
        let track = part.with {
            $0.volume = InstrumentLevel.volume
            $0.fx = Fx()
        }
        song.tracks = [track]
        song.playing = true
        // A tune needs something to play: a line of quarter notes up and down the chord.
        var takes: [MelodyTake] = []
        if track.role == .lead || track.role == .vocal {
            let line = [62, 65, 69, 72, 69, 65, 62, 65, 65, 69, 72, 69, 67, 71, 74, 71]
            takes = [MelodyTake(id: "take1", bars: 4, startBar: 0, notes: line.enumerated().map { MelodyNote(step: $0.offset * 4, len: 3, midi: $0.element, velocity: 0.8) }, lyrics: "la la la la")]
            song = attachTake(song, trackId: track.id, takeId: "take1")
        }
        let sound = SongSound(song: song, takes: takes)
        let plain = sound.tracks.map { placed in
            var plain = placed
            plain.trim = 0
            plain.pan = 0
            return plain
        }
        let seconds = 16.0
        let engine = try await SongRender.engine(playing: plain, source: sound.source, bpm: song.bpm, for: seconds, library: library, levelled: false)
        if library != nil, !engine.playsSamples(track.id) { throw Failure.noRecordings(track.instrument) }
        return MixMeter.measure(try engine.render(seconds: engine.startLead + seconds + SongRender.tail))
    }

    /// `InstrumentLevel+Measured.swift`, whole. Recordings come from `library`, which must hold every
    /// instrument that has them.
    public static func table(library: SampleLibrary) async throws -> String {
        func swift(_ sound: InstrumentLevel.Sound, patterns: [Pattern]) -> String {
            let fills = patterns.compactMap { pattern in sound.patterns[pattern].map { String(format: ".%@: %.1f", "\(pattern)", $0) } }
            return String(format: "Sound(%.1f, [%@])", sound.level, fills.joined(separator: ", "))
        }
        var lines = [
            "// Printed by `lumora-measure --calibrate`: paste the whole of what it prints over this file.",
            "import LumoraCore", "",
            "extension InstrumentLevel {",
            "    public static let measured: [Role: [Instrument: (synth: Sound, sampled: Sound?)]] = [",
        ]
        for role in Role.allCases {
            lines.append("        .\(role): [")
            for instrument in role.instruments {
                guard let synth = try await sound(of: instrument, as: role) else { continue }
                let sampled = library.hasSamples(instrument) ? try await sound(of: instrument, as: role, library: library) : nil
                lines.append("            .\(instrument): (\(swift(synth, patterns: role.patterns)), \(sampled.map { swift($0, patterns: role.patterns) } ?? "nil")),")
            }
            lines.append("        ],")
        }
        return (lines + ["    ]", "}"]).joined(separator: "\n")
    }
}
