import Foundation
import LumoraCore
import Testing
@testable import LumoraAudio

/// A change to the notes or the tempo waits for a bar line.
@Suite("Scheduler, landing on bar lines")
struct LandingTests {
    static let rate = 48_000.0

    /// One note a step on one part; the note says which set of notes it came from.
    static func notes(_ midi: Int) -> StepSource {
        { _, _ in [.note(NoteEvent(midis: [midi], len: 0.5, velocity: 1))] }
    }

    static func scheduler(bpm: Double = 120) -> LumoraAudio.Scheduler {
        let scheduler = Scheduler(sampleRate: rate)
        scheduler.bpm = bpm // at 120 a step is 6000 samples and a bar is two seconds
        scheduler.setSource(notes(60))
        scheduler.setTracks([.init(settings: TrackSettings(id: "keys", role: .keys, instrument: Role.keys.instruments[0]), queue: EventQueue(capacity: 4096))])
        scheduler.play(now: 0)
        return scheduler
    }

    /// Pumps a tenth of a second at a time, as the engine does, and gathers what was played.
    static func run(_ scheduler: LumoraAudio.Scheduler, from: Double, to: Double) -> [PlayedNote] {
        stride(from: from, to: to, by: 0.1).flatMap { scheduler.pump(now: Int64($0 * rate)) }
    }

    static func midi(_ note: PlayedNote) -> Int {
        if case .note(let n) = note.event { n.midis[0] } else { -1 }
    }

    @Test("new notes come in on the next bar line, and on no step before it")
    func landsOnTheBar() {
        let scheduler = Self.scheduler()
        var played = Self.run(scheduler, from: 0, to: 0.5)
        let step = scheduler.land(source: Self.notes(72), now: Int64(0.5 * Self.rate))
        #expect(step == 16)
        #expect(scheduler.comingStep == 16)
        played += Self.run(scheduler, from: 0.5, to: 5)
        #expect(played.map(\.absStep) == Array(0..<played.count))
        for note in played { #expect(Self.midi(note) == (note.absStep < 16 ? 60 : 72), "step \(note.absStep)") }
        #expect(scheduler.comingStep == nil)
        #expect(scheduler.landedAt == 16)
    }

    @Test("a bar line less than 150 ms away is too soon: the change takes the one after")
    func leavesRoom() {
        let scheduler = Self.scheduler()
        _ = Self.run(scheduler, from: 0, to: 1.95)
        // Bar 1 starts at 2.05 s, a tenth of a second from now.
        #expect(scheduler.land(source: Self.notes(72), now: Int64(1.95 * Self.rate)) == 32)
    }

    @Test("a second change before the first lands goes on top and takes the same bar line")
    func secondChange() {
        let scheduler = Self.scheduler()
        _ = Self.run(scheduler, from: 0, to: 0.3)
        #expect(scheduler.land(source: Self.notes(72), now: Int64(0.3 * Self.rate)) == 16)
        #expect(scheduler.land(bpm: 90, now: Int64(0.4 * Self.rate)) == 16)
        #expect(scheduler.land(source: Self.notes(84), now: Int64(1.99 * Self.rate)) == 16)
        let played = Self.run(scheduler, from: 0.3, to: 5)
        #expect(played.first { $0.absStep == 16 }.map(Self.midi) == 84)
        #expect(scheduler.settledBpm == 90)
    }

    @Test("nothing lands under a take; it lands on the first bar line after")
    func heldByATake() {
        let scheduler = Self.scheduler()
        scheduler.hold(true)
        scheduler.land(source: Self.notes(72), now: 0)
        var played = Self.run(scheduler, from: 0, to: 5) // through bar lines 16 and 32
        #expect(played.allSatisfy { Self.midi($0) == 60 })
        scheduler.hold(false)
        played = Self.run(scheduler, from: 5, to: 9)
        let first = played.first { Self.midi($0) == 72 }?.absStep
        #expect(first == 48)
        #expect(played.allSatisfy { Self.midi($0) == ($0.absStep < 48 ? 60 : 72) })
    }

    @Test("the tempo eases over the bar it lands in, then holds")
    func tempoEases() {
        let scheduler = Self.scheduler()
        scheduler.land(bpm: 150, now: 0)
        #expect(scheduler.bpm == 120)
        #expect(scheduler.settledBpm == 150)
        let played = Self.run(scheduler, from: 0, to: 8)
        let times = Dictionary(uniqueKeysWithValues: played.map { ($0.absStep, $0.time) })
        func length(_ step: Int) -> Double { times[step + 1]! - times[step]! }
        let before = 60.0 / 120 / 4, after = 60.0 / 150 / 4
        for step in 0..<16 { #expect(abs(length(step) - before) < 1e-4, "step \(step)") }
        for step in 16..<31 { #expect(length(step) > length(step + 1), "step \(step)") }
        #expect(length(16) < before)
        for step in 31..<40 { #expect(abs(length(step) - after) < 1e-4, "step \(step)") }
        #expect(scheduler.bpm == 150)
    }

    @Test("while stopped, and on a stop or a jump, a change doesn't wait")
    func noBarToWaitFor() {
        let stopped = Scheduler(sampleRate: Self.rate)
        #expect(stopped.land(source: Self.notes(72), bpm: 90, now: 0) == nil)
        #expect(stopped.bpm == 90)

        let jumped = Self.scheduler()
        _ = Self.run(jumped, from: 0, to: 0.3)
        jumped.land(source: Self.notes(72), bpm: 90, now: Int64(0.3 * Self.rate))
        jumped.seek(to: 64, now: Int64(0.3 * Self.rate))
        #expect(jumped.comingStep == nil)
        #expect(jumped.bpm == 90)
        let played = Self.run(jumped, from: 0.3, to: 1)
        #expect(played.filter { $0.absStep >= 64 }.allSatisfy { Self.midi($0) == 72 })

        let halted = Self.scheduler()
        halted.land(bpm: 90, now: 0)
        halted.stop()
        #expect(halted.bpm == 90)
    }

    @Test("setting the notes or the tempo outright still happens at once")
    func atOnce() {
        let scheduler = Self.scheduler()
        _ = Self.run(scheduler, from: 0, to: 0.3)
        scheduler.setSource(Self.notes(72))
        scheduler.bpm = 100
        let played = Self.run(scheduler, from: 0.3, to: 1)
        #expect(played.allSatisfy { Self.midi($0) == 72 })
        #expect(scheduler.bpm == 100)
    }
}
