// What the engine plays: LumoraCore's events and instruments, with what only the sound needs to know about them.
import Foundation
import LumoraCore

extension Instrument {
    /// Semitones the instrument sounds above the written note (instruments.ts: the whistle plays an octave up).
    var soundsUp: Int { self == .whistle ? 12 : 0 }

    /// Drums and percussion play hits; everything else plays pitches.
    public var playsHits: Bool {
        switch self {
        case .kit808, .kit909, .kitLive, .kitDisco,
             .tambourine, .shaker, .clap, .cowbell, .conga, .rimshot, .openHat: true
        default: false
        }
    }
}

extension DrumHit {
    static let count = 9

    /// A fixed index for lookup tables on the render thread (where `allCases` could allocate).
    var ordinal: Int {
        switch self {
        case .kick: 0
        case .snare: 1
        case .clap: 2
        case .chh: 3
        case .ohh: 4
        case .tomLow: 5
        case .tomMid: 6
        case .tomHigh: 7
        case .perc: 8
        }
    }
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
    /// The mix's own say on top of `volume`, in dB: where this part sits among the others.
    public var trim: Double
    /// -1 left to 1 right.
    public var pan: Double

    public init(id: String, role: Role, instrument: Instrument, volume: Double = 0.8, muted: Bool = false,
                fx: Fx = Fx(), lyrics: String? = nil, trim: Double = 0, pan: Double = 0) {
        self.trim = trim
        self.pan = pan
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

