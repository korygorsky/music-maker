import Foundation
import Testing
@testable import LumoraCore

/// "Try a few": three versions that differ, heard in turn, one kept or none.
struct AuditionTests {
    static let song = DialsTests.song()
    static let subjects: [AuditionSubject] = [.pattern(trackId: "bass"), .pattern(trackId: "drums"), .pattern(trackId: "keys"), .sound(trackId: "bass"), .sound(trackId: "keys"), .chords, .groove]

    static func heard(_ option: Audition.Option, in song: Song = song) -> Song { applyOps(song, option.ops, takes: []).song }

    @Test(arguments: subjects)
    func `three versions, each different from the others and from the song, and each named`(subject: AuditionSubject) throws {
        let first = try #require(audition(subject, in: Self.song))
        #expect(first.options.count == 3)
        let songs = first.options.map { Self.heard($0) }
        #expect(Set(songs.map { try! JSONEncoder().encode($0) }).count == 3 && !songs.contains(Self.song))
        #expect(Set(first.options.map(\.name)).count == 3 && first.options.allSatisfy { !$0.name.isEmpty && !$0.name.contains("_") })
        // They sound different, not only read different.
        let plays = songs.map { song in Score(song: song) }
        #expect(!plays[0].playsTheSameNotes(as: plays[1]) && !plays[1].playsTheSameNotes(as: plays[2]) && !plays[0].playsTheSameNotes(as: Score(song: Self.song)))
        // Asking for more gives others, where there are others to give.
        let more = try #require(audition(subject, in: Self.song, round: 1))
        #expect(more.options.map(\.name) != first.options.map(\.name))
    }

    @Test func `what is tried is only what was asked about`() throws {
        let bass = try #require(audition(.pattern(trackId: "bass"), in: Self.song))
        #expect(bass.title == "bass lines")
        for option in bass.options {
            let after = Self.heard(option)
            #expect(after.tracks.filter { $0.id != "bass" } == Self.song.tracks.filter { $0.id != "bass" } && after.progression == Self.song.progression)
            #expect(after.tracks[1].instrument == Self.song.tracks[1].instrument && after.tracks[1].pattern != .melody)
        }
        let sounds = try #require(audition(.sound(trackId: "keys"), in: Self.song))
        #expect(sounds.title == "keys sounds" && sounds.options.allSatisfy { Self.heard($0).tracks[2].pattern == Self.song.tracks[2].pattern })
        // A groove is the drums and a bass line that goes with them; a bass that's playing a sung line is left alone.
        let groove = try #require(audition(.groove, in: Self.song))
        #expect(groove.options.allSatisfy { $0.ops.compactMap(\.track?.id) == ["drums", "bass"] })
        let sung = DialsTests.song { $0.tracks[1].pattern = .melody }
        #expect(try #require(audition(.groove, in: sung)).options.allSatisfy { $0.ops.compactMap(\.track?.id) == ["drums"] })
    }

    @Test func `chord loops are the key's own chords, as long as the loop was`() throws {
        let loops = try #require(audition(.chords, in: Self.song))
        #expect(loops.options.map(\.name) == ["Dm → Bb → F → C", "Dm → C → Bb → C", "Dm → Gm → Am → Dm"])
        #expect(loops.options.allSatisfy { Self.heard($0).loopBars == Self.song.loopBars && Self.heard($0).key == "D minor" })
        let major = DialsTests.song { $0.key = "C major"; $0.progression = [ChordSlot(chord: "C", bars: 4), ChordSlot(chord: "F", bars: 4)] }
        let bright = try #require(audition(.chords, in: major))
        #expect(bright.options.first?.name == "C → G → Am → F" && Self.heard(bright.options[0], in: major).loopBars == 8)
        // The loop it already has isn't offered back.
        let already = DialsTests.song { $0.progression = ["Dm", "Bb", "F", "C"].map { ChordSlot(chord: $0, bars: 1) } }
        #expect(try #require(audition(.chords, in: already)).options.allSatisfy { $0.name != "Dm → Bb → F → C" })
    }

