import Foundation
import Testing
@testable import LumoraCore

/// The dials under the plain words: how a part plays its pattern, the shared swing, the key's brightness and
/// the chords' colour.
struct DialsTests {
    static func song(_ change: (inout Song) -> Void = { _ in }) -> Song {
        var song = Song.empty()
        song.key = "D minor"
        song.progression = [ChordSlot(chord: "Dm7", bars: 2), ChordSlot(chord: "Fmaj7", bars: 1), ChordSlot(chord: "G", bars: 1)]
        song.tracks = [
            Track(.drums).with { $0.pattern = .disco; $0.humanize = 0 }, Track(.bass).with { $0.pattern = .discoOctaves; $0.humanize = 0 },
            Track(.keys).with { $0.pattern = .houseStabs; $0.humanize = 0 }, Track(.chords).with { $0.humanize = 0 },
        ]
        change(&song)
        return song
    }

    /// What a part plays over the loop, step by step.
    static func played(_ part: String, in song: Song, bars: Int = 4) -> [[StepEvent]] {
        let score = Score(song: song)
        return (0..<bars * stepsPerBar).map { score.events(for: part, at: $0) }
    }

    static func turned(_ part: String, _ change: @escaping (inout Dials) -> Void) -> Song {
        song { song in song.tracks = song.tracks.map { $0.id == part ? $0.with { change(&$0.dial) } : $0 } }
    }

    @Test func `with every dial at zero a part plays what it always did, and is written as it always was`() throws {
        let plain = Self.song()
        #expect(plain.tracks.allSatisfy { $0.dials == nil })
        let written = String(decoding: try JSONEncoder().encode(plain), as: UTF8.self)
        #expect(!written.contains("dials") && !written.contains("swing\":null"))
        // Turned and turned back is the same song, byte for byte.
        var track = plain.tracks[0]
        track.dial.complexity = 0.5
        #expect(track.dials == Dials(complexity: 0.5))
        track.dial.complexity = 0
        #expect(track == plain.tracks[0])
        // A dial that isn't written is at zero; one out of range is brought in; fills are the drums' alone.
        let turned = try JSONDecoder().decode(Track.self, from: JSONEncoder().encode(plain.tracks[1].with { $0.dial.feel = 0.5 }))
        #expect(turned.dials == Dials(feel: 0.5))
        let wild = applyOps(plain, [Op(.updateTrack, track: plain.tracks[1].with { $0.dials = Dials(complexity: 7, intensity: -.infinity, fills: 1) })], takes: []).song
        #expect(wild.tracks[1].dials == Dials(complexity: 1))
        #expect(applyOps(plain, [Op(.updateTrack, track: plain.tracks[0].with { $0.dials = Dials(fills: 3) })], takes: []).song.tracks[0].dials == Dials(fills: 1))
    }

    @Test(arguments: ["drums", "bass", "keys"])
    func `simpler keeps the beats and drops what is between them; busier adds quiet notes and takes none away`(part: String) {
        let plain = Self.played(part, in: Self.song())
        let simpler = Self.played(part, in: Self.turned(part) { $0.complexity = -1 })
        let busier = Self.played(part, in: Self.turned(part) { $0.complexity = 1 })
        for step in plain.indices {
            if step % 4 == 0 {
                #expect(simpler[step] == plain[step] && busier[step] == plain[step])
            } else {
                #expect(simpler[step].isEmpty)
                #expect(plain[step].isEmpty || busier[step] == plain[step])
            }
        }
        #expect(simpler.joined().count < plain.joined().count && busier.joined().count > plain.joined().count)
        // What's added is quiet, and the same every time round the loop.
        let added = zip(plain, busier).filter { $0.0.isEmpty }.flatMap(\.1)
        #expect(added.allSatisfy { $0.velocity <= 0.3 })
        #expect(Self.played(part, in: Self.turned(part) { $0.complexity = 1 }, bars: 8).suffix(64).elementsEqual(busier))
        // Half a turn does less than a whole one.
        let half = Self.played(part, in: Self.turned(part) { $0.complexity = -0.5 })
        #expect(half.joined().count > simpler.joined().count && half.joined().count <= plain.joined().count)
    }

    @Test func `a held chord gets no extra stabs, and a sung line is left as it was sung`() {
        #expect(Self.played("chords", in: Self.turned("chords") { $0.complexity = 1 }) == Self.played("chords", in: Self.song()))
        let take = MelodyTake(id: "t", bars: 1, startBar: 0, notes: (0..<16).map { MelodyNote(step: $0, len: 1, midi: 60, velocity: 0.8) }, lyrics: "")
        func sung(_ busy: Double) -> [[StepEvent]] {
            var song = Self.song()
            song.tracks = [Track(.lead).with { $0.pattern = .melody; $0.melodyId = "t"; $0.humanize = 0; $0.dial.complexity = busy }]
            let score = Score(song: song, takes: [take])
            return (0..<16).map { score.events(for: "lead", at: $0) }
        }
        #expect(sung(-1) == sung(0) && sung(0).joined().count == 16)
    }

