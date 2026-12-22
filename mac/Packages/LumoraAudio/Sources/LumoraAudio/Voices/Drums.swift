// The synthesized drum kits and percussion: Tone's MembraneSynth, NoiseSynth and MetalSynth, and the kits
// and percussion instruments instruments.ts builds from them.
import LumoraCore
import Foundation

/// Tone's `MembraneSynth`: a sine whose pitch falls from `octaves` times the note to the note over
/// `pitchDecay`, through an amplitude envelope. Released `hold` seconds after each hit, as Tone's
/// `triggerAttackRelease(note, hold)` does.
struct Membrane {
    var pitchDecay: Double
    var octaves: Double
    var env: ADSR
    private var osc = Oscillator()
    private var hz = 100.0
    private var elapsed = 0.0
    private var releaseIn = 0

    init(pitchDecay: Double, octaves: Double, env: Env, sampleRate: Double) {
        self.pitchDecay = pitchDecay
        self.octaves = octaves
        self.env = env.make(sampleRate)
    }

    mutating func trigger(hz: Double, velocity: Float, hold: Double, sampleRate: Double) {
        self.hz = hz
        elapsed = 0
        releaseIn = max(1, Int(hold * sampleRate))
        env.noteOn(velocity: Double(velocity))
    }

    @inline(__always) mutating func next(sampleRate: Double) -> Float {
        if env.isIdle { return 0 }
        if releaseIn > 0 {
            releaseIn -= 1
            if releaseIn == 0 { env.noteOff() }
        }
        // exponentialRampToValueAtTime from hz*octaves down to hz.
        let t = min(1, elapsed / pitchDecay)
        let f = hz * octaves * pow(1 / octaves, t)
        elapsed += 1 / sampleRate
        return osc.next(.sine, increment: f / sampleRate) * env.next()
    }
}

/// Tone's `NoiseSynth` (white noise through an envelope), released `hold` seconds after the hit.
struct NoiseHit {
    var env: ADSR
    var gain: Float
    private var noise: Noise
    private var releaseIn = 0

    init(env: Env, volumeDb: Double = 0, seed: UInt32, sampleRate: Double) {
        self.env = env.make(sampleRate)
        gain = Float(dbToGain(volumeDb))
        noise = Noise(seed: seed)
    }

    mutating func trigger(velocity: Float, hold: Double, sampleRate: Double) {
        releaseIn = max(1, Int(hold * sampleRate))
        env.noteOn(velocity: Double(velocity))
    }

    @inline(__always) mutating func next() -> Float {
        if env.isIdle { return 0 }
        if releaseIn > 0 {
            releaseIn -= 1
            if releaseIn == 0 { env.noteOff() }
        }
        return noise.white() * env.next() * gain
    }
}

/// Tone's `MetalSynth`: six square-wave FM pairs at inharmonic ratios, through a high-pass whose cutoff
/// rides the envelope from `resonance` up `octaves` octaves.
struct Metal {
    private static let ratios: [Double] = [1.0, 1.483, 1.932, 2.546, 2.63, 3.897]
    let harmonicity: Double
    let modulationIndex: Double
    let resonance: Double
    let octaves: Double
    var env: ADSR
    let gain: Float
    private var carriers = [Oscillator](repeating: Oscillator(), count: 6)
    private var modulators = [Oscillator](repeating: Oscillator(), count: 6)
    private var highpass = Biquad()
    private var hz = 300.0
    private var releaseIn = 0
    private var filterCountdown = 0
    private var stopIn = 0

    init(harmonicity: Double = 5.1, modulationIndex: Double = 32, resonance: Double = 4000, octaves: Double = 1.5,
         env: Env, volumeDb: Double, sampleRate: Double) {
        self.harmonicity = harmonicity
        self.modulationIndex = modulationIndex
        self.resonance = resonance
        self.octaves = octaves
        self.env = env.make(sampleRate)
        gain = Float(dbToGain(volumeDb))
    }

