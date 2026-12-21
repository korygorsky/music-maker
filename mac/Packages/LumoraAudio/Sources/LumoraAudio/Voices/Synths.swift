// Tone's PolySynth (of Synth, FMSynth and AMSynth voices) and MonoSynth, as native DSP.
import Foundation

/// A PolySynth's voice type and its patch.
enum PolyPatch {
    /// Tone `Synth`: an oscillator through an amplitude envelope.
    case synth(osc: Shape, env: Env)
    /// Tone `FMSynth`: the modulator (with its own envelope) moves the carrier's frequency by
    /// `frequency * modulationIndex` Hz at full swing.
    case fm(harmonicity: Double, modulationIndex: Double, carrier: Shape, modulator: Shape, env: Env, modEnv: Env)
    /// Tone `AMSynth`: the carrier's amplitude follows the modulator, scaled from -1...1 to 0...1.
    case am(harmonicity: Double, carrier: Shape, modulator: Shape, env: Env, modEnv: Env)
}

/// Tone's `PolySynth`: chords, each note on its own voice. A full pool steals the oldest voice.
final class PolySynth: InstrumentDSP {
    private struct Voice {
        var carrier: MultiOscillator
        var modulator: Oscillator = Oscillator()
        var env: ADSR
        var modEnv: ADSR
        var hz: Double = 440
        var velocity: Float = 1
        var releaseIn = 0
        var age = 0
        var active = false
    }

    private let patch: PolyPatch
    private let level: Float
    private let sr: Double
    private var voices: [Voice]
    private var clock = 0
    static let polyphony = 16

    init(_ patch: PolyPatch, level: Double, sampleRate: Double) {
        self.patch = patch
        self.level = Float(level)
        sr = sampleRate
        let voice: Voice
        switch patch {
        case .synth(let osc, let env):
            voice = Voice(carrier: MultiOscillator(osc), env: env.make(sampleRate), modEnv: env.make(sampleRate))
        case .fm(_, _, let carrier, _, let env, let modEnv), .am(_, let carrier, _, let env, let modEnv):
            voice = Voice(carrier: MultiOscillator(carrier), env: env.make(sampleRate), modEnv: modEnv.make(sampleRate))
        }
        voices = Array(repeating: voice, count: Self.polyphony)
    }

    func note(midi: Int, velocity: Float, durationFrames: Int, index: Int) {
        clock += 1
        // A free voice, else the same note still ringing, else the oldest.
        var pick = voices.firstIndex { !$0.active }
        if pick == nil { pick = voices.firstIndex { $0.hz == Pitch.hz(Double(midi)) } }
        let i = pick ?? voices.indices.min { voices[$0].age < voices[$1].age }!
        voices[i].hz = Pitch.hz(Double(midi))
        voices[i].velocity = velocity
        voices[i].releaseIn = max(1, durationFrames)
        voices[i].age = clock
        voices[i].active = true
        voices[i].env.noteOn(velocity: Double(velocity))
        voices[i].modEnv.noteOn(velocity: Double(velocity))
    }

    func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        let patch = self.patch
        let sr = self.sr
        let level = self.level
        voices.withUnsafeMutableBufferPointer { pool in
            for v in pool.indices where pool[v].active {
                let inc = pool[v].hz / sr
                for f in 0..<frames {
                    if pool[v].releaseIn > 0 {
                        pool[v].releaseIn -= 1
                        if pool[v].releaseIn == 0 {
                            pool[v].env.noteOff()
                            pool[v].modEnv.noteOff()
                        }
                    }
                    let amp = pool[v].env.next()
                    let s: Float
                    switch patch {
                    case .synth:
                        s = pool[v].carrier.next(increment: inc)
                    case .fm(let harmonicity, let index, _, let modShape, _, _):
                        let m = pool[v].modulator.next(modShape, increment: inc * harmonicity) * pool[v].modEnv.next()
                        let hz = pool[v].hz * (1 + Double(m) * index)
                        s = pool[v].carrier.next(increment: hz / sr)
                    case .am(let harmonicity, _, let modShape, _, _):
                        let m = pool[v].modulator.next(modShape, increment: inc * harmonicity) * pool[v].modEnv.next()
                        s = pool[v].carrier.next(increment: inc) * (m + 1) * 0.5
                    }
                    let out = s * amp * level
                    left[f] += out
                    right[f] += out
                }
                if pool[v].env.isIdle && pool[v].releaseIn == 0 { pool[v].active = false }
            }
        }
    }
}

