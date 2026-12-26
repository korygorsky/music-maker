import LumoraCore
import Testing
@testable import LumoraAudio

/// Every instrument brought to one loudness, and a part's trim and place in the stereo picture.
@MainActor
struct LevelTests {
    @Test func `every instrument has a measured level, and no trim runs away`() {
        for instrument in Instrument.allCases {
            #expect(InstrumentLevel.measured[instrument] != nil, "\(instrument): run lumora-measure --calibrate")
            for sampled in [true, false] { #expect(abs(InstrumentLevel.trim(instrument, sampled: sampled)) <= InstrumentLevel.most) }
        }
        // A quiet instrument is brought up, a loud one down, and recordings are levelled as themselves.
        #expect(InstrumentLevel.trim(.pluck, sampled: false) > 0 && InstrumentLevel.trim(.subBass, sampled: false) < 0)
        #expect(InstrumentLevel.trim(.organ, sampled: true) != InstrumentLevel.trim(.organ, sampled: false))
        #expect(InstrumentLevel.trim(.synth, sampled: true) == InstrumentLevel.trim(.synth, sampled: false))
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
        #expect(abs((plain.left - asItComes.left) - InstrumentLevel.trim(.synth, sampled: false)) < 1)
    }

    @Test func `a part to one side is turned down on the other, and left alone on its own`() throws {
        let middle = try sides()
        let left = try sides(pan: -0.5)
        #expect(abs(left.left - middle.left) < 0.3)
        #expect(abs(left.right - (middle.right - 6)) < 0.7)
        #expect(try sides(pan: -1).right < middle.right - 60)
    }

    @Test func `the make-up lifts the whole mix`() throws {
        // A quiet part, so the limiter has nothing to hold back.
        let plain = try sides(trim: -20)
        #expect(abs(try sides(trim: -20, makeup: 6).left - (plain.left + 6)) < 0.7)
    }
}
