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

/// The tunnel has its own small copy of the roles and the drums, with the same raw values (the web app's words);
/// the tests check that every case has its match.
func sameCase<From: RawRepresentable, To: RawRepresentable>(_ value: From, as: To.Type = To.self) -> To
where From.RawValue == String, To.RawValue == String {
    guard let match = To(rawValue: value.rawValue) else {
        preconditionFailure("\(To.self) has no “\(value.rawValue)”: the packages' types have drifted apart")
    }
    return match
}