    mutating func trigger(hz: Double, velocity: Float, hold: Double, sampleRate: Double) {
        self.hz = hz
        releaseIn = max(1, Int(hold * sampleRate))
        // With no sustain, Tone stops the oscillators when attack + decay are over.
        stopIn = Int((env.attack + env.decay) * sampleRate)
        env.noteOn(velocity: Double(velocity))
    }

    @inline(__always) mutating func next(sampleRate: Double) -> Float {
        if env.isIdle || stopIn <= 0 { return 0 }
        stopIn -= 1
        if releaseIn > 0 {
            releaseIn -= 1
            if releaseIn == 0 { env.noteOff() }
        }
        let e = env.next()
        if filterCountdown == 0 {
            let top = resonance * pow(2, octaves)
            highpass.set(.highpass, frequency: resonance + Double(e) * (top - resonance), q: 0, sampleRate: sampleRate)
            filterCountdown = 8
        }
        filterCountdown -= 1
        var sum: Float = 0
        for i in 0..<6 {
            let fc = hz * Metal.ratios[i]
            let m = modulators[i].next(.square, increment: fc * harmonicity / sampleRate)
            let f = fc + Double(m) * fc * modulationIndex
            sum += carriers[i].next(.square, increment: f / sampleRate)
        }
        return highpass.process(sum) * e * gain
    }
}

/// A clap: band-passed noise, played as three bursts a few ms apart (`playClap` in instruments.ts).
struct Clap {
    private var noise: NoiseHit
    private var filter: Biquad
    /// Frames until each burst starts (-1: done), and its velocity and hold. Fixed-size for the render thread.
    private var countdown: (Int, Int, Int) = (-1, -1, -1)
    private var velocity: Float = 0
    private static let gains: (Float, Float, Float) = (0.7, 0.6, 1)
    private static let holds: (Double, Double, Double) = (0.01, 0.01, 0.12)

    init(decay: Double, volumeDb: Double, sampleRate: Double) {
        noise = NoiseHit(env: Env(0.001, decay, 0, 1), volumeDb: volumeDb, seed: 0xC1A9, sampleRate: sampleRate)
        filter = Biquad(.bandpass, frequency: 1300, q: 0.9, sampleRate: sampleRate)
    }

    mutating func trigger(velocity v: Float, sampleRate: Double) {
        velocity = v
        countdown = (0, Int(0.011 * sampleRate), Int(0.022 * sampleRate))
    }

    @inline(__always) mutating func next(sampleRate: Double) -> Float {
        countdown.0 = tick(countdown.0, gain: Self.gains.0, hold: Self.holds.0, sampleRate: sampleRate)
        countdown.1 = tick(countdown.1, gain: Self.gains.1, hold: Self.holds.1, sampleRate: sampleRate)
        countdown.2 = tick(countdown.2, gain: Self.gains.2, hold: Self.holds.2, sampleRate: sampleRate)
        return filter.process(noise.next())
    }

    /// Counts one burst down, and starts it when its time comes. Returns the new countdown.
    @inline(__always) private mutating func tick(_ frames: Int, gain: Float, hold: Double, sampleRate: Double) -> Int {
        guard frames >= 0 else { return frames }
        if frames == 0 { noise.trigger(velocity: velocity * gain, hold: hold, sampleRate: sampleRate) }
        return frames - 1
    }
}

/// Classic Freeverb (Tone's `Freeverb`): eight damped combs and four all-passes per side.
struct Freeverb {
    private static let combTunings = [1557, 1617, 1491, 1422, 1277, 1356, 1188, 1116]
    private static let allpassTunings = [225, 556, 441, 341]
    private static let stereoSpread = 23
    private var combsL: [DelayLine]
    private var combsR: [DelayLine]
    private var combLengthsL: [Int]
    private var combLengthsR: [Int]
    private var combStore: [Float]
    private var allpassL: [DelayLine]
    private var allpassR: [DelayLine]
    private var allpassLengthsL: [Int]
    private var allpassLengthsR: [Int]
    private let feedback: Float
    private let damp: Float
    let wet: Float

