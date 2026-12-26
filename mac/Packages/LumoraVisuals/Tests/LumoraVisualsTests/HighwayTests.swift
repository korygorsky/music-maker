import LumoraCore
import Testing
@testable import LumoraVisuals

/// The road is a pure function of the score and the song's position.
struct HighwayTests {
    static func song(_ roles: Role...) -> Song {
        Song(bpm: 120, key: "C minor", style: "disco",
             progression: [ChordSlot(chord: "Cm", bars: 1), ChordSlot(chord: "Fm", bars: 1)],
             tracks: roles.map { Track($0) }, playing: true)
    }

    static let band = Score(song: song(.drums, .bass, .chords, .arp))

    static func road(_ score: Score) -> Highway {
        var road = Highway()
        road.show(score, from: nil)
        return road
    }

    /// A frame at `position`, a sixtieth of a second on.
    static func frame(at position: Double?, showing shown: [(score: Score, step: Int?)] = []) -> TunnelInput.Frame {
        TunnelInput.Frame(notes: [], bpm: 120, energy: 0, position: position, shown: shown)
    }

    @Test func `the road holds the score's notes for the bar behind and eight ahead, each where it sounds`() {
        var road = Self.road(Self.band)
        let marks = road.marks(at: 40.5) // in bar 2
        let steps = 16..<(11 * 16)
        var expected: [Double] = []
        for note in Self.band.notes(in: steps) {
            switch note.event {
            case .hit: expected.append(Double(note.step) + note.event.offset)
            case .note(let played):
                expected += Array(repeating: Double(note.step) + played.offset, count: min(played.midis.count, Highway.chordNotes))
            }
        }
        #expect(marks.count > 200)
        #expect(marks.map(\.start).sorted() == expected.sorted())
        #expect(Set(marks.map(\.role)) == [.drums, .bass, .chords, .arp])
    }

    @Test func `a note is drawn its distance ahead and meets the line as the position reaches it`() throws {
        var road = Self.road(Self.band)
        let mark = try #require(road.marks(at: 0).first { $0.role == .bass && $0.start > 20 })
        for ahead in [12.0, 3.25, 0.5, 0] {
            var solids: [SolidInstance] = []
            Highway.solids(for: mark, at: mark.start - ahead, into: &solids)
            let bar = try #require(solids.first)
            // The model's translation is the bar's middle; its near end is half its length toward the line.
            let near = bar.model.columns.3.z + bar.model.columns.2.z / 2
            #expect(abs(near - (Highway.strikeZ - Float(ahead) * Highway.unitsPerStep)) < 0.0001)
            #expect(solids.count == (ahead == 0 ? 2 : 1)) // at the line it flares
        }
        // Once it has sounded it's gone.
        var after: [SolidInstance] = []
        Highway.solids(for: mark, at: mark.start + mark.length, into: &after)
        #expect(after.isEmpty)
    }

    @Test func `each lane keeps its place across the road, in the song's order`() {
        var road = Self.road(Self.band)
        #expect(road.lanes == ["drums", "bass", "chords", "arp"])
        let marks = road.marks(at: 0)
        let width = Layout.laneWidth / 4
        for (lane, role) in [Role.drums, .bass, .chords, .arp].enumerated() {
            let left = -Layout.laneWidth / 2 + width * Float(lane)
            for mark in marks where mark.role == role {
                #expect(mark.x - mark.width / 2 >= left - 0.001 && mark.x + mark.width / 2 <= left + width + 0.001)
            }
        }
    }

    @Test func `every hit fires at the line in the frame the position crosses it, once`() {
        var simulation = TunnelSimulation(seed: 1)
        simulation.advance(taking: Self.frame(at: 0, showing: [(Self.band, nil)]), dt: 1 / 60)
        let stepsPerFrame = 120.0 / 60 * 4 / 60
        var kicksSeen = 0
        var position = 0.0
        for _ in 0..<(60 * 8) {
            let last = position
            position += stepsPerFrame
            let before = simulation.kick
            simulation.advance(taking: Self.frame(at: position), dt: 1 / 60)
            let due = Highway.crossed(simulation.marks, from: last, to: position).filter { $0.hit == .kick }
            // The pulse jumps in exactly the frames a kick crosses, and only decays in the others.
            #expect((simulation.kick > before) == !due.isEmpty || before > 0.9)
            kicksSeen += due.count
        }
        let kicks = Self.band.notes(in: 0..<Int(position)).filter { $0.event == .hit(HitEvent(hit: .kick, velocity: $0.event.velocity, offset: $0.event.offset)) }
        #expect(kicks.count >= 8)
        #expect(abs(kicksSeen - kicks.count) <= 1) // the one the last frame stops short of or just past
    }

    @Test func `a stopped song keeps its road, and a jump fires nothing it passed over`() {
        var simulation = TunnelSimulation(seed: 1)
        simulation.advance(taking: Self.frame(at: 6, showing: [(Self.band, nil)]), dt: 1 / 60)
        let marks = simulation.marks
        for _ in 0..<30 { simulation.advance(taking: Self.frame(at: nil), dt: 1 / 60) }
        #expect(simulation.position == 6 && simulation.marks == marks)
        let quiet = simulation.kick
        simulation.advance(taking: Self.frame(at: 70), dt: 1 / 60) // forward, past four bars of kicks
        simulation.advance(taking: Self.frame(at: 2.5), dt: 1 / 60) // and back
        #expect(simulation.kick <= quiet && simulation.position == 2.5)
    }

    @Test func `a change on its way is drawn from its bar line on, and takes over there`() {
        let after = Score(song: Self.song(.drums, .bass, .chords, .arp, .pad))
        var road = Self.road(Self.band)
        road.show(after, from: 64)
        #expect(road.lanes == ["drums", "bass", "chords", "arp", "pad"])
        let marks = road.marks(at: 40)
        #expect(marks.contains { $0.role == .pad })
        #expect(marks.allSatisfy { $0.role != .pad || $0.start >= 63 }) // a pushed note may sit a hair early
        #expect(road.coming != nil)
        _ = road.marks(at: 64)
        #expect(road.coming == nil && road.score?.tracks.count == 5)
        // A change nobody knows the bar of yet is not drawn.
        road.show(Self.band, from: .max)
        #expect(road.marks(at: 80).contains { $0.role == .pad })
    }

    @Test func `the busiest road fits what the renderer has room for`() {
        let busy = Self.song(.drums, .perc, .bass, .chords, .keys, .pad, .arp, .lead)
        var simulation = TunnelSimulation(seed: 1)
        simulation.advance(taking: Self.frame(at: 3, showing: [(Score(song: busy), nil)]), dt: 1 / 60)
        var scene = SceneInstances()
        simulation.instances(into: &scene, aspect: 16 / 9, sceneSize: [1280, 720])
        #expect(scene.solids.count > 200 && scene.solids.count <= SceneInstances.maxSolids)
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
