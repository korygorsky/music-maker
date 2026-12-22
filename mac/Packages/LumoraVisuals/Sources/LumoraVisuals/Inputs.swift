// What the tunnel listens to: notes as they sound, with LumoraCore's roles and drums. (The tempo and how loud the
// music is go straight to `TunnelInput`.)
import LumoraCore

/// One note or hit, at the moment it sounds.
public struct TunnelNote: Sendable, Equatable {
    public enum Sound: Sendable, Equatable {
        /// MIDI note numbers, lowest first (a chord is one event with several).
        case pitched([Int])
        case hit(DrumHit)
    }

    public var role: Role
    public var sound: Sound
    /// 0–1.
    public var velocity: Float
    /// How long the note rings, in seconds.
    public var duration: Double
    /// When it sounds, in host-clock seconds (`CACurrentMediaTime()`; `AVAudioTime.seconds(forHostTime:)` converts
    /// an audio timestamp). The tunnel holds an early note until its frame, so the engine may post ahead.
    public var time: Double

    public init(role: Role, sound: Sound, velocity: Float, duration: Double, time: Double) {
        self.role = role
        self.sound = sound
        self.velocity = velocity
        self.duration = duration
        self.time = time
    }
}
