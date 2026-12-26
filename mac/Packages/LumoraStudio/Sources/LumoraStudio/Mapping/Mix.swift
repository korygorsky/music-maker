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

    /// What brings the whole song to `loudness`, in dB: an estimate from the parts that play.
    public static func makeup(for song: Song) -> Double {
        // Parts don't line up wave for wave, so their powers add.
        let power = song.tracks.filter { !$0.muted }.reduce(0.0) { sum, track in
            sum + pow(10, (InstrumentLevel.reference + level(of: track.role) + turned(track) + filled(track, bpm: song.bpm)) / 10)
        }
        guard power > 0 else { return 0 }
        let expected = 10 * log10(power) + masterOffset
        return min(makeupRange.upperBound, max(makeupRange.lowerBound, loudness - expected))
    }

    /// A part at its role's usual volume lands on its role's level: the trim takes back what that volume
    /// does on its own.
    static func place(of role: Role) -> Place {
        Place(trim: level(of: role) - InstrumentLevel.turned(Track(role).volume), pan: pan(of: role))
    }

    /// How far each pattern's loudness sits from the level its instrument was brought to, in dB: a busy beat is
    /// louder than a sparse one that hits as hard. Drum kits differ in how their beats fill, so each has its
    /// own row in `beats`. Measured (`lumora-measure --calibrate` prints both), and used only to tell how loud
    /// the whole will be: a part's place doesn't move with what it plays.
    static let fill: [Role: [Pattern: Double]] = [
        .chords: [.sustained: 0.0, .stabs: -1.3, .offbeat: -0.1, .pulse: -1.5, .syncopated: 0.0, .houseStabs: 0.8],
        .keys: [.houseStabs: 0.0, .stabs: -1.7, .offbeat: -1.0, .syncopated: -0.6, .sustained: -8.0, .pulse: 0.1],
        .pad: [.sustained: 0.0, .pulse: -17.5],
        .bass: [.root: 0.0, .discoOctaves: -1.2, .live: -0.1, .walking: -1.6, .syncopated: 0.2, .offbeat: -0.0],
        .arp: [.up: 0.0, .down: 0.2, .updown: -0.1, .random: 0.1],
        .lead: [.melody: 0.0],
        .vocal: [.melody: 0.0],
        .perc: [.eighths: -3.5, .sixteenths: -1.2, .offbeats: -4.3, .backbeat: -4.4, .quarters: -4.4],
    ]
    static let beats: [Instrument: [Pattern: Double]] = [
        .kit909: [.fourOnFloor: -0.1, .disco: 0.6, .house: 0.5, .liveGroove: 1.3, .breakbeat: 0.1, .halftime: -1.4],
        .kit808: [.fourOnFloor: -0.8, .disco: 4.5, .house: 4.6, .liveGroove: 3.6, .breakbeat: 1.8, .halftime: 1.2],
        .kitLive: [.fourOnFloor: -0.8, .disco: 3.4, .house: 3.6, .liveGroove: 1.8, .breakbeat: 0.2, .halftime: -1.1],
        .kitDisco: [.fourOnFloor: -0.5, .disco: 5.5, .house: 5.6, .liveGroove: 3.1, .breakbeat: 1.1, .halftime: 0.2],
    ]

    /// The tempo the patterns were measured at.
    static let measuredBpm = 110.0

    /// How far what this part plays puts it from its level. A part with steps of its own, or a pattern not
    /// measured, counts as its role's usual one. Hits come more often in a faster song, and are louder for it;
    /// the master then holds them back.
    static func filled(_ track: Track, bpm: Double) -> Double {
        let fills = (track.role == .drums ? beats[track.instrument] : fill[track.role]) ?? [:]
        let pattern = (track.steps == nil ? fills[track.pattern] : nil) ?? fills[track.role.patterns[0]] ?? 0
        return pattern + (track.role.isRhythmic ? 10 * log10(bpm / measuredBpm) + hitsHeldBack : 0)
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
