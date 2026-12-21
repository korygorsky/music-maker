// What the tunnel listens to: notes as they sound, the tempo, and how loud the music is.
// These are this package's own small types. LumoraCore and LumoraAudio will have their own; the app maps theirs
// onto these (a few lines), so the visuals never depend on the audio engine.

/// A part's role in the song. Mirrors `ROLES` in `src/song/schema.ts`.
public enum TunnelRole: String, CaseIterable, Sendable {
    case chords, keys, pad, bass, arp, lead, vocal, drums, perc

    /// What kind of part a role is (`ROLE_FAMILY` in `src/song/schema.ts`).
    var family: Family {
        switch self {
        case .chords, .keys, .pad: .harmony
        case .bass: .bass
        case .arp: .arp
        case .lead, .vocal: .melody
        case .drums: .drums
        case .perc: .perc
        }
    }
}

enum Family: Sendable {
    case harmony, bass, arp, melody, drums, perc
}

/// A drum sound (`DrumHit` in `src/song/patterns.ts`).
public enum TunnelHit: String, CaseIterable, Sendable {
    case kick, snare, clap, chh, ohh
    case tomLow = "tom_low", tomMid = "tom_mid", tomHigh = "tom_high"
    case perc
}

/// One note or hit, at the moment it sounds.
public struct TunnelNote: Sendable, Equatable {
    public enum Sound: Sendable, Equatable {
        /// MIDI note numbers, lowest first (a chord is one event with several).
        case pitched([Int])
        case hit(TunnelHit)
    }

    public var role: TunnelRole
    public var sound: Sound
    /// 0–1.
    public var velocity: Float
    /// How long the note rings, in seconds.
    public var duration: Double
    /// When it sounds, in host-clock seconds (`CACurrentMediaTime()`; `AVAudioTime.seconds(forHostTime:)` converts
    /// an audio timestamp). The tunnel holds an early note until its frame, so the engine may post ahead.
    public var time: Double

    public init(role: TunnelRole, sound: Sound, velocity: Float, duration: Double, time: Double) {
        self.role = role
        self.sound = sound
        self.velocity = velocity
        self.duration = duration
        self.time = time
    }
}
