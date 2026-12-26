// The step clock. It runs on the audio clock, not on timers: each pump looks ahead about 100 ms of
// sample time and gives every event in that window an exact sample time, so the timing doesn't depend on
// the main thread, the timer's wake-ups or whether the app is in front (in the web view, timers dropped
// to 7/s when minimized). Step times add up as doubles, so nothing drifts.
//
// A change to the notes or the tempo doesn't cut in mid-bar: it waits as the one `Coming` change and lands
// on a bar line, the tempo easing over that bar. `setSource` and `bpm` still change things at once, for when
// nothing is playing or the notes are the same.
import LumoraCore
import Foundation
import Synchronization

final class Scheduler: Sendable {
    struct Slot {
        var settings: TrackSettings
        var queue: EventQueue<TrackCommand>
    }

    /// A change on its way: what replaces the notes and the tempo, and the bar line it lands on.
    private struct Coming {
        var source: StepSource?
        var bpm: Double?
        /// The first step it may land on. It lands on the first bar line from here on that isn't held.
        var step: Int
        /// Tells this change from one that replaced it while a pump was running.
        var serial: Int
    }

    /// The tempo on its way from one value to another, a step at a time.
    private struct Ramp {
        var from: Double
        var to: Double
        var start: Int
        var steps: Int

        func bpm(at step: Int) -> Double { from + (to - from) * min(1, Double(step - start + 1) / Double(steps)) }
        func isOver(at step: Int) -> Bool { step - start + 1 >= steps }
    }

    private struct State {
        var bpm = 120.0
        var ramp: Ramp?
        var coming: Coming?
        var serial = 0
        /// While held (someone is singing a take), nothing lands.
        var held = false
        /// The step the last change landed on.
        var landedAt: Int?
        var playing = false
        var nextStep = 0
        var nextStepTime = 0.0 // sample time of `nextStep`
        /// Where play or a jump last started from: the position doesn't read as before it while its first step waits.
        var startedAt = 0
        var lastNow: Int64 = 0
        var tracks: [String: Slot] = [:]
        var order: [String] = []
        var source: StepSource = { _, _ in [] }
        /// Bumped by play and stop, so a pump that ran across one doesn't write back stale positions.
        var epoch = 0
    }

    let sampleRate: Double
    /// How far ahead events are placed.
    let lookahead: Double
    /// How far after `play()` the first step lands, so it is never late.
    let startLead = 0.05
    private let state = Mutex(State())

    init(sampleRate: Double, lookahead: Double = 0.1) {
        self.sampleRate = sampleRate
        self.lookahead = lookahead
    }

    /// The tempo now. Setting it changes it at once, and drops any tempo on its way.
    var bpm: Double {
        get { state.withLock { $0.bpm } }
        set {
            state.withLock { s in
                s.bpm = Self.inRange(newValue)
                s.ramp = nil
                s.coming?.bpm = nil
            }
        }
    }

    /// The tempo once everything on its way has landed.
    var settledBpm: Double { state.withLock { $0.coming?.bpm ?? $0.ramp?.to ?? $0.bpm } }

    /// The step a waiting change lands on at the earliest; nil when nothing is waiting.
    var comingStep: Int? { state.withLock { $0.coming?.step } }

    /// The step the last change landed on.
    var landedAt: Int? { state.withLock { $0.landedAt } }

    private static func inRange(_ bpm: Double) -> Double { max(20, min(400, bpm)) }

    /// Changes the notes, the tempo or both on the next bar line at least `minLead` seconds away; the tempo
    /// eases over that bar. A change already waiting keeps its bar line and takes these on top. While stopped
    /// there is no bar to wait for, so it happens at once. Returns the step it lands on, nil for at once.
    @discardableResult
    func land(source: StepSource? = nil, bpm: Double? = nil, now: Int64, minLead: Double = 0.15) -> Int? {
        let bar = nextBar(now: now, minLead: minLead).bar
        return state.withLock { s in
            guard s.playing else {
                if let source { s.source = source }
                if let bpm { s.bpm = Self.inRange(bpm) }
                return nil
            }
            s.serial += 1
            var coming = s.coming ?? Coming(step: bar * stepsPerBar, serial: s.serial)
            coming.serial = s.serial
            if let source { coming.source = source }
            if let bpm { coming.bpm = Self.inRange(bpm) }
            s.coming = coming
            return coming.step
        }
    }

