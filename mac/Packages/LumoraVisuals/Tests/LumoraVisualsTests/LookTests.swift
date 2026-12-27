import CoreGraphics
import LumoraCore
import simd
import Testing
@testable import LumoraVisuals

/// One scene, two looks: the studio's has the parts' names, chords and the bar count, and lanes that can be clicked;
/// the stage's has nothing written and more glow.
struct LookTests {
    static let aspect: Float = 16 / 9

    static func simulation(_ look: TunnelLook, muting muted: String? = nil) -> TunnelSimulation {
        var song = HighwayTests.song(.drums, .bass, .chords, .arp)
        song.tracks = song.tracks.map { track in var track = track; track.muted = track.id == muted; return track }
        let input = TunnelInput()
        input.show(Score(song: song))
        input.followPosition { _ in 20 }
        input.setLook(look)
        var simulation = TunnelSimulation(seed: 1)
        simulation.advance(taking: input.take(dueBy: 0), dt: 1 / 60)
        return simulation
    }

    static func scene(_ simulation: TunnelSimulation) -> SceneInstances {
        var scene = SceneInstances()
        simulation.instances(into: &scene, aspect: aspect, sceneSize: [1280, 720])
        return scene
    }

    /// Where a point of the road is in the picture, -1 to 1 each way.
    static func picture(of world: SIMD3<Float>, in simulation: TunnelSimulation) -> SIMD2<Float> {
        let p = simulation.viewProjection(aspect: aspect) * SIMD4(world, 1)
        return SIMD2(p.x, p.y) / p.w
    }

    @Test func `the studio names each lane, a muted part's dimly; the stage writes nothing and glows more`() {
        let studio = Self.scene(Self.simulation(.studio, muting: "bass"))
        let names = studio.labels.filter { ["Drums", "Bass", "Chords", "Arp"].contains($0.text ?? "") }
        #expect(names.map(\.text) == ["Drums", "Bass", "Chords", "Arp"])
        // Left to right in lane order, each over its own lane, this side of the line.
        let xs = names.compactMap { if case .world(let at) = $0.place { at.x } else { nil } }
        #expect(xs == xs.sorted() && xs.first == -Layout.laneWidth / 2 + Layout.laneWidth / 8)
        #expect(names.allSatisfy { if case .world(let at) = $0.place { at.z == Highway.strikeZ && at.y > Highway.roadY } else { false } })
        #expect(names[1].color.x < names[0].color.x && names[0].color.x == names[2].color.x)
        #expect(studio.labels.contains { $0.text == "bar 2 of 2" })

        let stage = Self.scene(Self.simulation(.stage))
        #expect(stage.labels.isEmpty)
        #expect(stage.uniforms.bloomStrength > studio.uniforms.bloomStrength && TunnelLook.studio.glow == 0)
        // The road itself is the same.
        #expect(stage.solids.count == Self.scene(Self.simulation(.studio)).solids.count)
    }

    @Test func `the part that's pointed at has its name stand out, and the others step back`() {
        func names(pointing part: String?) -> [Label] {
            var simulation = Self.simulation(.studio)
            let input = TunnelInput()
            input.point(at: part)
            input.followPosition { _ in 20 }
            simulation.advance(taking: input.take(dueBy: 0), dt: 1 / 60)
            return Self.scene(simulation).labels.filter { ["Drums", "Bass", "Chords", "Arp"].contains($0.text ?? "") }
        }
        let (plain, pointed) = (names(pointing: nil), names(pointing: "bass"))
        #expect(plain.count == 4 && pointed.count == 4)
        #expect(pointed[1].height > plain[1].height && pointed[1].color == plain[1].color)
        #expect(pointed[0].height == plain[0].height && pointed[0].color.x < plain[0].color.x)
        // Pointing at a part that isn't there changes nothing but the others' brightness; letting go puts it all back.
        #expect(names(pointing: nil).map(\.height) == plain.map(\.height))
    }

