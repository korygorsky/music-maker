import Foundation
import simd

/// The tunnel's moving parts, stepped on the CPU. No Metal and no drawing here (`TunnelScene.swift` turns a
/// simulation into draw lists), so it's tested directly. Behaviour follows `src/visuals/tunnel.ts` closely; the
/// differences are noted where they are.
struct TunnelSimulation {
    struct Spark {
        var position: SIMD3<Float>
        var velocity: SIMD3<Float>
    }

    struct Drifter {
        enum Look {
            /// Stepped "staircase" blocks, premultiplied linear color.
            case stairs(SIMD4<Float>)
            /// A dot with a thin ring around it.
            case dot
        }

        var look: Look
        var position: SIMD3<Float> = .zero
        var rotation: SIMD3<Float> = .zero
        var spin: SIMD3<Float> = .zero
    }

    private(set) var bpm: Double = 120
    /// The smoothed loudness the colors and bloom follow.
    private(set) var energy: Float = 0
    /// The latest loudness reported; `energy` eases toward it.
    private(set) var energyTarget: Float = 0
    private(set) var kick: Float = 0
    private(set) var time: Double = 0

    private(set) var ringZ: [Float]
    /// Pools: nil is a free slot. The next spawn takes the slot after the last one, oldest first when full.
    private(set) var blocks: [Block?]
    private(set) var sparks: [Spark?]
    private(set) var drifters: [Drifter] = []
    /// The road, and where the song was last frame (kept while it's stopped, so a paused song's road stays).
    private(set) var highway = Highway()
    private(set) var position: Double = 0
    /// A frame that moves the song further than this, in steps, or back by more than `wobble`, is a jump: nothing
    /// it passed over sounded, so nothing fires in that frame. A jump or a start lands a little before the step it
    /// plays from (the engine's run-up), so the first notes are still ahead and fire as they're reached.
    static let mostStepsAFrame = 4.0
    static let wobble = 0.5
    private var isStopped = true
    private(set) var look = TunnelLook.studio
    /// The sung pitch of the last moments.
    private(set) var trail = VoiceTrail()
    /// What the background's colours are multiplied by; it eases toward the colour of the section the line is in.
    private(set) var tint: SIMD3<Float> = .one
    /// The marks that reached the line in the last frame.
    private(set) var struck: [Highway.Mark] = []
    private var nextBlock = 0
    private var nextSpark = 0
    private var random: SplitMix64

    init(seed: UInt64 = 1) {
        random = SplitMix64(seed: seed)
        ringZ = (0..<Layout.ringCount).map { -Float($0) * Layout.ringGap }
        blocks = Array(repeating: nil, count: Layout.blockCapacity)
        sparks = Array(repeating: nil, count: Layout.sparkCapacity)
        for i in 0..<Layout.drifterCount {
            let still = i % 2 == 1
            let opacity: Float = 0.85
            let coral = linearRGB(hex: i % 4 == 0 ? 0xFF5A4E : 0xFF8A5C)
            var drifter = Drifter(look: still ? .dot : .stairs(SIMD4(coral * opacity, opacity)))
            if !still {
                drifter.spin = [random.unit() * 0.4, random.unit() * 0.6, random.unit() * 0.3]
            }
            drifter.position = placeDrifter(z: -random.unit() * -Layout.far)
            drifters.append(drifter)
        }
    }

    /// How much more the stage look glows.
    static let stageGlow: Float = 0.25

    var bloomStrength: Float {
        0.55 + energy * 0.4 + kick * 0.25 + (look == .stage ? Self.stageGlow : 0)
    }

    /// One frame: take in the frame's input (tempo and loudness first, so new blocks move at the new tempo; then
    /// the notes), then move everything on by `dt`.
    mutating func advance(taking frame: TunnelInput.Frame, dt: Double) {
        bpm = frame.bpm
        look = frame.look
        energyTarget = frame.energy
        for note in frame.notes { apply(note) }
        for shown in frame.shown { highway.show(shown.score, shown.arrival) }
        follow(frame.position)
        trail.advance(singing: frame.voice, dt: dt)
        step(dt: dt)
    }

    /// Moves the road to where the song is, and fires what happens at the line for every hit it passed.
    private mutating func follow(_ heard: Double?) {
        defer { isStopped = heard == nil }
        struck = []
        guard let heard else { return highway.move(to: position) }
        let moved = heard - position
        // The clock can read a hair early while the tempo eases; the road doesn't go back for that.
        if !isStopped, moved <= 0, moved > -Self.wobble { return highway.move(to: position) }
        let jumped = isStopped || moved < 0 || moved > Self.mostStepsAFrame
        let last = jumped ? heard : position
        position = heard
        highway.move(to: position)
        struck = Highway.crossed(highway.marks, from: last, to: position)
        for mark in struck {
            if let hit = mark.hit { strike(NoteMapping.effect(of: hit, velocity: mark.velocity)) }
        }
    }

    mutating func apply(_ note: TunnelNote) { strike(NoteMapping.effect(of: note, bpm: bpm)) }

    private mutating func strike(_ effect: NoteEffect) {
        switch effect {
        case .kick(let strength):
            kick = max(kick, strength)
        case .sparks(let count, let velocity):
            spark(count: count, velocity: velocity)
        case .blocks(let spawned):
            for block in spawned {
                blocks[nextBlock] = block
                nextBlock = (nextBlock + 1) % blocks.count
            }
        case .none:
            break
        }
    }