    init(roomSize: Double, dampening: Double, wet: Double, sampleRate: Double) {
        let scale = sampleRate / 44_100
        combLengthsL = Freeverb.combTunings.map { Int(Double($0) * scale) }
        combLengthsR = Freeverb.combTunings.map { Int(Double($0 + Freeverb.stereoSpread) * scale) }
        allpassLengthsL = Freeverb.allpassTunings.map { Int(Double($0) * scale) }
        allpassLengthsR = Freeverb.allpassTunings.map { Int(Double($0 + Freeverb.stereoSpread) * scale) }
        combsL = combLengthsL.map { DelayLine(maxSamples: $0) }
        combsR = combLengthsR.map { DelayLine(maxSamples: $0) }
        allpassL = allpassLengthsL.map { DelayLine(maxSamples: $0) }
        allpassR = allpassLengthsR.map { DelayLine(maxSamples: $0) }
        combStore = [Float](repeating: 0, count: 16)
        feedback = Float(roomSize) * 0.28 + 0.7
        // Tone's dampening is the cutoff of each comb's low-pass.
        damp = Float(exp(-2 * Double.pi * dampening / sampleRate))
        self.wet = Float(wet)
    }

    func free() {
        (combsL + combsR + allpassL + allpassR).forEach { $0.free() }
    }

    /// Mono in, stereo wet out.
    @inline(__always) mutating func process(_ x: Float) -> (Float, Float) {
        let input = x * 0.015
        var l: Float = 0, r: Float = 0
        for i in 0..<8 {
            let yl = combsL[i].read(Double(combLengthsL[i]))
            combStore[i] = yl * (1 - damp) + combStore[i] * damp
            combsL[i].push(input + combStore[i] * feedback)
            l += yl
            let yr = combsR[i].read(Double(combLengthsR[i]))
            combStore[8 + i] = yr * (1 - damp) + combStore[8 + i] * damp
            combsR[i].push(input + combStore[8 + i] * feedback)
            r += yr
        }
        for i in 0..<4 {
            let bl = allpassL[i].read(Double(allpassLengthsL[i]))
            allpassL[i].push(l + bl * 0.5)
            l = bl - l
            let br = allpassR[i].read(Double(allpassLengthsR[i]))
            allpassR[i].push(r + br * 0.5)
            r = br - r
        }
        return (l * 3, r * 3)
    }
}

/// Each drum machine's character (`KITS` in instruments.ts).
private struct KitParams {
    var kickOctaves: Double, kickDecay: Double, kickPitch: Double
    var snareTone: Double, snareDecay: Double, hatDecay: Double
    var roomy: Bool
}

private func kitParams(_ kit: Instrument) -> KitParams {
    switch kit {
    case .kit808: KitParams(kickOctaves: 7, kickDecay: 1.2, kickPitch: 38, snareTone: 170, snareDecay: 0.14, hatDecay: 0.04, roomy: false)
    case .kitDisco: KitParams(kickOctaves: 4, kickDecay: 0.3, kickPitch: 52, snareTone: 210, snareDecay: 0.16, hatDecay: 0.06, roomy: false)
    case .kitLive: KitParams(kickOctaves: 3.5, kickDecay: 0.35, kickPitch: 55, snareTone: 200, snareDecay: 0.28, hatDecay: 0.08, roomy: true)
    default: KitParams(kickOctaves: 5, kickDecay: 0.45, kickPitch: 45, snareTone: 190, snareDecay: 0.18, hatDecay: 0.05, roomy: false)
    }
}

/// A synthesized drum kit: kick, snare (body + noise), clap, closed and open hats and toms.
/// The live kit plays everything but the kick through a small room.
final class DrumKit: InstrumentDSP {
    private let p: KitParams
    private let sr: Double
    private var kick: Membrane
    private var snareBody: Membrane
    private var snareNoise: NoiseHit
    private var snareFilter: Biquad
    private var clap: Clap
    private var hat: Metal
    private var openHat: Metal
    private var hatFilter: Biquad
    private var toms: Membrane
    private var room: Freeverb?
    private let output: Float = 0.9
    private let snareBodyGain = Float(dbToGain(-8))

