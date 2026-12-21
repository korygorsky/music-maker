// The building blocks every voice and effect is made of. All are value types that run on the render
// thread: no allocation, no locks, nothing that can block once they're set up.
import Foundation

@inline(__always) func dbToGain(_ db: Double) -> Double { pow(10, db / 20) }
@inline(__always) func clamp<T: Comparable>(_ x: T, _ lo: T, _ hi: T) -> T { min(hi, max(lo, x)) }

// MARK: - Biquad

/// A Web Audio `BiquadFilterNode`, so Tone's filter settings mean the same thing here: for low-pass and
/// high-pass, `q` is the resonance in dB, as Web Audio reads it; for band-pass and all-pass it is plain Q.
struct Biquad {
    enum Kind { case lowpass, highpass, bandpass, allpass }

    private var b0: Float = 1, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0
    private var z1: Float = 0, z2: Float = 0

    init() {}

    init(_ kind: Kind, frequency: Double, q: Double, sampleRate: Double) {
        set(kind, frequency: frequency, q: q, sampleRate: sampleRate)
    }

    mutating func set(_ kind: Kind, frequency: Double, q: Double, sampleRate: Double) {
        let f = clamp(frequency, 1, sampleRate * 0.49)
        let w0 = 2 * Double.pi * f / sampleRate
        let cosw = cos(w0), sinw = sin(w0)
        let alpha: Double
        switch kind {
        case .lowpass, .highpass: alpha = sinw / (2 * pow(10, q / 20))
        case .bandpass, .allpass: alpha = sinw / (2 * max(q, 0.0001))
        }
        var nb0, nb1, nb2: Double
        let na0 = 1 + alpha, na1 = -2 * cosw, na2 = 1 - alpha
        switch kind {
        case .lowpass: nb0 = (1 - cosw) / 2; nb1 = 1 - cosw; nb2 = (1 - cosw) / 2
        case .highpass: nb0 = (1 + cosw) / 2; nb1 = -(1 + cosw); nb2 = (1 + cosw) / 2
        case .bandpass: nb0 = alpha; nb1 = 0; nb2 = -alpha
        case .allpass: nb0 = 1 - alpha; nb1 = -2 * cosw; nb2 = 1 + alpha
        }
        b0 = Float(nb0 / na0); b1 = Float(nb1 / na0); b2 = Float(nb2 / na0)
        a1 = Float(na1 / na0); a2 = Float(na2 / na0)
    }

    @inline(__always) mutating func process(_ x: Float) -> Float {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        if !y.isFinite { reset(); return 0 }
        return y
    }

    mutating func reset() { z1 = 0; z2 = 0 }
}

/// Tone's `Filter`: one biquad per 12 dB of roll-off.
struct ToneFilter {
    private var stages: (Biquad, Biquad) = (Biquad(), Biquad())
    private let twoStages: Bool
    let kind: Biquad.Kind

    init(_ kind: Biquad.Kind, rolloff: Int = -12) {
        self.kind = kind
        twoStages = rolloff <= -24
    }

    mutating func set(frequency: Double, q: Double, sampleRate: Double) {
        stages.0.set(kind, frequency: frequency, q: q, sampleRate: sampleRate)
        if twoStages { stages.1.set(kind, frequency: frequency, q: q, sampleRate: sampleRate) }
    }

    @inline(__always) mutating func process(_ x: Float) -> Float {
        let y = stages.0.process(x)
        return twoStages ? stages.1.process(y) : y
    }
}

// MARK: - Envelope

/// Tone's `Envelope`: a linear attack to the velocity, then decay and release that approach their target
/// exponentially (time constant ln(t+1)/ln(200)) and finish with a straight line over the last 10%.
struct ADSR {
    var attack: Double
    var decay: Double
    var sustain: Double
    var release: Double

