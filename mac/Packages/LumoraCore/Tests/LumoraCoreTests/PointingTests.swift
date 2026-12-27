import Foundation
import Testing
@testable import LumoraCore

/// Click a part or a section, then speak: what's pointed at is what the sentence is about.
struct PointingTests {
    static let loop = DialsTests.song()
    static let song = applyOps(loop, [Op(.arrangeSong)], takes: []).song
    /// A section everything plays in, so there's something to take out of it.
    static let full = song.sections.firstIndex { $0.silent.isEmpty }!

    static func after(_ line: String, section: Int, in song: Song = song) -> (reply: String, song: Song)? {
        parsePointed(line, song: song, section: section).map { ($0.reply, applyOps(song, $0.ops, takes: []).song) }
    }

    @Test(arguments: ["drop the bass", "lose the bass here", "Mute the bass.", "take the bass line out", "no bass in this part", "please cut the bass"])
    func `a part dropped while a section is pointed at sits out that section, and stays in the song`(line: String) throws {
        let (reply, song) = try #require(Self.after(line, section: Self.full))
        #expect(song.sections[Self.full].silent == ["bass"] && song.tracks == Self.song.tracks)
        #expect(song.sections.enumerated().allSatisfy { $0.offset == Self.full || $0.element == Self.song.sections[$0.offset] })
        #expect(reply == "bass out of the \(Self.song.sections[Self.full].name)")
    }

    @Test func `and it comes back in that section when asked`() throws {
        let without = try #require(Self.after("drop the bass and the drums", section: Self.full)).song
        #expect(without.sections[Self.full].silent == ["bass", "drums"])
        for line in ["bring the bass back", "add the bass", "unmute the bass", "put the bass back in"] {
            let back = try #require(Self.after(line, section: Self.full, in: without))
            #expect(back.song.sections[Self.full].silent == ["drums"] && back.reply == "bass back in the \(Self.song.sections[Self.full].name)", "\(line)")
        }
        // Dropped twice, it says so and changes nothing.
        let again = try #require(parsePointed("drop the bass", song: without, section: Self.full))
        #expect(again.ops.isEmpty && again.reply.contains("already sits out"))
    }

    @Test(arguments: ["loop this", "stay here", "Loop it", "stay on this part", "loop"])
    func `loop this stays on the section pointed at`(line: String) throws {
        let (reply, song) = try #require(Self.after(line, section: 1))
        #expect(song.form?.looping == 1 && reply == "Looping the \(Self.song.sections[1].name)")
    }

    @Test func `the second section of a name is the one looped`() throws {
        let twice = Self.song.sections.indices.first { i in Self.song.sections[..<i].contains { $0.name == Self.song.sections[i].name } }
        let index = try #require(twice)
        #expect(sectionName(index, in: Self.song) == "\(Self.song.sections[index].name) 2")
        #expect(try #require(Self.after("loop this", section: index)).song.form?.looping == index)
    }

    @Test(arguments: [
        "make it faster", "more reverb on the bass", "add an arp", "make the bass busier", "try a few bass lines", "bring the bass back",
        "what's missing?", "loop this forever and add strings", "nice",
        // More than the place: an effect, a pitch, another change, the whole song.
        "cut the reverb on the bass", "drop the bass an octave", "lose the delay on the keys", "make the bass cut through",
        "don't drop the bass", "drop the beat", "drop the bass and add an arp", "cut the strings and make the keys louder",
        "drop the bass from the whole thing", "drop the bass completely", "drop the bass in the choruses", "mute the keys in the break down",
        "keep playing", "repeat that again", "stay", "work on it later", "add a bass line", "put more bass in", "bring the energy back",
    ])
    func `a sentence that isn't about the section is read as it always was`(line: String) {
        #expect(parsePointed(line, song: Self.song, section: Self.full) == nil)
    }

    @Test func `a section that's named is the one meant, wherever the pointing is`() {
        let other = Self.song.sections.first { $0.name != Self.song.sections[Self.full].name }!.name
        #expect(parsePointed("drop the bass in the \(other)", song: Self.song, section: Self.full) == nil)
        #expect(parsePointed("loop the \(other)", song: Self.song, section: Self.full) == nil)
        #expect(parsePointed("drop the bass from the whole song", song: Self.song, section: Self.full) == nil)
        // No such section, or no sections at all.
        #expect(parsePointed("drop the bass", song: Self.song, section: 99) == nil && parsePointed("loop this", song: Self.loop, section: 0) == nil)
    }

    @Test func `the last part playing in a section stays, and the answer says so`() throws {
        var song = Self.song
        let others = song.tracks.dropLast().map(\.id)
        song.form?.sections[Self.full].silent = others
        let last = song.tracks.last!.id
        let intent = try #require(parsePointed("drop the \(last)", song: song, section: Self.full))
        #expect(intent.ops.isEmpty && intent.reply.hasPrefix("Nothing else plays in the"))
    }

