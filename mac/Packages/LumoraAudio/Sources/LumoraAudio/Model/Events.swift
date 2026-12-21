// What the engine plays, in its own small types. They mirror src/song/schema.ts and src/song/patterns.ts
// (raw values are the web app's strings) and get mapped from LumoraCore's types once Core lands.
import Foundation

/// What kind of part a track is.
public enum Role: String, Sendable, CaseIterable, Codable {
    case chords, keys, pad, bass, arp, lead, vocal, drums, perc
}

/// Every instrument in the song schema (`ROLE_INSTRUMENTS` in schema.ts).
public enum Instrument: String, Sendable, CaseIterable, Codable {
    // chords, keys, pad, arp, lead
    case synth, organ, house_piano, electric_piano, strings, pad, pluck, brass, sparkle, bell
    // bass
    case synth_bass, live_bass, sub_bass, acid_bass, slap_bass
    // lead
    case saw_lead, square_lead, flute, whistle
    // vocal
    case female_vocal, male_vocal, choir
    // drums
    case kit_808, kit_909, kit_live, kit_disco
    // perc
    case tambourine, shaker, clap, cowbell, conga, rimshot, open_hat

    /// Drums and percussion play hits; everything else plays pitches.
    /// Semitones the instrument sounds above the written note (instruments.ts: the whistle plays an octave up).
    var soundsUp: Int { self == .whistle ? 12 : 0 }

    public var playsHits: Bool {
        switch self {
        case .kit_808, .kit_909, .kit_live, .kit_disco,
             .tambourine, .shaker, .clap, .cowbell, .conga, .rimshot, .open_hat: true
        default: false
        }
    }
}

/// One drum sound in a pattern (`DrumHit` in patterns.ts).
public enum DrumHit: String, Sendable, CaseIterable, Codable, BitwiseCopyable {
    case kick, snare, clap, chh, ohh, tom_low, tom_mid, tom_high, perc

    static let count = 9

    /// A fixed index for lookup tables on the render thread (where `allCases` could allocate).
    var ordinal: Int {
        switch self {
        case .kick: 0
        case .snare: 1
        case .clap: 2
        case .chh: 3
        case .ohh: 4
        case .tom_low: 5
        case .tom_mid: 6
        case .tom_high: 7
        case .perc: 8
        }
    }
}

/// Steps per bar: the scheduler's grid is the 16th note.
public let stepsPerBar = 16

/// A pitched event: one note or a chord, starting at a step.
public struct NoteEvent: Sendable, Equatable {
    public var midis: [Int]
    /// Length in 16th steps.
    public var len: Double
    /// 0-1.
    public var velocity: Double
    /// In 16th steps, for swing and humanize (may be negative).
    public var offset: Double
    /// Position of the note in a recorded take; the formant singer takes its syllable from it.
    public var index: Int?

    public init(midis: [Int], len: Double, velocity: Double, offset: Double = 0, index: Int? = nil) {
        self.midis = midis
        self.len = len
        self.velocity = velocity
        self.offset = offset
        self.index = index
    }
}

/// A drum or percussion hit at a step.
public struct HitEvent: Sendable, Equatable {
    public var hit: DrumHit
    public var velocity: Double
    public var offset: Double

    public init(hit: DrumHit, velocity: Double, offset: Double = 0) {
        self.hit = hit
        self.velocity = velocity
        self.offset = offset
    }
}

/// What one track plays at one 16th step (`StepEvent`).
public enum StepEvent: Sendable, Equatable {
    case note(NoteEvent)
    case hit(HitEvent)

    public var velocity: Double {
        switch self {
        case .note(let n): n.velocity
        case .hit(let h): h.velocity
        }
    }

    public var offset: Double {
        switch self {
        case .note(let n): n.offset
        case .hit(let h): h.offset
        }
    }
}

/// A track's effect amounts, all 0-1 (`FxSchema`). `filter` is the low-pass cutoff: 1 is fully open.
public struct Fx: Sendable, Equatable, Codable {
    public var reverb: Double
    public var delay: Double
    public var phaser: Double
    public var leslie: Double
    public var chorus: Double
    public var distortion: Double
    public var filter: Double

    public init(reverb: Double = 0, delay: Double = 0, phaser: Double = 0, leslie: Double = 0,
                chorus: Double = 0, distortion: Double = 0, filter: Double = 1) {
        self.reverb = reverb
        self.delay = delay
        self.phaser = phaser
        self.leslie = leslie
        self.chorus = chorus
        self.distortion = distortion
        self.filter = filter
    }

    public static let dry = Fx()
}

/// What the engine needs to know about a track to sound it. The notes come from a `StepSource`.
public struct TrackSettings: Sendable, Equatable {
    public var id: String
    public var role: Role
    public var instrument: Instrument
    /// 0-1; the gain is `volume^1.6`, as in engine.ts.
    public var volume: Double
    public var muted: Bool
    public var fx: Fx
    /// Vocal tracks only: the words the formant singer takes its vowels from.
    public var lyrics: String?

    public init(id: String, role: Role, instrument: Instrument, volume: Double = 0.8, muted: Bool = false,
                fx: Fx = .dry, lyrics: String? = nil) {
        self.id = id
        self.role = role
        self.instrument = instrument
        self.volume = volume
        self.muted = muted
        self.fx = fx
        self.lyrics = lyrics
    }
}

/// Asks what a track plays at an absolute step (steps since the transport started). Core's `eventsAt`
/// fills this in; it runs on the scheduler's thread, so it must be pure and quick.
public typealias StepSource = @Sendable (_ trackID: String, _ absStep: Int) -> [StepEvent]

/// An event as it was played, for the visuals and the note display.
public struct PlayedNote: Sendable, Equatable {
    public var trackID: String
    public var role: Role
    public var event: StepEvent
    public var absStep: Int
    /// When it sounds, in seconds on the engine's audio clock.
    public var time: Double
    /// How long it sounds, in seconds.
    public var duration: Double

    /// The notes it plays (empty for a hit).
    public var midis: [Int] {
        if case .note(let n) = event { return n.midis }
        return []
    }

    public var velocity: Double { event.velocity }
}

/// Note helpers shared with the web app's theory.ts.
public enum Pitch {
    public static func hz(_ midi: Double) -> Double { 440 * pow(2, (midi - 69) / 12) }

    /// "A0", "Bb3", "C#4", "Db1" -> MIDI number (C4 = 60).
    public static func midi(named name: String) -> Int? {
        let letters: [Character: Int] = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11]
        var chars = Array(name)
        guard let first = chars.first, let base = letters[Character(first.uppercased())] else { return nil }
        chars.removeFirst()
        var pc = base
        while let c = chars.first, c == "#" || c == "b" {
            pc += c == "#" ? 1 : -1
            chars.removeFirst()
        }
        guard let octave = Int(String(chars)) else { return nil }
        return (octave + 1) * 12 + pc
    }
}

