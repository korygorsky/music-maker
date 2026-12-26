import LumoraAudio
import LumoraCore
import Testing
@testable import LumoraStudio
@testable import LumoraVisuals

/// The road is drawn from the score the engine plays, at the position the engine is heard at: whatever is done
/// to the song, the notes that reach the road's line are the notes heard then.
@MainActor
struct RoadTests {
    /// An offline engine playing through `Playback`, with the tunnel's simulation fed a frame every sixtieth of
    /// a second of sound, as the view would feed it.
    @MainActor
    final class Road {
        struct Note: Hashable, CustomStringConvertible {
            var part: String
            var step: Int // thousandths of a step
            init(_ part: String, _ step: Double) { (self.part, self.step) = (part, Int((step * 1000).rounded())) }
            var description: String { "\(part)@\(Double(step) / 1000)" }
        }

        let rig = try! LandingTests.Rig()
        var simulation = TunnelSimulation(seed: 1)
        /// Every mark that reached the line, with the time of the frame it did in.
        var seen: [(time: Double, note: Note)] = []
        var playback: Playback { rig.playback }
        var now: Double { rig.engine.now }

        func run(_ seconds: Double) throws {
            for _ in 0..<Int((seconds * 60).rounded()) {
                _ = try rig.engine.render(seconds: 1.0 / 60)
                // Offline the frame's moment is on the audio clock.
                simulation.advance(taking: playback.tunnel.take(dueBy: now), dt: 1.0 / 60)
                seen += simulation.struck.map { (now, Note($0.trackID, $0.start)) }
            }
        }

        /// The notes the engine queued that are heard in a stretch of time.
        func heard(_ times: ClosedRange<Double>) -> Set<Note> {
            Set(rig.played.filter { times.contains($0.time + rig.engine.masterLatency) }
                .map { Note($0.trackID, Double($0.absStep) + $0.event.offset) })
        }

        func seen(_ times: ClosedRange<Double>) -> Set<Note> { Set(seen.filter { times.contains($0.time) }.map(\.note)) }

        /// Over a stretch of time, what reached the line is what was heard: nothing more and nothing missing. A
        /// frame is a sixtieth of a second, so each side is given that much room at the ends.
        func expectSeenIsHeard(_ times: ClosedRange<Double>, sourceLocation: SourceLocation = #_sourceLocation) {
            let inner = (times.lowerBound + 0.05)...(times.upperBound - 0.05)
            let (notSeen, notHeard) = (heard(inner).subtracting(seen(times)), seen(inner).subtracting(heard(times)))
            #expect(heard(inner).count > 20, sourceLocation: sourceLocation)
            #expect(notSeen.isEmpty, "heard but never reached the line: \(notSeen.sorted { $0.step < $1.step }.prefix(8))", sourceLocation: sourceLocation)
            #expect(notHeard.isEmpty, "reached the line but not heard: \(notHeard.sorted { $0.step < $1.step }.prefix(8))", sourceLocation: sourceLocation)
        }
    }

    static let loop = LandingTests.loop
    /// The same song with another bass line, and with the bass gone.
    static func loop(_ change: (inout Song) -> Void) -> Song {
        var song = loop
        change(&song)
        return song
    }

    static func bass(_ pattern: Pattern) -> Song {
        loop { $0.tracks = $0.tracks.map { $0.role == .bass ? $0.with { $0.pattern = pattern } : $0 } }
    }

    static let walking = bass(.walking)
    static let offbeat = bass(.offbeat)
    static let noBass = loop { $0.tracks.removeAll { $0.role == .bass } }

    @Test func `every note is heard when the road's position reaches its step`() throws {
        let rig = try LandingTests.Rig()
        rig.playback.update(Self.loop, takes: [])
        _ = try rig.engine.render(seconds: 6)
        #expect(rig.played.count > 60)
        for note in rig.played {
            // Offline the moment is on the audio clock: the note's time, once it's through the master chain.
            let heard = try #require(rig.engine.heardPosition(atHost: note.time + rig.engine.masterLatency))
            #expect(abs(heard - (Double(note.absStep) + note.event.offset)) < 0.001)
        }
    }

    @Test func `a change comes onto the road at the bar line it's heard from`() throws {
        let road = Road()
        road.playback.update(Self.loop, takes: [])
        try road.run(0.7)
        road.playback.update(Self.walking, takes: [])
        let lands = try #require(road.rig.engine.comingStep)
        // It's on the road ahead, from its bar line, before it's heard.
        try road.run(0.1)
        let ahead = road.simulation.highway.marks.filter { $0.trackID == "bass" && $0.start > Double(lands) - 0.5 }.map(\.start)
        #expect(road.simulation.position < Double(lands))
        #expect(ahead.prefix(4) == Score(song: Self.walking).notes(in: lands..<(lands + 32)).filter { $0.trackID == "bass" }.map { Double($0.step) + $0.event.offset }.prefix(4))
        try road.run(5)
        road.expectSeenIsHeard(0...road.now)
        #expect(Score(song: Self.loop).notes(in: lands..<(lands + 32)) != Score(song: Self.walking).notes(in: lands..<(lands + 32)))
    }

