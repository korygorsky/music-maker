import LumoraCore
import Testing
@testable import LumoraVisuals

/// The road is laid out from which score plays from which step, and the song's position.
struct HighwayTests {
    static func song(_ roles: Role..., chordBars: Int = 1) -> Song {
        Song(bpm: 120, key: "C minor", style: "disco",
             progression: [ChordSlot(chord: "Cm", bars: chordBars), ChordSlot(chord: "Fm", bars: chordBars)],
             tracks: roles.map { Track($0) }, playing: true)
    }

    static let band = Score(song: song(.drums, .bass, .chords, .arp))

    static func road(_ score: Score, at position: Double = 0) -> Highway {
        var road = Highway()
        road.show(score, .now)
        road.move(to: position)
        return road
    }

    static func frame(at position: Double?, showing shown: [(score: Score, arrival: Arrival)] = []) -> TunnelInput.Frame {
        TunnelInput.Frame(notes: [], bpm: 120, energy: 0, position: position, shown: shown)
    }

    /// Where the score says each note of some parts starts, a chord once per note drawn.
    static func starts(_ score: Score, _ steps: Range<Int>, part: String? = nil) -> [Double] {
        score.notes(in: steps).filter { part == nil || $0.trackID == part }.flatMap { note -> [Double] in
            let count = if case .note(let played) = note.event { min(played.midis.count, Highway.chordNotes) } else { 1 }
            return Array(repeating: Double(note.step) + note.event.offset, count: count)
        }.sorted()
    }

    @Test func `the road holds the score's notes around the line, each where it sounds`() {
        let road = Self.road(Self.band, at: 40.5) // in bar 2
        let steps = 0..<((2 + Highway.barsAhead + 1) * 16)
        #expect(road.marks.count > 200)
        #expect(road.marks.map(\.start).sorted() == Self.starts(Self.band, steps))
        #expect(Set(road.marks.map(\.role)) == [.drums, .bass, .chords, .arp])
        // Further on, the bars far behind are let go.
        let later = Self.road(Self.band, at: 16 * 20 + 3)
        #expect(later.marks.map(\.start).sorted() == Self.starts(Self.band, ((20 - Highway.barsBehind) * 16)..<((20 + Highway.barsAhead + 1) * 16)))
    }

    @Test func `a note is drawn its distance ahead and meets the line as the position reaches it`() throws {
        let road = Self.road(Self.band)
        let mark = try #require(road.marks.first { $0.role == .bass && $0.start > 20 })
        for ahead in [12.0, 3.25, 0.5, 0] {
            var solids: [SolidInstance] = []
            road.solids(for: mark, at: mark.start - ahead, into: &solids)
            let bar = try #require(solids.first)
            // The model's translation is the bar's middle; its near end is half its length toward the line.
            let near = bar.model.columns.3.z + bar.model.columns.2.z / 2
            #expect(abs(near - (Highway.strikeZ - Float(ahead) * Highway.unitsPerStep)) < 0.0001)
            #expect(solids.count == (ahead == 0 ? 2 : 1)) // at the line it flares
        }
        // Half sounded, half of it is left, still ending on the line; once it has sounded it's gone.
        var half: [SolidInstance] = [], after: [SolidInstance] = []
        road.solids(for: mark, at: mark.start + mark.length / 2, into: &half)
        #expect(abs(half[0].model.columns.2.z - Float(mark.length / 2) * 0.92) < 0.0001)
        #expect(abs(half[0].model.columns.3.z + half[0].model.columns.2.z / 2 - Highway.strikeZ) < 0.0001)
        road.solids(for: mark, at: mark.start + mark.length, into: &after)
        #expect(after.isEmpty)
    }

    @Test func `a chord held for bars stays on the road until it ends, and a jump into it finds it`() throws {
        let held = Score(song: Self.song(.pad, chordBars: 4))
        let long = try #require(Self.road(held).marks.first { $0.length > 40 })
        #expect(long.start < 1)
        // Arriving in its last bar, with no frames before: it began three bars back and is still sounding.
        let road = Self.road(held, at: long.start + long.length - 5)
        var solids: [SolidInstance] = []
        for mark in road.marks where mark.start == long.start { road.solids(for: mark, at: long.start + long.length - 5, into: &solids) }
        #expect(!solids.isEmpty)
        #expect(abs(solids[0].model.columns.2.z - 5 * 0.92) < 0.001)
    }

