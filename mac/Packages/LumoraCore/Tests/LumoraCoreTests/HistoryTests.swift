import Foundation
import Testing
@testable import LumoraCore

/// Every change to the song can be taken back, by the sentence that made it.
@MainActor
struct HistoryTests {
    static let sentences = [
        "make it disco", "add some chords", "bring in a bass line", "add drums", "a bit faster", "make the bass louder",
        "add an arp", "put it in F sharp minor", "swing the drums", "more reverb on the chords", "add a pad", "slower",
        "walking bass", "take out the arp", "add a tambourine", "make the chords brighter", "half-time drums", "add strings",
        "make it a full song", "mute the drums", "make it jazz", "louder drums", "add a lead", "take out the pad",
    ]

    /// Says a sentence to the offline rules, as the app does when Claude can't be reached.
    @discardableResult
    static func say(_ sentence: String, to session: Session) -> Bool {
        let before = session.song
        let context = LocalContext(takes: session.takes, lastTrackId: session.lastTrackId, library: LibraryView(current: "", saved: []))
        session.apply(said: sentence, intent: parseLocally(sentence, song: before, context: context))
        return session.song != before
    }

    /// The same sentences on every run, so a failure can be run again (SplitMix64).
    struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    static func bytes(_ song: Song) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(song)
    }

    @Test func `twenty edits then twenty undos give the first song back, byte for byte`() throws {
        for seed in 0..<5 {
            var random = Seeded(state: UInt64(seed) &+ 0x9E37_79B9_7F4A_7C15)
            let session = Session()
            Self.say("make it disco", to: session)
            Self.say("add some chords", to: session)
            let first = try Self.bytes(session.song)
            var songs = [first], made = 0
            while made < 20 {
                let sentence = Self.sentences.randomElement(using: &random)!
                guard Self.say(sentence, to: session) else { continue }
                made += 1
                songs.append(try Self.bytes(session.song))
            }
            #expect(session.changes.count == 22, "run \(seed)")
            // Back through every song on the way, then forward through them again.
            for step in (0..<20).reversed() {
                #expect(session.undo() != nil)
                #expect(try Self.bytes(session.song) == songs[step], "run \(seed), undo to \(step)")
            }
            #expect(try Self.bytes(session.song) == first)
            #expect(session.takes.isEmpty)
            for step in 1...20 {
                #expect(session.redo() != nil)
                #expect(try Self.bytes(session.song) == songs[step], "run \(seed), redo to \(step)")
            }
            #expect(session.redo() == nil)
        }
    }

    @Test func `undo names the sentence it took back, and stops at the start`() {
        let session = Session()
        #expect(session.undo() == nil)
        Self.say("add some chords", to: session)
        Self.say("nice", to: session) // changes nothing, so there's nothing of it to take back
        Self.say("add drums", to: session)
        #expect(session.changes == ["add some chords", "add drums"])
        #expect(session.undo() == "add drums")
        #expect(session.song.tracks.map(\.role) == [.chords])
        #expect(session.undo() == "add some chords")
        #expect(session.undo() == nil)
        #expect(session.song.tracks.isEmpty)
    }

    @Test func `a new change after an undo leaves nothing to redo`() {
        let session = Session()
        Self.say("add some chords", to: session)
        Self.say("add drums", to: session)
        session.undo()
        #expect(session.canRedo)
        Self.say("bring in a bass line", to: session)
        #expect(!session.canRedo && session.redo() == nil)
        #expect(session.song.tracks.map(\.role) == [.chords, .bass])
    }

    @Test func `going back to before a change finds it by its words, and redo walks forward again`() {
        let session = Session()
        Self.say("add some chords", to: session)
        Self.say("bring in a bass line", to: session)
        Self.say("add an arp", to: session)
        Self.say("add drums", to: session)
        #expect(session.goBack(before: "the bass") == "bring in a bass line")
        #expect(session.song.tracks.map(\.role) == [.chords])
        #expect(session.redo() == "bring in a bass line")
        #expect(session.redo() == "add an arp")
        #expect(session.song.tracks.map(\.role) == [.chords, .bass, .arp])
        #expect(session.goBack(before: "arps") == "add an arp")
        #expect(session.goBack(before: "the trombone") == nil)
        #expect(session.goBack(before: "the") == nil)
        #expect(session.song.tracks.map(\.role) == [.chords, .bass])
    }

    @Test func `a change is found by what it did, and a part by the change that brought it in`() {
        let session = Session()
        Self.say("add some chords", to: session)
        Self.say("add an arp", to: session)
        Self.say("make the arp louder", to: session)
        Self.say("a bit faster", to: session)
        Self.say("add drums", to: session)
        // "Faster" never says tempo; it changed it.
        #expect(session.goBack(before: "the tempo change") == "a bit faster")
        // Before the arp is before there was one, not before it was last touched.
        #expect(session.goBack(before: "the arp") == "add an arp")
        #expect(session.song.tracks.map(\.role) == [.chords])
        // A part is found by its instrument too, whatever word asked for it.
        let instrument = session.song.tracks[0].instrument.rawValue.replacingOccurrences(of: "_", with: " ")
        #expect(session.goBack(before: "the \(instrument)") == "add some chords")
    }

    @Test func `only the last hundred changes are kept`() {
        let session = Session()
        Self.say("add some chords", to: session)
        for i in 0..<(History.depth + 5) { session.setTempo(Double(80 + i)) }
        #expect(session.changes.count == History.depth)
        var steps = 0
        while session.undo() != nil { steps += 1 }
        #expect(steps == History.depth && session.song.bpm == 84)
    }

    @Test func `words that arrive late for a take survive an undo of something else, and of the take`() throws {
        let session = Session()
        Self.say("add an arp", to: session)
        var handle = session.addTake(RecordedMelody(bars: 1, startBar: 0, notes: []), trackId: "arp")
        session.setTempo(100)
        handle = try #require(session.setLyrics(handle, "shine"))
        session.undo() // the tempo
        #expect(session.takes.map(\.lyrics) == ["shine"])
        handle = try #require(session.setLyrics(handle, "shine on")) // the handle is still good
        session.undo() // the take
        #expect(session.takes.isEmpty)
        #expect(session.setLyrics(handle, "shine on me") != nil) // kept for when it's put back
        session.redo()
        #expect(session.takes.map(\.lyrics) == ["shine on me"])
        // Once it can't be put back, it's gone, and a new take doesn't reuse its name.
        session.undo()
        session.setTempo(90)
        let next = session.addTake(RecordedMelody(bars: 1, startBar: 0, notes: []), trackId: "arp")
        #expect(next.take.id == "take1" && session.takes.count == 1)
    }

    @Test func `undo gives back what "it" meant`() {
        let session = Session()
        Self.say("add some chords", to: session)
        Self.say("add an arp", to: session)
        #expect(session.lastTrackId == "arp")
        session.undo()
        #expect(session.lastTrackId == "chords")
    }

    @Test func `undo leaves playing as it is, and takes a sung take, a tap and a mute back too`() {
        let session = Session()
        Self.say("add some chords", to: session)
        Self.say("add an arp", to: session)
        session.togglePlaying()
        let playing = session.song.playing
        #expect(session.changes.count == 2) // starting and stopping isn't a change to the song

        session.addTake(RecordedMelody(bars: 1, startBar: 0, notes: []), trackId: "arp")
        session.setTempo(session.song.bpm + 10)
        session.toggleTrack("chords")
        #expect(session.changes.count == 5)
        session.undo()
        #expect(session.song.tracks.first { $0.id == "chords" }?.muted == false)
        session.undo()
        session.undo()
        #expect(session.takes.isEmpty && session.song.tracks.first { $0.id == "arp" }?.melodyId == nil)
        #expect(session.song.playing == playing)
        session.redo()
        #expect(session.takes.count == 1)
    }

    @Test func `opening another song forgets this one's changes`() {
        let session = Session()
        Self.say("add some chords", to: session)
        session.load(.empty(), takes: [])
        #expect(session.changes.isEmpty && session.undo() == nil)
    }

    @Test func `the offline rules hear undo, redo and going back, and only as whole requests`() {
        func command(_ said: String) -> SongCommand? { parseSongCommand(said, library: LibraryView(current: "", saved: ["Night Drive"])) }
        for said in ["undo", "Undo that.", "no, take that back", "oops, undo", "go back", "scrap that", "I liked it better before", "put it back the way it was"] {
            #expect(command(said) == SongCommand(.undo), "\(said)")
        }
        for said in ["redo", "redo that", "undo the undo"] { #expect(command(said) == SongCommand(.redo), "\(said)") }
        #expect(command("go back to before the piano") == SongCommand(.back, name: "the piano"))
        #expect(command("go back to before I added the piano") == SongCommand(.back, name: "the piano"))
        #expect(command("undo the tempo change") == SongCommand(.back, name: "tempo change"))
        #expect(command("it was better before the strings") == SongCommand(.back, name: "the strings"))
        #expect(command("go back to Night Drive") == SongCommand(.load, name: "Night Drive"))
        // A kept song wins over a change of the same words.
        #expect(parseSongCommand("go back to Before Sunrise", library: LibraryView(current: "", saved: ["Before Sunrise"])) == SongCommand(.load, name: "Before Sunrise"))
        // Not requests to take a change back, or ones the rules can't tell apart.
        for said in ["take the bass back in", "bring the drums back", "put the bass back", "make it sound undone", "take that out", "never mind", "bring that back", "bring that back in", "put that back", "go back to the chorus"] {
            #expect(command(said) == nil, "\(said)")
        }
        #expect(SongCommand(.back).meaning == .history(.undo) && SongCommand(.back, name: "").meaning == .history(.undo))
        #expect(SongCommand(.back, name: "piano").meaning == .history(.back(before: "piano")))
    }
}
