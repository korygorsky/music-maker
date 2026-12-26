// The step clock. It runs on the audio clock, not on timers: each pump looks ahead about 100 ms of
// sample time and gives every event in that window an exact sample time, so the timing doesn't depend on
// the main thread, the timer's wake-ups or whether the app is in front (in the web view, timers dropped
// to 7/s when minimized). Step times add up as doubles, so nothing drifts.
//
// A change to the notes, the parts or the tempo doesn't cut in mid-bar: it waits as the one `Coming` change
// and lands whole on a bar line, the tempo easing over that bar. `setSource`, `setTracks` and `bpm` still
// change things at once, for when nothing is playing or the notes are the same.
import LumoraCore
import Foundation
import Synchronization

final class Scheduler: Sendable {
    struct Slot {
        var settings: TrackSettings
        var queue: EventQueue<TrackCommand>
    }

    /// A change that landed: which one, and the bar line it landed on.
    struct Landed: Equatable {
        var id: Int
        var step: Int
        /// Sample time of that bar line.
        var time: Int64
        /// Not on a bar line: a stop or a jump brought it in where the song was.
        var atOnce = false
    }

    /// A change on its way: what replaces the notes, the parts and the tempo, and the bar line it lands on.
    private struct Coming {
        /// The caller's name for it, handed back when it lands.
        var id: Int
        var source: StepSource?
        var slots: [Slot]?
        var bpm: Double?
        /// The first step it may land on. It lands on the first bar line from here on that isn't held.
        var step: Int

        var isEmpty: Bool { source == nil && slots == nil && bpm == nil }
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
        /// While held (someone is singing a take), nothing lands.
        var held = false
        /// The last change to land, until someone takes it.
        var landed: Landed?
        var playing = false
        var nextStep = 0
        var nextStepTime = 0.0 // sample time of `nextStep`
        /// Where play or a jump last started from: the position doesn't read as before it while its first step
        /// waits, but for a run-up that's asked for.
        var startedAt = 0
        var lastNow: Int64 = 0
        var tracks: [String: Slot] = [:]
        var order: [String] = []
        var source: StepSource = { _, _ in [] }

        /// The tempo of `step`, given the tempo of the step before it.
        func tempo(at step: Int) -> Double { ramp?.bpm(at: step) ?? bpm }

        mutating func setSlots(_ slots: [Slot]) {
            tracks = Dictionary(slots.map { ($0.settings.id, $0) }, uniquingKeysWith: { first, _ in first })
            order = slots.map(\.settings.id)
        }
    }

