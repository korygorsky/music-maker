import LumoraCore
import Testing
@testable import LumoraAudio

@Suite("Instruments")
struct InstrumentTests {
    /// Every instrument's synth patch, played for a second: it must make a sound, stay finite and sane.
    @Test("every instrument's synth patch makes a sound", arguments: Instrument.allCases)
    func synthSounds(instrument: Instrument) {
        // Drums: every hit on its own. Pitched: a two-note chord.
        let plays: [(String, (InstrumentDSP) -> Void)] = instrument.playsHits
            ? DrumHit.allCases.filter { $0 != .perc }.map { hit in (hit.rawValue, { $0.hit(hit, velocity: 0.9) }) }
            : [("chord", { dsp in
                dsp.note(midi: 57, velocity: 0.9, durationFrames: 24_000, index: 0)
                dsp.note(midi: 64, velocity: 0.9, durationFrames: 24_000, index: 1)
            })]
        for (name, play) in plays {
            let out = renderDSP(makeSynth(instrument, sampleRate: 48_000), seconds: 1.2, play: play)
            let all = out.left + out.right
            #expect(all.allSatisfy { $0.isFinite }, "\(instrument) \(name) produced NaN or infinity")
            let level = Measure.rms(out.left[0..<24_000])
            #expect(level > 0.002, "\(instrument) \(name) is too quiet: rms \(level)")
            #expect(Measure.peak(all[...]) < 1.5, "\(instrument) \(name) peaks at \(Measure.peak(all[...]))")
        }
    }

    @Test("a note is released after its duration and dies away")
    func release() {
        let out = renderDSP(makeSynth(.brass, sampleRate: 48_000), seconds: 1.5) { dsp in
            dsp.note(midi: 60, velocity: 1, durationFrames: 12_000, index: 0)
        }
        let held = Measure.rms(out.left[6_000..<12_000])
        let after = Measure.rms(out.left[60_000..<72_000])
        #expect(held > 0.02)
        #expect(after < held / 100)
    }

    @Test("pitched voices play the pitch asked for", arguments: [Instrument.pluck, .subBass, .flute, .organ])
    func pitch(instrument: Instrument) {
        let out = renderDSP(makeSynth(instrument, sampleRate: 48_000), seconds: 0.6) { dsp in
            dsp.note(midi: 57, velocity: 1, durationFrames: 28_000, index: 0) // A3, 220 Hz
        }
        // Count upward zero crossings over the first 0.2 s (the pluck has died away by 0.25 s).
        let x = out.left[0..<9_600]
        let crossings = zip(x.dropFirst(), x).filter { $0 >= 0 && $1 < 0 }.count
        let hz = Double(crossings) / 0.2
        #expect(abs(hz - 220) < 12, "\(instrument): \(hz) Hz")
    }

    @Test("the singer takes one vowel per note from the words")
    func vowels() {
        #expect(lyricsToVowels("getting on the moon") == [.e, .i, .o, .e, .u])
        #expect(lyricsToVowels("time") == [.i])
        #expect(lyricsToVowels("") == [.a])
        #expect(lyricsToVowels("rhythm") == [.i])
        // Different vowels sound different.
        let sing = { (lyrics: String) -> [Float] in
            let voice = FormantVoice(.female, sampleRate: 48_000)
            voice.setLyrics(lyrics)
            return renderDSP(voice, seconds: 0.5) { $0.note(midi: 69, velocity: 1, durationFrames: 20_000, index: 0) }.left
        }
        let a = sing("ah"), u = sing("oo")
        #expect(Measure.brightness(a[8_000..<20_000]) > Measure.brightness(u[8_000..<20_000]) * 1.2)
    }
}

@Suite("Effects")
@MainActor
struct EffectTests {
    /// A held saw chord on one track, rendered with `fx`.
    func render(_ fx: Fx, seconds: Double = 2.5) throws -> (left: [Float], right: [Float]) {
        let track = TrackSettings(id: "t", role: .chords, instrument: .brass, volume: 0.8, fx: fx)
        let engine = try offlineEngine([track]) { _, step in
            step == 0 ? [.note(NoteEvent(midis: [48, 55, 60, 64], len: 8, velocity: 0.9))] : []
        }
        engine.play()
        let out = try engine.render(seconds: seconds)
        return (out.channel(0), out.channel(1))
    }

    func difference(_ a: [Float], _ b: [Float], _ range: Range<Int>) -> Double {
        Measure.rms(zip(a[range], b[range]).map { $0 - $1 }[...]) / max(Measure.rms(a[range]), 1e-9)
    }

    @Test("every insert effect changes the sound and keeps it finite",
          arguments: ["distortion", "filter", "phaser", "chorus", "leslie"])
    func inserts(name: String) throws {
        let dry = try render(Fx())
        var fx = Fx()
        switch name {
        case "distortion": fx.distortion = 0.8
        case "filter": fx.filter = 0.2
        case "phaser": fx.phaser = 0.4
        case "chorus": fx.chorus = 0.8
        default: fx.leslie = 0.8
        }
        let wet = try render(fx)
        let held = 12_000..<48_000
        #expect((wet.left + wet.right).allSatisfy { $0.isFinite })
        #expect(Measure.rms(wet.left[held]) > 0.01, "\(name) silenced the track")
        #expect(difference(dry.left, wet.left, held) > 0.1, "\(name) didn't change the sound")
        switch name {
        case "filter":
            #expect(Measure.brightness(wet.left[held]) < Measure.brightness(dry.left[held]) * 0.5)
        case "distortion":
            #expect(Measure.brightness(wet.left[held]) > Measure.brightness(dry.left[held]))
        default: // the modulation effects are stereo
            #expect(difference(wet.left, wet.right, held) > 0.05, "\(name) isn't stereo")
        }
    }

    @Test("the reverb and delay sends ring on after the note", arguments: ["reverb", "delay"])
    func sends(name: String) throws {
        var fx = Fx()
        if name == "reverb" { fx.reverb = 0.8 } else { fx.delay = 0.8 }
        let dry = try render(Fx(), seconds: 3.5)
        let wet = try render(fx, seconds: 3.5)
        // The chord is held 8 steps (1 s at 120 bpm) and has died away by about 1.4 s.
        let tail = 76_000..<100_000
        #expect(Measure.rms(dry.left[tail]) < 0.001)
        #expect(Measure.rms(wet.left[tail]) > 0.002, "\(name) has no tail")
        #expect((wet.left + wet.right).allSatisfy { $0.isFinite })
    }

    @Test("effects switched off are left out: the sound returns to dry")
    func offIsDry() throws {
        let dry = try render(Fx())
        let off = try render(Fx(phaser: 0.005, leslie: 0.005, chorus: 0.005, distortion: 0.005, filter: 1))
        #expect(difference(dry.left, off.left, 12_000..<48_000) < 0.001)
    }
}