    @Test func `Claude is told what is pointed at, unless the sentence says which part itself`() {
        for line in ["make it louder", "quieter", "turn it into an organ", "make it sound like a piano", "give it more voice", "make that bass thing brighter", "change the key"] {
            #expect(said(line, pointingAt: "keys") == "\(line) (said while pointing at the keys part)")
        }
        for line in ["make the bass louder", "More reverb on the drums.", "add a piano"] { #expect(said(line, pointingAt: "keys") == line) }
    }

    @Test func `you could say follows what is pointed at, and every sentence of it does something there`() throws {
        // A part: it is "it".
        for part in Self.loop.tracks {
            let hints = youCouldSay(Self.loop, it: part.id, pointed: .part(part.id), isTrying: false)
            #expect(hints.count == 3 && hints.contains("make it louder"))
            for line in hints {
                let tries = parseAudition(line, song: Self.loop, lastTrackId: part.id, isTrying: false)
                let intent = parseLocally(line, song: Self.loop, context: LocalContext(takes: [], lastTrackId: part.id, library: LibraryView(current: "", saved: [])))
                let changed = applyOps(Self.loop, intent.ops, takes: []).song
                #expect(tries != nil || changed.tracks.first { $0.id == part.id } != part, "“\(line)” for the \(part.id)")
                if let tries, line != "try a few chords" { #expect(tries == .start(.pattern(trackId: part.id))) }
            }
        }
        // A section: who plays in it, and staying on it.
        var song = Self.song
        for _ in 0..<3 {
            for index in song.sections.indices {
                let hints = youCouldSay(song, it: nil, pointed: .section(index), isTrying: false)
                #expect(hints.count == 3)
                for line in hints.prefix(2) {
                    let pointed = parsePointed(line, song: song, section: index)
                    let intent = try #require(pointed ?? parseLocally(line, song: song, context: LocalContext(takes: [], lastTrackId: nil, library: LibraryView(current: "", saved: []))))
                    #expect(applyOps(song, intent.ops, takes: []).song != song, "“\(line)” in section \(index): \(intent.reply)")
                }
            }
            // Again with one looping, and with parts sitting out.
            let looping = song.form?.looping
            song.form?.looping = looping == nil ? Self.full : nil
            song.form?.sections[Self.full].silent = ["bass"]
        }
        // Pointing at something that has gone is pointing at nothing.
        #expect(youCouldSay(Self.loop, it: nil, pointed: .section(3), isTrying: false) == youCouldSay(Self.loop, it: nil, isTrying: false))
    }
}

@MainActor
struct PointingSessionTests {
    @Test func `a click points, the same click lets go, and what's gone can't be pointed at`() {
        let session = Session()
        session.replaceSong(PointingTests.song)
        session.apply(said: "louder keys", intent: Intent(reply: "", ops: [Op(.updateTrack, track: PointingTests.song.tracks[2].with { $0.volume = 0.9 })]))
        var told = 0
        let stop = session.subscribe { _ in told += 1 }
        defer { stop() }
        #expect(session.pointed == nil && session.itTrackId == "keys")
        #expect(session.point(at: .part("bass")) == .part("bass") && session.itTrackId == "bass" && told == 1)
        #expect(session.point(at: .section(1)) == .section(1) && session.itTrackId == "keys")
        // The same again changes nothing and tells no one; nothing, or something that isn't there, lets go.
        #expect(session.point(at: .section(1)) == .section(1) && told == 2)
        #expect(session.point(at: nil) == nil && session.pointed == nil && told == 3)
        #expect(session.point(at: .part("tuba")) == nil && session.point(at: .section(40)) == nil && told == 3)
        // Pointing isn't a change to the song.
        #expect(session.changes == ["louder keys"] && session.song.tracks[1] == PointingTests.song.tracks[1])
        // It outlasts a sentence, and ends when what it points at goes, or the song does.
        session.point(at: .part("bass"))
        session.apply(said: "more reverb", intent: Intent(reply: "", ops: [Op(.updateTrack, track: session.song.tracks[2].with { $0.fx.reverb = 0.7 })]))
        #expect(session.itTrackId == "bass")
        session.apply(said: "no bass", intent: Intent(reply: "", ops: [Op(.removeTrack, trackId: "bass")]))
        #expect(session.pointed == nil)
        // Let go is let go: the part coming back doesn't bring the pointing back.
        session.undo()
        #expect(session.song.tracks.contains { $0.id == "bass" } && session.pointed == nil)
        // A section is pointed at by its place, so a new shape for the song ends it; a change inside it doesn't.
        session.point(at: .section(2))
        var sections = session.song.sections
        sections[2].silent = ["bass"]
        session.apply(said: "no bass there", intent: Intent(reply: "", ops: [Op(.setSections, sections: sections)]))
        #expect(session.pointed == .section(2))
        session.apply(said: "an intro first", intent: Intent(reply: "", ops: [Op(.setSections, sections: [sections[0]] + sections)]))
        #expect(session.pointed == nil)
        session.undo()
        #expect(session.pointed == nil)
        session.point(at: .section(2))
        session.apply(said: "one loop", intent: Intent(reply: "", ops: [Op(.setSections, sections: [])]))
        session.undo()
        #expect(session.pointed == nil)
        session.point(at: .part("keys"))
        session.load(PointingTests.loop, takes: [])
        #expect(session.pointed == nil)
    }
}
