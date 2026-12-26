// The step clock. It runs on the audio clock, not on timers: each pump looks ahead about 100 ms of
// sample time and gives every event in that window an exact sample time, so the timing doesn't depend on
// the main thread, the timer's wake-ups or whether the app is in front (in the web view, timers dropped
// to 7/s when minimized). Tempo changes take effect from the next unscheduled step; step times add up as
// doubles, so nothing drifts.
import LumoraCore
import Foundation
import Synchronization

final class Scheduler: Sendable {
    struct Slot {
        var settings: TrackSettings
        var queue: EventQueue<TrackCommand>
    }

    private struct State {
        var bpm = 120.0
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

    var bpm: Double {
        get { state.withLock { $0.bpm } }
        set { state.withLock { $0.bpm = max(20, min(400, newValue)) } }
    }

    var isPlaying: Bool { state.withLock { $0.playing } }

    /// The last step scheduled.
    var currentStep: Int { state.withLock { max(0, $0.nextStep - 1) } }

    func setSource(_ source: @escaping StepSource) { state.withLock { $0.source = source } }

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
        }
    }

    /// Carries on from `step` instead of where it was, `startLead` after `now`. Notes already placed (the next
    /// tenth of a second) still sound. Does nothing while stopped: play starts from the top.
    func seek(to step: Int, now: Int64) {
        state.withLock { s in
            guard s.playing else { return }
            s.epoch += 1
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
        let step = stepFrames(s.bpm)
        while s.nextStepTime < horizon {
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
        }
        return played
    }
}
