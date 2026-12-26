import Foundation
import Synchronization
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
        #expect(scheduler.takeLanded()?.step == 16)
        #expect(scheduler.takeLanded() == nil)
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

    @Test("the parts land with the notes: one on its way out plays to the bar line, one on its way in starts there")
    func partsLandToo() {
        let scheduler = Self.scheduler()
        _ = Self.run(scheduler, from: 0, to: 0.3)
        let bass = Scheduler.Slot(settings: TrackSettings(id: "bass", role: .bass, instrument: Role.bass.instruments[0]), queue: EventQueue(capacity: 4096))
        scheduler.land(id: 7, slots: [bass], now: Int64(0.3 * Self.rate))
        let played = Self.run(scheduler, from: 0.3, to: 5)
        #expect(played.allSatisfy { $0.trackID == ($0.absStep < 16 ? "keys" : "bass") })
        #expect(scheduler.takeLanded() == Scheduler.Landed(id: 7, step: 16, time: 98_400))
    }

    @Test("a change made while a step's notes are being worked out is never lost or undone")
    func duringAPump() {
        // The step source runs with the clock unlocked, so it can stand in for another thread.
        let scheduler = Self.scheduler()
        let calls = Mutex(0)
        scheduler.land(source: Self.notes(72), bpm: 150, now: 0)
        _ = Self.run(scheduler, from: 0, to: 1.9)
        scheduler.setSource { _, step in
            // Step 16 is where the waiting change would land. On the step before it: new notes and a new tempo, at once.
            if step == 15, calls.withLock({ $0 += 1; return $0 }) == 1 {
                scheduler.setSource(Self.notes(84))
                scheduler.bpm = 100
            }
            return []
        }
        let played = Self.run(scheduler, from: 1.9, to: 5)
        #expect(played.filter { $0.absStep >= 16 }.allSatisfy { Self.midi($0) == 84 })
        #expect(scheduler.bpm == 100 && scheduler.comingStep == nil)

        // A hold set on the step before the bar line holds that bar line.
        let held = Self.scheduler()
        _ = Self.run(held, from: 0, to: 1.9)
        let once = Mutex(false)
        held.setSource { _, step in
            if step == 15, !once.withLock({ let was = $0; $0 = true; return was }) { held.hold(true) }
            return [.note(NoteEvent(midis: [60], len: 0.5, velocity: 1))]
        }
        held.land(source: Self.notes(72), now: Int64(1.9 * Self.rate))
        #expect(held.comingStep == 16)
        #expect(Self.run(held, from: 1.9, to: 7).allSatisfy { Self.midi($0) == 60 })
        #expect(held.comingStep != nil)
    }

    @Test("a stop or a jump in the middle of an ease leaves the tempo where it was going")
    func stopMidEase() {
        let scheduler = Self.scheduler()
        scheduler.land(bpm: 150, now: 0)
        _ = Self.run(scheduler, from: 0, to: 2.6) // into the easing bar
        #expect(scheduler.bpm > 120 && scheduler.bpm < 150)
        scheduler.land(source: Self.notes(72), now: Int64(2.6 * Self.rate))
        scheduler.seek(to: 0, now: Int64(2.6 * Self.rate))
        #expect(scheduler.bpm == 150)
    }

    @Test("the next bar line is found through an easing tempo, as it will be played")
    func nextBarThroughAnEase() {
        let scheduler = Self.scheduler()
        scheduler.land(bpm: 90, now: 0)
        let played = Self.run(scheduler, from: 0, to: 2.3) // a little into the easing bar, which starts at 2.05 s
        #expect(played.contains { $0.absStep == 17 })
        let said = scheduler.nextBar(now: Int64(2.3 * Self.rate), minLead: 0.15)
        let later = Self.run(scheduler, from: 2.3, to: 8)
        let real = later.first { $0.absStep == 32 }!.time
        #expect(said.bar == 2)
        #expect(abs(Double(said.time) / Self.rate - real) < 0.001)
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
