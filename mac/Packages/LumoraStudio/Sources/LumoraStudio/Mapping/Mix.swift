// The mix nobody asked for: where each part sits by its role, and how loud the whole song comes out.
import Foundation
import LumoraAudio
import LumoraCore

/// A song's mix, worked out from what's in it. Nothing here listens: the engine has already brought every
/// instrument to one loudness (`InstrumentLevel`), so a part's place follows from its role, and the loudness of
/// the whole from which parts are playing and how far each was turned up or down.
///
/// The balance between roles lives here and nowhere else. A role's usual volume (`Track(role).volume`) is only
/// where its slider starts: a part at that volume sits exactly at its role's level.
public enum Mix {
    /// Where a part sits: its level against the engine's reference, in dB, and from left (-1) to right (1).
    public struct Place: Equatable, Sendable {
        public var trim: Double
        public var pan: Double
    }

    /// What a song is brought to, in LUFS: where streaming services play music back.
    public static let loudness = -14.0
    /// How much the make-up may add or take: a lone quiet pad isn't pushed to the loudness of a full band.
    static let makeupRange = -6.0...AudioEngine.mostMakeup
    /// What the master takes off a mix on its way through, and what more it takes off drums and percussion,
    /// whose peaks are what the compressor and the limiter hold back. Both in dB, fitted to the reference
    /// songs (`mac/mix-check.sh`).
    static let masterOffset = -1.2
    static let hitsHeldBack = -2.5
    /// The tempo the patterns were measured at.
    static let measuredBpm = 110.0

    /// What brings the whole song to `loudness`, in dB: an estimate from the parts that play.
    /// - Parameter recorded: whether instruments that have recordings play them (false: every synth patch).
    public static func makeup(for song: Song, takes: [MelodyTake], recorded: Bool) -> Double {
        // Parts don't line up wave for wave, so their powers add.
        let power = song.tracks.filter { plays($0, takes: takes) }.reduce(0.0) { sum, track in
            let level = InstrumentLevel.reference + level(of: track.role) + turned(track) + filled(track, bpm: song.bpm, recorded: recorded)
            return sum + pow(10, level / 10)
        }
        guard power > 0 else { return 0 }
        let expected = 10 * log10(power) + masterOffset
        return min(makeupRange.upperBound, max(makeupRange.lowerBound, loudness - expected))
    }

    /// Whether the part makes any sound: not muted, and if it plays a take, one with notes in it.
    static func plays(_ track: Track, takes: [MelodyTake]) -> Bool {
        guard !track.muted else { return false }
        guard track.playsTake else { return true }
        return takes.contains { $0.id == track.melodyId && $0.bars != 0 && !$0.notes.isEmpty }
    }

    /// How far what this part plays puts it from its level. Steps of its own aren't measured: they count as
    /// its role's usual pattern, where the score plays them at all (drums and arps keep to their pattern).
    /// Hits come more often in a faster song, and are louder for it; the master then holds them back.
    static func filled(_ track: Track, bpm: Double, recorded: Bool) -> Double {
        let ownSteps = track.steps != nil && [.harmony, .bass, .perc].contains(track.role.family)
        let pattern = ownSteps ? track.role.patterns[0] : track.pattern
        let fill = InstrumentLevel.fill(pattern, on: track.instrument, as: track.role, recorded: recorded)
        return fill + (track.role.isRhythmic ? 10 * log10(bpm / measuredBpm) + hitsHeldBack : 0)
    }

    /// A part at its role's usual volume lands on its role's level: the trim takes back what that volume
    /// does on its own.
    static func place(of role: Role) -> Place {
        Place(trim: level(of: role) - InstrumentLevel.turned(Track(role).volume), pan: pan(of: role))
    }

    /// How far a part was turned from its role's usual volume, in dB.
    static func turned(_ track: Track) -> Double {
        max(-40, InstrumentLevel.turned(track.volume) - InstrumentLevel.turned(Track(track.role).volume))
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
}
