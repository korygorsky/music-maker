import Foundation
import simd

/// The tunnel's moving parts, stepped on the CPU and drawn by `TunnelRenderer`. No Metal here, so it's tested
/// directly. Behaviour follows `src/visuals/tunnel.ts` closely; the differences are noted where they are.
struct TunnelSimulation {
    struct Block {
        var position: SIMD3<Float> = .zero
        var scale: SIMD3<Float> = .one
        var color: SIMD3<Float> = .zero
        var speed: Float = 0
        var alive = false
    }

    struct Spark {
        var position: SIMD3<Float> = .zero
        var velocity: SIMD3<Float> = .zero
        var alive = false
    }

    struct Drifter {
        enum Look {
            /// Stepped "staircase" blocks in a coral color (sRGB hex).
            case stairs(hex: UInt32)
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
    var energyTarget: Float = 0
    private(set) var kick: Float = 0
    private(set) var time: Double = 0

    private(set) var ringZ: [Float]
    private(set) var blocks: [Block]
    private(set) var sparks: [Spark]
    private(set) var drifters: [Drifter] = []
    private var nextBlock = 0
    private var nextSpark = 0
    private var random: SplitMix64

    init(seed: UInt64 = 1) {
        random = SplitMix64(seed: seed)
        ringZ = (0..<Layout.ringCount).map { -Float($0) * Layout.ringGap }
        blocks = Array(repeating: Block(), count: Layout.blockCapacity)
        sparks = Array(repeating: Spark(), count: Layout.sparkCapacity)
        for i in 0..<Layout.drifterCount {
            let still = i % 2 == 1
            var drifter = Drifter(look: still ? .dot : .stairs(hex: i % 4 == 0 ? 0xFF5A4E : 0xFF8A5C))
            if !still {
                drifter.spin = [random.unit() * 0.4, random.unit() * 0.6, random.unit() * 0.3]
            }
            drifter.position = placeDrifter(z: -random.unit() * -Layout.far)
            drifters.append(drifter)
        }
    }

    var bloomStrength: Float {
        0.55 + energy * 0.4 + kick * 0.25
    }

    mutating func setTempo(_ bpm: Double) {
        self.bpm = min(max(bpm, 20), 400)
    }