    @Test func `each lane keeps its place across the road, in the song's order`() throws {
        let road = Self.road(Self.band)
        #expect(road.lanes == ["drums", "bass", "chords", "arp"])
        let width = Layout.laneWidth / 4
        for (lane, id) in road.lanes.enumerated() {
            let left = -Layout.laneWidth / 2 + width * Float(lane)
            let marks = road.marks.filter { $0.trackID == id }
            #expect(!marks.isEmpty)
            for mark in marks {
                let (x, w) = try #require(road.place(mark))
                #expect(x - w / 2 >= left - 0.001 && x + w / 2 <= left + width + 0.001)
            }
        }
    }

    @Test func `every kick pulses the tunnel in the frame the position crosses it, and no other`() {
        var simulation = TunnelSimulation(seed: 1)
        let stepsPerFrame = 120.0 / 60 * 4 / 60
        // Worked out from the score, not from the road: the frames a kick's start falls in.
        let kicks = Self.band.notes(in: 0..<80).filter { if case .hit(let hit) = $0.event { hit.hit == .kick } else { false } }
            .map { Double($0.step) + $0.event.offset }
        #expect(kicks.count >= 16)
        var pulsed: [Int] = []
        simulation.advance(taking: Self.frame(at: nil, showing: [(Self.band, .now)]), dt: 1 / 60)
        for frame in 0..<(60 * 8) {
            let before = simulation.kick
            simulation.advance(taking: Self.frame(at: Double(frame) * stepsPerFrame), dt: 1 / 60)
            // A pulse is set and then decays within the same frame; without one it only decays.
            if simulation.kick > before * 0.99 { pulsed.append(frame) }
        }
        let due = kicks.map { Int(($0 / stepsPerFrame).rounded(.up)) }.filter { $0 < 60 * 8 }
        #expect(pulsed == due)
    }

    @Test func `a hit right where the song starts or lands fires, and a jump fires nothing it passed over`() {
        var onTheBeat = Self.song(.drums)
        onTheBeat.tracks[0].humanize = 0
        let exact = Score(song: onTheBeat)
        #expect(exact.notes(in: 0..<1).contains { $0.event.offset == 0 })
        var simulation = TunnelSimulation(seed: 1)
        simulation.advance(taking: Self.frame(at: nil, showing: [(exact, .now)]), dt: 1 / 60)
        #expect(simulation.kick == 0)
        simulation.advance(taking: Self.frame(at: 0), dt: 1 / 60) // play: the kick on step 0
        #expect(simulation.kick > 0.5)
        for _ in 0..<60 { simulation.advance(taking: Self.frame(at: nil), dt: 1 / 60) }
        #expect(simulation.position == 0 && simulation.kick < 0.01) // stopped: the road stays, nothing fires
        simulation.advance(taking: Self.frame(at: 0.1), dt: 1 / 60)
        for _ in 0..<60 { simulation.advance(taking: Self.frame(at: 0.2), dt: 1 / 60) }
        let quiet = simulation.kick
        simulation.advance(taking: Self.frame(at: 70.5), dt: 1 / 60) // forward past four bars of kicks, between beats
        #expect(simulation.kick <= quiet && simulation.position == 70.5)
        simulation.advance(taking: Self.frame(at: 32), dt: 1 / 60) // back, onto a kick
        #expect(simulation.kick > 0.5 && simulation.position == 32)
        // The clock reading a hair early doesn't take the road back or fire the kick again.
        for _ in 0..<30 { simulation.advance(taking: Self.frame(at: 32.2), dt: 1 / 60) }
        let settled = simulation.kick
        simulation.advance(taking: Self.frame(at: 31.9), dt: 1 / 60)
        #expect(simulation.position == 32.2 && simulation.kick <= settled)
    }

    @Test func `a change waiting is drawn from its bar line, and one nobody knows the bar of isn't drawn`() {
        let after = Score(song: Self.song(.drums, .bass, .chords, .arp, .pad))
        var road = Self.road(Self.band, at: 40)
        road.show(after, .waiting(step: 64))
        road.move(to: 40)
        #expect(road.lanes == ["drums", "bass", "chords", "arp", "pad"])
        let pad = road.marks.filter { $0.trackID == "pad" }.map(\.start)
        #expect(pad == Self.starts(after, 64..<((2 + Highway.barsAhead + 1) * 16), part: "pad") && !pad.isEmpty)

        road.show(after, .waiting(step: nil)) // a take began
        road.move(to: 40)
        #expect(road.lanes == ["drums", "bass", "chords", "arp"] && !road.marks.contains { $0.trackID == "pad" })

        road.show(after, .landed(step: 80)) // and it landed later than first thought
        road.move(to: 70)
        #expect(road.coming == nil)
        #expect(road.marks.filter { $0.trackID == "pad" }.map(\.start) == Self.starts(after, 80..<((4 + Highway.barsAhead + 1) * 16), part: "pad"))
    }

