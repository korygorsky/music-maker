import LumoraCore
import simd
import Testing
@testable import LumoraVisuals

/// A change on its way is seen coming: its new notes are ghosts from the bar it lands on, solid once it lands. And
/// the pitch being sung leaves a trail.
struct GhostTests {
    static let before = Score(song: HighwayTests.song(.drums, .bass))
    static let after = Score(song: HighwayTests.song(.drums, .bass, .arp))

    static func road(waitingAt step: Int?, at position: Double = 3) -> Highway {
        var road = Highway()
        road.show(before, .now)
        road.show(after, .waiting(step: step))
        road.move(to: position)
        return road
    }

    @Test func `what a waiting change adds is a ghost from its bar line; what plays already is not`() {
        let road = Self.road(waitingAt: 64)
        let ghosts = road.marks.filter(\.isComing)
        #expect(ghosts.count > 8)
        #expect(ghosts.allSatisfy { $0.trackID == "arp" && $0.start >= 63.5 })
        // The arp's notes from that bar on, each of them, and nothing of it before.
        #expect(ghosts.map(\.start).sorted() == HighwayTests.starts(Self.after, 64..<(16 * 9), part: "arp").sorted())
        #expect(!road.marks.contains { $0.trackID == "arp" && !$0.isComing })
        #expect(road.marks.filter { $0.trackID != "arp" }.allSatisfy { !$0.isComing })
        #expect(road.landingStep == 64)
    }

    @Test func `a part that changes what it plays is a ghost where it differs`() {
        var song = HighwayTests.song(.drums, .bass)
        song.tracks[1].pattern = .walking
        var road = Highway()
        road.show(Self.before, .now)
        road.show(Score(song: song), .waiting(step: 32))
        road.move(to: 3)
        let bass = road.marks.filter { $0.trackID == "bass" && $0.start >= 31.5 }
        #expect(bass.contains { $0.isComing })
        #expect(road.marks.filter { $0.trackID == "drums" }.allSatisfy { !$0.isComing })
        #expect(road.marks.filter { $0.start < 31.5 }.allSatisfy { !$0.isComing })
    }

    @Test func `a sung pitch sits across the road as the same note sits across its lane`() {
        #expect(Highway.across(pitch: 57) == Highway.across(pitch: 81) && Highway.across(pitch: 57.5) > Highway.across(pitch: 57))
        let road = HighwayTests.road(Score(song: HighwayTests.song(.bass)), at: 3)
        let midis = Score(song: HighwayTests.song(.bass)).notes(in: 0..<16).compactMap { note -> Int? in
            if case .note(let played) = note.event { played.midis.first } else { nil }
        }
        #expect(!midis.isEmpty && road.marks.prefix(midis.count).map(\.across) == midis.map { Highway.across(pitch: Double($0)) })
    }

    @Test func `a ghost that reaches the line before its landing is told still strikes: it is sounding`() {
        var simulation = TunnelSimulation(seed: 1)
        let drums = Score(song: HighwayTests.song(.drums))
        simulation.advance(taking: HighwayTests.frame(at: 60, showing: [(Self.before, .now), (Score(song: HighwayTests.song(.bass)), .now), (drums, .waiting(step: 64))]), dt: 1 / 60)
        simulation.advance(taking: HighwayTests.frame(at: 63.5), dt: 1 / 60)
        simulation.advance(taking: HighwayTests.frame(at: 64.2), dt: 1 / 60)
        #expect(simulation.struck.contains { $0.isComing && $0.hit == .kick } && simulation.kick > 0.5)
    }

    @Test func `once it lands its notes are solid, and a change with no bar yet shows nothing`() {
        var road = Self.road(waitingAt: 64)
        road.show(Self.after, .landed(step: 64))
        road.move(to: 3)
        #expect(road.marks.contains { $0.trackID == "arp" } && road.marks.allSatisfy { !$0.isComing })
        #expect(road.landingStep == nil)
        let unknown = Self.road(waitingAt: nil)
        #expect(!unknown.marks.contains { $0.trackID == "arp" } && unknown.landingStep == nil)
    }

