import AVFoundation
import LumoraCore
import Synchronization
import Foundation
import os
import Testing
@testable import LumoraAudio
import LumoraAudioDemoSong

@Suite("Energy meter")
struct SpectrumEnergyTests {
    /// What a settled AnalyserNode reports for `samples`, worked out the slow way from the Web Audio spec, then
    /// averaged as main.ts's meter() does.
    static func reference(_ samples: [Double]) -> Double {
        let n = samples.count
        var sum = 0.0
        for k in 0..<n / 2 {
            var re = 0.0, im = 0.0
            for (i, x) in samples.enumerated() {
                let t = 2 * Double.pi * Double(i) / Double(n)
                let windowed = x * (0.42 - 0.5 * cos(t) + 0.08 * cos(2 * t))
                re += windowed * cos(t * Double(k))
                im -= windowed * sin(t * Double(k))
            }
            sum += max(0, (20 * log10(max(hypot(re, im) / Double(n), 1e-12)) + 100) / 70)
        }
        return min(1, sum / Double(n / 2))
    }

    @Test("settles on what the web app's analyser reads")
    func matchesAnalyser() throws {
        // A tone, its octave and a little noise: energy in some bins, a floor in the rest.
        var seed: UInt64 = 7
        let samples = (0..<128).map { i -> Double in
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let noise = Double(seed >> 33) / Double(1 << 31) * 2 - 1
            return 0.3 * sin(Double(i) * 0.31) + 0.1 * sin(Double(i) * 0.62) + 0.002 * noise
        }
        var spectrum = try SpectrumEnergy()
        var energy = 0.0
        for _ in 0..<120 { energy = spectrum.read(samples.map(Float.init)) }
        #expect(energy > 0.2 && energy < 0.95)
        #expect(abs(energy - Self.reference(samples)) < 0.001)
    }

    @Test("smooths as the analyser does: each reading keeps 80% of the last")
    func smoothing() throws {
        var spectrum = try SpectrumEnergy()
        let loud = (0..<128).map { Float(sin(Double($0) * 0.31)) }
        for _ in 0..<120 { _ = spectrum.read(loud) }
        let full = spectrum.read(loud)
        // One silent reading takes 20% off every bin: 1.94 dB, or 0.0277 of the 70 dB range.
        let after = spectrum.read([Float](repeating: 0, count: 128))
        #expect(after < full && full - after < 0.03)
        #expect(spectrum.read([Float](repeating: 0, count: 128)) < after)
    }

    @Test("the dip while someone sings is taken back out")
    func duckingRemoved() throws {
        let plan = OSAllocatedUnfairLock(initialState: DuckPlan())
        let meter = try EnergyMeter(sampleRate: 48_000, duck: plan)
        let tone = (0..<48_000).map { Float(0.2 * sin(Double($0) * 0.05)) }
        meter.hear(Array(tone[..<24_000]), start: 24_000)
        let before = meter.value
        plan.withLock { $0 = DuckPlan(on: true, at: 48_000) }
        // The bus as the tracks' own ducking leaves it.
        var ducker = Ducker(sampleRate: 48_000)
        ducker.plan = DuckPlan(on: true, at: 48_000)
        meter.hear(tone[..<24_000].enumerated().map { $1 * Float(ducker.next(at: 48_000 + Int64($0))) }, start: 48_000)
        #expect(abs(meter.value - before) < 0.001)
    }

    @Test("it falls to nothing when the sound stops coming, but not in the gap between two blocks")
    func soundGone() throws {
        let time = Mutex(100.0)
        let meter = try EnergyMeter(sampleRate: 48_000, duck: OSAllocatedUnfairLock(initialState: DuckPlan())) { time.withLock { $0 } }
        #expect(meter.value == 0)
        meter.hear((0..<24_000).map { Float(0.2 * sin(Double($0) * 0.05)) }, start: 0)
        let playing = meter.value
        #expect(playing > 0.05) // one tone fills few of the 64 bins
        time.withLock { $0 += 0.1 }
        #expect(meter.value == playing)
        time.withLock { $0 += 0.25 }
        let falling = meter.value
        #expect(falling < playing && falling > 0)
        time.withLock { $0 += 2 }
        #expect(meter.value == 0)
        meter.hear((0..<24_000).map { Float(0.2 * sin(Double($0) * 0.05)) }, start: 24_000) // and it's back
        #expect(meter.value > 0.05)
    }
}

@Suite("Ducking")
struct DuckerTests {
    @Test("ended with no time given, the music comes back even on a clock that started over behind the old one")
    func clockStartsOver() {
        var ducker = Ducker(sampleRate: 48_000)
        ducker.plan = DuckPlan(on: true, at: 960_000)
        for time in 960_000..<970_000 { _ = ducker.next(at: Int64(time)) }
        #expect(abs(ducker.next(at: 970_000) - Ducker.duckedGain) < 1e-9)
        ducker.plan = DuckPlan()
        for time in 0..<10_000 { _ = ducker.next(at: Int64(time)) }
        #expect(ducker.next(at: 10_000) == 1)
    }
}