    mutating func step(dt: Double) {
        time += dt
        let fdt = Float(dt)
        kick = Easing.decay(kick, dt: dt, ratePerSecond: Easing.kickDecayPerSecond)
        let section = highway.whereabouts(at: position)?.section
        tint = Easing.follow(tint, toward: NoteMapping.tint(ofSection: section), dt: dt, ratePerSecond: Easing.tintFollowPerSecond)
        energy = Easing.follow(energy, toward: energyTarget, dt: dt, ratePerSecond: Easing.energyFollowPerSecond)
        let travel = Float(bpm / 60) * Layout.ringGap * 0.5 * fdt

        for i in ringZ.indices {
            ringZ[i] += travel
            if ringZ[i] > 2 { ringZ[i] += Layout.far }
        }

        let shrink = Easing.decay(1, dt: dt, ratePerSecond: Easing.farBlockShrinkPerSecond)
        for i in blocks.indices {
            guard var block = blocks[i] else { continue }
            block.position.z -= block.speed * fdt
            let depth = (Layout.spawnZ - block.position.z) / Layout.blockRun
            if depth > 0.6 { block.scale *= shrink }
            blocks[i] = depth > 1 ? nil : block
        }

        for i in drifters.indices {
            drifters[i].position.z += travel * 0.6
            drifters[i].rotation += drifters[i].spin * fdt
            if drifters[i].position.z > -1.5 {
                drifters[i].position = placeDrifter(z: Layout.far * 0.8)
            }
        }

        for i in sparks.indices {
            guard var spark = sparks[i] else { continue }
            spark.position += spark.velocity * fdt
            spark.velocity.y -= 1.5 * fdt
            sparks[i] = spark.position.z < -60 ? nil : spark
        }
    }

    /// Where the camera sits: a slow sway down the tunnel's axis. (tunnel.ts also set a small roll, but its
    /// `lookAt` that follows overwrote it, so the web tunnel never rolled; neither does this.)
    var cameraPosition: SIMD3<Float> {
        let t = Float(time)
        return [sin(t * 0.21) * 0.25, 0.2 + sin(t * 0.17) * 0.12, 2]
    }

    static let cameraTarget: SIMD3<Float> = [0, 0.35, -60]
    static let fieldOfViewDegrees: Float = 72

    /// How far down the tunnel `z` is: 0 at the camera, 1 at the far end.
    static func ringDepth(z: Float) -> Float {
        min(max(-z / -Layout.far, 0), 1)
    }

    /// A ring's opacity at `depth`: bright near the camera, fading into the distance, and faded in again right at
    /// the far end so wrapping rings don't pop.
    func ringOpacity(depth: Float) -> Float {
        let fadeIn = depth < 0.04 ? depth / 0.04 : 1
        return (1 - depth) * (0.35 + kick * 0.5) * fadeIn
    }

    // MARK: - Private

    private mutating func spark(count: Int, velocity: Float) {
        for _ in 0..<count {
            let side: Float = random.unit() < 0.5 ? -1 : 1
            sparks[nextSpark] = Spark(
                position: [side * (2.4 + random.unit() * 1.5), -0.5 + random.unit() * 2.5, -6 - random.unit() * 4],
                velocity: [side * random.unit() * 0.6, 0.5 + random.unit() * velocity, -6 - random.unit() * 6]
            )
            nextSpark = (nextSpark + 1) % sparks.count
        }
    }

    private mutating func placeDrifter(z: Float) -> SIMD3<Float> {
        let angle = random.unit() * .pi * 2
        let radius = 3 + random.unit() * 2.2
        return [cos(angle) * radius, 0.6 + sin(angle) * radius * 0.8, z]
    }
}

/// How the tunnel eases, as rates per second so every frame rate looks the same. tunnel.ts eased some things by a
/// fixed fraction per frame, which assumed 60 Hz; those are converted here.
enum Easing {
    /// The kick's glow dies away at e^-6 per second.
    static let kickDecayPerSecond: Double = 6
    /// A new section's colour comes in over about a second.
    static let tintFollowPerSecond: Double = 3
    /// Energy eased 15% of the way per 60 Hz frame: -ln(0.85) × 60 per second.
    static let energyFollowPerSecond: Double = -log(0.85) * 60
    /// Blocks far down the lane shrank 3% per 60 Hz frame: -ln(0.97) × 60 per second.
    static let farBlockShrinkPerSecond: Double = -log(0.97) * 60

    static func decay(_ value: Float, dt: Double, ratePerSecond: Double) -> Float {
        value * Float(exp(-dt * ratePerSecond))
    }

    /// Move `value` toward `target`, covering the same share of the gap per second whatever the frame rate.
    static func follow(_ value: Float, toward target: Float, dt: Double, ratePerSecond: Double) -> Float {
        value + (target - value) * Float(1 - exp(-dt * ratePerSecond))
    }

    static func follow(_ value: SIMD3<Float>, toward target: SIMD3<Float>, dt: Double, ratePerSecond: Double) -> SIMD3<Float> {
        value + (target - value) * Float(1 - exp(-dt * ratePerSecond))
    }
}
