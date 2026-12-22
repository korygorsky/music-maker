// The engine's played notes as the tunnel draws them.
import LumoraAudio
import LumoraVisuals

extension TunnelNote {
    /// `heardAt` is host-clock seconds, the tunnel's clock (a played note's own time is on the audio clock).
    init(_ note: PlayedNote, heardAt: Double) {
        let sound: Sound = switch note.event {
        case .note(let n): .pitched(n.midis)
        case .hit(let h): .hit(sameCase(h.hit))
        }
        self.init(role: sameCase(note.role), sound: sound, velocity: Float(note.velocity), duration: note.duration, time: heardAt)
    }
}