    private enum Stage { case idle, attack, decay, sustain, release }
    private var stage: Stage = .idle
    private(set) var value: Double = 0
    private var peak: Double = 1
    private var elapsed: Double = 0      // seconds into the current stage
    private var stageLength: Double = 0  // the stage's length in seconds
    private var from: Double = 0
    private var to: Double = 0
    private var timeConstant: Double = 0
    private var lineFrom: Double = 0     // value where the last-10% line starts
    private var dt: Double = 1.0 / 48_000

    init(attack: Double, decay: Double, sustain: Double, release: Double) {
        self.attack = attack
        self.decay = decay
        self.sustain = sustain
        self.release = release
    }

    var isIdle: Bool { stage == .idle }
    var isReleasing: Bool { stage == .release }

    mutating func prepare(sampleRate: Double) { dt = 1 / sampleRate }

    mutating func noteOn(velocity: Double) {
        peak = velocity
        // Like Tone, a retrigger picks up from the current level and shortens the attack in proportion.
        let length = attack * max(0, 1 - value)
        if length < dt {
            value = peak
            startDecay()
        } else {
            stage = .attack
            from = value
            to = peak
            stageLength = length
            elapsed = 0
        }
    }

    mutating func noteOff() {
        guard stage != .idle, stage != .release else { return }
        if release < dt || value <= 0 {
            value = 0
            stage = .idle
            return
        }
        startApproach(.release, target: 0, length: release)
    }

    /// Cuts the voice to silence at once (voice stealing does its own short fade instead).
    mutating func kill() {
        stage = .idle
        value = 0
    }

    private mutating func startDecay() {
        if decay > 0 && sustain < 1 {
            startApproach(.decay, target: peak * sustain, length: decay)
        } else {
            // Tone skips the decay when it has no length or nothing to fall to: the level stays at the peak.
            stage = .sustain
            value = peak
        }
    }

    private mutating func startApproach(_ next: Stage, target: Double, length: Double) {
        stage = next
        from = value
        to = target
        stageLength = length
        elapsed = 0
        timeConstant = log(length + 1) / log(200)
        lineFrom = to + (from - to) * exp(-(0.9 * length) / timeConstant)
    }

    @inline(__always) mutating func next() -> Float {
        switch stage {
        case .idle:
            return 0
        case .sustain:
            return Float(value)
        case .attack:
            elapsed += dt
            if elapsed >= stageLength {
                value = to
                startDecay()
            } else {
                value = from + (to - from) * elapsed / stageLength
            }
        case .decay, .release:
            elapsed += dt
            if elapsed >= stageLength {
                value = to
                if stage == .release { stage = .idle } else { stage = .sustain }
            } else if elapsed < 0.9 * stageLength {
                value = to + (from - to) * exp(-elapsed / timeConstant)
            } else {
                let t = (elapsed - 0.9 * stageLength) / (0.1 * stageLength)
                value = lineFrom + (to - lineFrom) * t
            }
        }
        return Float(value)
    }
}

// MARK: - Oscillators

/// A single-cycle waveform for Tone's "custom" oscillators (a list of harmonic levels), normalized to a
/// peak of 1 as Web Audio's PeriodicWave is.
final class Wavetable: Sendable {
    static let size = 2048
    let samples: [Float]

    init(partials: [Double]) {
        var table = [Float](repeating: 0, count: Wavetable.size + 1)
        for i in 0..<Wavetable.size {
            let phase = 2 * Double.pi * Double(i) / Double(Wavetable.size)
            var v = 0.0
            for (k, a) in partials.enumerated() where a != 0 { v += a * sin(phase * Double(k + 1)) }
            table[i] = Float(v)
        }
        let peak = table.map(abs).max() ?? 1
        for i in 0..<Wavetable.size { table[i] /= max(peak, 1e-9) }
        table[Wavetable.size] = table[0]
        samples = table
    }

    @inline(__always) func read(_ phase: Double) -> Float {
        let pos = phase * Double(Wavetable.size)
        let i = Int(pos)
        let frac = Float(pos - Double(i))
        return samples.withUnsafeBufferPointer { s in s[i] + (s[i + 1] - s[i]) * frac }
    }
}

