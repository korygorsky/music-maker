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

    /// When the first note of each part reached the line, against when it was heard.
    static func firstNotes(_ road: Road, from start: Double, step first: Int = 0) -> [(seen: Double, heard: Double)] {
        return road.rig.played.filter { $0.time >= start && $0.absStep == first }.compactMap { note in
            road.seen.first { $0.time >= start && $0.note == Road.Note(note.trackID, Double(note.absStep) + note.event.offset) }
                .map { ($0.time, note.time + road.rig.engine.masterLatency) }
        }
    }

    @Test func `the first notes reach the line as they're heard, not when play is pressed`() throws {
        let road = Road()
        road.playback.update(Self.loop, takes: [])
        try road.run(1)
        let first = Self.firstNotes(road, from: 0)
        #expect(first.count >= 2)
        // Within the frame they're heard in, not the frame the song started in.
        for note in first { #expect(note.seen >= note.heard - 0.001 && note.seen <= note.heard + 1.0 / 60 + 0.001) }
        #expect(try #require(first.first).heard > 2.0 / 60)
        // And after a jump.
        road.playback.playFromTheTop()
        let from = road.now
        try road.run(1)
        let again = Self.firstNotes(road, from: from)
        #expect(again.count >= 2)
        for note in again { #expect(note.seen >= note.heard - 0.001 && note.seen <= note.heard + 1.0 / 60 + 0.001) }
    }

    @Test func `a jump into the middle of the song strikes only what is heard after it`() throws {
        let road = Road()
        road.playback.update(Self.loop, takes: [])
        try road.run(2)
        road.rig.engine.seek(toStep: 64)
        let from = road.now
        try road.run(2)
        // Nothing from before the step it jumped to: those were never heard.
        let after = road.seen.filter { $0.time >= from }
        #expect(after.count > 10 && after.allSatisfy { $0.note.step >= 63_900 })
        let first = Self.firstNotes(road, from: from, step: 64)
        #expect(first.count >= 2)
        for note in first { #expect(note.seen >= note.heard - 0.001 && note.seen <= note.heard + 1.0 / 60 + 0.001) }
    }

    @Test func `the heard position is never far before where the song starts, whatever the clock reads`() throws {
        let road = Road()
        road.rig.engine.pictureTrim = 0.2
        road.playback.update(Self.loop, takes: [])
        try road.run(1)
        let step = 60 / road.rig.engine.bpm / 4
        // A moment long before play was pressed, as a device change leaves the clock reading for an instant.
        let longBefore = try #require(road.rig.engine.heardPosition(atHost: -600))
        #expect(longBefore < 0 && longBefore > -(0.05 + 0.2 + road.rig.engine.masterLatency) / step - 0.01)
        // And the road takes any position at all.
        var highway = Highway()
        highway.show(Score(song: Self.loop), .now)
        highway.move(to: -5000)
        #expect(highway.marks.allSatisfy { $0.start < 16 } && highway.whereabouts(at: -5000) == nil)
    }

    @Test func `a correction for a device that's later than it says moves the whole road later by that much`() throws {
        let road = Road()
        road.rig.engine.pictureTrim = 0.2
        road.playback.update(Self.loop, takes: [])
        try road.run(3)
        let late = road.seen.compactMap { seen in
            road.rig.played.first { Road.Note($0.trackID, Double($0.absStep) + $0.event.offset) == seen.note }
                .map { seen.time - ($0.time + road.rig.engine.masterLatency) }
        }
        #expect(late.count > 20)
        #expect(late.allSatisfy { $0 >= 0.2 - 0.001 && $0 <= 0.2 + 1.0 / 60 + 0.001 })
    }

    @Test func `tapping the beat as it's heard finds how late the sound is, moves the picture, and is kept`() throws {
        let road = Road()
        let store = MemoryStore()
        let lineUp = LineUp(engine: road.rig.engine, store: store)
        #expect(lineUp.trim == 0 && lineUp.label == "LINE UP")
        road.playback.update(Self.loop, takes: [])
        try road.run(1)
        // Offline a tap's moment is on the audio clock. The sound is 150 ms later than the engine believes: each
        // tap comes that long after the moment it believes the beat is heard.
        let engine = road.rig.engine
        let step = 60 / engine.bpm / 4
        func moment(ofBeat beat: Int) throws -> Double {
            road.now + (Double(beat * 4) - (try #require(engine.heardPosition(atHost: road.now)))) * step
        }
        lineUp.tap(at: try moment(ofBeat: 2) + 0.15) // off: not taken
        lineUp.toggle()
        #expect(lineUp.isOn && lineUp.taps == 0)
        for beat in 2..<10 {
            #expect(lineUp.isOn && lineUp.taps == beat - 2)
            lineUp.tap(at: try moment(ofBeat: beat) + 0.15)
        }
        #expect(!lineUp.isOn && abs(lineUp.trim - 0.15) < 0.0005 && engine.pictureTrim == lineUp.trim)
        #expect(lineUp.label == "LINE UP · +150 MS")
        lineUp.toggle()
        #expect(lineUp.label == "CANCEL · 0/8 TAPS")
        lineUp.toggle()
        // The picture now believes what the ear hears: tapped again the same way, there's nothing left to correct.
        lineUp.toggle()
        for beat in 2..<10 { lineUp.tap(at: try moment(ofBeat: beat)) }
        #expect(!lineUp.isOn && abs(lineUp.trim - 0.15) < 0.0005)
        // Kept for next time; nonsense that was kept is not used.
        #expect(abs(LineUp(engine: try AudioEngine(mode: .offline, library: nil), store: store).trim - 0.15) < 0.0005)
        try store.setValue("lots", forKey: LineUp.key)
        #expect(LineUp(engine: engine, store: store).trim == 0 && engine.pictureTrim == 0)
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
