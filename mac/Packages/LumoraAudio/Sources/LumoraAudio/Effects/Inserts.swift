// One track's insert effects (the `Channel` chain in engine.ts): drive before the tone filter, modulation
// after it. Each is custom DSP: macOS has no built-in chorus, phaser, tremolo or auto-pan unit, and the
// drive and filter need Tone's exact curves to sound the same. Reverb and delay are sends to shared AU
// built-ins on the master bus (MasterBus.swift).
import Foundation

/// At or below this amount an effect is left out of the chain (`OFF` in engine.ts).
let effectOff = 0.01

/// Tone's `Distortion`: the waveshaper curve `(3 + k) x 20° / (π + k|x|)`, mixed in by `wet`.
struct Distortion {
    private var k: Smoothed = Smoothed(40)
    private var wet: Smoothed = Smoothed(0)

    mutating func prepare(sampleRate: Double) {
        k.setTime(0.05, sampleRate: sampleRate)
        wet.setTime(0.05, sampleRate: sampleRate)
    }

    var isOn: Bool { wet.value > 0.0005 || wet.target > 0 }

    /// engine.ts: distortion 0.2 + 0.7a, wet min(1, 1.5a).
    mutating func set(amount a: Double) {
        if a <= effectOff {
            wet.target = 0
        } else {
            k.target = (0.2 + a * 0.7) * 100
            wet.target = min(1, a * 1.5)
        }
    }

    @inline(__always) private static func shape(_ x: Float, _ k: Float) -> Float {
        let deg = Float.pi / 180
        return (3 + k) * x * 20 * deg / (Float.pi + k * abs(x))
    }

    mutating func process(_ l: inout Float, _ r: inout Float) {
        let kk = Float(k.next())
        let w = Float(wet.next())
        l = equalPowerMix(dry: l, wet: Distortion.shape(l, kk), amount: w)
        r = equalPowerMix(dry: r, wet: Distortion.shape(r, kk), amount: w)
    }
}

/// The track's tone filter: a 12 dB low-pass, Q 0.7, cutoff `150 * (20000/150)^filter`, gliding 0.15 s.
struct ToneControl {
    private var left = Biquad()
    private var right = Biquad()
    private var cutoff = Smoothed(20_000)
    private var countdown = 0
    private var sr = 48_000.0

    mutating func prepare(sampleRate: Double) {
        sr = sampleRate
        cutoff.setTime(0.05, sampleRate: sampleRate)
        update()
    }

    var isOpen: Bool { cutoff.isSettled && cutoff.value >= 19_999 }

    mutating func set(filter: Double) {
        cutoff.target = 150 * pow(20_000 / 150, clamp(filter, 0, 1))
    }

    private mutating func update() {
        left.set(.lowpass, frequency: cutoff.value, q: 0.7, sampleRate: sr)
        right.set(.lowpass, frequency: cutoff.value, q: 0.7, sampleRate: sr)
    }

    mutating func process(_ l: inout Float, _ r: inout Float) {
        _ = cutoff.next()
        if countdown == 0 {
            update()
            countdown = 32
        }
        countdown -= 1
        l = left.process(l)
        r = right.process(r)
    }
}

/// Tone's `Phaser` (0.45 Hz, 3.5 octaves up from 380 Hz, Q 6, 10 stages): each side sweeps a chain of
/// all-passes, the right a half-cycle behind the left, crossfaded with the dry sound by `wet`.
struct Phaser {
    private static let stages = 10
    private var left = [Biquad](repeating: Biquad(), count: Phaser.stages)
    private var right = [Biquad](repeating: Biquad(), count: Phaser.stages)
    private var lfo = LFO(frequency: 0.45)
    private var wet = Smoothed(0)
    private var countdown = 0
    private var sr = 48_000.0
    private let base = 380.0
    private let top = 380.0 * pow(2, 3.5)

    mutating func prepare(sampleRate: Double) {
        sr = sampleRate
        wet.setTime(0.05, sampleRate: sampleRate)
    }

    var isOn: Bool { wet.value > 0.0005 || wet.target > 0 }

    /// engine.ts: wet 0.3 + 0.7a.
    mutating func set(amount a: Double) { wet.target = a <= effectOff ? 0 : 0.3 + a * 0.7 }

    mutating func process(_ l: inout Float, _ r: inout Float) {
        let phase = lfo.next(sampleRate: sr)
        if countdown == 0 {
            let fl = base + phase * (top - base)
            let fr = base + (1 - phase) * (top - base)
            for i in 0..<Phaser.stages {
                left[i].set(.allpass, frequency: fl, q: 6, sampleRate: sr)
                right[i].set(.allpass, frequency: fr, q: 6, sampleRate: sr)
            }
            countdown = 32
        }
        countdown -= 1
        var wl = l, wr = r
        for i in 0..<Phaser.stages {
            wl = left[i].process(wl)
            wr = right[i].process(wr)
        }
        let w = Float(wet.next())
        l = equalPowerMix(dry: l, wet: wl, amount: w)
        r = equalPowerMix(dry: r, wet: wr, amount: w)
    }
}

/// Tone's `Chorus` (1.4 Hz, 3.5 ms, depth 0.7, spread 180°): each side's delay swings between
/// 1.05 and 5.95 ms, the two sides opposite.
struct Chorus {
    private var left: DelayLine
    private var right: DelayLine
    private var lfo = LFO(frequency: 1.4)
    private var wet = Smoothed(0)
    private var sr: Double