    mutating func apply(_ note: PlayedNote) {
        switch NoteMapping.effect(of: note, bpm: bpm) {
        case .kick(let strength):
            kick = max(kick, strength)
        case .sparks(let count, let velocity):
            spark(count: count, velocity: velocity)
        case .blocks(let spawns):
            for spawn in spawns {
                blocks[nextBlock] = Block(
                    position: spawn.position, scale: spawn.scale, color: spawn.color, speed: spawn.speed, alive: true
                )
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
        energy = Easing.follow(energy, toward: energyTarget, dt: dt, ratePerSecond: Easing.energyFollowPerSecond)
        let travel = Float(bpm / 60) * Layout.ringGap * 0.5 * fdt

        for i in ringZ.indices {
            ringZ[i] += travel
            if ringZ[i] > 2 { ringZ[i] += Layout.far }
        }

        let shrink = Easing.shrink(dt: dt)
        for i in blocks.indices where blocks[i].alive {
            blocks[i].position.z -= blocks[i].speed * fdt
            let depth = (Layout.spawnZ - blocks[i].position.z) / Layout.blockRun
            if depth > 0.6 { blocks[i].scale *= shrink }
            if depth > 1 { blocks[i].alive = false }
        }

        for i in drifters.indices {
            drifters[i].position.z += travel * 0.6
            drifters[i].rotation += drifters[i].spin * fdt
            if drifters[i].position.z > -1.5 {
                drifters[i].position = placeDrifter(z: Layout.far * 0.8)
            }
        }

        for i in sparks.indices where sparks[i].alive {
            sparks[i].position += sparks[i].velocity * fdt
            sparks[i].velocity.y -= 1.5 * fdt
            if sparks[i].position.z < -60 { sparks[i].alive = false }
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

    /// A ring's opacity at depth `z`: bright near the camera, fading into the distance, and faded in again right at
    /// the far end so wrapping rings don't pop.
    func ringOpacity(z: Float) -> Float {
        let depth = min(max(-z / -Layout.far, 0), 1)
        let fadeIn = depth < 0.04 ? depth / 0.04 : 1
        return (1 - depth) * (0.35 + kick * 0.5) * fadeIn
    }

    /// Writes this frame's draw lists.
    func instances(into scene: inout SceneInstances, aspect: Float, sceneSize: SIMD2<Float>) {
        scene.removeAll()
        let projection = float4x4.perspective(
            fovyRadians: Self.fieldOfViewDegrees * .pi / 180, aspect: aspect, near: 0.1, far: 400
        )
        let view = float4x4.lookAt(eye: cameraPosition, target: Self.cameraTarget, up: [0, 1, 0])
        scene.uniforms = FrameUniforms(
            viewProjection: projection * view,
            params: [Float(time), energy, kick, aspect],
            viewport: [sceneSize.x, sceneSize.y, bloomStrength, 0]
        )

        for (i, z) in ringZ.enumerated() {
            let depth = min(max(-z / -Layout.far, 0), 1)
            let s = 1 + kick * 0.06 * (1 - depth)
            let opacity = ringOpacity(z: z)
            guard opacity > 0.0005 else { continue }
            scene.rings.append(RingInstance(
                model: .translation([0, Layout.ringY, z]) * .scale([s, s, 1]),
                color: [opacity, opacity, opacity, 0],
                radii: [5.6, i % 3 == 0 ? 5.75 : 5.66, 0, 0]
            ))
        }
        let haloScale = 1 + kick * 0.04
        let haloOpacity = 0.5 + kick * 0.5
        scene.rings.append(RingInstance(
            model: .translation([0, Layout.ringY, -6]) * .scale([haloScale, haloScale, 1]),
            color: [haloOpacity, haloOpacity, haloOpacity, 0],
            radii: [9.6, 9.9, 0, 0]
        ))

        for block in blocks where block.alive {
            scene.solids.append(SolidInstance(
                model: .translation(block.position) * .scale(block.scale * SIMD3(0.62, 0.14, 0.62)),
                color: SIMD4(block.color, 1)
            ))
        }

        for drifter in drifters {
            let placed = float4x4.translation(drifter.position) * .rotationXYZ(drifter.rotation)
            switch drifter.look {
            case .stairs(let hex):
                let opacity: Float = 0.85
                let color = SIMD4(NoteMapping.linear(fromHex: hex) * opacity, opacity)
                for step in 0..<4 {
                    let s = Float(step)
                    scene.solids.append(SolidInstance(
                        model: placed * .translation([s * 0.12, s * 0.3, 0]) * .scale([1.4 - s * 0.25, 0.28, 0.9]),
                        color: color
                    ))
                }
            case .dot:
                scene.rings.append(RingInstance(model: placed, color: [1, 1, 1, 1], radii: [0, 0.06, 0, 0]))
                scene.rings.append(RingInstance(model: placed, color: [0.7, 0.7, 0.7, 0.7], radii: [0.32, 0.345, 0, 0]))
            }
        }

        for spark in sparks where spark.alive {
            scene.sparks.append(SparkInstance(position: SIMD4(spark.position, 0.05)))
        }
    }

    // MARK: - Private

    private mutating func spark(count: Int, velocity: Float) {
        for _ in 0..<count {
            let side: Float = random.unit() < 0.5 ? -1 : 1
            sparks[nextSpark] = Spark(
                position: [side * (2.4 + random.unit() * 1.5), -0.5 + random.unit() * 2.5, -6 - random.unit() * 4],
                velocity: [side * random.unit() * 0.6, 0.5 + random.unit() * velocity, -6 - random.unit() * 6],
                alive: true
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
