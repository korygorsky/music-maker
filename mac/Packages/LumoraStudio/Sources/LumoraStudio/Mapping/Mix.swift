// The mix nobody asked for: where each part sits by its role, and how loud the whole song comes out.
import Foundation
import LumoraAudio
import LumoraCore

/// A song's mix, worked out from what's in it. Nothing here listens: the engine has already brought every
/// instrument to one loudness (`InstrumentLevel`), so a part's place follows from its role, and the loudness of
/// the whole from which parts are playing and how far each was turned up or down.
public struct Mix: Equatable, Sendable {
    /// Each part's level against the others, in dB, and where it sits from left (-1) to right (1).
    public var places: [String: (trim: Double, pan: Double)] { Dictionary(parts.map { ($0.id, ($0.trim, $0.pan)) }, uniquingKeysWith: { first, _ in first }) }
    /// What brings the whole song to `Mix.loudness`, in dB.
    public var makeup: Double

    private struct Part: Equatable, Sendable {
        var id: String
        var trim: Double
        var pan: Double
    }

    private var parts: [Part]

    /// What a song is brought to, in LUFS: where streaming services play music back.
    public static let loudness = -14.0
    /// The loudness every instrument has alone before the mix places it (the engine's reference).
    static let reference = -20.0
    /// How much the make-up may add or take: a lone quiet pad isn't pushed to the loudness of a full band.
    static let makeupRange = -6.0...12.0
    /// What the master does to a mix on its way through, measured on the reference songs.
    static let masterOffset = -1.0

    public init(song: Song) {
        parts = song.tracks.map { Part(id: $0.id, trim: Self.level(of: $0.role), pan: Self.pan(of: $0.role)) }
        // Parts don't line up wave for wave, so their powers add.
        let power = song.tracks.filter { !$0.muted }.reduce(0.0) { sum, track in
            sum + pow(10, (Self.reference + Self.level(of: track.role) + Self.turned(track.volume)) / 10)
        }
        let expected = power > 0 ? 10 * log10(power) + Self.masterOffset : Self.loudness
        makeup = min(Self.makeupRange.upperBound, max(Self.makeupRange.lowerBound, Self.loudness - expected))
    }

    /// A mix that leaves everything where it is, for measuring the instruments themselves.
    public static let flat = Mix(parts: [], makeup: 0)

    private init(parts: [Part], makeup: Double) {
        self.parts = parts
        self.makeup = makeup
    }

    /// A role's place against the others, in dB: the drums and the bass carry the song, the tune sits on top,
    /// the chords under it, and what decorates sits back.
    static func level(of role: Role) -> Double {
        switch role {
        case .drums: 3
        case .vocal: 2
        case .bass, .lead: 1
        case .chords: -2
        case .keys: -3
        case .perc: -5
        case .arp, .pad: -6
        }
    }

    /// The low end and the tune stay in the middle; the rest is spread a little so the parts don't sit on
    /// each other.
    static func pan(of role: Role) -> Double {
        switch role {
        case .drums, .bass, .lead, .vocal, .pad: 0
        case .chords: -0.2
        case .keys: 0.25
        case .arp: -0.3
        case .perc: 0.35
        }
    }

    /// How far a part was turned from the default volume, in dB (the engine's gain is volume to the 1.6).
    static func turned(_ volume: Double) -> Double {
        max(-40, 32 * log10(max(volume, 0.001) / 0.8))
    }
}