    @Test func `harder plays every note harder and gentler softer; laid back is late and pushing early`() {
        let plain = Self.played("bass", in: Self.song()).joined()
        let harder = Self.played("bass", in: Self.turned("bass") { $0.intensity = 1 }).joined()
        let gentler = Self.played("bass", in: Self.turned("bass") { $0.intensity = -1 }).joined()
        #expect(plain.count == harder.count && plain.count == gentler.count && !plain.isEmpty)
        #expect(zip(plain, harder).allSatisfy { $0.velocity < $1.velocity || $1.velocity == 1 })
        #expect(zip(plain, gentler).allSatisfy { $0.velocity > $1.velocity && $1.velocity > 0 })

        let late = Self.played("bass", in: Self.turned("bass") { $0.feel = 1 }).joined()
        let early = Self.played("bass", in: Self.turned("bass") { $0.feel = -1 }).joined()
        #expect(zip(plain, late).allSatisfy { $1.offset == $0.offset + Arrangement.feelSteps })
        #expect(zip(plain, early).allSatisfy { $1.offset == $0.offset - Arrangement.feelSteps })
    }

    @Test func `fills come on the last bar of every eight, four or two, and not at all at zero`() {
        func fillBars(_ fills: Double) -> [Int] {
            let plain = Self.played("drums", in: Self.song(), bars: 16)
            let filled = Self.played("drums", in: Self.turned("drums") { $0.fills = fills }, bars: 16)
            return (0..<16).filter { bar in (bar * 16..<bar * 16 + 16).contains { plain[$0] != filled[$0] } }
        }
        #expect(fillBars(0) == [])
        #expect(fillBars(0.25) == [7, 15])
        #expect(fillBars(0.5) == [3, 7, 11, 15])
        #expect(fillBars(1) == [1, 3, 5, 7, 9, 11, 13, 15])
    }

    @Test func `the song's swing is every part's, whatever their own`() {
        let own = Self.song { $0.tracks[0].swing = 0.6 }
        let shared = Self.song { $0.tracks[0].swing = 0.6; $0.swing = 0.3 }
        // How late the sixteenths between the eighths are, in hundredths of a step.
        func lateness(_ part: String, _ song: Song) -> Set<Int> {
            Set(Self.played(part, in: song).enumerated().flatMap { step, events in step % 2 == 1 ? events.map { Int(($0.offset * 100).rounded()) } : [] })
        }
        let busyBass = { (song: Song) in Self.song { $0 = song; $0.tracks[1].steps = "xoxoxoxoxoxoxoxo" } }
        #expect(lateness("drums", busyBass(own)) == [20] && lateness("bass", busyBass(own)) == [0])
        #expect(lateness("drums", busyBass(shared)) == [10] && lateness("bass", busyBass(shared)) == [10])
        // On the eighths nothing moves.
        #expect(Self.played("drums", in: shared).enumerated().allSatisfy { step, events in step % 2 == 1 || events.allSatisfy { $0.offset == 0 } })
        #expect(applyOps(own, [Op(.setSwing, amount: 4)], takes: []).song.swing == 1)
        #expect(applyOps(own, [Op(.setSwing)], takes: []).song.swing == nil)
        // It changes when notes sound, so it lands on a bar line like any change to the notes.
        #expect(!Score(song: own).playsTheSameNotes(as: Score(song: shared)))
    }

    @Test func `darker and brighter step the key along the modes, and stop at the ends`() {
        var names = ["D lydian"]
        while let next = keyName(parseKey(names.last!), brighterBy: -1) { names.append(next) }
        #expect(names == ["D lydian", "D major", "D mixolydian", "D dorian", "D minor", "D phrygian"])
        #expect(keyName(parseKey("Eb minor"), brighterBy: 1) == "Eb dorian" && keyName(parseKey("D lydian"), brighterBy: 1) == nil)
        #expect(keyName(parseKey("D minor"), brighterBy: 0) == nil)
    }

    @Test(arguments: [
        ("Dm", "Dm7", "Dm"), ("Dm7", "Dm9", "Dm"), ("F", "Fmaj7", "F"), ("Fmaj7", "Fmaj9", "F"), ("G", "G7", "G"), ("G7", "G9", ""), ("C/E", "Cmaj7/E", "C/E"),
        ("Edim", "Em7b5", "Edim"), ("Bb", "Bbmaj7", "Bb"), ("A", "A7", "A"), ("E", "E7", "E"), ("Gsus4", "Gsus4", "Gsus4"), ("Am9", "Am9", "Am7"), ("H", "H", "H"),
    ])
    func `a chord a step richer or plainer, in C major`(chord: String, richer: String, plainer: String) {
        let key = parseKey("C major")
        #expect(chordSymbol(chord, richer: true, in: key) == richer)
        #expect(chordSymbol(chord, richer: false, in: key) == (plainer.isEmpty ? "G" : plainer))
    }
}