    @Test func `a song started again from the top is drawn from the top`() throws {
        let road = Road()
        road.playback.update(Self.loop, takes: [])
        try road.run(5)
        road.playback.update(Self.walking, takes: [])
        road.playback.playFromTheTop()
        let from = road.now
        try road.run(4)
        road.expectSeenIsHeard((from + 0.2)...road.now)
    }

    @Test func `a jump back brings what was waiting with it`() throws {
        let road = Road()
        road.playback.update(Self.loop, takes: [])
        try road.run(5)
        road.playback.update(Self.walking, takes: [])
        road.rig.engine.seek(toStep: 0)
        let from = road.now
        try road.run(4)
        road.expectSeenIsHeard((from + 0.2)...road.now)
        // And a jump with nothing waiting, after a change has landed: the road has no old song left on it.
        road.playback.update(Self.offbeat, takes: [])
        try road.run(3)
        road.rig.engine.seek(toStep: 0)
        let again = road.now
        try road.run(3)
        road.expectSeenIsHeard((again + 0.2)...road.now)
    }

    @Test func `a take holds a waiting change off the road until it lands`() throws {
        let road = Road()
        road.playback.update(Self.loop, takes: [])
        try road.run(0.7)
        road.playback.update(Self.walking, takes: [])
        road.playback.hold(true)
        try road.run(4)
        road.playback.update(Self.offbeat, takes: []) // and one asked for during the take
        try road.run(2)
        #expect(road.rig.engine.comingStep != nil)
        road.playback.hold(false)
        try road.run(4)
        #expect(road.rig.engine.comingStep == nil)
        road.expectSeenIsHeard(0...road.now)
    }

    @Test func `a second change straight after the first lands doesn't take the first off the road`() throws {
        let road = Road()
        road.playback.update(Self.loop, takes: [])
        try road.run(0.7)
        road.playback.update(Self.walking, takes: [])
        let lands = try #require(road.rig.engine.comingStep)
        // The moment the clock has it, which is before its bar line is heard.
        while road.rig.engine.comingStep != nil { try road.run(1.0 / 60) }
        #expect(road.simulation.position < Double(lands))
        road.playback.update(Self.offbeat, takes: [])
        try road.run(6)
        road.expectSeenIsHeard(0...road.now)
    }

    @Test func `a part that leaves gives up its lane and the others close up`() throws {
        let road = Road()
        road.playback.update(Self.loop, takes: [])
        try road.run(0.7)
        #expect(road.simulation.highway.lanes == Self.loop.tracks.map(\.id))
        road.playback.update(Self.noBass, takes: [])
        try road.run(1)
        // While both songs are on the road, every mark sits inside its own part's lane.
        let highway = road.simulation.highway
        let width = Layout.laneWidth / Float(highway.lanes.count)
        for mark in highway.marks {
            let lane = try #require(highway.lanes.firstIndex(of: mark.trackID))
            let (x, w) = try #require(highway.place(mark))
            let left = -Layout.laneWidth / 2 + width * Float(lane)
            #expect(x - w / 2 >= left - 0.001 && x + w / 2 <= left + width + 0.001)
        }
        try road.run(22) // until the last bar with a bass in it is well behind
        #expect(road.simulation.highway.lanes == Self.noBass.tracks.map(\.id))
        road.expectSeenIsHeard(0...road.now)
    }

    @Test func `a song emptied, and touched again before the bar line, leaves the road when it leaves the air`() throws {
        let road = Road()
        road.playback.update(Self.loop, takes: [])
        try road.run(0.7)
        let empty = Self.loop { $0.tracks = [] }
        road.playback.update(empty, takes: []) // waits for the bar line
        road.playback.update(empty, takes: []) // nothing left to wait for: silent at once
        let from = road.now
        try road.run(3)
        let unheard = road.seen((from + 0.1)...road.now).subtracting(road.heard(from...road.now))
        #expect(unheard.isEmpty, "reached the line but not heard: \(unheard.prefix(8))")
        #expect(road.simulation.highway.coming == nil)
    }

    @Test func `a level change alone leaves the road alone, and a mute takes its notes off`() throws {
        let road = Road()
        road.playback.update(Self.loop, takes: [])
        try road.run(1)
        road.playback.update(Self.loop { $0.tracks[0].volume = 0.3 }, takes: [])
        #expect(road.playback.tunnel.take(dueBy: road.now).shown.isEmpty)
        road.playback.update(Self.loop { $0.tracks[0].muted = true }, takes: [])
        try road.run(3)
        #expect(!road.simulation.highway.marks.contains { $0.trackID == Self.loop.tracks[0].id })
        road.expectSeenIsHeard(1.2...road.now)
    }
}
