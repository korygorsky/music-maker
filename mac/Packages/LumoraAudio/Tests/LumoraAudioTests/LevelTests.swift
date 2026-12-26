import LumoraCore
import Testing
@testable import LumoraAudio

/// Every instrument brought to one loudness, and a part's trim and place in the stereo picture.
@MainActor
struct LevelTests {
    @Test func `every instrument has a measured level: quiet ones are brought up, loud ones down`() {
        for instrument in Instrument.allCases {
            #expect(InstrumentLevel.measured[instrument] != nil, "\(instrument): run lumora-measure --calibrate")
        }
        #expect(InstrumentLevel.trim(.pluck) > 0 && InstrumentLevel.trim(.subBass) < 0)
        // Recordings are matched to the synth patch they replace, so one trim serves both.
        #expect(InstrumentLevel.recordingsToSynth(.organ) < 0 && InstrumentLevel.recordingsToSynth(.slapBass) > 0)
        #expect(InstrumentLevel.recordingsToSynth(.synth) == 0)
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
        #expect(abs((plain.left - asItComes.left) - InstrumentLevel.trim(.synth)) < 1)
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

    /// A held chord, with the make-up changed part way: by hand at once, or brought in by `show` on the bar.
    private func held(_ change: (AudioEngine) -> Void) throws -> [Float] {
        let track = TrackSettings(id: "chords", role: .chords, instrument: .organ, trim: -20)
        let source: StepSource = { _, step in step % 16 == 0 ? [.note(NoteEvent(midis: [45, 57], len: 16, velocity: 0.8))] : [] }
        let engine = try offlineEngine([track], source: source)
        engine.play()
        var audio = try engine.render(seconds: 1).channel(0)
        change(engine)
        audio += try engine.render(seconds: 3).channel(0)
        return audio
    }

    @Test func `a change of make-up is a ramp, not a step`() throws {
        let audio = try held { $0.makeup = 9 }
        func jump(_ range: Range<Int>) -> Float { zip(audio[range], audio[range].dropFirst()).reduce(0) { max($0, abs($1.0 - $1.1)) } }
        // The level did go up 9 dB.
        #expect(abs(Measure.dB(Measure.rms(audio[96_000..<140_000])) - Measure.dB(Measure.rms(audio[24_000..<46_000])) - 9) < 1)
        // Sample to sample, the change is no rougher than the louder sound itself.
        #expect(jump(47_000..<52_000) < jump(96_000..<140_000) * 1.2)
    }

    @Test func `a song's make-up comes in with its notes, on the bar line`() throws {
        let track = TrackSettings(id: "chords", role: .chords, instrument: .organ, trim: -20)
        let source: StepSource = { _, step in step % 16 == 0 ? [.note(NoteEvent(midis: [45, 57], len: 16, velocity: 0.8))] : [] }
        let engine = try offlineEngine([track], source: source)
        engine.play()
        var audio = try engine.render(seconds: 0.5).channel(0)
        // Half a second into a two-second bar: the change waits for the bar line.
        engine.show([track], source: source, bpm: 120, makeup: 9, landing: .onBar)
        audio += try engine.render(seconds: 3.5).channel(0)
        func level(_ from: Double, _ to: Double) -> Double { Measure.dB(Measure.rms(audio[Int(from * 48_000)..<Int(to * 48_000)])) }
        #expect(abs(level(1.2, 1.9) - level(0.2, 0.45)) < 1)
        #expect(abs(level(2.6, 3.6) - level(1.2, 1.9) - 9) < 1)
    }
}