/// Oscillator shapes the patches use (Tone's oscillator `type`).
enum Shape: Sendable {
    case sine, triangle, square, sawtooth
    /// Tone's "fat" oscillator: `count` copies spread over `spread` cents.
    case fatSawtooth(count: Int, spread: Double)
    case custom(Wavetable)
}

@inline(__always) private func polyBLEP(_ t: Double, _ dt: Double) -> Double {
    if t < dt {
        let x = t / dt
        return x + x - x * x - 1
    }
    if t > 1 - dt {
        let x = (t - 1) / dt
        return x * x + x + x + 1
    }
    return 0
}

/// One band-limited oscillator (polyBLEP saw and square).
struct Oscillator {
    var phase: Double = 0

    /// `dt` may be negative: deep FM swings the frequency below zero, and a Web Audio oscillator then runs
    /// backwards through its cycle. The band-limiting uses the step's size either way.
    @inline(__always) mutating func next(_ shape: Shape, increment rawDt: Double) -> Float {
        let t = phase
        phase += rawDt
        if phase >= 1 || phase < 0 { phase -= floor(phase) }
        let dt = min(0.5, abs(rawDt))
        switch shape {
        case .sine:
            return Float(sin(2 * Double.pi * t))
        case .triangle:
            return Float(t < 0.5 ? 4 * t - 1 : 3 - 4 * t)
        case .square:
            var v = t < 0.5 ? 1.0 : -1.0
            v += polyBLEP(t, dt)
            var t2 = t + 0.5
            if t2 >= 1 { t2 -= 1 }
            v -= polyBLEP(t2, dt)
            return Float(v)
        case .sawtooth, .fatSawtooth:
            return Float(2 * t - 1 - polyBLEP(t, dt))
        case .custom(let table):
            return table.read(t)
        }
    }
}

/// Up to four oscillators playing one shape, detuned for Tone's fat oscillators.
struct MultiOscillator {
    private var oscs = (Oscillator(), Oscillator(), Oscillator(), Oscillator())
    private var ratios: (Double, Double, Double, Double) = (1, 1, 1, 1)
    private var count = 1
    private var gain: Float = 1
    let shape: Shape

    init(_ shape: Shape) {
        self.shape = shape
        if case .fatSawtooth(let n, let spread) = shape {
            count = clamp(n, 1, 4)
            // Tone: detunes from -spread/2 to +spread/2, each copy at -6 - 1.1*count dB, phases spread out.
            gain = Float(dbToGain(-6 - Double(count) * 1.1))
            var r = [1.0, 1, 1, 1]
            for i in 0..<count {
                let cents = count == 1 ? 0 : -spread / 2 + spread * Double(i) / Double(count - 1)
                r[i] = pow(2, cents / 1200)
            }
            ratios = (r[0], r[1], r[2], r[3])
            oscs.0.phase = 0
            oscs.1.phase = 1.0 / Double(count)
            oscs.2.phase = 2.0 / Double(count)
            oscs.3.phase = 3.0 / Double(count)
        }
    }

    @inline(__always) mutating func next(increment dt: Double) -> Float {
        if count == 1 { return oscs.0.next(shape, increment: dt) }
        var sum = oscs.0.next(shape, increment: dt * ratios.0) + oscs.1.next(shape, increment: dt * ratios.1)
        if count > 2 { sum += oscs.2.next(shape, increment: dt * ratios.2) }
        if count > 3 { sum += oscs.3.next(shape, increment: dt * ratios.3) }
        return sum * gain
    }
}

// MARK: - Noise

/// White and pink noise from a fast deterministic generator, so renders repeat exactly.
struct Noise {
    private var state: UInt32

    init(seed: UInt32 = 0x9E37_79B9) { state = seed == 0 ? 1 : seed }

