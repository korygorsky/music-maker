import Foundation
import Testing
@testable import LumoraCore

/// Start from a feeling: no music words, and a whole loop comes back.
struct FeelingsTests {
    static let said: [(String, String)] = [
        ("something for a rainy Sunday", "a rainy day"), ("Make me a night drive.", "a night drive"), ("a party on the beach", "a party"),
        ("something happy for the summer", "a sunny day"), ("I'm sad today", "something sad"), ("a lullaby for my baby", "a lullaby"),
        ("something calm to relax to", "something calm"), ("epic, like a movie trailer", "something epic"), ("music for the gym", "a workout"),
        ("something romantic for dinner", "something romantic"), ("spooky halloween music", "something spooky"), ("it should feel like old memories", "old memories"),
    ]

    @Test func `every feeling is a playing loop of at least four parts, each one sounding`() throws {
        #expect(feelings.count >= 10 && Set(feelings.map(\.name)).count == feelings.count)
        for feeling in feelings {
            let made = applyOps(.empty(), feeling.ops, takes: [])
            #expect(made.warnings.isEmpty, "\(feeling.name): \(made.warnings)")
            let song = made.song
            #expect(song.playing && song.bpm == feeling.bpm && song.key == feeling.key && song.progression.map(\.chord) == feeling.chords, "\(feeling.name)")
            #expect(song.tracks.count >= 4 && song.tracks.allSatisfy { !$0.muted && $0.volume > 0.2 }, "\(feeling.name)")
            // Nothing was put right on the way in: each part has a sound and a way of playing its role allows.
            #expect(song.tracks == feeling.parts, "\(feeling.name)")
            for track in song.tracks {
                #expect(track.role.instruments.contains(track.instrument) && track.role.patterns.contains(track.pattern), "\(feeling.name) \(track.id)")
            }
            #expect(feeling.chords.allSatisfy { parseChord($0) != nil }, "\(feeling.name)")
            // Every part has notes to play, and something keeps the bottom.
            let notes = Score(song: song).notes(in: 0..<64)
            for track in song.tracks { #expect(notes.contains { $0.trackID == track.id }, "\(feeling.name): the \(track.id) is silent") }
            #expect(song.tracks.contains { $0.role == .bass })
        }
    }

    @Test(arguments: said)
    func `a feeling said to an empty song is found`(line: String, name: String) throws {
        let intent = try #require(parseFeeling(line, song: .empty()))
        let feeling = try #require(feelings.first { $0.name == name })
        #expect(intent.reply == "\(feeling.reply). Say what to change" && intent.ops.count == feeling.ops.count)
        #expect(applyOps(.empty(), intent.ops, takes: []).song.bpm == feeling.bpm)
    }

    @Test func `each feeling's own example finds it`() {
        for feeling in feelings {
            #expect(parseFeeling(feeling.example, song: .empty())?.reply.hasPrefix(feeling.reply) == true, "\(feeling.example)")
        }
    }

    @Test func `with parts already there a feeling is a change, not a new start; and plain requests aren't feelings`() {
        #expect(parseFeeling("something for a rainy Sunday", song: DialsTests.song()) == nil)
        for line in ["add some drums", "give me a disco beat", "a piano", "120 bpm", "what can I say?", "hello"] {
            #expect(parseFeeling(line, song: .empty()) == nil, "\(line)")
        }
    }

    @Test(arguments: [
        // Chatter, complaints, questions, and saying what it shouldn't be.
        "I love this", "I love you", "that's sweet", "I'm happy with that", "remember what I said", "I'm going out", "be quiet", "it's too quiet",
        "not sad", "nothing sad please", "I don't want anything sad, something upbeat", "what's a good tempo for running", "more energy", "blue", "alone", "five stars",
        // More than the feeling: Claude would honour the rest.
        "make a movie soundtrack with a saxophone and a cello", "a film score with timpani", "a song for my wedding with violin and harp",
        "a love song with acoustic guitar", "bossa nova for dinner", "a quiet storm r&b ballad at 70", "give me something like Daft Punk, around midnight",
        "retro video game music", "reggae for the beach", "a happy ukulele tune", "heavy metal, angry", "country song about a broken heart", "sad guitar",
        "something calm with a flute", "a gentle waltz in 3/4", "chill hop", "something spooky with a theremin", "a sad piano", "something sad at 90 bpm",
        // Titles, and songs to open.
        "sweet child o mine", "sweet dreams by eurythmics", "baby shark", "something like the star wars theme", "I want to make a song about my baby",
        "home alone theme", "happy birthday", "open my dream song", "play my wedding song",
    ])
    func `a sentence with more in it than a feeling isn't a start`(line: String) {
        #expect(parseFeeling(line, song: .empty()) == nil)
        let rules = parseLocally(line, song: .empty(), context: LocalContext(takes: [], lastTrackId: nil, library: LibraryView(current: "", saved: [])))
        #expect(rules.ops.count < 4)
    }

    @Test func `from any feeling, the first thing offered each time leads to a song, and nothing is offered twice`() throws {
        for feeling in feelings {
            var song = applyOps(.empty(), feeling.ops, takes: []).song
            var said: [String] = []
            while song.form == nil, said.count < 6 {
                let next = try #require(youCouldSay(song, it: nil, isTrying: false).first)
                #expect(!said.contains(next), "\(feeling.name): offered “\(next)” twice")
                said.append(next)
                let intent = parseLocally(next, song: song, context: LocalContext(takes: [], lastTrackId: nil, library: LibraryView(current: "", saved: [])))
                let after = applyOps(song, intent.ops, takes: []).song
                #expect(after != song, "\(feeling.name): “\(next)” did nothing")
                song = after
            }
            #expect(song.form != nil, "\(feeling.name): \(said)")
        }
    }

    @Test func `what's said of a start is its parts, not a tempo nobody heard change`() {
        let made = applyOps(.empty(), feelings[0].ops, takes: []).song
        let named = nameChanges(from: .empty(), to: made)
        #expect(named.count == made.tracks.count && named.allSatisfy { $0.term.contains("track") })
        #expect(made.tracks.map(\.id).contains("clap") == false && applyOps(.empty(), feelings[2].ops, takes: []).song.tracks.map(\.id).contains("clap"))
    }
}