@Suite("Scheduler, after a stop")
struct SchedulerCatchUpTests {
    @Test("steps missed while the sound was stopped are skipped, and the beat carries on where it would have been")
    func skipsMissed() {
        let scheduler = Scheduler(sampleRate: 48_000)
        scheduler.bpm = 120 // a step is 6000 samples
        scheduler.setSource { _, _ in [.hit(HitEvent(hit: .kick, velocity: 1))] }
        scheduler.setTracks([.init(settings: TrackSettings(id: "drums", role: .drums, instrument: .kit909), queue: EventQueue(capacity: 64))])
        scheduler.play(now: 0)
        #expect(scheduler.pump(now: 0).map(\.absStep) == [0])
        // Ten seconds later, 80 steps have gone by; the first is 50 ms after play.
        let played = scheduler.pump(now: 480_000)
        #expect(played.map(\.absStep) == [80])
        #expect(played.map(\.time) == [10.05])
    }
}

@Suite("Engine, for the app")
@MainActor
struct EngineForAppTests {
    @Test("the energy rises with the music and falls back when it stops, and a silent engine still has it")
    func energy() throws {
        let loud = try offlineEngine(DiscoLoop.tracks, bpm: DiscoLoop.bpm, source: DiscoLoop.source)
        let silent = try AudioEngine(mode: .offline, library: nil, silent: true)
        silent.setStepSource(DiscoLoop.source)
        silent.bpm = DiscoLoop.bpm
        silent.setTracks(DiscoLoop.tracks)

        for engine in [loud, silent] {
            _ = try engine.render(seconds: 0.2)
            #expect(engine.energy == 0)
            engine.play()
            let out = try engine.render(seconds: 2)
            #expect(engine.energy > 0.2, "energy while playing: \(engine.energy)")
            let peak = Measure.peak(out.mono[...])
            if engine === silent { #expect(peak == 0) } else { #expect(peak > 0.1) }
            // It moves with the music, not in jumps: about 60 readings a second.
            var readings: Set<Double> = []
            for _ in 0..<60 {
                _ = try engine.render(seconds: 1 / 60)
                readings.insert(engine.energy)
            }
            #expect(readings.count >= 55, "\(readings.count) different readings in a second")
            let playing = engine.energy
            engine.stop()
            _ = try engine.render(seconds: 8)
            #expect(engine.energy < playing / 2, "energy after stopping: \(engine.energy)")
        }
    }

    @Test("notes are announced when they're scheduled, ahead of being heard, with the time they'll be heard")
    func scheduleFeed() throws {
        let engine = try offlineEngine(DiscoLoop.tracks, bpm: DiscoLoop.bpm, source: DiscoLoop.source)
        var announced: [(note: PlayedNote, heardAt: Double, at: Double)] = [], heard: [PlayedNote] = []
        let tokens = [engine.onSchedule { announced.append(($0, $1, engine.now)) }, engine.onNote { heard.append($0) }]
        engine.play()
        _ = try engine.render(seconds: 2)
        #expect(!heard.isEmpty)
        #expect(Set(heard.map(\.time)).isSubset(of: Set(announced.map(\.note.time))))
        for (note, heardAt, at) in announced {
            #expect(heardAt == note.time + engine.masterLatency)
            #expect(note.time - at <= 0.11 && note.time >= at)
        }
        // Most of the way ahead, past the first steps (which start 50 ms after play).
        #expect(announced.filter { $0.note.absStep > 2 }.allSatisfy { $0.note.time - $0.at > 0.07 })
        tokens.forEach { $0.cancel() }
    }

    @Test("the audio clock and the host clock are tied by the times stamped on the device's buffers")
    func clocks() {
        let clock = ClockTime()
        #expect(clock.hostAtZero == nil)
        var stamp = AudioTimeStamp()
        stamp.mSampleTime = 96_000
        stamp.mFlags = .sampleTimeValid
        clock.rendered(stamp, frames: 512, sampleRate: 48_000)
        #expect(clock.hostAtZero == nil) // no host time on it (offline)
        #expect(clock.value.load(ordering: .relaxed) == 96_512)
        stamp.mFlags = [.sampleTimeValid, .hostTimeValid]
        stamp.mHostTime = AVAudioTime.hostTime(forSeconds: 1002)
        clock.rendered(stamp, frames: 512, sampleRate: 48_000)
        #expect(abs((clock.hostAtZero ?? 0) - 1000) < 1e-6) // sample 96,000 is 2 s in, and played at 1002
    }
}