    @Test func `a click on a lane is that part, from the line to a few bars on`() {
        let simulation = Self.simulation(.studio)
        let lanes = simulation.highway.lanes
        #expect(lanes == ["drums", "bass", "chords", "arp"])
        for (lane, part) in lanes.enumerated() {
            let (left, width) = simulation.highway.edges(ofLane: lane)
            let far = Highway.z(stepsAhead: Double(Highway.clickable.bars * stepsPerBar))
            for z in [Highway.strikeZ + Highway.clickable.near * 0.9, Highway.strikeZ, (Highway.strikeZ + far) / 2, far + 0.1] {
                for across: Float in [0.1, 0.5, 0.9] {
                    let at = Self.picture(of: [left + width * across, Highway.roadY, z], in: simulation)
                    #expect(simulation.lane(at: at, aspect: Self.aspect) == part)
                }
            }
        }
    }

    @Test func `a click off the road, on the sky, or in the stage look is nobody's`() {
        let simulation = Self.simulation(.studio)
        let edge = Layout.laneWidth / 2
        for world: SIMD3<Float> in [
            [edge + 0.3, Highway.roadY, Highway.strikeZ - 5], [-edge - 0.3, Highway.roadY, Highway.strikeZ - 5],
            [0, Highway.roadY, Highway.strikeZ + Highway.clickable.near + 0.3], // under the app's footer
            [0, Highway.roadY, Highway.z(stepsAhead: Double(Highway.clickable.bars * stepsPerBar)) - 1], // too thin to pick
            [0, Highway.roadY, Highway.z(stepsAhead: Double(Highway.barsAhead * stepsPerBar)) - 5],
        ] {
            #expect(simulation.lane(at: Self.picture(of: world, in: simulation), aspect: Self.aspect) == nil)
        }
        #expect(simulation.lane(at: [0, 0.9], aspect: Self.aspect) == nil) // above the horizon
        let onTheRoad = Self.picture(of: [0.5, Highway.roadY, Highway.strikeZ - 5], in: simulation)
        #expect(simulation.lane(at: onTheRoad, aspect: Self.aspect) != nil)
        #expect(Self.simulation(.stage).lane(at: onTheRoad, aspect: Self.aspect) == nil)
        #expect(TunnelSimulation(seed: 1).lane(at: onTheRoad, aspect: Self.aspect) == nil) // no song, no lanes
    }

    @Test func `a muted part's name is dim at once, though the mute waits with another change`() {
        var song = HighwayTests.song(.drums, .bass)
        var simulation = TunnelSimulation(seed: 1)
        let before = Score(song: song)
        song.tracks = song.tracks.map { track in var track = track; track.muted = track.id == "bass"; return track }
        simulation.advance(taking: HighwayTests.frame(at: 20, showing: [(before, .now), (Score(song: song), .waiting(step: 64))]), dt: 1 / 60)
        #expect(simulation.highway.isMuted("bass") && !simulation.highway.isMuted("drums") && !simulation.highway.isMuted("nobody"))
    }

    @Test @MainActor func `a point of the view is the same point of the picture, y up`() {
        let size = CGSize(width: 1280, height: 800)
        #expect(TunnelMTKView.picturePoint(.zero, in: size) == [-1, -1])
        #expect(TunnelMTKView.picturePoint(CGPoint(x: 1280, y: 800), in: size) == [1, 1])
        #expect(TunnelMTKView.picturePoint(CGPoint(x: 640, y: 200), in: size) == [0, -0.5])
    }

    @Test func `the look is the input's, from the next frame on`() {
        let input = TunnelInput()
        var simulation = TunnelSimulation(seed: 1)
        #expect(simulation.look == .studio)
        input.setLook(.stage)
        simulation.advance(taking: input.take(dueBy: 0), dt: 1 / 60)
        #expect(simulation.look == .stage)
        input.setLook(.studio)
        simulation.advance(taking: input.take(dueBy: 0), dt: 1 / 60)
        #expect(simulation.look == .studio)
    }
}