    @Test func `a ghost is drawn fainter and see-through, and a line marks where it lands`() throws {
        let road = Self.road(waitingAt: 64)
        let ghost = try #require(road.marks.first { $0.isComing })
        var solid = ghost
        solid.isComing = false
        var (drawnGhost, drawnSolid, line): ([SolidInstance], [SolidInstance], [SolidInstance]) = ([], [], [])
        road.solids(for: ghost, at: 3, into: &drawnGhost)
        road.solids(for: solid, at: 3, into: &drawnSolid)
        #expect(drawnGhost.count == 1 && drawnSolid.count == 1)
        #expect(drawnGhost[0].color.w < drawnSolid[0].color.w * 0.6 && drawnGhost[0].color.x < drawnSolid[0].color.x)
        #expect(drawnGhost[0].model.columns.3.x == drawnSolid[0].model.columns.3.x) // in its own lane, where it will be
        road.landingLine(at: 3, into: &line)
        #expect(line.count == 1 && abs(line[0].model.columns.3.z - Highway.z(stepsAhead: 61)) < 0.001)
        var none: [SolidInstance] = []
        HighwayTests.road(Self.before, at: 3).landingLine(at: 3, into: &none)
        road.landingLine(at: 70, into: &none) // passed
        #expect(none.isEmpty)
    }

    @Test func `the sung pitch leaves a trail that rises and fades, and stops growing when the singing does`() {
        var trail = VoiceTrail()
        for frame in 0..<30 { trail.advance(singing: 60 + Double(frame) * 0.1, dt: 1 / 60) }
        #expect(trail.points.count == 30 && trail.points.last == VoiceTrail.Point(age: 0, pitch: 62.9))
        var solids: [SolidInstance] = []
        trail.solids(into: &solids)
        #expect(solids.count == 30)
        // The newest is at the line, brightest; older ones are higher and fainter; higher pitch is further right.
        let (oldest, newest) = (solids[0], solids[29])
        #expect(newest.model.columns.3.z == Highway.strikeZ && newest.color.w == 1)
        #expect(oldest.model.columns.3.y > newest.model.columns.3.y && oldest.color.w < newest.color.w)
        #expect(newest.model.columns.3.x > oldest.model.columns.3.x)
        #expect(abs(newest.model.columns.3.x) <= Layout.laneWidth / 2)
        for _ in 0..<60 { trail.advance(singing: nil, dt: 1 / 60) }
        #expect(trail.points.count == 30 && trail.points.allSatisfy { $0.age >= 1 })
        for _ in 0..<40 { trail.advance(singing: nil, dt: 1 / 60) }
        #expect(trail.points.isEmpty)
        // It never holds more than it has room for.
        for _ in 0..<1000 { trail.advance(singing: 60, dt: 1 / 1000) }
        #expect(trail.points.count == VoiceTrail.capacity)
    }

    @Test func `singing reaches the picture through the input, and silence ends it`() {
        let input = TunnelInput()
        var simulation = TunnelSimulation(seed: 1)
        input.sing(57.25)
        simulation.advance(taking: input.take(dueBy: 0), dt: 1 / 60)
        simulation.advance(taking: input.take(dueBy: 0), dt: 1 / 60)
        #expect(simulation.trail.points.map(\.pitch) == [57.25, 57.25])
        input.sing(.nan)
        simulation.advance(taking: input.take(dueBy: 0), dt: 1 / 60)
        input.sing(nil)
        simulation.advance(taking: input.take(dueBy: 0), dt: 1 / 60)
        #expect(simulation.trail.points.count == 2)
        // A full trail over a full road still fits what the renderer has room for.
        input.show(HighwayTests.band)
        input.followPosition { _ in 40 }
        input.sing(60)
        for _ in 0..<400 { simulation.advance(taking: input.take(dueBy: 0), dt: 1 / 1000) }
        #expect(simulation.trail.points.count == VoiceTrail.capacity)
        var scene = SceneInstances()
        simulation.instances(into: &scene, aspect: 16 / 9, sceneSize: [1280, 720])
        #expect(scene.solids.count <= SceneInstances.maxSolids && scene.solids.count > VoiceTrail.capacity)
    }
}