    /// Holds changes back while a take is being sung, and lets them land on the next bar line after it.
    func hold(_ on: Bool) { state.withLock { $0.held = on } }

    var isPlaying: Bool { state.withLock { $0.playing } }

    /// The last step scheduled.
    var currentStep: Int { state.withLock { max(0, $0.nextStep - 1) } }

    /// Changes the notes from the next step. A change of notes on its way is dropped for this one.
    func setSource(_ source: @escaping StepSource) {
        state.withLock { s in
            s.source = source
            s.coming?.source = nil
        }
    }

    func setTracks(_ slots: [Slot]) {
        state.withLock { s in
            s.tracks = Dictionary(uniqueKeysWithValues: slots.map { ($0.settings.id, $0) })
            s.order = slots.map(\.settings.id)
        }
    }

    /// Starts the transport from step 0 (bar 0) `startLead` after `now`.
    func play(now: Int64) {
        state.withLock { s in
            guard !s.playing else { return }
            s.playing = true
            s.epoch += 1
            s.nextStep = 0
            s.startedAt = 0
            s.nextStepTime = Double(now) + startLead * sampleRate
            s.lastNow = now
        }
    }

    func stop() {
        state.withLock { s in
            s.playing = false
            s.epoch += 1
            Self.landNow(&s)
        }
    }

    /// Carries on from `step` instead of where it was, `startLead` after `now`. Notes already placed (the next
    /// tenth of a second) still sound. Does nothing while stopped: play starts from the top.
    func seek(to step: Int, now: Int64) {
        state.withLock { s in
            guard s.playing else { return }
            s.epoch += 1
            // A jump is a break in the music already: what was waiting for a bar line comes in with it.
            Self.landNow(&s)
            s.nextStep = max(0, step)
            s.startedAt = s.nextStep
            s.nextStepTime = Double(now) + startLead * sampleRate
            s.lastNow = now
        }
    }

    /// Where the transport is at `now`, in steps and parts of a step, for drawing a playhead. Nil while stopped.
    func position(now: Int64) -> Double? {
        state.withLock { s in
            guard s.playing else { return nil }
            return max(Double(s.startedAt), Double(s.nextStep) - (s.nextStepTime - Double(now)) / stepFrames(s.bpm))
        }
    }

    private func stepFrames(_ bpm: Double) -> Double { 60 / bpm / 4 * sampleRate }

    /// What's waiting takes over without a bar line or an ease: for a stop or a jump.
    private static func landNow(_ s: inout State) {
        if let coming = s.coming {
            if let source = coming.source { s.source = source }
            if let bpm = coming.bpm { s.bpm = bpm }
        } else if let ramp = s.ramp {
            s.bpm = ramp.to
        }
        s.coming = nil
        s.ramp = nil
    }

    /// Before `step` is placed: lands a waiting change if this is its bar line, and moves the tempo along.
    /// Returns whether a change landed.
    private static func arrive(at step: Int, _ s: inout State) -> Bool {
        var landed = false
        if let coming = s.coming, !s.held, step >= coming.step, step % stepsPerBar == 0 {
            if let source = coming.source { s.source = source }
            if let bpm = coming.bpm, bpm != s.bpm { s.ramp = Ramp(from: s.bpm, to: bpm, start: step, steps: stepsPerBar) }
            s.coming = nil
            s.landedAt = step
            landed = true
        }
        if let ramp = s.ramp {
            s.bpm = ramp.bpm(at: step)
            if ramp.isOver(at: step) { s.ramp = nil }
        }
        return landed
    }