extension StepEvent {
    var velocity: Double { switch self { case .note(let n): n.velocity; case .hit(let h): h.velocity } }
    var offset: Double { switch self { case .note(let n): n.offset; case .hit(let h): h.offset } }
}

/// Every plain word in the research table's rows for the dials, through the offline rules.
struct DialWordTests {
    static let song = DialsTests.song()

    static func after(_ line: String, last: String? = nil) -> (song: Song, reply: String) {
        let intent = parseLocally(line, song: song, context: LocalContext(takes: [], lastTrackId: last, library: LibraryView(current: "", saved: [])))
        return (applyOps(song, intent.ops, takes: []).song, intent.reply)
    }

    static func dial(_ line: String, _ part: String) -> Dials { after(line).song.tracks.first { $0.id == part }!.dial }

    @Test(arguments: [
        ("make the drums busier", "drums", Dials(complexity: 0.5)), ("simpler bass", "bass", Dials(complexity: -0.5)),
        ("hit the drums harder", "drums", Dials(intensity: 0.5)), ("more energy from the drums", "drums", Dials(intensity: 0.5)),
        ("play the keys more gently", "keys", Dials(intensity: -0.5)),
        ("make the drums more laid back", "drums", Dials(feel: 0.5)), ("the bass should be pushing", "bass", Dials(feel: -0.5)),
        ("more fills", "drums", Dials(fills: 0.5)), ("drum fills please", "drums", Dials(fills: 0.5)),
    ])
    func `a word about how a part plays turns that part's dial, and nothing else`(line: String, part: String, dials: Dials) {
        let after = Self.after(line).song
        #expect(after.tracks.first { $0.id == part }?.dial == dials)
        #expect(after.tracks.filter { $0.id != part } == Self.song.tracks.filter { $0.id != part })
        #expect(after.key == Self.song.key && after.progression == Self.song.progression && after.swing == nil)
    }

    @Test func `said twice a dial turns further, and no fills takes them away`() {
        var song = Self.song
        for _ in 0..<3 { song = applyOps(song, parseLocally("busier drums", song: song, context: LocalContext(takes: [], lastTrackId: nil, library: LibraryView(current: "", saved: []))).ops, takes: []).song }
        #expect(song.tracks[0].dial.complexity == 1)
        song.tracks[0].dial.fills = 0.75
        let none = parseLocally("no fills", song: song, context: LocalContext(takes: [], lastTrackId: nil, library: LibraryView(current: "", saved: [])))
        #expect(applyOps(song, none.ops, takes: []).song.tracks[0].dial.fills == 0)
    }

    @Test func `stiff and robotic take the looseness out; too stiff asks for it back`() {
        #expect(Self.after("make the drums robotic").song.tracks[0].humanize == 0)
        #expect(Self.after("the drums are too stiff, loosen them up").song.tracks[0].humanize >= 0.5)
    }

    @Test(arguments: [("make it darker", "D phrygian"), ("sadder", "D phrygian"), ("make it brighter", "D dorian"), ("happier", "D dorian")])
    func `darker and brighter with no part named are the key's`(line: String, key: String) {
        let after = Self.after(line)
        #expect(after.song.key == key && after.song.tracks == Self.song.tracks && after.reply.contains(key))
    }

    @Test func `said of a part, darker and brighter are still its sound`() {
        let after = Self.after("make the keys darker").song
        #expect(after.key == "D minor" && after.tracks[2].fx.filter < 1)
    }

    @Test func `jazzier and richer add to the chords, plainer and simpler chords take away, and say what they became`() {
        let richer = Self.after("make it jazzier")
        #expect(richer.song.progression.map(\.chord) == ["Dm9", "Fmaj9", "G7"] && richer.reply.contains("Dm9 → Fmaj9 → G7"))
        #expect(richer.song.tracks == Self.song.tracks && richer.song.key == "D minor")
        #expect(Self.after("richer chords").song.progression == richer.song.progression)
        #expect(Self.after("simpler chords").song.progression.map(\.chord) == ["Dm", "F", "G"])
        #expect(Self.after("simpler chords").song.tracks == Self.song.tracks) // not a simpler chords part
        #expect(Self.after("plainer").song.progression.map(\.chord) == ["Dm", "F", "G"])
    }

    @Test func `bounce and swing with no part named are the whole band's; with a part named, that part's`() {
        let bounce = Self.after("give it more bounce").song
        #expect(bounce.swing == 0.3 && bounce.tracks == Self.song.tracks)
        #expect(Self.after("swing it").song.swing == 0.3)
        let drums = Self.after("swing the drums").song
        #expect(drums.swing == nil && drums.tracks[0].swing == 0.5)
        var swung = Self.song
        swung.swing = 0.5
        let straight = parseLocally("play it straight", song: swung, context: LocalContext(takes: [], lastTrackId: nil, library: LibraryView(current: "", saved: [])))
        #expect(applyOps(swung, straight.ops, takes: []).song.swing == 0)
    }
}
