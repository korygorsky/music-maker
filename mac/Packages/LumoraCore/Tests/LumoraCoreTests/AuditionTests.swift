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

    @Test func `the next comes in at a top of the loop, about a pass on`() {
        // A four-bar loop: asked at the start of bar 1, the next comes in at bar 5; asked in bar 3, with under
        // half a pass left, this one gets the next pass too.
        #expect(Audition.nextTurn(after: 0, loopBars: 4) == 4 * stepsPerBar)
        #expect(Audition.nextTurn(after: stepsPerBar, loopBars: 4) == 4 * stepsPerBar)
        #expect(Audition.nextTurn(after: 2 * stepsPerBar + 3, loopBars: 4) == 8 * stepsPerBar)
        #expect(Audition.nextTurn(after: 4 * stepsPerBar - 8, loopBars: 4) == 8 * stepsPerBar)
        // A one-bar loop goes round four times; an eight-bar one once.
        #expect(Audition.nextTurn(after: 4 * stepsPerBar - 8, loopBars: 1) == 8 * stepsPerBar)
        #expect(Audition.nextTurn(after: 8 * stepsPerBar - 8, loopBars: 8) == 16 * stepsPerBar)
    }

    @Test func `each plays for a pass of the loop, and a short loop goes round until there has been time to hear it`() {
        #expect([1, 2, 3, 4, 8, 16].map { Audition.passBars(loopBars: $0) } == [4, 4, 6, 4, 8, 16])
    }

}

/// A try under way in the session.
@MainActor
struct AuditionSessionTests {
    static let song = AuditionTests.song

    static func session() -> Session {
        let session = Session()
        session.replaceSong(song)
        session.apply(said: "louder bass", intent: Intent(reply: "", ops: [Op(.updateTrack, track: song.tracks[1].with { $0.volume = 0.9 })]))
        return session
    }

    @Test func `what is heard changes and the song does not, until one is kept`() throws {
        let session = Self.session()
        let before = session.song
        var told = 0
        let stop = session.subscribe { _ in told += 1 }
        defer { stop() }
        let audition = try #require(session.tryAFew(.pattern(trackId: "bass")))
        #expect(session.trying?.playing == 0 && session.heard.tracks[1].pattern == audition.options[0].ops[0].track?.pattern)
        #expect(session.song == before && session.changes == ["louder bass"])
        // Round and round: second, third, first again, each a new turn.
        let first = try #require(session.trying?.turn)
        session.hearNext()
        session.hearNext()
        #expect(session.trying?.playing == 2 && session.heard.tracks[1].pattern == audition.options[2].ops[0].track?.pattern)
        session.hearNext()
        #expect(session.trying?.playing == 0 && told == 4 && session.song == before && session.trying?.turn != first)
        // With nothing being tried, what's heard is the song.
        session.keepNone()
        #expect(session.heard == before)
    }

    @Test func `a try starts the song playing`() {
        let session = Self.session()
        session.togglePlaying()
        session.tryAFew(.groove)
        #expect(session.song.playing && session.heard.playing)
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
        let playing = session.heard
        #expect(session.keep() != nil && session.song.tracks == playing.tracks)
        let grooves = try #require(session.tryAFew(.groove))
        #expect(session.keep(7) == nil && session.trying != nil)
        #expect(session.keep(-1) == grooves.options[2].name)
    }

    @Test func `none of them, and taking it back, leave the song and what's remembered alone`() throws {
        let session = Self.session()
        let before = session.song
        session.tryAFew(.chords)
        session.hearNext()
        #expect(session.keepNone() && session.song == before && session.heard == before && session.changes == ["louder bass"])
        #expect(!session.keepNone())
        session.tryAFew(.chords)
        #expect(session.undo() == "try a few chord loops" && session.trying == nil && session.song == before && session.changes == ["louder bass"])
        // Three more are others.
        let first = try #require(session.tryAFew(.pattern(trackId: "drums")))
        let more = try #require(session.tryMore())
        #expect(!Set(more.options.map(\.name)).isSubset(of: first.options.map(\.name)) && session.trying?.playing == 0)
    }

    @Test func `any other change to the song ends the try with none kept`() throws {
        let session = Self.session()
        let before = session.song
        session.tryAFew(.pattern(trackId: "bass"))
        session.hearNext()
        session.apply(said: "more reverb on the keys", intent: Intent(reply: "", ops: [Op(.updateTrack, track: before.tracks[2].with { $0.fx.reverb = 0.8 })]))
        #expect(session.trying == nil && session.song.tracks[1] == before.tracks[1] && session.song.tracks[2].fx.reverb == 0.8)
        #expect(session.changes == ["louder bass", "more reverb on the keys"])
        // Something said that changes nothing leaves the try going, on the same turn.
        session.tryAFew(.groove)
        let turn = session.trying?.turn
        session.apply(said: "nice", intent: Intent(reply: "Thanks", ops: []))
        #expect(session.trying?.turn == turn)
        // A mute, the tempo, going back, a new song: each ends it.
        session.toggleTrack("keys")
        #expect(session.trying == nil && session.song.tracks[2].muted)
        session.tryAFew(.groove)
        session.setTempo(90)
        #expect(session.trying == nil)
        session.tryAFew(.groove)
        session.goBack(before: "reverb")
        #expect(session.trying == nil && session.song.tracks[2].fx.reverb != 0.8)
        session.tryAFew(.groove)
        session.redo()
        #expect(session.trying == nil)
        session.tryAFew(.groove)
        session.load(Self.song, takes: [])
        #expect(session.trying == nil)
        session.tryAFew(.groove)
        session.replaceSong(Self.song)
        #expect(session.trying == nil && session.heard == session.song)
    }
}