    @inline(__always) mutating func white() -> Float {
        state ^= state << 13
        state ^= state >> 17
        state ^= state << 5
        return Float(Int32(bitPattern: state)) / Float(Int32.max)
    }

    private var b0: Float = 0, b1: Float = 0, b2: Float = 0, b3: Float = 0, b4: Float = 0, b5: Float = 0, b6: Float = 0

    /// Paul Kellet's pink-noise filter on white noise.
    @inline(__always) mutating func pink() -> Float {
        let w = white()
        b0 = 0.99886 * b0 + w * 0.0555179
        b1 = 0.99332 * b1 + w * 0.0750759
        b2 = 0.96900 * b2 + w * 0.1538520
        b3 = 0.86650 * b3 + w * 0.3104856
        b4 = 0.55000 * b4 + w * 0.5329522
        b5 = -0.7616 * b5 - w * 0.0168980
        let out = b0 + b1 + b2 + b3 + b4 + b5 + b6 + w * 0.5362
        b6 = w * 0.115926
        return out * 0.11
    }
}

// MARK: - Smoothing and modulation

/// A parameter that glides to its target, like `AudioParam.setTargetAtTime`.
struct Smoothed {
    private(set) var value: Double
    var target: Double
    private var coeff: Double = 0

    init(_ value: Double) {
        self.value = value
        target = value
    }

    /// Glides with this time constant (63% of the way in `seconds`).
    mutating func setTime(_ seconds: Double, sampleRate: Double) {
        coeff = seconds <= 0 ? 0 : exp(-1 / (seconds * sampleRate))
    }

    mutating func jump(to v: Double) {
        value = v
        target = v
    }

    @inline(__always) mutating func next() -> Double {
        value = target + (value - target) * coeff
        return value
    }

    var isSettled: Bool { abs(value - target) < 1e-6 }
}

/// A sine LFO from 0 to 1.
struct LFO {
    var phase: Double
    var frequency: Double

    init(frequency: Double, phase: Double = 0) {
        self.frequency = frequency
        self.phase = phase
    }

    /// The next value, 0...1.
    @inline(__always) mutating func next(sampleRate: Double) -> Double {
        let v = 0.5 + 0.5 * sin(2 * Double.pi * phase)
        phase += frequency / sampleRate
        if phase >= 1 { phase -= 1 }
        return v
    }
}

/// A fixed-size delay line read with linear interpolation. Its buffer is made once, off the render thread.
struct DelayLine {
    private var buffer: UnsafeMutablePointer<Float>
    private let size: Int
    private var write = 0

    init(maxSamples: Int) {
        size = max(4, maxSamples + 2)
        buffer = .allocate(capacity: size)
        buffer.initialize(repeating: 0, count: size)
    }

    /// The owner frees it: DelayLine is a value type so it can sit inline in DSP structs.
    func free() { buffer.deallocate() }

    @inline(__always) mutating func push(_ x: Float) {
        buffer[write] = x
        write += 1
        if write == size { write = 0 }
    }

    /// The sample written `delay` samples ago (fractional), after the latest push.
    @inline(__always) func read(_ delay: Double) -> Float {
        let d = clamp(delay, 1, Double(size - 2))
        var pos = Double(write) - d
        if pos < 0 { pos += Double(size) }
        let i = Int(pos)
        let frac = Float(pos - Double(i))
        let j = i + 1 == size ? 0 : i + 1
        return buffer[i] + (buffer[j] - buffer[i]) * frac
    }

    mutating func clear() { buffer.update(repeating: 0, count: size) }
}

/// Web Audio's equal-power dry/wet crossfade (Tone's `CrossFade`, what an effect's `wet` drives).
@inline(__always) func equalPowerMix(dry: Float, wet: Float, amount: Float) -> Float {
    let a = clamp(amount, 0, 1)
    return dry * cos(a * .pi / 2) + wet * sin(a * .pi / 2)
}
