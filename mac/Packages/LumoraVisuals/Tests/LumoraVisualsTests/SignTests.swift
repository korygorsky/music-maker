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

    static func drawn(_ road: Highway, at position: Double, aspect: Float = 16 / 9) -> (labels: [Label], solids: [SolidInstance]) {
        var (labels, solids): ([Label], [SolidInstance]) = ([], [])
        road.signs(at: position, aspect: aspect, labels: &labels, solids: &solids)
        return (labels, solids)
    }

    @Test func `a chord's name stands ahead at the bar it starts on, and nowhere else`() {
        let road = Self.road(sections: false, at: 3)
        #expect(road.signs.map(\.text) == ["G", "Dm7", "G", "Dm7"]) // no sections, no gates
        #expect(road.signs.map(\.step) == [32, 64, 96, 128])
        #expect(road.signs.allSatisfy { $0.kind == .chord })
    }

    @Test func `the next section's gate stands at its first bar, with its name, and is gone once passed`() {
        let road = Self.road(sections: true, at: 3)
        #expect(road.signs.filter { $0.kind == .section } == [Highway.Sign(kind: .section, text: "verse", step: 64)])
        let (labels, solids) = Self.drawn(road, at: 3)
        #expect(labels.contains { $0.text == "Verse" })
        #expect(solids.count == Highway.solidsPerGate) // two posts and a beam
        #expect(abs(solids[2].model.columns.3.z - Highway.z(stepsAhead: 61)) < 0.001)
        let past = Self.road(sections: true, at: 70)
        // What stands ahead now is the intro's gate, where the song comes round (bar 12).
        let after = Self.drawn(past, at: 70)
        #expect(after.labels.compactMap { if case .world = $0.place { $0.text } else { nil } }.filter { $0 == "Verse" || $0 == "Intro" } == ["Intro"])
        #expect(after.solids.count == Highway.solidsPerGate && abs(after.solids[2].model.columns.3.z - Highway.z(stepsAhead: 192 - 70)) < 0.001)
    }

    @Test func `a looped section's gate comes round each time`() {
        var song = Self.song(sections: true)
        song.form?.looping = 1 // the verse, eight bars
        var road = Highway()
        road.show(Score(song: song), .now)
        road.move(to: 3)
        #expect(road.signs.filter { $0.kind == .section }.map(\.step) == [128])
        #expect(road.whereabouts(at: 16 * 9) == Highway.Whereabouts(section: "verse", bar: 1, bars: 8))
    }

    static func onGlass(_ labels: [Label]) -> [String] {
        labels.compactMap { if case .screen = $0.place { $0.text } else { nil } }
    }

    @Test func `the chord sounding now is on the glass, and the next ones along the road`() throws {
        let road = Self.road(sections: false, at: 40)
        let labels = Self.drawn(road, at: 40).labels
        #expect(Self.onGlass(labels).first == "G") // G began at step 32
        let ahead = labels.compactMap { label -> (String, Float)? in
            if case .world(let at) = label.place, let text = label.text { (text, at.z) } else { nil }
        }
        #expect(ahead.prefix(2).map(\.0) == ["Dm7", "G"])
        #expect(abs(try #require(ahead.first).1 - Highway.z(stepsAhead: 24)) < 0.001)
    }

    @Test func `a score that takes over in the middle of a chord changes the chord on the glass at once`() {
        var road = Self.road(sections: false, at: 3)
        var other = Self.song(sections: false)
        other.progression = [ChordSlot(chord: "Am", bars: 4)]
        road.show(Score(song: other), .landed(step: 32))
        road.move(to: 30)
        #expect(road.chord(at: 30) == "Dm7")
        road.move(to: 40) // Am's fourth bar, as the new score counts: no sign stands behind for it
        #expect(road.chord(at: 40) == "Am")
        #expect(Self.onGlass(Self.drawn(road, at: 40).labels).first == "Am")
    }

    @Test func `before the song's start, and for a song with no parts, nothing is written`() {
        let road = Self.road(sections: true, at: -1)
        #expect(road.whereabouts(at: -1) == nil && road.chord(at: -20) == nil)
        #expect(Self.onGlass(Self.drawn(road, at: -1).labels).isEmpty)
        #expect(Self.road(sections: false, at: -20).whereabouts(at: -20) == nil)

        var empty = Highway()
        var song = Self.song(sections: false)
        song.tracks = []
        empty.show(Score(song: song), .now)
        empty.move(to: 40)
        #expect(empty.signs.isEmpty && empty.whereabouts(at: 40) == nil && empty.chord(at: 40) == nil)
        #expect(Highway().whereabouts(at: 0) == nil)

        // Muted parts are still a song: its chords and bars stay written.
        var muted = Highway()
        song.tracks = [Track(.drums), Track(.chords)].map { var t = $0; t.muted = true; return t }
        muted.show(Score(song: song), .now)
        muted.move(to: 40)
        #expect(muted.chord(at: 40) == "G" && muted.whereabouts(at: 40) != nil)
    }

    @Test func `the glass says which bar of the section this is, with a pip for each and this one lit`() {
        let road = Self.road(sections: true, at: 16 * 6 + 2) // the verse's third bar
        #expect(road.whereabouts(at: 16 * 6 + 2) == Highway.Whereabouts(section: "verse", bar: 2, bars: 8))
        let labels = Self.drawn(road, at: 16 * 6 + 2).labels
        // The name and the count are separate words, so a count is drawn once however many sections share it.
        #expect(Self.onGlass(labels).suffix(3) == ["Verse", "·", "bar 3 of 8"])
        let pips = labels.filter { $0.text == nil }
        #expect(pips.map { $0.color.x == 1 } == [false, false, true, false, false, false, false, false])
        // With no sections it counts the bars the chords take to come round.
        let loop = Self.road(sections: false, at: 16 * 5)
        #expect(loop.whereabouts(at: 16 * 5) == Highway.Whereabouts(section: nil, bar: 1, bars: 4))
        #expect(Self.onGlass(Self.drawn(loop, at: 16 * 5).labels) == ["Dm7", "bar 2 of 4"])
    }

    @Test func `a long section's pips each stand for more than a bar, and the row fits a narrow picture`() {
        var song = Self.song(sections: false)
        song.form = SongForm(sections: [Section(name: "jam", bars: 64)])
        var road = Highway()
        road.show(Score(song: song), .now)
        road.move(to: 16 * 41)
        for aspect: Float in [16 / 9, 1, 0.6] {
            let labels = Self.drawn(road, at: 16 * 41, aspect: aspect).labels
            let pips = labels.filter { $0.text == nil }
            #expect(pips.count == 32 && pips.firstIndex { $0.color.x == 1 } == 20) // bar 42 of 64: two bars a pip
            // Nothing on the glass starts or ends outside the picture's edges, at plus and minus `aspect`.
            for pip in pips {
                guard case .screen(let at) = pip.place else { continue }
                #expect(abs(at.x) + pip.width / 2 <= aspect)
            }
            let chord = labels.first { $0.text == "Dm7" && $0.anchor == .leading }
            if case .screen(let at)? = chord?.place { #expect(at.x > -aspect) } else { Issue.record("no chord on the glass") }
            #expect(labels.count <= SceneInstances.maxLabels)
        }
    }

    @Test func `each section tints the tunnel, the verse leaves it pink, and the colour eases in`() {
        #expect(NoteMapping.tint(ofSection: nil) == .one && NoteMapping.tint(ofSection: "Verse 2") == .one)
        let names = ["intro", "chorus", "bridge", "breakdown", "outro"]
        #expect(Set(names.map { NoteMapping.tint(ofSection: $0) }).count == names.count)
        #expect((names + ["something else"]).allSatisfy { NoteMapping.tint(ofSection: $0) != .one })

        var simulation = TunnelSimulation(seed: 1)
        let score = Score(song: Self.song(sections: true))
        simulation.advance(taking: TunnelInput.Frame(notes: [], bpm: 120, energy: 0, position: 1, shown: [(score, .now)]), dt: 1 / 60)
        let intro = NoteMapping.tint(ofSection: "intro")
        #expect(simulation.tint != .one && simd_distance(simulation.tint, intro) > 0.1) // on its way
        for _ in 0..<180 { simulation.advance(taking: TunnelInput.Frame(notes: [], bpm: 120, energy: 0, position: 2), dt: 1 / 60) }
        #expect(simd_distance(simulation.tint, intro) < 0.01)
        var scene = SceneInstances()
        simulation.instances(into: &scene, aspect: 16 / 9, sceneSize: [1280, 720])
        #expect(simd_distance(SIMD3(scene.uniforms.tint.x, scene.uniforms.tint.y, scene.uniforms.tint.z), intro) < 0.01)
        #expect(scene.labels.count <= SceneInstances.maxLabels && scene.labels.contains { $0.text == "bar 1 of 4" })
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func `a word is drawn into the texture once, and a full texture starts over`() throws {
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
        // An end can be what's placed: the word then runs from there.
        let leading = atlas.instance(of: Label(text: nil, place: .world([1, 0, 0]), anchor: .leading, height: 1, width: 4, color: .one), aspect: 2)
        let trailing = atlas.instance(of: Label(text: nil, place: .world([1, 0, 0]), anchor: .trailing, height: 1, width: 4, color: .one), aspect: 2)
        #expect(leading.model.columns.3.x == 3 && trailing.model.columns.3.x == -1)
        // More words than fit: it starts over. A frame laid out across that is laid out again, so every one of
        // its words is where the texture now has it.
        var filled = 0
        while atlas.resets == 0, filled < 5000 {
            filled += 1
            let before = atlas.resets
            let frame = (0..<40).map { Label(text: "word \(filled) \($0), a long one", place: .screen(.zero), height: 1, color: .one) }
            let laid = atlas.instances(of: frame, aspect: 1)
            if atlas.resets != before {
                #expect(laid.map(\.uv) == frame.map { atlas.region(for: $0.text!).uv })
                #expect(Set(laid.map(\.uv)).count == frame.count)
            }
        }
        #expect(atlas.resets == 1)
        #expect(atlas.region(for: "Fmaj7").aspect == first.aspect)
    }
}