/// The words for trying a few and choosing.
struct AuditionWordTests {
    static func heard(_ line: String, trying: Bool = false, last: String? = nil, in song: Song = AuditionTests.song) -> AuditionRequest? {
        parseAudition(line, song: song, lastTrackId: last, isTrying: trying)
    }

    @Test(arguments: [
        ("try a few bass lines", AuditionSubject.pattern(trackId: "bass")), ("show me some other basslines", .pattern(trackId: "bass")),
        ("give me three different drum beats", .pattern(trackId: "drums")), ("let me hear a few options for the keys", .pattern(trackId: "keys")),
        ("try a few drums", .pattern(trackId: "drums")), ("Can you try out a couple of other bass lines please?", .pattern(trackId: "bass")),
        ("try a few chords", .chords), ("can we try some different chord progressions", .chords), ("play me a few grooves", .groove),
        ("try some other sounds for the bass", .sound(trackId: "bass")), ("show me a few different piano sounds", .sound(trackId: "keys")),
        ("try a few sounds for the chords", .sound(trackId: "chords")),
    ])
    func `try a few of something`(line: String, subject: AuditionSubject) {
        #expect(Self.heard(line) == .start(subject))
    }

    @Test func `with nothing named it is the part changed last, else the groove`() {
        #expect(Self.heard("try a few", last: "bass") == .start(.pattern(trackId: "bass")))
        #expect(Self.heard("try a few") == .start(.groove))
        #expect(Self.heard("show me some options", in: DialsTests.song { $0.tracks.removeFirst() }) == .start(.chords))
        #expect(Self.heard("try a few sounds", last: "keys") == .start(.sound(trackId: "keys")))
    }

    @Test(arguments: ["try a few bass lines", "try a few sounds for the bass", "play me a few grooves", "try a few"])
    func `a part that isn't there is not some other part, and an empty song has nothing to try`(line: String) {
        let noBass = DialsTests.song { $0.tracks.removeAll { $0.role == .bass || $0.role == .drums } }
        if line != "try a few" { #expect(Self.heard(line, last: "keys", in: noBass) == nil) }
        #expect(Self.heard(line, in: DialsTests.song { $0.tracks = [] }) == nil)
    }

    @Test(arguments: [
        ("the second one", AuditionRequest.keep(1)), ("the first", .keep(0)), ("I like the third one", .keep(2)), ("number two", .keep(1)), ("let's go with the last one", .keep(-1)),
        ("keep the 2nd one please", .keep(1)), ("no, the first one", .keep(0)), ("option three", .keep(2)),
        ("that one", .keepPlaying), ("keep that", .keepPlaying), ("I like this one", .keepPlaying), ("yes", .keepPlaying), ("yes please", .keepPlaying), ("ok", .keepPlaying),
        ("none of them", .keepNone), ("neither", .keepNone), ("never mind", .keepNone), ("the original", .keepNone),
        ("some more", .more), ("try some more", .more), ("show me others", .more),
    ])
    func `choosing, while a few are playing`(line: String, request: AuditionRequest) {
        #expect(Self.heard(line, trying: true) == request)
        // With nothing being tried the same words aren't a choice.
        #expect(Self.heard(line) == nil)
    }

    @Test(arguments: [
        "give me some reverb on the keys", "try a different key", "add some strings", "make the second chord two bars", "show me the first verse",
        "give me a few more bars", "try it with more swing", "the second verse needs drums", "no drums", "add a few fills",
        // Asking for one thing, or for the thing itself, is not asking to choose.
        "give me some chords", "give me some disco chords", "give me some chords on the piano", "play me some beats", "give me a different beat",
        "try a different sound for the bass", "add drums and give me some chords", "make it faster and try some other chords",
        "can you hear me? add some chords", "i can hear three instruments",
        // A stray word over the music is not a choice.
        "it", "this", "that", "one", "three", "take two", "the one", "no", "cancel",
    ])
    func `sentences that only sound like it are read as themselves`(line: String) {
        #expect(Self.heard(line) == nil && Self.heard(line, trying: true) == nil, "\(String(describing: Self.heard(line, trying: true)))")
    }

    @Test func `places are said the way they are heard`() {
        #expect([0, 1, 2, 9].map(placeWord) == ["first", "second", "third", "third"])
    }
}
