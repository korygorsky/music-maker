import LumoraCore
import Metal
import simd
import Testing
@testable import LumoraVisuals

/// What is written along the road: chord names, section gates, the bar count, and the section's colour.
struct SignTests {
    /// Dm for two bars then G for two; with `sections`, an intro of four bars and a verse of eight.
    static func song(sections: Bool) -> Song {
        var song = Song(bpm: 120, key: "D minor", style: "disco",
                        progression: [ChordSlot(chord: "Dm7", bars: 2), ChordSlot(chord: "G", bars: 2)],
                        tracks: [Track(.drums), Track(.chords)], playing: true)
        if sections { song.form = SongForm(sections: [Section(name: "intro", bars: 4, silent: ["drums"]), Section(name: "verse", bars: 8)]) }
        return song
    }

    static func road(sections: Bool, at position: Double) -> Highway {
        var road = Highway()
        road.show(Score(song: song(sections: sections)), .now)
        road.move(to: position)
        return road
    }

    static func drawn(_ road: Highway, at position: Double) -> (labels: [Label], solids: [SolidInstance]) {
        var (labels, solids): ([Label], [SolidInstance]) = ([], [])
        road.signs(at: position, labels: &labels, solids: &solids)
        return (labels, solids)
    }

    @Test func `a chord's name stands at the bar it starts on, and nowhere else`() {
        let road = Self.road(sections: false, at: 3)
        let chords = road.signs.filter { $0.kind == .chord }
        #expect(chords.prefix(4).map(\.text) == ["Dm7", "G", "Dm7", "G"])
        #expect(chords.prefix(4).map(\.step) == [0, 32, 64, 96])
        #expect(road.signs.allSatisfy { $0.kind == .chord }) // no sections, no gates
    }

    @Test func `a section's gate stands at its first bar, with its name`() {
        let road = Self.road(sections: true, at: 3)
        let gates = road.signs.filter { $0.kind == .section }
        #expect(gates.map(\.text) == ["intro", "verse"])
        #expect(gates.map(\.step) == [0, 64])
        // Ahead, a gate is two posts, a beam and its name; once passed, nothing.
        let (labels, solids) = Self.drawn(road, at: 3)
        #expect(labels.contains { $0.text == "Verse" })
        #expect(solids.count == Highway.solidsPerGate)
        let beam = solids[2].model.columns.3
        #expect(abs(beam.z - Highway.z(stepsAhead: 61)) < 0.001)
        let past = Self.road(sections: true, at: 70)
        #expect(!Self.drawn(past, at: 70).labels.contains { $0.text == "Verse" })
    }

    @Test func `the chord sounding now is on the glass, and the next ones along the road`() throws {
        let road = Self.road(sections: false, at: 40)
        let labels = Self.drawn(road, at: 40).labels
        let onGlass = labels.filter { if case .screen = $0.place { $0.text == "G" || $0.text == "Dm7" } else { false } }
        #expect(onGlass.map(\.text) == ["G"]) // G began at step 32
        let ahead = labels.compactMap { label -> (String, Float)? in
            if case .world(let at) = label.place, let text = label.text { (text, at.z) } else { nil }
        }
        #expect(ahead.prefix(2).map(\.0) == ["Dm7", "G"])
        #expect(abs(try #require(ahead.first).1 - Highway.z(stepsAhead: 24)) < 0.001)
    }

    @Test func `the glass says which bar of the section this is, with a pip for each and this one lit`() {
        let road = Self.road(sections: true, at: 16 * 6 + 2) // the verse's third bar
        #expect(road.whereabouts(at: 16 * 6 + 2) == Highway.Whereabouts(section: "verse", bar: 2, bars: 8))
        let labels = Self.drawn(road, at: 16 * 6 + 2).labels
        #expect(labels.contains { $0.text == "Verse  ·  bar 3 of 8" })
        let pips = labels.filter { $0.text == nil }
        #expect(pips.count == 8)
        #expect(pips.map { $0.color.x == 1 } == [false, false, true, false, false, false, false, false])
        // With no sections it counts the bars the chords take to come round.
        let loop = Self.road(sections: false, at: 16 * 5)
        #expect(loop.whereabouts(at: 16 * 5) == Highway.Whereabouts(section: nil, bar: 1, bars: 4))
        #expect(Self.drawn(loop, at: 16 * 5).labels.contains { $0.text == "bar 2 of 4" })
        #expect(Highway().whereabouts(at: 0) == nil)
    }