    /// One step, ready to be placed: taken under the lock, sounded outside it.
    private struct Due {
        var step: Int
        var time: Double
        var frames: Double
        var source: StepSource
        var slots: [Slot]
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
                if s.coming?.isEmpty == true { s.coming = nil }
            }
        }
    }

    /// The tempo once the ease it's in, if any, is over: what a bar lasts from the next bar line on.
    var steadyBpm: Double { state.withLock { $0.ramp?.to ?? $0.bpm } }

    /// The tempo once everything on its way has landed.
    var settledBpm: Double { state.withLock { $0.coming?.bpm ?? $0.ramp?.to ?? $0.bpm } }

    /// The step a waiting change lands on at the earliest; nil when nothing is waiting.
    var comingStep: Int? { state.withLock { $0.coming?.step } }

    /// The bar line a waiting change lands on as things stand. Nil when nothing waits, and while it's held: nobody
    /// knows the bar until the take ends.
    var landingStep: Int? {
        state.withLock { s in
            guard s.playing, !s.held, let coming = s.coming else { return nil }
            return (max(coming.step, s.nextStep) + stepsPerBar - 1) / stepsPerBar * stepsPerBar
        }
    }

    var isPlaying: Bool { state.withLock { $0.playing } }

    /// The last step scheduled.
    var currentStep: Int { state.withLock { max(0, $0.nextStep - 1) } }

    private static func inRange(_ bpm: Double) -> Double { max(20, min(400, bpm)) }

    /// Changes the notes, the parts, the tempo or any of them together on the next bar line at least `minLead`
    /// seconds away; the tempo eases over that bar. A change already waiting keeps its bar line and takes these
    /// on top. While stopped there is no bar to wait for, so it happens at once. Returns the step it lands on,
    /// nil for at once.
    @discardableResult
    func land(id: Int = 0, source: StepSource? = nil, slots: [Slot]? = nil, bpm: Double? = nil, now: Int64, minLead: Double = 0.15) -> Int? {
        state.withLock { s in
            guard s.playing else {
                if let source { s.source = source }
                if let slots { s.setSlots(slots) }
                if let bpm { s.bpm = Self.inRange(bpm) }
                return nil
            }
            var coming = s.coming ?? Coming(id: id, step: nextBar(s, now: now, minLead: minLead).bar * stepsPerBar)
            coming.id = id
            if let source { coming.source = source }
            if let slots { coming.slots = slots }
            if let bpm { coming.bpm = Self.inRange(bpm) }
            s.coming = coming
            return coming.step
        }
    }

    /// Holds changes back while a take is being sung, and lets them land on the next bar line after it.
    func hold(_ on: Bool) { state.withLock { $0.held = on } }

    /// Whether a change has landed that nobody has taken yet.
    var hasLanded: Bool { state.withLock { $0.landed != nil } }

    /// The last change to land since this was last asked.
    func takeLanded() -> Landed? {
        state.withLock { s in
            defer { s.landed = nil }
            return s.landed
        }
    }

    /// Changes the notes from the next step. Notes and parts on their way are dropped for these.
    func setSource(_ source: @escaping StepSource) {
        state.withLock { s in
            s.source = source
            s.coming?.source = nil
            s.coming?.slots = nil
            if s.coming?.isEmpty == true { s.coming = nil }
        }
    }

    /// Changes the parts from the next step. Parts on their way still land.
    func setTracks(_ slots: [Slot]) { state.withLock { $0.setSlots(slots) } }

    /// Starts the transport from step 0 (bar 0) `startLead` after `now`.
    func play(now: Int64) {
        state.withLock { s in
            guard !s.playing else { return }
            s.playing = true
            s.nextStep = 0
            s.startedAt = 0
            s.nextStepTime = Double(now) + startLead * sampleRate
            s.lastNow = now
        }
    }

    func stop() {
        state.withLock { s in
            s.playing = false
            Self.landNow(&s, at: s.lastNow)
        }
    }

    /// Carries on from `step` instead of where it was, `startLead` after `now`. Notes already placed (the next
    /// tenth of a second) still sound. Does nothing while stopped: play starts from the top.
    func seek(to step: Int, now: Int64) {
        state.withLock { s in
            guard s.playing else { return }
            // A jump is a break in the music already: what was waiting for a bar line comes in with it.
            Self.landNow(&s, at: now)
            s.nextStep = max(0, step)
            s.startedAt = s.nextStep
            s.nextStepTime = Double(now) + startLead * sampleRate
            s.lastNow = now
        }
    }

    /// Where the transport is at `now`, in steps and parts of a step, for drawing a playhead. Nil while stopped.
    /// Before the first step sounds it waits at that step, or with a run-up as far before it as there is still
    /// to go, up to that many seconds: for a picture that shows the first note arriving. It never reads as
    /// further back than that, whatever `now` is (the clock starts over when the device changes).
    func position(now: Int64, runUp seconds: Double = 0) -> Double? {
        state.withLock { s in
            guard s.playing else { return nil }
            let position = Double(s.nextStep) - (s.nextStepTime - Double(now)) / stepFrames(s.bpm)
            return max(Double(s.startedAt) - seconds * sampleRate / stepFrames(s.bpm), position)
        }
    }

    private func stepFrames(_ bpm: Double) -> Double { 60 / bpm / 4 * sampleRate }

    /// What's waiting takes over without a bar line or an ease, and an ease under way ends: for a stop or a jump.
    private static func landNow(_ s: inout State, at time: Int64) {
        s.bpm = s.coming?.bpm ?? s.ramp?.to ?? s.bpm
        s.ramp = nil
        guard let coming = s.coming else { return }
        if let source = coming.source { s.source = source }
        if let slots = coming.slots { s.setSlots(slots) }
        s.landed = Landed(id: coming.id, step: s.nextStep, time: time, atOnce: true)
        s.coming = nil
    }

    /// Before `step` is placed: lands a waiting change if this is its bar line, and moves the tempo along.
    private static func arrive(at step: Int, time: Double, _ s: inout State) {
        if let coming = s.coming, !s.held, step >= coming.step, step % stepsPerBar == 0 {
            if let source = coming.source { s.source = source }
            if let slots = coming.slots { s.setSlots(slots) }
            if let bpm = coming.bpm, bpm != s.bpm { s.ramp = Ramp(from: s.bpm, to: bpm, start: step, steps: stepsPerBar) }
            s.landed = Landed(id: coming.id, step: step, time: Int64(time.rounded()))
            s.coming = nil
        }
        if let ramp = s.ramp {
            s.bpm = ramp.bpm(at: step)
            if ramp.isOver(at: step) { s.ramp = nil }
        }
    }

    /// The next bar line at least `minLead` seconds after `now`: its sample time and bar number.
    func nextBar(now: Int64, minLead: Double) -> (time: Int64, bar: Int) {
        state.withLock { nextBar($0, now: now, minLead: minLead) }
    }

    /// Walks the steps to come one at a time, so a tempo that is easing is counted as it will be played.
    private func nextBar(_ s: State, now: Int64, minLead: Double) -> (time: Int64, bar: Int) {
        guard s.playing else {
            let t = Double(now) + max(minLead, startLead) * sampleRate
            return (Int64(t.rounded()), 0)
        }
        var step = s.nextStep, time = s.nextStepTime
        while step % stepsPerBar != 0 || time - Double(now) < minLead * sampleRate {
            time += stepFrames(s.tempo(at: step))
            step += 1
        }
        return (Int64(time.rounded()), step / stepsPerBar)
    }

    /// Schedules every step that starts before `now + lookahead` into the tracks' queues, and returns what
    /// was scheduled for the played-note feed. Called from one thread at a time. Each step is taken under the
    /// lock, where a waiting change lands; the step source is called with the lock released, so reading the
    /// transport never waits on the song.
    func pump(now: Int64) -> [PlayedNote] {
        let horizon = Double(now) + lookahead * sampleRate
        state.withLock { s in
            guard s.playing else { return }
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
        }

        var played: [PlayedNote] = []
        while let due = next(before: horizon) {
            for slot in due.slots where !slot.settings.muted {
                for event in due.source(slot.settings.id, due.step) {
                    let time = Int64(max(Double(now), due.time + event.offset * due.frames).rounded())
                    let velocity = Float(event.velocity)
                    let duration: Double
                    switch event {
                    case .note(let n):
                        duration = max(0.03, n.len * due.frames / sampleRate)
                        for midi in n.midis {
                            slot.queue.push(.note(time: time, midi: Int16(clamp(midi + slot.settings.instrument.soundsUp, 0, 127)),
                                                  velocity: velocity, durationFrames: Int32(duration * sampleRate),
                                                  index: Int32(n.index ?? 0)))
                        }
                    case .hit(let h):
                        duration = 0.1
                        slot.queue.push(.hit(time: time, h.hit, velocity: velocity))
                    }
                    played.append(PlayedNote(trackID: slot.settings.id, role: slot.settings.role, event: event, absStep: due.step,
                                             time: Double(time) / sampleRate, duration: duration))
                }
            }
        }
        return played
    }

    /// Takes the next step if it starts before `horizon`, landing whatever is due on it first.
    private func next(before horizon: Double) -> Due? {
        state.withLock { s in
            guard s.playing, s.nextStepTime < horizon else { return nil }
            Self.arrive(at: s.nextStep, time: s.nextStepTime, &s)
            let due = Due(step: s.nextStep, time: s.nextStepTime, frames: stepFrames(s.bpm), source: s.source,
                          slots: s.order.compactMap { s.tracks[$0] })
            s.nextStep += 1
            s.nextStepTime += due.frames
            return due
        }
    }
}
