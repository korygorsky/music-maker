import AVFoundation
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

        init(silent: Bool = true) throws {
            engine = try AudioEngine(mode: .offline, library: nil, silent: silent)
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

    /// How loud one part is over a stretch of the song, soloed by rendering the same edits with the others silent.
    static func level(of role: Role, from: Double, to: Double, edits: (Rig) throws -> Void) throws -> Double {
        let rig = try Rig(silent: false)
        var only = Self.loop
        only.tracks = only.tracks.map { $0.role == role ? $0 : $0.with { $0.volume = 0 } }
        rig.playback.update(only, takes: [])
        let before = try rig.engine.render(seconds: 0.7)
        try edits(rig)
        let after = try rig.engine.render(seconds: to - 0.7)
        let rate = after.format.sampleRate
        _ = before
        let samples = UnsafeBufferPointer(start: after.floatChannelData![0], count: Int(after.frameLength))
        let part = samples[Int((from - 0.7) * rate)..<Int((to - 0.7) * rate)]
        return 10 * log10(Double(part.reduce(0) { $0 + $1 * $1 }) / Double(part.count) + 1e-12)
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

    @Test func `a part on its way out is still heard right up to the bar line, even when another edit follows`() throws {
        // The bar after the edit starts at 60 / bpm * 4 seconds (plus the 50 ms lead).
        let bar = 240 / Self.loop.bpm + 0.05
        let level = try Self.level(of: .bass, from: bar - 0.4, to: bar - 0.05) { rig in
            var only = Self.loop
            only.tracks = only.tracks.filter { $0.role != .bass }.map { $0.with { $0.volume = 0 } }
            rig.playback.update(only, takes: [])
            // A second edit before the bar line, to a level only.
            only.tracks = only.tracks.map { $0.with { $0.fx.reverb = 0.9 } }
            rig.playback.update(only, takes: [])
        }
        let gone = try Self.level(of: .bass, from: bar * 2 - 0.4, to: bar * 2 - 0.05) { rig in
            var only = Self.loop
            only.tracks = only.tracks.filter { $0.role != .bass }.map { $0.with { $0.volume = 0 } }
            rig.playback.update(only, takes: [])
        }
        #expect(level > -50)
        #expect(gone < level - 30)
    }

    @Test func `a second edit before the first lands keeps the bar line, and both are heard from it`() throws {
        let rig = try Rig()
        rig.playback.update(Self.loop, takes: [])
        _ = try rig.engine.render(seconds: 0.5)
        var one = Self.loop
        one.tracks = one.tracks.map { $0.role == .bass ? $0.with { $0.pattern = .walking } : $0 }
        rig.playback.update(one, takes: [])
        let lands = try #require(rig.engine.comingStep)
        _ = try rig.engine.render(seconds: 0.3)
        var two = one
        two.tracks.removeAll { $0.role == .drums }
        two.bpm += 15
        rig.playback.update(two, takes: [])
        #expect(rig.engine.comingStep == lands)
        _ = try rig.engine.render(seconds: 6)
        let end = try #require(rig.played.map(\.absStep).max())
        #expect(rig.notes(0..<lands) == Score(song: Self.loop).notes(in: 0..<lands))
        #expect(rig.notes(lands..<end) == Score(song: two).notes(in: lands..<end))
        #expect(rig.engine.bpm == two.bpm)
    }

    @Test func `muting everything and bringing a part back carries on in place`() throws {
        let rig = try Rig()
        rig.playback.update(Self.loop, takes: [])
        _ = try rig.engine.render(seconds: 3)
        var muted = Self.loop
        muted.tracks = muted.tracks.map { $0.with { $0.muted = true } }
        rig.playback.update(muted, takes: [])
        _ = try rig.engine.render(seconds: 1)
        let step = rig.engine.currentStep
        rig.playback.update(Self.loop, takes: [])
        _ = try rig.engine.render(seconds: 0.5)
        #expect(rig.engine.currentStep > step)
    }

    @Test func `an empty song's first notes start at once from the top of a bar, but not under a take`() throws {
        var empty = Self.loop
        empty.tracks = []
        for held in [false, true] {
            let rig = try Rig()
            rig.playback.update(empty, takes: [])
            _ = try rig.engine.render(seconds: 1.3)
            rig.playback.hold(held)
            rig.playback.update(Self.loop, takes: [])
            #expect(rig.engine.comingStep == nil)
            let before = rig.played.count
            _ = try rig.engine.render(seconds: 0.5)
            let first = try #require(rig.played.dropFirst(before).first?.absStep)
            #expect(held ? first > 8 : first == 0)
        }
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