    init(sampleRate: Double) {
        sr = sampleRate
        left = DelayLine(maxSamples: Int(0.02 * sampleRate))
        right = DelayLine(maxSamples: Int(0.02 * sampleRate))
        wet.setTime(0.05, sampleRate: sampleRate)
    }

    func free() { left.free(); right.free() }

    var isOn: Bool { wet.value > 0.0005 || wet.target > 0 }

    mutating func set(amount a: Double) { wet.target = a <= effectOff ? 0 : a }

    mutating func process(_ l: inout Float, _ r: inout Float) {
        let phase = lfo.next(sampleRate: sr)
        let delay = 0.0035, deviation = delay * 0.7
        let dl = (delay - deviation + 2 * deviation * phase) * sr
        let dr = (delay - deviation + 2 * deviation * (1 - phase)) * sr
        left.push(l)
        right.push(r)
        let w = Float(wet.next())
        l = equalPowerMix(dry: l, wet: left.read(dl), amount: w)
        r = equalPowerMix(dry: r, wet: right.read(dr), amount: w)
    }
}

/// A rotary speaker: the horn's doppler (vibrato), its swing past you (tremolo + auto-pan), all at the fast
/// "tremolo" speed of 6.4 Hz (engine.ts's `leslie`). Its three parts are Tone's Vibrato, Tremolo and
/// AutoPanner, rebuilt as one stage so they share one rotor.
struct Leslie {
    private var vibratoLeft: DelayLine
    private var vibratoRight: DelayLine
    private var rotor = LFO(frequency: 6.4)
    private var vibratoDepth = Smoothed(0)
    private var tremoloDepth = Smoothed(0)
    private var panDepth = Smoothed(0)
    private var on = Smoothed(0)
    private var sr: Double
    private let maxDelay = 0.005 // Tone.Vibrato's

    init(sampleRate: Double) {
        sr = sampleRate
        vibratoLeft = DelayLine(maxSamples: Int(0.01 * sampleRate))
        vibratoRight = DelayLine(maxSamples: Int(0.01 * sampleRate))
        for i in 0..<4 {
            switch i {
            case 0: vibratoDepth.setTime(0.05, sampleRate: sampleRate)
            case 1: tremoloDepth.setTime(0.05, sampleRate: sampleRate)
            case 2: panDepth.setTime(0.05, sampleRate: sampleRate)
            default: on.setTime(0.02, sampleRate: sampleRate)
            }
        }
    }

    func free() { vibratoLeft.free(); vibratoRight.free() }

    var isOn: Bool { on.value > 0.0005 || on.target > 0 }

    mutating func set(amount a: Double) {
        if a <= effectOff {
            on.target = 0
            return
        }
        on.target = 1
        vibratoDepth.target = 0.02 + a * 0.08
        tremoloDepth.target = 0.15 + a * 0.45
        panDepth.target = 0.2 + a * 0.6
    }

    mutating func process(_ l: inout Float, _ r: inout Float) {
        let phase = rotor.next(sampleRate: sr)
        let mix = Float(on.next())
        // Vibrato: a delay swinging between 0 and depth * 5 ms.
        let delay = max(1, vibratoDepth.next() * maxDelay * phase * sr)
        vibratoLeft.push(l)
        vibratoRight.push(r)
        var wl = vibratoLeft.read(delay)
        var wr = vibratoRight.read(delay)
        // Tremolo: each side's level dips by `depth`, the right a half-turn after the left.
        let td = Float(tremoloDepth.next())
        wl *= 1 - td * Float(phase)
        wr *= 1 - td * Float(1 - phase)
        // Auto-pan: an equal-power pan swinging by `depth`.
        let pan = Float((2 * phase - 1) * panDepth.next())
        let angle = (pan + 1) * Float.pi / 4
        let mono = (wl + wr) * 0.5
        let side = (wl - wr) * 0.5
        wl = (mono + side) * cos(angle) * Float(2).squareRoot()
        wr = (mono - side) * sin(angle) * Float(2).squareRoot()
        l = l + (wl - l) * mix
        r = r + (wr - r) * mix
    }
}

/// The whole insert chain of one track, in engine.ts's order: drive, tone filter, phaser, chorus, Leslie.
/// Effects that are off are skipped; switching one on clears nothing it hasn't used.
struct InsertChain {
    private var distortion = Distortion()
    private var tone = ToneControl()
    private var phaser = Phaser()
    private var chorus: Chorus
    private var leslie: Leslie

    init(sampleRate: Double) {
        chorus = Chorus(sampleRate: sampleRate)
        leslie = Leslie(sampleRate: sampleRate)
        distortion.prepare(sampleRate: sampleRate)
        tone.prepare(sampleRate: sampleRate)
        phaser.prepare(sampleRate: sampleRate)
    }

    func free() {
        chorus.free()
        leslie.free()
    }

    mutating func set(_ fx: Fx) {
        distortion.set(amount: fx.distortion)
        tone.set(filter: fx.filter)
        phaser.set(amount: fx.phaser)
        chorus.set(amount: fx.chorus)
        leslie.set(amount: fx.leslie)
    }

    mutating func process(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        let drive = distortion.isOn, filter = !tone.isOpen, phase = phaser.isOn, chorused = chorus.isOn, rotary = leslie.isOn
        if !(drive || filter || phase || chorused || rotary) { return }
        for f in 0..<frames {
            var l = left[f], r = right[f]
            if drive { distortion.process(&l, &r) }
            if filter { tone.process(&l, &r) }
            if phase { phaser.process(&l, &r) }
            if chorused { chorus.process(&l, &r) }
            if rotary { leslie.process(&l, &r) }
            left[f] = l
            right[f] = r
        }
    }
}