    init(_ kit: Instrument, sampleRate sr: Double) {
        p = kitParams(kit)
        self.sr = sr
        kick = Membrane(pitchDecay: 0.045, octaves: p.kickOctaves, env: Env(0.001, p.kickDecay, 0, 0.1), sampleRate: sr)
        snareBody = Membrane(pitchDecay: 0.02, octaves: 1.5, env: Env(0.001, 0.12, 0, 1.4), sampleRate: sr)
        snareNoise = NoiseHit(env: Env(0.001, p.snareDecay, 0, 1), volumeDb: -10, seed: 0x5A4E, sampleRate: sr)
        snareFilter = Biquad(.highpass, frequency: 1400, q: 1, sampleRate: sr)
        clap = Clap(decay: 0.16, volumeDb: -8, sampleRate: sr)
        hat = Metal(resonance: 5000, env: Env(0.001, p.hatDecay, 0, 0.01), volumeDb: -16, sampleRate: sr)
        openHat = Metal(resonance: 5000, env: Env(0.001, 0.32, 0, 0.05), volumeDb: -18, sampleRate: sr)
        hatFilter = Biquad(.highpass, frequency: 7000, q: 1, sampleRate: sr)
        toms = Membrane(pitchDecay: 0.06, octaves: 2, env: Env(0.001, 0.4, 0, 1.4), sampleRate: sr)
        if p.roomy { room = Freeverb(roomSize: 0.45, dampening: 3500, wet: 0.18, sampleRate: sr) }
    }

    deinit { room?.free() }

    func hit(_ hit: DrumHit, velocity: Float) {
        let v = p.roomy ? velocity : 0.4 + velocity * 0.6
        switch hit {
        case .kick: kick.trigger(hz: p.kickPitch, velocity: v, hold: 0.1, sampleRate: sr)
        case .snare:
            snareBody.trigger(hz: p.snareTone, velocity: v, hold: 0.08, sampleRate: sr)
            snareNoise.trigger(velocity: v, hold: 0.1, sampleRate: sr)
        case .clap: clap.trigger(velocity: v, sampleRate: sr)
        case .chh: hat.trigger(hz: 300, velocity: v, hold: 0.03, sampleRate: sr)
        case .ohh: openHat.trigger(hz: 300, velocity: v, hold: 0.25, sampleRate: sr)
        case .tomHigh: toms.trigger(hz: 190, velocity: v, hold: 0.2, sampleRate: sr)
        case .tomMid: toms.trigger(hz: 140, velocity: v, hold: 0.2, sampleRate: sr)
        case .tomLow: toms.trigger(hz: 100, velocity: v, hold: 0.25, sampleRate: sr)
        case .perc: break
        }
    }

    func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        for f in 0..<frames {
            let dry = kick.next(sampleRate: sr)
            var roomed = snareBody.next(sampleRate: sr) * snareBodyGain
            roomed += snareFilter.process(snareNoise.next())
            roomed += clap.next(sampleRate: sr)
            roomed += hatFilter.process(hat.next(sampleRate: sr) + openHat.next(sampleRate: sr))
            roomed += toms.next(sampleRate: sr)
            var l = dry + roomed, r = dry + roomed
            if room != nil {
                let (wl, wr) = room!.process(roomed)
                let w = room!.wet
                // Tone's wet 0.18 is an equal-power crossfade of the dry and reverberated sound.
                l = dry + equalPowerMix(dry: roomed, wet: wl, amount: w)
                r = dry + equalPowerMix(dry: roomed, wet: wr, amount: w)
            }
            left[f] += l * output
            right[f] += r * output
        }
    }
}

/// The percussion instruments (`percussion()` in instruments.ts).
final class Percussion: InstrumentDSP {
    private let kind: Instrument
    private let sr: Double
    private var metal: Metal?
    private var noise: NoiseHit?
    private var highpass: Biquad?
    private var clap: Clap?
    private var membrane: Membrane?
    private var cowbellOscs = (Oscillator(), Oscillator())
    private var cowbellEnvs: (ADSR, ADSR)
    private var cowbellFilter = Biquad()
    private let cowbellGain = Float(dbToGain(-14))
    private let output: Float = 0.8