    @Test func `nothing to try: a part that isn't there, or one with nothing else to play`() {
        #expect(audition(.pattern(trackId: "tuba"), in: Self.song) == nil)
        #expect(audition(.groove, in: DialsTests.song { $0.tracks.removeFirst() }) == nil)
        #expect(audition(.pattern(trackId: "lead"), in: DialsTests.song { $0.tracks = [Track(.lead)] }) == nil)
    }

    @Test func `each plays for a pass of the loop, and a short loop goes round until there has been time to hear it`() {
        #expect([1, 2, 3, 4, 8, 16].map { Audition.passBars(loopBars: $0) } == [4, 4, 6, 4, 8, 16])
    }

}

/// A try under way in the session.
@MainActor
struct AuditionSessionTests {
    static let song = AuditionTests.song

    static func heard(_ option: Audition.Option, in song: Song) -> Song { applyOps(song, option.ops, takes: []).song }

    static func session() -> Session {
        let session = Session()
        session.replaceSong(song)
        session.apply(said: "louder bass", intent: Intent(reply: "", ops: [Op(.updateTrack, track: song.tracks[1].with { $0.volume = 0.9 })]))
        return session
    }

    @Test func `trying puts the first in the song and remembers nothing until one is kept`() throws {
        let session = Self.session()
        let before = session.song
        var heard: [Song] = []
        let stop = session.subscribe { _ in heard.append(session.song) }
        defer { stop() }
        let audition = try #require(session.tryAFew(.pattern(trackId: "bass")))
        #expect(session.trying?.playing == 0 && session.song.tracks == Self.heard(audition.options[0], in: before).tracks && session.song.playing)
        #expect(session.changes == ["louder bass"])
        // Round and round: second, third, first again.
        session.hearNext()
        session.hearNext()
        #expect(session.trying?.playing == 2 && session.song.tracks[1].pattern == audition.options[2].ops[0].track?.pattern)
        session.hearNext()
        #expect(session.trying?.playing == 0 && heard.count == 4 && session.changes == ["louder bass"])
    }

    @Test func `the second one keeps the second, as one change that can be taken back`() throws {
        let session = Self.session()
        let before = session.song
        let audition = try #require(session.tryAFew(.pattern(trackId: "bass")))
        #expect(session.keep(1) == audition.options[1].name)
        #expect(session.trying == nil && session.song.tracks[1].pattern == audition.options[1].ops[0].track?.pattern && session.song.tracks[1].volume == 0.9)
        #expect(session.changes == ["louder bass", "try a few bass lines: \(audition.options[1].name)"] && session.lastTrackId == "bass")
        #expect(session.undo() == "try a few bass lines: \(audition.options[1].name)" && session.song.tracks == before.tracks)
        // "That one" is the one playing; "the last one" the third; a place that isn't there keeps the try going.
        session.tryAFew(.sound(trackId: "keys"))
        session.hearNext()
        #expect(session.keep() == session.song.tracks[2].instrument.rawValue.replacingOccurrences(of: "_", with: " "))
        let grooves = try #require(session.tryAFew(.groove))
        #expect(session.keep(7) == nil && session.trying != nil)
        #expect(session.keep(-1) == grooves.options[2].name)
    }

    @Test func `none of them is the song as it was, and so is taking it back`() throws {
        let session = Self.session()
        let before = session.song
        session.tryAFew(.chords)
        session.hearNext()
        #expect(session.keepNone() && session.song == before && session.trying == nil && session.changes == ["louder bass"])
        #expect(!session.keepNone())
        session.tryAFew(.chords)
        #expect(session.undo() == "try a few chord loops" && session.song == before && session.changes == ["louder bass"])
        // Three more, from the song as it was, not from the one that was playing.
        let first = try #require(session.tryAFew(.pattern(trackId: "drums")))
        let more = try #require(session.tryMore())
        #expect(!Set(more.options.map(\.name)).isSubset(of: first.options.map(\.name)))
        session.keepNone()
        #expect(session.song == before)
    }