    /// The next bar line at least `minLead` seconds after `now`: its sample time and bar number.
    func nextBar(now: Int64, minLead: Double) -> (time: Int64, bar: Int) {
        state.withLock { s in
            let step = stepFrames(s.bpm)
            if !s.playing {
                let t = Double(now) + max(minLead, startLead) * sampleRate
                return (Int64(t.rounded()), 0)
            }
            var toBar = (stepsPerBar - s.nextStep % stepsPerBar) % stepsPerBar
            var time = s.nextStepTime + Double(toBar) * step
            while time - Double(now) < minLead * sampleRate {
                time += Double(stepsPerBar) * step
                toBar += stepsPerBar
            }
            return (Int64(time.rounded()), (s.nextStep + toBar) / stepsPerBar)
        }
    }

    /// Schedules every step that starts before `now + lookahead` into the tracks' queues, and returns what
    /// was scheduled for the played-note feed. Called from one thread at a time. The step source is called
    /// with the lock released, so reading the transport never waits on the song.
    func pump(now: Int64) -> [PlayedNote] {
        let horizon = Double(now) + lookahead * sampleRate
        guard var s = state.withLock({ s -> State? in
            guard s.playing else { return nil }
            // The audio clock went backwards (the device changed and the engine restarted): pick the beat
            // up again from here rather than scheduling into the past.
            if now < s.lastNow { s.nextStepTime = Double(now) + startLead * sampleRate }
            // Or it went on without us (the sound was stopped for a while): skip the steps missed, on the beat,
            // rather than playing them all at once.
            let behind = Double(now) - s.nextStepTime
            if behind > lookahead * sampleRate {
                let missed = (behind / stepFrames(s.bpm)).rounded(.up)
                s.nextStep += Int(missed)
                s.nextStepTime += missed * stepFrames(s.bpm)
            }
            s.lastNow = now
            return s.nextStepTime < horizon ? s : nil
        }) else { return [] }

        var played: [PlayedNote] = []
        let waiting = s.coming?.serial
        var landed = false, eased = s.ramp != nil
        while s.nextStepTime < horizon {
            if Self.arrive(at: s.nextStep, &s) { landed = true }
            eased = eased || s.ramp != nil
            let step = stepFrames(s.bpm)
            for id in s.order {
                guard let slot = s.tracks[id], !slot.settings.muted else { continue }
                for event in s.source(id, s.nextStep) {
                    let time = Int64(max(Double(now), s.nextStepTime + event.offset * step).rounded())
                    let velocity = Float(event.velocity)
                    let duration: Double
                    switch event {
                    case .note(let n):
                        duration = max(0.03, n.len * step / sampleRate)
                        for midi in n.midis {
                            slot.queue.push(.note(time: time, midi: Int16(clamp(midi + slot.settings.instrument.soundsUp, 0, 127)),
                                                  velocity: velocity, durationFrames: Int32(duration * sampleRate),
                                                  index: Int32(n.index ?? 0)))
                        }
                    case .hit(let h):
                        duration = 0.1
                        slot.queue.push(.hit(time: time, h.hit, velocity: velocity))
                    }
                    played.append(PlayedNote(trackID: id, role: slot.settings.role, event: event, absStep: s.nextStep,
                                             time: Double(time) / sampleRate, duration: duration))
                }
            }
            s.nextStep += 1
            s.nextStepTime += step
        }
        state.withLock { current in
            guard current.epoch == s.epoch else { return }
            current.nextStep = s.nextStep
            current.nextStepTime = s.nextStepTime
            if landed {
                current.source = s.source
                current.landedAt = s.landedAt
                // One that replaced it while this pump ran waits for the next bar line.
                if current.coming?.serial == waiting { current.coming = nil }
            }
            if landed || eased {
                current.bpm = s.bpm
                current.ramp = s.ramp
            }
        }
        return played
    }
}