    init(_ kind: Instrument, sampleRate sr: Double) {
        self.kind = kind
        self.sr = sr
        let bell = Env(0.001, 0.3, 0, 0.05)
        cowbellEnvs = (bell.make(sr), bell.make(sr))
        switch kind {
        case .tambourine:
            highpass = Biquad(.highpass, frequency: 5500, q: 1, sampleRate: sr)
            metal = Metal(harmonicity: 7.3, modulationIndex: 22, resonance: 7500, octaves: 1,
                          env: Env(0.002, 0.12, 0, 0.05), volumeDb: -14, sampleRate: sr)
            noise = NoiseHit(env: Env(0.004, 0.07, 0, 1), volumeDb: -12, seed: 0x7A3B, sampleRate: sr)
        case .shaker:
            highpass = Biquad(.highpass, frequency: 4500, q: 1, sampleRate: sr)
            noise = NoiseHit(env: Env(0.012, 0.05, 0, 1), volumeDb: -10, seed: 0x5BA7, sampleRate: sr)
        case .clap:
            clap = Clap(decay: 0.15, volumeDb: -6, sampleRate: sr)
        case .cowbell:
            cowbellFilter = Biquad(.bandpass, frequency: 800, q: 1.5, sampleRate: sr)
        case .conga:
            membrane = Membrane(pitchDecay: 0.008, octaves: 2, env: Env(0.001, 0.25, 0, 1.4), sampleRate: sr)
        case .rimshot:
            metal = Metal(harmonicity: 3, modulationIndex: 10, resonance: 2000, octaves: 0.5,
                          env: Env(0.001, 0.04, 0, 0.02), volumeDb: -10, sampleRate: sr)
        default: // open_hat
            highpass = Biquad(.highpass, frequency: 7000, q: 1, sampleRate: sr)
            metal = Metal(resonance: 5000, env: Env(0.001, 0.3, 0, 0.05), volumeDb: -16, sampleRate: sr)
        }
    }

    func hit(_ hit: DrumHit, velocity v: Float) {
        let accent = v > 0.85
        switch kind {
        case .tambourine:
            metal?.trigger(hz: 620, velocity: v, hold: 0.08, sampleRate: sr)
            noise?.trigger(velocity: v, hold: 0.06, sampleRate: sr)
        case .shaker: noise?.trigger(velocity: v, hold: 0.04, sampleRate: sr)
        case .clap: clap?.trigger(velocity: v, sampleRate: sr)
        case .cowbell:
            cowbellEnvs.0.noteOn(velocity: Double(v))
            cowbellEnvs.1.noteOn(velocity: Double(v))
            cowbellRelease = Int(0.1 * sr)
        case .conga: membrane?.trigger(hz: accent ? 330 : 220, velocity: v, hold: 0.1, sampleRate: sr)
        case .rimshot: metal?.trigger(hz: 1700, velocity: v, hold: 0.02, sampleRate: sr)
        default: metal?.trigger(hz: 300, velocity: v, hold: 0.2, sampleRate: sr)
        }
    }

    private var cowbellRelease = 0

    func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        for f in 0..<frames {
            var s: Float = 0
            switch kind {
            case .cowbell:
                if cowbellRelease > 0 {
                    cowbellRelease -= 1
                    if cowbellRelease == 0 { cowbellEnvs.0.noteOff(); cowbellEnvs.1.noteOff() }
                }
                let a = cowbellOscs.0.next(.square, increment: 545 / sr) * cowbellEnvs.0.next()
                let b = cowbellOscs.1.next(.square, increment: 815 / sr) * cowbellEnvs.1.next()
                s = cowbellFilter.process((a + b) * cowbellGain)
            case .clap:
                s = clap!.next(sampleRate: sr)
            case .conga:
                s = membrane!.next(sampleRate: sr)
            default:
                if metal != nil { s += metal!.next(sampleRate: sr) }
                if noise != nil { s += noise!.next() }
                if highpass != nil { s = highpass!.process(s) }
            }
            left[f] += s * output
            right[f] += s * output
        }
    }
}
