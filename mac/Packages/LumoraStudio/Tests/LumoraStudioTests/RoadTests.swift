import LumoraAudio
import LumoraCore
import Testing
@testable import LumoraStudio
@testable import LumoraVisuals

/// The road is drawn from the score the engine plays, at the position the engine is heard at.
@MainActor
struct RoadTests {
    typealias Rig = LandingTests.Rig

    @Test func `every note is heard when the road's position reaches its step`() throws {
        let rig = try Rig()
        rig.playback.update(LandingTests.loop, takes: [])
        _ = try rig.engine.render(seconds: 6)
        let position = rig.engine.heardPosition
        #expect(rig.played.count > 60)
        for note in rig.played {
            // Offline the moment is on the audio clock: the note's time, once it's through the master chain.
            let heard = try #require(position(note.time + rig.engine.masterLatency))
            #expect(abs(heard - (Double(note.absStep) + note.event.offset)) < 0.001)
        }
    }

    @Test func `the road is shown the song at once, and a change from the bar line it lands on`() throws {
        let rig = try Rig()
        let before = LandingTests.loop
        var after = before
        after.tracks = after.tracks.map { $0.role == .bass ? $0.with { $0.pattern = .walking } : $0 }
        rig.playback.update(before, takes: [])
        var shown = rig.playback.tunnel.take(dueBy: 0).shown
        #expect(shown.count == 1 && shown[0].step == nil)
        #expect(shown[0].score.notes(in: 0..<64) == Score(song: before).notes(in: 0..<64))

        _ = try rig.engine.render(seconds: 0.7)
        rig.playback.update(after, takes: [])
        let lands = try #require(rig.engine.comingStep)
        shown = rig.playback.tunnel.take(dueBy: 0).shown
        #expect(shown.count == 1 && shown[0].step == lands)
        #expect(shown[0].score.notes(in: 0..<64) == Score(song: after).notes(in: 0..<64))

        // When it lands the engine says where, and the road is told the same step again.
        _ = try rig.engine.render(seconds: 4)
        shown = rig.playback.tunnel.take(dueBy: 0).shown
        #expect(shown.map(\.step) == [lands])
    }

    @Test func `a change held back by a take is drawn from where it lands, not where it would have`() throws {
        let rig = try Rig()
        var after = LandingTests.loop
        after.tracks = after.tracks.map { $0.role == .bass ? $0.with { $0.pattern = .walking } : $0 }
        rig.playback.update(LandingTests.loop, takes: [])
        _ = try rig.engine.render(seconds: 0.7)
        _ = rig.playback.tunnel.take(dueBy: 0)
        rig.playback.hold(true)
        rig.playback.update(after, takes: [])
        let earliest = try #require(rig.engine.comingStep)
        #expect(rig.playback.tunnel.take(dueBy: 0).shown.map(\.step) == [Int.max])
        _ = try rig.engine.render(seconds: 5)
        #expect(rig.playback.tunnel.take(dueBy: 0).shown.isEmpty)
        rig.playback.hold(false)
        _ = try rig.engine.render(seconds: 3)
        let landed = try #require(rig.playback.tunnel.take(dueBy: 0).shown.last?.step)
        #expect(landed > earliest && landed % stepsPerBar == 0)
        #expect(rig.notes(landed..<(landed + 16)) == Score(song: after).notes(in: landed..<(landed + 16)))
    }
}
