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
}
