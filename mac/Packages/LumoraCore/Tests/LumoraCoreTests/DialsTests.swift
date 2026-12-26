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
        song { song in song.tracks = song.tracks.map { $0.id == part ? $0.with { change(&$0.dials) } : $0 } }
    }

    @Test func `with every dial at zero a part plays what it always did, and is written as it always was`() throws {
        let plain = Self.song()
        let written = String(decoding: try JSONEncoder().encode(plain), as: UTF8.self)
        #expect(!written.contains("dials") && !written.contains("swing\":null"))
        // Turned and turned back is the same song, and so is a file that writes a dial at zero.
        var track = plain.tracks[0]
        track.dials.complexity = 0.5
        track.dials.complexity = 0
        #expect(track == plain.tracks[0])
        let zero = written.replacingOccurrences(of: #""id":"drums""#, with: #""id":"drums","dials":{"complexity":0}"#)
        #expect(zero != written)
        #expect(try JSONDecoder().decode(Song.self, from: Data(zero.utf8)) == plain)
        // Only the dials that are turned are written, and one that isn't written is at zero.
        let turned = try JSONEncoder().encode(plain.tracks[1].with { $0.dials.feel = 0.5 })
        #expect(String(decoding: turned, as: UTF8.self).contains(#""dials":{"feel":0.5}"#))
        #expect(try JSONDecoder().decode(Track.self, from: turned).dials == Dials(feel: 0.5))
        // One out of range is brought in; fills are the drums' alone.
        let wild = applyOps(plain, [Op(.updateTrack, track: plain.tracks[1].with { $0.dials = Dials(complexity: 7, intensity: -.infinity, fills: 1) })], takes: []).song
        #expect(wild.tracks[1].dials == Dials(complexity: 1))
        #expect(applyOps(plain, [Op(.updateTrack, track: plain.tracks[0].with { $0.dials = Dials(fills: 3) })], takes: []).song.tracks[0].dials == Dials(fills: 1))
    }

    /// One bar of a part as a line: x where it plays, . where it doesn't.
    static func bar(_ part: String, _ song: Song) -> String {
        String(played(part, in: song, bars: 1).map { $0.isEmpty ? "." : "x" })
    }

    static func with(_ part: String, complexity: Double, _ change: @escaping (inout Track) -> Void = { _ in }) -> Song {
        song { song in song.tracks = song.tracks.map { $0.id == part ? $0.with { change(&$0); $0.dials.complexity = complexity } : $0 } }
    }

    @Test func `simpler takes the sixteenths first and then the off-beat eighths, and never a beat`() {
        #expect(Self.bar("keys", Self.song()) == "..x..x..x...x..x")
        #expect(Self.bar("keys", Self.with("keys", complexity: -0.5)) == "..x.....x...x...")
        #expect(Self.bar("keys", Self.with("keys", complexity: -1)) == "........x...x...")
        // Part of a turn does part of it: at a quarter some sixteenths have gone, at three quarters some eighths.
        let hats = { (turn: Double) in Self.played("drums", in: Self.with("drums", complexity: turn) { $0.pattern = .disco }).joined().count }
        #expect(hats(0) > hats(-0.25) && hats(-0.25) > hats(-0.5) && hats(-0.5) > hats(-0.75) && hats(-0.75) > hats(-1))
    }

    @Test(arguments: [Pattern.disco, .breakbeat, .house, .halftime])
    func `a simpler drummer keeps every kick, snare and clap, wherever they fall`(pattern: Pattern) {
        func hits(_ turn: Double) -> [[DrumHit]] {
            Self.played("drums", in: Self.with("drums", complexity: turn) { $0.pattern = pattern }).map { $0.compactMap { if case .hit(let hit) = $0 { hit.hit } else { nil } } }
        }
        let backbone: Set<DrumHit> = [.kick, .snare, .clap]
        let plain = hits(0), simpler = hits(-1)
        #expect(simpler.map { $0.filter(backbone.contains) } == plain.map { $0.filter(backbone.contains) })
        #expect(simpler.enumerated().allSatisfy { step, hits in step % 4 == 0 || hits.allSatisfy(backbone.contains) })
        #expect(simpler.joined().count < plain.joined().count)
    }

    @Test func `simpler never empties a part: an off-beat rhythm is left alone, and a held note keeps its strike`() {
        let skank = { (turn: Double) in Self.bar("chords", Self.with("chords", complexity: turn) { $0.pattern = .offbeat }) }
        #expect(skank(-1) == "..x...x...x...x." && skank(-1) == skank(0))
        let held = { (turn: Double) in Self.bar("bass", Self.with("bass", complexity: turn) { $0.steps = "x-----x---x-----" }) }
        #expect(held(-1) == "x.....x...x....." && held(-1) == held(0))
    }

    @Test(arguments: ["drums", "bass", "keys"])
    func `busier adds quiet notes in the gaps, takes none away, and plays the same every time round`(part: String) {
        let plain = Self.played(part, in: Self.song())
        let busier = Self.played(part, in: Self.with(part, complexity: 1))
        #expect(zip(plain, busier).allSatisfy { $0.isEmpty || $0 == $1 })
        let added = zip(plain, busier).filter { $0.0.isEmpty }.flatMap(\.1)
        // Enough to hear, even in a pattern as full as the disco beat: two more notes a bar at a full turn.
        #expect(added.count >= 8 && added.allSatisfy { $0.velocity <= 0.3 })
        let half = Self.played(part, in: Self.with(part, complexity: 0.5)).joined().count - plain.joined().count
        #expect(half > 0 && half < added.count)
        #expect(plain.indices.allSatisfy { $0 % 4 != 0 || plain[$0] == busier[$0] })
        #expect(Self.played(part, in: Self.with(part, complexity: 1), bars: 8).suffix(64).elementsEqual(busier))
    }

    @Test func `busier puts nothing over a note that is being held, and a sung line is left as it was sung`() {
        #expect(Self.played("chords", in: Self.with("chords", complexity: 1)) == Self.played("chords", in: Self.song()))
        // The holds stay clear; only the rests can take a note.
        let held = Self.bar("bass", Self.with("bass", complexity: 1) { $0.steps = "x-----x---..x---" })
        #expect(held.prefix(10) == "x.....x..." && held.suffix(4) == "x...")
        let take = MelodyTake(id: "t", bars: 1, startBar: 0, notes: (0..<16).map { MelodyNote(step: $0, len: 1, midi: 60, velocity: 0.8) }, lyrics: "")
        func sung(_ busy: Double) -> [[StepEvent]] {
            var song = Self.song()
            song.tracks = [Track(.lead).with { $0.pattern = .melody; $0.melodyId = "t"; $0.humanize = 0; $0.dials.complexity = busy }]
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

    /// The bars, of the first `bars`, where the drums play something other than their pattern.
    static func fillBars(_ song: Song, bars: Int, _ change: @escaping (inout Track) -> Void) -> [Int] {
        let plain = played("drums", in: song, bars: bars)
        let filled = played("drums", in: Self.song { $0 = song; $0.tracks[0] = $0.tracks[0].with(change) }, bars: bars)
        return (0..<bars).filter { bar in (bar * 16..<bar * 16 + 16).contains { plain[$0] != filled[$0] } }
    }

    @Test func `fills come on the last bar of every eight, four or two, and not at all at zero`() {
        let fills = { (turn: Double) in Self.fillBars(Self.song(), bars: 16) { $0.dials.fills = turn } }
        #expect(fills(0) == [])
        #expect(fills(0.25) == [7, 15])
        #expect(fills(0.5) == [3, 7, 11, 15])
        #expect(fills(1) == [1, 3, 5, 7, 9, 11, 13, 15])
    }

    @Test func `fills are counted back from the end of the loop, so one always leads back to the top`() {
        // Three bars: every loop ends on a fill, and every other bar counts back from there.
        let three = Self.song { $0.progression = [ChordSlot(chord: "Dm", bars: 3)] }
        #expect(Self.fillBars(three, bars: 9) { $0.dials.fills = 0.5 } == [2, 5, 8])
        #expect(Self.fillBars(three, bars: 9) { $0.dials.fills = 1 } == [0, 2, 3, 5, 6, 8])
        // The same bars every time round, where counting from when play began would drift.
        #expect(Self.fillBars(three, bars: 18) { $0.dials.fills = 0.25 } == [8, 17])
    }

    @Test func `a fill is played whole whatever the busier dial says, the live drummer's own too`() {
        let live = Self.song { $0.tracks[0].pattern = .liveGroove }
        let thinned = Self.song { $0 = live; $0.tracks[0].dials.complexity = -1 }
        let lastBar = { (song: Song) in Array(Self.played("drums", in: song).suffix(16)) }
        #expect(lastBar(thinned) == lastBar(live))
        #expect(Self.played("drums", in: thinned).joined().count < Self.played("drums", in: live).joined().count)
    }

    @Test func `swing it gives every part the same swing, a named part its own, and a new part joins in`() {
        // How late the sixteenths between the eighths are, in hundredths of a step.
        func lateness(_ part: String, _ song: Song) -> Set<Int> {
            Set(Self.played(part, in: song).enumerated().flatMap { step, events in step % 2 == 1 ? events.map { Int(($0.offset * 100).rounded()) } : [] })
        }
        let busyBass = Self.song { $0.tracks[1].steps = "xoxoxoxoxoxoxoxo" }
        let all = DialWordTests.after("swing it", in: busyBass).song
        #expect(all.tracks.allSatisfy { $0.swing == 0.3 })
        #expect(lateness("drums", all) == [10] && lateness("bass", all) == [10])
        // A part named afterwards is still its own to set: nothing overrides it.
        let more = DialWordTests.after("more swing on the drums", in: all).song
        #expect(more.tracks.map(\.swing) == [0.55, 0.3, 0.3, 0.3] && lateness("drums", more) == [18] && lateness("bass", more) == [10])
        let none = DialWordTests.after("no swing on the bass", in: all).song
        #expect(none.tracks.map(\.swing) == [0.3, 0, 0.3, 0.3])
        // A part that joins a band swinging together swings with it; one that joins a mixed band doesn't.
        #expect(applyOps(all, [Op(.addTrack, track: Track(.pad))], takes: []).song.tracks.last?.swing == 0.3)
        #expect(applyOps(more, [Op(.addTrack, track: Track(.pad))], takes: []).song.tracks.last?.swing == 0)
        #expect(applyOps(Self.song(), [Op(.addTrack, track: Track(.pad))], takes: []).song.tracks.last?.swing == 0)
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
        // The ninth only where the key has it (Em9 would bring an F sharp), and a slash chord's bass as it was written.
        ("Em7", "Em7", "Em"), ("Bm7b5", "Bm7b5", "Bdim"), ("D/F#", "D7/F#", "D/F#"), ("Abm/Cb", "Abm7/Cb", "Abm/Cb"),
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

    static func after(_ line: String, last: String? = nil, in song: Song = song) -> (song: Song, reply: String) {
        let intent = parseLocally(line, song: song, context: LocalContext(takes: [], lastTrackId: last, library: LibraryView(current: "", saved: [])))
        return (applyOps(song, intent.ops, takes: []).song, intent.reply)
    }

    static func dial(_ line: String, _ part: String) -> Dials { after(line).song.tracks.first { $0.id == part }!.dials }

    @Test(arguments: [
        ("make the drums busier", "drums", Dials(complexity: 0.5)), ("simpler bass", "bass", Dials(complexity: -0.5)),
        ("hit the drums harder", "drums", Dials(intensity: 0.5)), ("more energy from the drums", "drums", Dials(intensity: 0.5)),
        ("play the keys more gently", "keys", Dials(intensity: -0.5)),
        ("make the drums more laid back", "drums", Dials(feel: 0.5)), ("the bass should be pushing", "bass", Dials(feel: -0.5)),
        ("more fills", "drums", Dials(fills: 0.5)), ("drum fills please", "drums", Dials(fills: 0.5)),
    ])
    func `a word about how a part plays turns that part's dial, and nothing else`(line: String, part: String, dials: Dials) {
        let after = Self.after(line).song
        #expect(after.tracks.first { $0.id == part }?.dials == dials)
        #expect(after.tracks.filter { $0.id != part } == Self.song.tracks.filter { $0.id != part })
        #expect(after.key == Self.song.key && after.progression == Self.song.progression)
    }

    @Test func `said twice a dial turns further; fewer fills is fewer and no fills is none`() {
        var song = Self.song
        for _ in 0..<3 { song = Self.after("busier drums", in: song).song }
        #expect(song.tracks[0].dials.complexity == 1)
        song.tracks[0].dials.fills = 0.75
        #expect(Self.after("fewer fills", in: song).song.tracks[0].dials.fills == 0.5)
        #expect(Self.after("fewer fills", in: song).reply.lowercased().contains("fewer fills"))
        #expect(Self.after("no fills", in: song).song.tracks[0].dials.fills == 0)
    }

    @Test(arguments: [
        ("it's too busy", -0.5), ("too busy", -0.5), ("not so busy", -0.5), ("less busy drums", -0.5), ("make it busy", 0.5),
        ("simple drums", -0.5), ("a simpler beat", -0.5),
    ])
    func `too busy asks for simpler, and with no part named it is the drums`(line: String, complexity: Double) {
        let after = Self.after(line)
        #expect(after.song.tracks[0].dials == Dials(complexity: complexity))
        #expect(after.song.tracks.dropFirst() == Self.song.tracks.dropFirst())
        #expect(after.reply.lowercased().contains(complexity < 0 ? "simpler" : "busier") && !after.reply.lowercased().contains(complexity < 0 ? "busier" : "simpler"))
    }

    @Test func `with no part named a dial word is the part changed last`() {
        #expect(Self.after("make it busier", last: "bass").song.tracks[1].dials == Dials(complexity: 0.5))
        #expect(Self.after("make it busier", last: "bass").song.tracks[0].dials == Dials())
    }

    /// Sentences that only sound like the dials' words. Whatever else the rules make of them, they turn no
    /// dial, change no chord and leave the swing alone.
    @Test(arguments: [
        "fill out the sound", "the drums fill the room", "go straight to the chorus", "straight ahead jazz", "bounce the track", "export a bounce",
        "a richer sound", "richer bass", "jazzier drums", "a relaxed vibe", "lazy sunday vibe", "something lighter", "it's dragging", "the bass is rushing",
        "stop rushing",
    ])
    func `a word that only sounds like a dial's turns nothing`(line: String) {
        let after = Self.after(line).song
        #expect(after.tracks.map(\.dials) == Self.song.tracks.map(\.dials), "\(after.tracks.map(\.dials))")
        #expect(after.tracks.map(\.swing) == Self.song.tracks.map(\.swing))
        #expect(after.progression == Self.song.progression)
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
        // The chords' colour and nothing else: not the style, the tempo or a part.
        #expect(richer.song.tracks == Self.song.tracks && richer.song.key == "D minor" && richer.song.style == Self.song.style && richer.song.bpm == Self.song.bpm)
        #expect(Self.after("richer chords").song.progression == richer.song.progression)
        #expect(Self.after("simpler chords").song.progression.map(\.chord) == ["Dm", "F", "G"])
        #expect(Self.after("simpler chords").song.tracks == Self.song.tracks) // not a simpler chords part
        #expect(Self.after("plainer").song.progression.map(\.chord) == ["Dm", "F", "G"])
        let less = Self.after("less jazzy")
        #expect(less.song.progression.map(\.chord) == ["Dm", "F", "G"] && less.song.style == Self.song.style && less.song.bpm == Self.song.bpm)
        // "Jazzy" alone is the style, as it was.
        #expect(Self.after("make it jazzy").song.style == "jazz" && Self.after("make it jazzy").song.progression == Self.song.progression)
    }

    @Test func `plainer chords in a new key are that key's chords made plainer`() {
        let after = Self.after("plainer chords in E minor").song
        #expect(after.key == "E minor" && after.progression.map(\.chord) == ["Em", "G", "A"])
    }

    @Test func `bounce and swing with no part named are the whole band's; with a part named, that part's`() {
        let bounce = Self.after("give it more bounce")
        #expect(bounce.song.tracks.allSatisfy { $0.swing == 0.3 } && bounce.reply.contains("on everything"))
        #expect(bounce.song.tracks.map { $0.with { $0.swing = 0 } } == Self.song.tracks)
        #expect(Self.after("swing the drums").song.tracks.map(\.swing) == [0.5, 0, 0, 0])
        let swung = DialsTests.song { $0.tracks = $0.tracks.map { $0.with { $0.swing = 0.5 } } }
        #expect(Self.after("play it straight", in: swung).song.tracks.allSatisfy { $0.swing == 0 })
        #expect(Self.after("less swing", in: swung).song.tracks.allSatisfy { $0.swing == 0.25 })
        #expect(Self.after("more swing", in: swung).song.tracks.allSatisfy { $0.swing == 0.75 })
    }
}
