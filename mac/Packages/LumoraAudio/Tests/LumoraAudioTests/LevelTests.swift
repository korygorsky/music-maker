import LumoraCore
import Testing
@testable import LumoraAudio

/// Every instrument brought to one loudness, and a part's trim and place in the stereo picture.
@MainActor
struct LevelTests {
    @Test func `every instrument is measured in every role that offers it, in every pattern it can play there`() {
        for role in Role.allCases {
            for instrument in role.instruments {
                guard let sounds = InstrumentLevel.measured[role]?[instrument] else {
                    Issue.record("\(instrument) as \(role): run lumora-measure --calibrate")
                    continue
                }
                // A tune has only its take to play; no other part has anything of its own to play as one.
                let played = Set(role.patterns == [.melody] ? role.patterns : role.patterns.filter { $0 != .melody })
                #expect(Set(sounds.synth.patterns.keys) == played, "\(instrument) as \(role)")
                // Recordings are measured exactly where there are recordings: a missing row would match nothing.
                #expect((sounds.sampled != nil) == (sampledPart(instrument) != nil), "\(instrument) as \(role)")
                if let sampled = sounds.sampled { #expect(Set(sampled.patterns.keys) == played, "\(instrument) as \(role)") }
            }
        }
    }

    @Test func `quiet instruments are brought up and loud ones down, each as the role it plays`() {
        #expect(InstrumentLevel.trim(.pluck, as: .chords) > 0 && InstrumentLevel.trim(.subBass, as: .bass) < 0)
        // The same synth is a different sound as a lead than under chords.
        #expect(InstrumentLevel.trim(.synth, as: .lead) != InstrumentLevel.trim(.synth, as: .chords))
        #expect(InstrumentLevel.trim(.synth, as: .bass) == 0, "not offered there: left alone")
        // Recordings are matched to the synth patch they replace, so one trim serves both.
        #expect(InstrumentLevel.recordingsToSynth(.organ, as: .chords) < 0 && InstrumentLevel.recordingsToSynth(.slapBass, as: .bass) > 0)
        #expect(InstrumentLevel.recordingsToSynth(.synth, as: .chords) == 0)
        // A piano held for the bar is well under one that is struck; a pad is the other way about.
        #expect(InstrumentLevel.fill(.sustained, on: .housePiano, as: .chords, recorded: false) < -4)
        #expect(InstrumentLevel.fill(.pulse, on: .pad, as: .chords, recorded: false) < -4)
        #expect(InstrumentLevel.fill(.melody, on: .pad, as: .chords, recorded: false) == 0)
        // A volume moves a part along the engine's own curve.
        #expect(InstrumentLevel.turned(InstrumentLevel.volume) == 0)
        #expect(abs(InstrumentLevel.turned(0.4) - -9.63) < 0.01)
    }

    /// One held chord on a synth, rendered for a second and a half: the level of each side.
    private func sides(trim: Double = 0, pan: Double = 0, makeup: Double = 0, levelled: Bool = true) throws -> (left: Double, right: Double) {
        let track = TrackSettings(id: "chords", role: .chords, instrument: .synth, trim: trim, pan: pan)
        let engine = try AudioEngine(mode: .offline, sampleRate: 48_000, library: nil, levelled: levelled)
        engine.setStepSource { _, step in step == 0 ? [.note(NoteEvent(midis: [57, 60, 64], len: 16, velocity: 0.8))] : [] }
        engine.bpm = 120
        engine.setTracks([track])
        engine.makeup = makeup
        engine.play()
        let audio = try engine.render(seconds: 1.5)
        return (Measure.dB(Measure.rms(audio.channel(0)[12_000...])), Measure.dB(Measure.rms(audio.channel(1)[12_000...])))
    }

    @Test func `a trim moves a part by that many dB, and levelling by the instrument's own`() throws {
        let plain = try sides()
        #expect(abs(try sides(trim: -6).left - (plain.left - 6)) < 0.5)
        let asItComes = try sides(levelled: false)
        #expect(abs((plain.left - asItComes.left) - InstrumentLevel.trim(.synth, as: .chords)) < 1)
    }

    @Test func `a part to one side is turned down on the other, and left alone on its own`() throws {
        let middle = try sides()
        let left = try sides(pan: -0.5)
        #expect(abs(left.left - middle.left) < 0.3)
        #expect(abs(left.right - (middle.right - 6)) < 0.7)
        #expect(try sides(pan: -1).right < middle.right - 60)
    }

    @Test func `the make-up lifts the whole mix, dB for dB`() throws {
        // A quiet part, so the limiter has nothing to hold back.
        let plain = try sides(trim: -30)
        #expect(abs(try sides(trim: -30, makeup: 6).left - (plain.left + 6)) < 0.3)
        #expect(abs(try sides(trim: -30, makeup: AudioEngine.mostMakeup).left - (plain.left + 12)) < 0.3)
    }

    private static let chord: StepSource = { _, step in step % 16 == 0 ? [.note(NoteEvent(midis: [45, 57], len: 16, velocity: 0.8))] : [] }
    /// Quiet, so the limiter has nothing to hold back and the make-up is all that moves the level.
    private static let part = TrackSettings(id: "chords", role: .chords, instrument: .organ, trim: -20)

    /// A held chord for four seconds, with something done to the engine after `at` seconds.
    private func held(after at: Double = 1, _ change: (AudioEngine) -> Void = { _ in }) throws -> [Float] {
        let engine = try offlineEngine([Self.part], source: Self.chord)
        engine.play()
        var audio = try engine.render(seconds: at).channel(0)
        change(engine)
        audio += try engine.render(seconds: 4 - at).channel(0)
        return audio
    }

    /// The gain a change put on the sound, sample by sample from `from` seconds on: the changed render over
    /// the same render left alone; nil where there is too little sound to divide by.
    private func gain(_ changed: [Float], over plain: [Float], from: Double, to: Double) -> [Double?] {
        (Int(from * 48_000)..<Int(to * 48_000)).map { abs(plain[$0]) > 0.002 ? Double(changed[$0] / plain[$0]) : nil }
    }

    @Test func `a change of make-up is a ramp of some milliseconds, not a step`() throws {
        let plain = try held()
        let sampled = gain(try held { $0.makeup = 9 }, over: plain, from: 0.9, to: 1.5)
        let gain = sampled.compactMap { $0 }
        let full = dbToGain(9)
        let (first, last) = (try #require(gain.first), try #require(gain.last))
        #expect(abs(first - 1) < 0.02 && abs(last - full) < 0.05)
        // No sample moves the gain by more than a hundredth of the whole change: a step would do it in one.
        let steepest = zip(sampled, sampled.dropFirst()).compactMap { a, b in a.flatMap { a in b.map { abs($0 - a) } } }.max() ?? 0
        #expect(steepest < (full - 1) / 100)
        // And from a tenth of the way to nine tenths takes at least two milliseconds.
        let rising = gain.filter { $0 > 1 + (full - 1) * 0.1 && $0 < 1 + (full - 1) * 0.9 }
        #expect(rising.count > 96)
    }

    @Test func `a song's make-up comes in on the bar line: not before it, and all there just after`() throws {
        let plain = try held()
        // Half a second into a two-second bar: the change waits for the bar line.
        let changed = try held(after: 0.5) { $0.show([Self.part], source: Self.chord, bpm: 120, makeup: 9, landing: .onBar) }
        let before = gain(changed, over: plain, from: 0.5, to: 2.04)
        #expect(before.allSatisfy { $0.map { abs($0 - 1) < 0.02 } ?? true })
        let after = gain(changed, over: plain, from: 2.15, to: 3.5)
        #expect(after.allSatisfy { $0.map { abs($0 - dbToGain(9)) < 0.1 } ?? true })
    }

    @Test func `a change that landed doesn't undo one shown since`() throws {
        // The bar line lands in the clock a moment before it is heard. Shown in between, a newer make-up stays.
        let engine = try offlineEngine([Self.part], source: Self.chord)
        engine.play()
        _ = try engine.render(seconds: 0.5)
        engine.show([Self.part], source: Self.chord, bpm: 120, makeup: 9, landing: .onBar)
        var seconds = 0.5
        while engine.comingStep != nil, seconds < 3 {
            _ = try engine.render(seconds: 512.0 / 48_000)
            seconds += 512.0 / 48_000
        }
        engine.show([Self.part], source: Self.chord, bpm: 120, makeup: 3, landing: .now)
        _ = try engine.render(seconds: 1)
        #expect(engine.makeup == 3)
    }
}
