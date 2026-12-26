import LumoraAudio
import LumoraCore
import Testing
@testable import LumoraStudio

/// The score is what the engine plays, and a change to it comes in on a bar line.
@MainActor
struct LandingTests {
    static func song(_ sentences: String...) -> Song { SpokenSong.make(saying: sentences).song }

    static let loop = song("make it disco", "D minor 7 two bars into F major 7 into G", "bring in a bass line", "add drums")

    /// An offline engine playing through `Playback`, and every note it queues.
    @MainActor
    final class Rig {
        let engine: AudioEngine
        let playback: Playback
        var played: [PlayedNote] = []
        private var token: NoteSubscription?

        init() throws {
            engine = try AudioEngine(mode: .offline, library: nil, silent: true)
            playback = Playback(engine: engine)
            token = engine.onSchedule { [weak self] note, _ in self?.played.append(note) }
        }

        func notes(_ range: Range<Int>) -> [Score.Note] {
            played.filter { range.contains($0.absStep) }.map { Score.Note(trackID: $0.trackID, role: $0.role, step: $0.absStep, event: $0.event) }
        }
    }

    @Test func `the score's notes are the notes the engine queues`() throws {
        var arranged = Self.loop
        arranged.form = SongForm(sections: arrangeSong(arranged, seconds: 60))
        let jazz = Self.song("make it jazz", "add some chords", "walking bass", "add drums", "add an arp")
        for song in [Self.loop, arranged, jazz] {
            let rig = try Rig()
            rig.playback.update(song, takes: [])
            _ = try rig.engine.render(seconds: 20)
            let steps = 0..<(rig.played.map(\.absStep).max() ?? 0)
            #expect(steps.count > 100)
            #expect(rig.notes(steps) == Score(song: song).notes(in: steps))
        }
    }

    @Test func `new notes come in on the next bar line and nowhere before it`() throws {
        let rig = try Rig()
        let before = Self.loop
        var after = before
        after.tracks = after.tracks.map { $0.role == .bass ? $0.with { $0.pattern = .walking } : $0 }
        rig.playback.update(before, takes: [])
        _ = try rig.engine.render(seconds: 0.7)
        rig.playback.update(after, takes: [])
        let lands = try #require(rig.engine.comingStep)
        #expect(lands % stepsPerBar == 0 && lands > rig.engine.currentStep)
        _ = try rig.engine.render(seconds: 6)
        #expect(rig.engine.comingStep == nil)
        let end = try #require(rig.played.map(\.absStep).max())
        #expect(end > lands + 16)
        #expect(rig.notes(0..<lands) == Score(song: before).notes(in: 0..<lands))
        #expect(rig.notes(lands..<end) == Score(song: after).notes(in: lands..<end))
        #expect(Score(song: before).notes(in: lands..<end) != Score(song: after).notes(in: lands..<end))
    }

    @Test func `a part taken out plays to the bar line, then goes`() throws {
        let rig = try Rig()
        var after = Self.loop
        after.tracks.removeAll { $0.role == .bass }
        rig.playback.update(Self.loop, takes: [])
        _ = try rig.engine.render(seconds: 0.7)
        rig.playback.update(after, takes: [])
        let lands = try #require(rig.engine.comingStep)
        _ = try rig.engine.render(seconds: 5)
        let bass = rig.played.filter { $0.role == .bass }.map(\.absStep)
        #expect(bass.contains { $0 > 6 && $0 < lands })
        #expect(!bass.contains { $0 >= lands })
    }

    @Test func `a level, an effect or a mute is heard at once; a tempo eases in from the bar line`() throws {
        let rig = try Rig()
        rig.playback.update(Self.loop, takes: [])
        _ = try rig.engine.render(seconds: 0.7)
        var quieter = Self.loop
        quieter.tracks = quieter.tracks.map { $0.with { $0.volume = 0.2; $0.fx.reverb = 0.9; $0.muted = $0.role == .drums } }
        rig.playback.update(quieter, takes: [])
        #expect(rig.engine.comingStep == nil)
        let mutedAt = rig.engine.currentStep
        _ = try rig.engine.render(seconds: 1)
        #expect(!rig.played.contains { $0.role == .drums && $0.absStep > mutedAt })

        var faster = quieter
        faster.bpm = quieter.bpm + 20
        rig.playback.update(faster, takes: [])
        #expect(rig.engine.comingStep != nil)
        #expect(rig.engine.bpm == quieter.bpm && rig.engine.settledBpm == faster.bpm)
        _ = try rig.engine.render(seconds: 6)
        #expect(rig.engine.bpm == faster.bpm)
    }

    @Test func `nothing lands under a take being sung`() throws {
        let rig = try Rig()
        var after = Self.loop
        after.tracks = after.tracks.map { $0.role == .bass ? $0.with { $0.pattern = .walking } : $0 }
        rig.playback.update(Self.loop, takes: [])
        rig.playback.hold(true)
        rig.playback.update(after, takes: [])
        _ = try rig.engine.render(seconds: 5)
        #expect(rig.engine.comingStep != nil)
        rig.playback.hold(false)
        _ = try rig.engine.render(seconds: 3)
        #expect(rig.engine.comingStep == nil)
    }

    @Test func `while stopped, a change is there when play starts`() throws {
        let rig = try Rig()
        var stopped = Self.loop
        stopped.playing = false
        rig.playback.update(stopped, takes: [])
        #expect(rig.engine.comingStep == nil)
        rig.playback.update(Self.loop, takes: [])
        _ = try rig.engine.render(seconds: 2)
        #expect(rig.notes(0..<16) == Score(song: Self.loop).notes(in: 0..<16))
    }
}
