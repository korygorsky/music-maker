import simd

/// Everything drawn in one frame, rebuilt each frame into storage that keeps its capacity.
struct SceneInstances {
    /// The most of each kind `TunnelSimulation.instances(into:)` can emit; the renderer sizes its buffers by these.
    static let maxRings = Layout.ringCount + 1 + Layout.drifterCount * 2 // rings, the halo, a dot and ring per drifter
    /// Blocks, four steps per staircase, the road (its lines, and as many notes as fit: a full song of
    /// sixteenths in every lane is about two thousand), and the trail of a sung line.
    static let maxSolids = Layout.blockCapacity + Layout.drifterCount * 4 + roadSolids + VoiceTrail.capacity
    static let roadSolids = 2600
    /// Room for the most the road writes, about 50: a chord name and a gate at every bar ahead (8 each), the
    /// chord on the glass, the count's three words and its pips (`Highway.mostPips`), and a name for each lane.
    static let maxLabels = 96
    static let maxSparks = Layout.sparkCapacity

    var uniforms = FrameUniforms(
        viewProjection: matrix_identity_float4x4, time: 0, energy: 0, kick: 0, aspect: 1, sceneSize: .one,
        bloomStrength: 0
    )
    var rings: [RingInstance] = []
    var solids: [SolidInstance] = []
    var sparks: [SparkInstance] = []
    var labels: [Label] = []

    init() {
        rings.reserveCapacity(Self.maxRings)
        solids.reserveCapacity(Self.maxSolids)
        sparks.reserveCapacity(Self.maxSparks)
        labels.reserveCapacity(Self.maxLabels)
    }

    mutating func removeAll() {
        rings.removeAll(keepingCapacity: true)
        solids.removeAll(keepingCapacity: true)
        sparks.removeAll(keepingCapacity: true)
        labels.removeAll(keepingCapacity: true)
    }
}

/// How the simulation looks: ring sizes, the halo, block and staircase shapes, spark size, the camera.
extension TunnelSimulation {
    /// The unit cube scaled to a note block (tunnel.ts's `BoxGeometry(0.62, 0.14, 0.62)`).
    static let blockSize: SIMD3<Float> = [0.62, 0.14, 0.62]

    /// The camera, for a picture `aspect` times as wide as it is tall.
    func viewProjection(aspect: Float) -> float4x4 {
        .perspective(fovyRadians: Self.fieldOfViewDegrees * .pi / 180, aspect: aspect, near: 0.1, far: 400)
            * .lookAt(eye: cameraPosition, target: Self.cameraTarget, up: [0, 1, 0])
    }

    /// The part whose lane is under a point of the picture, in the studio look: x and y from -1 to 1, y up.
    func lane(at point: SIMD2<Float>, aspect: Float) -> String? {
        guard look == .studio else { return nil }
        // The point's line of sight, and where it meets the road.
        let back = viewProjection(aspect: aspect).inverse
        func world(_ depth: Float) -> SIMD3<Float> {
            let p = back * SIMD4(point.x, point.y, depth, 1)
            return SIMD3(p.x, p.y, p.z) / p.w
        }
        let (near, far) = (world(0), world(1))
        let fall = near.y - far.y
        guard fall > 0 else { return nil } // looking level or up: never reaches the road
        let along = (near.y - Highway.roadY) / fall
        guard along >= 0, along <= 1 else { return nil }
        let on = near + (far - near) * along
        return highway.lane(atX: on.x, z: on.z)
    }

    /// Writes this frame's draw lists.
    func instances(into scene: inout SceneInstances, aspect: Float, sceneSize: SIMD2<Float>) {
        scene.removeAll()
        scene.uniforms = FrameUniforms(
            viewProjection: viewProjection(aspect: aspect), time: Float(time), energy: energy, kick: kick, aspect: aspect,
            sceneSize: sceneSize, bloomStrength: bloomStrength, tint: SIMD4(tint, 1)
        )

        for (i, z) in ringZ.enumerated() {
            let depth = Self.ringDepth(z: z)
            let opacity = ringOpacity(depth: depth)
            guard opacity > 0.0005 else { continue }
            let s = 1 + kick * 0.06 * (1 - depth)
            scene.rings.append(RingInstance(
                model: .translation([0, Layout.ringY, z]) * .scale([s, s, 1]),
                color: [opacity, opacity, opacity, 0],
                innerRadius: 5.6, outerRadius: i % 3 == 0 ? 5.75 : 5.66
            ))
        }
        let haloScale = 1 + kick * 0.04
        let haloOpacity = 0.5 + kick * 0.5
        scene.rings.append(RingInstance(
            model: .translation([0, Layout.ringY, -6]) * .scale([haloScale, haloScale, 1]),
            color: [haloOpacity, haloOpacity, haloOpacity, 0],
            innerRadius: 9.6, outerRadius: 9.9
        ))

        for case let block? in blocks {
            scene.solids.append(SolidInstance(
                model: .translation(block.position) * .scale(block.scale * Self.blockSize),
                color: SIMD4(block.color, 1)
            ))
        }

        for drifter in drifters {
            let placed = float4x4.translation(drifter.position) * .rotationXYZ(drifter.rotation)
            switch drifter.look {
            case .stairs(let color):
                for step in 0..<4 {
                    let s = Float(step)
                    scene.solids.append(SolidInstance(
                        model: placed * .translation([s * 0.12, s * 0.3, 0]) * .scale([1.4 - s * 0.25, 0.28, 0.9]),
                        color: color
                    ))
                }
            case .dot:
                scene.rings.append(RingInstance(model: placed, color: [1, 1, 1, 1], innerRadius: 0, outerRadius: 0.06))
                scene.rings.append(RingInstance(
                    model: placed, color: [0.7, 0.7, 0.7, 0.7], innerRadius: 0.32, outerRadius: 0.345
                ))
            }
        }

        if !highway.isEmpty {
            let roadEnd = scene.solids.count + SceneInstances.roadSolids
            highway.lines(at: position, kick: kick, into: &scene.solids)
            highway.landingLine(at: position, into: &scene.solids)
            highway.signs(at: position, aspect: aspect, labels: &scene.labels, solids: &scene.solids)
            // The stage has nothing written on it: the gates stand, without their names.
            if look == .stage { scene.labels.removeAll(keepingCapacity: true) }
            // Past what there's room for, the furthest notes go undrawn: marks come nearest bar first.
            for mark in highway.marks where scene.solids.count <= roadEnd - Highway.solidsPerMark {
                highway.solids(for: mark, at: position, into: &scene.solids)
            }
        }
        trail.solids(into: &scene.solids)
        for case let spark? in sparks {
            scene.sparks.append(SparkInstance(position: spark.position, size: 0.05))
        }

        assert(scene.rings.count <= SceneInstances.maxRings, "more rings than SceneInstances.maxRings")
        assert(scene.solids.count <= SceneInstances.maxSolids, "more solids than SceneInstances.maxSolids")
        assert(scene.labels.count <= SceneInstances.maxLabels, "more labels than SceneInstances.maxLabels")
        assert(scene.sparks.count <= SceneInstances.maxSparks, "more sparks than SceneInstances.maxSparks")
    }
}