    @Test func `another change is made to the one that's playing, so that one is kept first`() throws {
        let session = Self.session()
        let audition = try #require(session.tryAFew(.pattern(trackId: "bass")))
        session.hearNext()
        let playing = session.song
        session.apply(said: "more reverb on the keys", intent: Intent(reply: "", ops: [Op(.updateTrack, track: playing.tracks[2].with { $0.fx.reverb = 0.8 })]))
        #expect(session.trying == nil && session.song.tracks[1] == playing.tracks[1] && session.song.tracks[2].fx.reverb == 0.8)
        #expect(session.changes == ["louder bass", "try a few bass lines: \(audition.options[1].name)", "more reverb on the keys"])
        // Something said that changes nothing leaves the try going; a new song ends it.
        session.tryAFew(.groove)
        session.apply(said: "nice", intent: Intent(reply: "Thanks", ops: []))
        #expect(session.trying != nil)
        session.load(Self.song, takes: [])
        #expect(session.trying == nil)
    }
}

/// The words for trying a few and choosing.
struct AuditionWordTests {
    static func heard(_ line: String, trying: Bool = false, last: String? = nil, in song: Song = AuditionTests.song) -> Intent {
        parseLocally(line, song: song, context: LocalContext(takes: [], lastTrackId: last, library: LibraryView(current: "", saved: []), isTrying: trying))
    }

    @Test(arguments: [
        ("try a few bass lines", AuditionSubject.pattern(trackId: "bass")), ("show me some other basslines", .pattern(trackId: "bass")),
        ("give me three different drum beats", .pattern(trackId: "drums")), ("let me hear a few options for the keys", .pattern(trackId: "keys")),
        ("try a few chords", .chords), ("can we try some different chord progressions", .chords), ("play me a few grooves", .groove),
        ("try some other sounds for the bass", .sound(trackId: "bass")), ("show me a few different piano sounds", .sound(trackId: "keys")),
        ("try a few sounds for the chords", .sound(trackId: "chords")),
    ])
    func `try a few of something`(line: String, subject: AuditionSubject) {
        let intent = Self.heard(line)
        #expect(intent.audition == .start(subject) && intent.ops.isEmpty && intent.songCommand == nil)
    }

    @Test func `with nothing named it is the part changed last, else the groove`() {
        #expect(Self.heard("try a few", last: "bass").audition == .start(.pattern(trackId: "bass")))
        #expect(Self.heard("try a few").audition == .start(.groove))
        #expect(Self.heard("show me some options", in: DialsTests.song { $0.tracks.removeFirst() }).audition == .start(.chords))
        #expect(Self.heard("try a few sounds", last: "keys").audition == .start(.sound(trackId: "keys")))
    }

    @Test(arguments: [
        ("the second one", AuditionRequest.keep(1)), ("the first", .keep(0)), ("I like the third one", .keep(2)), ("number two", .keep(1)), ("let's go with the last one", .keep(-1)),
        ("keep the 2nd one please", .keep(1)), ("that one", .keepPlaying), ("keep that", .keepPlaying), ("I like this one", .keepPlaying), ("yes", .keepPlaying),
        ("none of them", .keepNone), ("neither", .keepNone), ("never mind", .keepNone), ("the original", .keepNone),
        ("some more", .more), ("try some more", .more), ("show me others", .more),
    ])
    func `choosing, while a few are playing`(line: String, request: AuditionRequest) {
        #expect(Self.heard(line, trying: true).audition == request)
        // ("Go back" is taking the last change back, which while a few are playing keeps none: the session's test.)
        // With nothing being tried the same words aren't a choice.
        #expect(Self.heard(line).audition == nil)
    }

    @Test(arguments: [
        "give me some reverb on the keys", "try a different key", "add some strings", "make the second chord two bars", "show me the first verse",
        "give me a few more bars", "try it with more swing", "the second verse needs drums", "no drums", "add a few fills",
    ])
    func `sentences that only sound like it are read as themselves`(line: String) {
        #expect(Self.heard(line).audition == nil && Self.heard(line, trying: true).audition == nil, "\(String(describing: Self.heard(line, trying: true).audition))")
    }

    @Test func `the request is written down only when there is one`() throws {
        let plain = try JSONEncoder().encode(Intent(reply: "ok", ops: []))
        #expect(!String(decoding: plain, as: UTF8.self).contains("audition"))
        let asked = Intent(reply: "", ops: [], audition: .start(.pattern(trackId: "bass")))
        #expect(try JSONDecoder().decode(Intent.self, from: JSONEncoder().encode(asked)) == asked)
    }
}
