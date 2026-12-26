import LumoraCore
import simd

/// A block on the lane: launched by a note, then moved and shrunk by the simulation.
struct Block: Equatable {
    var position: SIMD3<Float>
    var scale: SIMD3<Float>
    /// Linear RGB.
    var color: SIMD3<Float>
    /// World units per second, away from the camera.
    var speed: Float
}

/// What a played note does to the tunnel.
enum NoteEffect: Equatable {
    /// Pulse the rings, to at least this strength.
    case kick(Float)
    case sparks(count: Int, velocity: Float)
    case blocks([Block])
    /// Hats, shakers and toms would just fog the tunnel.
    case none
}

enum NoteMapping {
    /// `ROLE_COLORS` in `src/visuals/tunnel.ts`, as sRGB hex.
    static func hex(for role: Role) -> UInt32 {
        switch role {
        case .chords: 0xA8FFE0
        case .keys: 0xFFF3A8
        case .pad: 0xD6C8FF
        case .bass: 0x7FE8FF
        case .arp: 0xC9D4FF
        case .lead: 0xFFB36B
        case .vocal: 0xFFD2F0
        case .drums: 0xFFFFFF
        case .perc: 0xFFF0C0
        }
    }

    /// What a drum does, whether it came as a played note or crossed the road's line.
    static func effect(of hit: DrumHit, velocity: Float) -> NoteEffect {
        switch hit {
        case .kick: .kick(0.6 + velocity * 0.4)
        case .snare, .clap: .sparks(count: 3, velocity: velocity)
        case .perc where velocity > 0.85: .sparks(count: 1, velocity: velocity)
        default: .none
        }
    }

    static func effect(of note: TunnelNote, bpm: Double) -> NoteEffect {
        let velocity = note.velocity // clamped by TunnelInput
        switch note.sound {
        case .hit(let hit):
            return effect(of: hit, velocity: velocity)
        case .pitched(let midis):
            let family = note.role.family
            // Chords show their two lowest notes; one block per note is enough to read the harmony moving.
            let shown = midis.sorted().prefix(family == .harmony ? 2 : 1)
            // Arps and sung lines float above the lane; everything else rides on it.
            let floating = family == .arp || family == .melody
            let color = linearRGB(hex: hex(for: note.role)) * (0.55 + velocity * 0.35)
            let stretch = Float(min(3, 0.6 + note.duration * 1.6))
            let speed = Float(14 + (bpm - 120) * 0.08)
            let blocks = shown.map { midi in
                // Lay pitch across the lane: low notes left, high notes right.
                let x = ((Float(midi - 30) / 60) * 2 - 1) * 2.4
                let y = floating
                    ? Layout.laneY + 0.6 + Float(midi.positiveModulo(24)) / 24 * 1.8
                    : Layout.laneY + 0.08
                return Block(
                    position: [min(max(x, -2.6), 2.6), y, Layout.spawnZ],
                    scale: [floating ? 0.45 : 1, 1, stretch],
                    color: color,
                    speed: speed
                )
            }
            return blocks.isEmpty ? .none : .blocks(blocks)
        }
    }
}