    @Test func `a change that landed but isn't heard yet stays when another starts waiting`() {
        let first = Score(song: Self.song(.drums, .bass, .chords, .arp, .pad))
        let second = Score(song: Self.song(.drums, .chords))
        var road = Self.road(Self.band, at: 12)
        road.show(first, .waiting(step: 16))
        road.show(first, .landed(step: 16))
        road.show(second, .waiting(step: 32))
        road.move(to: 12)
        // A note can be pushed a hair early, so a bar's notes are those nearest its steps.
        func parts(_ bar: Int) -> Set<String> { Set(road.marks.filter { Int(($0.start + 0.5) / 16) == bar }.map(\.trackID)) }
        #expect(parts(0) == ["drums", "bass", "chords", "arp"])
        #expect(parts(1) == ["drums", "bass", "chords", "arp", "pad"])
        #expect(parts(2) == ["drums", "chords"])
        // Started again or jumped: the newest plays everywhere, and nothing older is left on the road.
        road.show(second, .now)
        road.move(to: 0)
        #expect(Set(road.marks.map(\.trackID)) == ["drums", "chords"] && road.lanes == ["drums", "chords"])
    }

    @Test func `when a part leaves, every note is placed by the lanes as they are now`() throws {
        let fewer = Score(song: Self.song(.drums, .chords, .arp))
        var road = Self.road(Self.band, at: 60)
        road.show(fewer, .landed(step: 64))
        road.move(to: 64.5)
        // Both songs are on the road, so the bass keeps its lane and nothing overlaps.
        #expect(road.lanes == ["drums", "bass", "chords", "arp"])
        road.move(to: Double((4 + Highway.barsBehind + 1) * 16)) // the old song has left the road
        #expect(road.lanes == ["drums", "chords", "arp"])
        let width = Layout.laneWidth / 3
        for mark in road.marks {
            let lane = try #require(road.lanes.firstIndex(of: mark.trackID))
            let (x, w) = try #require(road.place(mark))
            let left = -Layout.laneWidth / 2 + width * Float(lane)
            #expect(x - w / 2 >= left - 0.001 && x + w / 2 <= left + width + 0.001)
        }
    }

    @Test func `past what the renderer has room for, the road is cut short and nothing overflows`() {
        let busy = Score(song: Self.song(.drums, .perc, .bass, .chords, .keys, .pad, .arp, .lead))
        var simulation = TunnelSimulation(seed: 1)
        simulation.advance(taking: Self.frame(at: 3, showing: [(busy, .now)]), dt: 1 / 60)
        var scene = SceneInstances()
        simulation.instances(into: &scene, aspect: 16 / 9, sceneSize: [1280, 720])
        #expect(scene.solids.count > 200 && scene.solids.count <= SceneInstances.maxSolids)
        // More notes than there is room for: fill the pool as the scene does, with a road of nothing but one note.
        let highway = simulation.highway
        var solids: [SolidInstance] = []
        let mark = highway.marks[0]
        let room = SceneInstances.roadSolids
        for _ in 0..<(room * 2) where solids.count <= room - Highway.solidsPerMark {
            highway.solids(for: mark, at: mark.start, into: &solids)
        }
        #expect(solids.count == room)
    }

    @Test func `the same score at the same position is the same frame`() throws {
        func frame() throws -> [UInt8] {
            let tunnel = try TunnelOffscreen(seed: 3)
            tunnel.input.show(Self.band)
            tunnel.input.followPosition { $0 * 8 }
            for _ in 0..<90 { tunnel.step(dt: 1 / 60) }
            return Array(try tunnel.renderBGRA(width: 320, height: 180))
        }
        let (first, second) = (try frame(), try frame())
        #expect(first == second)
        let bare = try TunnelOffscreen(seed: 3)
        for _ in 0..<90 { bare.step(dt: 1 / 60) }
        #expect(Array(try bare.renderBGRA(width: 320, height: 180)) != first)
    }
}