/// Tone's `FrequencyEnvelope`: the cutoff moves from `base` up `octaves` octaves as the envelope rises,
/// along `env^exponent`.
struct FilterEnv {
    var env: Env
    var base: Double
    var octaves: Double
    var exponent: Double = 2

    /// MonoSynth's own filter-envelope times, for patches that only set the frequencies.
    init(_ env: Env = Env(0.6, 0.2, 0.5, 2), base: Double, octaves: Double) {
        self.env = env
        self.base = base
        self.octaves = octaves
    }

    func cutoff(_ e: Double) -> Double {
        let top = base * pow(2, octaves)
        return base + pow(max(0, e), exponent) * (top - base)
    }
}

/// A MonoSynth patch. Defaults are Tone's (`filter: { Q: 1, rolloff: -12 }`).
struct MonoPatch {
    var osc: Shape
    var q: Double = 1
    var rolloff: Int = -12
    var env: Env
    var filterEnv: FilterEnv
    var portamento: Double = 0
    /// The leads' `Tone.Vibrato` (5.2 Hz, depth 0.06): about ±8 cents of pitch wobble.
    var vibrato = false
}

/// Tone's `MonoSynth`: one oscillator through an enveloped low-pass filter and an amplitude envelope.
/// A new note retriggers the envelopes and, with portamento, glides from the last pitch.
final class MonoSynth: InstrumentDSP {
    private let patch: MonoPatch
    private let level: Float
    private let sr: Double
    private var osc: MultiOscillator
    private var filter: ToneFilter
    private var env: ADSR
    private var filterEnv: ADSR
    private var pitch: Smoothed
    private var vibrato = LFO(frequency: 5.2)
    private var releaseIn = 0
    private var filterCountdown = 0

    init(_ patch: MonoPatch, level: Double, sampleRate: Double) {
        self.patch = patch
        self.level = Float(level)
        sr = sampleRate
        osc = MultiOscillator(patch.osc)
        filter = ToneFilter(.lowpass, rolloff: patch.rolloff)
        env = patch.env.make(sampleRate)
        filterEnv = patch.filterEnv.env.make(sampleRate)
        pitch = Smoothed(440)
        // Tone glides with an exponential ramp over `portamento`; a time constant of a third of it lands
        // within 5% by then.
        pitch.setTime(patch.portamento / 3, sampleRate: sampleRate)
        filter.set(frequency: patch.filterEnv.base, q: patch.q, sampleRate: sampleRate)
    }

    func note(midi: Int, velocity: Float, durationFrames: Int, index: Int) {
        let hz = Pitch.hz(Double(midi))
        // Tone glides only from a note that is still sounding.
        if patch.portamento > 0 && env.value > 0.05 { pitch.target = hz } else { pitch.jump(to: hz) }
        env.noteOn(velocity: Double(velocity))
        filterEnv.noteOn(velocity: 1)
        releaseIn = max(1, durationFrames)
    }

    func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        if env.isIdle && releaseIn == 0 { return }
        let fe = patch.filterEnv
        let sweeps = fe.octaves != 0
        for f in 0..<frames {
            if releaseIn > 0 {
                releaseIn -= 1
                if releaseIn == 0 {
                    env.noteOff()
                    filterEnv.noteOff()
                }
            }
            var hz = pitch.next()
            if patch.vibrato { hz *= 1 + 0.0049 * (2 * vibrato.next(sampleRate: sr) - 1) }
            let e = filterEnv.next()
            if sweeps {
                if filterCountdown == 0 {
                    filter.set(frequency: fe.cutoff(Double(e)), q: patch.q, sampleRate: sr)
                    filterCountdown = 16
                }
                filterCountdown -= 1
            }
            let out = filter.process(osc.next(increment: hz / sr)) * env.next() * level
            left[f] += out
            right[f] += out
        }
    }
}
