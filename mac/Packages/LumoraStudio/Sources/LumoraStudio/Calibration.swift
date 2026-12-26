// Measuring how loud each instrument comes, for the engine's level table.
import AVFoundation
import LumoraAudio
import LumoraCore

/// Each instrument alone, as it comes: one part at the measured volume with no effects, playing its role's
/// usual pattern over three chords, unlevelled and unplaced. What it reads is `InstrumentLevel.measured`.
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

    /// Every instrument with the role it is measured in: the first that offers it.
    public static var instruments: [(instrument: Instrument, role: Role)] {
        var seen: Set<Instrument> = []
        return Role.allCases.flatMap { role in
            role.instruments.filter { seen.insert($0).inserted }.map { ($0, role) }
        }
    }

    /// How loud the instrument is alone, as `InstrumentLevel.measured` holds it; nil if it made no sound.
    /// - Parameter library: nil measures the synth patch. With a library the recordings are measured, and it
    ///   is an error if they didn't play.
    public static func level(of instrument: Instrument, as role: Role, library: SampleLibrary? = nil) async throws -> Double? {
        func heard(playing pattern: Pattern) async throws -> MixMeasurement {
            try await measure(Track(role).with { $0.instrument = instrument; $0.pattern = pattern }, library: library)
        }
        let usual = try await heard(playing: role.patterns[0])
        // Hits are placed by how hard they hit, not by how much of the bar they fill: a clap on two and four is
        // as loud as a clap on every beat. Their peak stands in, less what separates a full kit's peak from its
        // loudness.
        if role.isRhythmic { return usual.truePeak.map { $0 - InstrumentLevel.peakToLoudness } }
        // The chords' usual pattern holds one chord for the bar. A piano or a pluck dies away over a bar and
        // would read as quiet as its tail, and a pad struck every eighth never opens up: each is as loud as
        // the louder of held and struck.
        guard role == .chords, let held = usual.loudness, let struck = try await heard(playing: .pulse).loudness else { return usual.loudness }
        return max(held, struck)
    }

    /// How far a part playing this pattern sits from the level its instrument was measured at, in dB, as
    /// `Mix.fill` holds it: a busy beat is louder than a sparse one that hits as hard. Nil if it made no sound.
    /// A drum kit's beats differ from kit to kit, so each is measured on its own, with its recordings if
    /// `library` is given; every other role is measured on its first instrument.
    public static func fill(of pattern: Pattern, as role: Role, on kit: Instrument? = nil, library: SampleLibrary? = nil) async throws -> Double? {
        let instrument = kit ?? role.instruments[0]
        let heard = try await measure(Track(role).with { $0.pattern = pattern; $0.instrument = instrument }, library: library)
        guard let loudness = heard.loudness, let level = try await level(of: instrument, as: role, library: library) else { return nil }
        return loudness - level
    }

    /// One part alone, as it comes: at the measured volume with no effects, unlevelled and unplaced, over
    /// three chords at 110 bpm.
    private static func measure(_ part: Track, library: SampleLibrary?) async throws -> MixMeasurement {
        var song = Song.empty()
        song.bpm = 110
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

    /// The tables as Swift: `InstrumentLevel.measured`, then `Mix.fill` and `Mix.beats`. Recordings come from `library`, which
    /// must hold every instrument that has them.
    public static func tables(library: SampleLibrary) async throws -> String {
        var lines = ["// InstrumentLevel.swift", "    public static let measured: [Instrument: (synth: Double, sampled: Double?)] = ["]
        for (instrument, role) in instruments {
            guard let synth = try await level(of: instrument, as: role) else { continue }
            let sampled = library.hasSamples(instrument) ? try await level(of: instrument, as: role, library: library) : nil
            lines.append(String(format: "        .%@: (%.1f, %@),", "\(instrument)", synth, sampled.map { String(format: "%.1f", $0) } ?? "nil"))
        }
        lines += ["    ]", "", "// Mix.swift", "    static let fill: [Role: [Pattern: Double]] = ["]
        func row(_ name: String, _ role: Role, kit: Instrument? = nil) async throws {
            var fills: [String] = []
            let recorded = kit.map(library.hasSamples) ?? false
            for pattern in role.patterns {
                if let fill = try await fill(of: pattern, as: role, on: kit, library: recorded ? library : nil) {
                    fills.append(String(format: ".%@: %.1f", "\(pattern)", fill))
                }
            }
            if !fills.isEmpty { lines.append("        .\(name): [\(fills.joined(separator: ", "))],") }
        }
        for role in Role.allCases where role != .drums { try await row("\(role)", role) }
        lines += ["    ]", "    static let beats: [Instrument: [Pattern: Double]] = ["]
        for kit in Role.drums.instruments { try await row("\(kit)", .drums, kit: kit) }
        return (lines + ["    ]"]).joined(separator: "\n")
    }
}
