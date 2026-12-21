import simd

/// The tunnel's fixed geometry, in world units (the same numbers as `src/visuals/tunnel.ts`).
enum Layout {
    static let ringCount = 22
    static let ringGap: Float = 7
    /// How far back the ring train reaches; a ring that passes the camera wraps back by this much.
    static let far: Float = -Float(ringCount) * ringGap
    static let ringY: Float = 0.6
    static let blockCapacity = 260
    static let sparkCapacity = 400
    static let drifterCount = 7
    static let laneY: Float = -1.55
    /// Where note blocks appear: far enough down the lane not to fill the lens.
    static let spawnZ: Float = -5
    /// How far a block travels before it is gone.
    static let blockRun: Float = 85
}

/// One block to launch down the lane.
struct BlockSpawn: Equatable {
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
    case blocks([BlockSpawn])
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

    static func effect(of note: PlayedNote, bpm: Double) -> NoteEffect {
        let velocity = min(max(note.velocity, 0), 1)
        switch note.sound {
        case .hit(.kick):
            return .kick(0.6 + velocity * 0.4)
        case .hit(.snare), .hit(.clap):
            return .sparks(count: 3, velocity: velocity)
        case .hit(.perc) where velocity > 0.85:
            return .sparks(count: 1, velocity: velocity)
        case .hit:
            return .none
        case .pitched(let midis):
            let family = note.role.family
            // Chords show their two lowest notes; one block per note is enough to read the harmony moving.
            let shown = midis.sorted().prefix(family == .harmony ? 2 : 1)
            // Arps and sung lines float above the lane; everything else rides on it.
            let floating = family == .arp || family == .melody
            let color = linear(fromHex: hex(for: note.role)) * (0.55 + velocity * 0.35)
            let stretch = Float(min(3, 0.6 + note.duration * 1.6))
            let speed = Float(14 + (bpm - 120) * 0.08)
            let blocks = shown.map { midi in
                // Lay pitch across the lane: low notes left, high notes right.
                let x = ((Float(midi - 30) / 60) * 2 - 1) * 2.4
                let y = floating
                    ? Layout.laneY + 0.6 + Float(midi.positiveModulo(24)) / 24 * 1.8
                    : Layout.laneY + 0.08
                return BlockSpawn(
                    position: [min(max(x, -2.6), 2.6), y, Layout.spawnZ],
                    scale: [floating ? 0.45 : 1, 1, stretch],
                    color: color,
                    speed: speed
                )
            }
            return blocks.isEmpty ? .none : .blocks(blocks)
        }
    }

    /// sRGB hex to linear RGB, the way three.js reads a material's hex color.
    static func linear(fromHex hex: UInt32) -> SIMD3<Float> {
        let srgb = SIMD3<Float>(Float((hex >> 16) & 0xFF), Float((hex >> 8) & 0xFF), Float(hex & 0xFF)) / 255
        return SIMD3(srgbToLinear(srgb.x), srgbToLinear(srgb.y), srgbToLinear(srgb.z))
    }

    private static func srgbToLinear(_ c: Float) -> Float {
        c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }
}

extension Int {
    /// `self mod n`, never negative (JavaScript's `%` and Swift's `%` both keep the sign).
    func positiveModulo(_ n: Int) -> Int {
        let r = self % n
        return r < 0 ? r + n : r
    }
}