    @Test func `each section tints the tunnel, the verse leaves it pink, and the colour eases in`() {
        #expect(Highway.tint(ofSection: nil) == .one && Highway.tint(ofSection: "Verse 2") == .one)
        let names = ["intro", "chorus", "bridge", "breakdown", "outro", "something else"]
        #expect(Set(names.map { Highway.tint(ofSection: $0) }).count == names.count)
        #expect(names.allSatisfy { Highway.tint(ofSection: $0) != .one })

        var simulation = TunnelSimulation(seed: 1)
        let score = Score(song: Self.song(sections: true))
        simulation.advance(taking: TunnelInput.Frame(notes: [], bpm: 120, energy: 0, position: 1, shown: [(score, .now)]), dt: 1 / 60)
        let intro = Highway.tint(ofSection: "intro")
        #expect(simulation.tint != .one && simd_distance(simulation.tint, intro) > 0.1) // on its way
        for _ in 0..<180 { simulation.advance(taking: TunnelInput.Frame(notes: [], bpm: 120, energy: 0, position: 2), dt: 1 / 60) }
        #expect(simd_distance(simulation.tint, intro) < 0.01)
        var scene = SceneInstances()
        simulation.instances(into: &scene, aspect: 16 / 9, sceneSize: [1280, 720])
        #expect(simd_distance(SIMD3(scene.uniforms.tint.x, scene.uniforms.tint.y, scene.uniforms.tint.z), intro) < 0.01)
        #expect(scene.labels.count <= SceneInstances.maxLabels && scene.labels.contains { $0.text == "Intro  ·  bar 1 of 4" })
    }

    @Test func `a word is drawn into the texture once, and a full texture starts over`() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let atlas = try LabelAtlas(device: device)
        let first = atlas.region(for: "Fmaj7")
        #expect(atlas.region(for: "Fmaj7") == first && atlas.count == 1)
        let wider = atlas.region(for: "Fmaj7 and more")
        #expect(wider != first && wider.aspect > first.aspect && first.aspect > 1)
        // Its letters are there: some texels lit, some not.
        let (x, y) = (Int(first.uv.x * Float(LabelAtlas.size.width)), Int(first.uv.y * Float(LabelAtlas.size.height)))
        let (w, h) = (Int(first.uv.z * Float(LabelAtlas.size.width)), LabelAtlas.rowHeight)
        var pixels = [UInt8](repeating: 0, count: w * h)
        atlas.texture.getBytes(&pixels, bytesPerRow: w, from: MTLRegionMake2D(x, y, w, h), mipmapLevel: 0)
        #expect(pixels.contains { $0 > 200 } && pixels.count { $0 < 20 } > pixels.count / 2)
        // A rectangle is solid.
        let plain = atlas.instance(of: Label(text: nil, place: .screen([0.5, 0]), height: 0.1, width: 0.4, color: .one), aspect: 2)
        #expect(plain.uv == atlas.white.uv && plain.space.x == 1)
        #expect(abs(plain.model.columns.0.x - 0.2) < 0.0001 && abs(plain.model.columns.3.x - 0.25) < 0.0001)
        // More words than fit: it starts over and still answers.
        for i in 0..<600 { _ = atlas.region(for: "bar \(i) of 600, a long one") }
        #expect(atlas.count < 600)
        #expect(atlas.region(for: "Fmaj7").aspect == first.aspect)
    }
}
