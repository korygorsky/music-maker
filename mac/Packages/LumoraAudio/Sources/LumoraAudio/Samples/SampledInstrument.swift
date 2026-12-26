// The native sampler, and the instrument that plays recordings once they're loaded and its synth patch
// until then (samples.ts's SampledVoice): a part is never silent, even offline.
import LumoraCore
import Foundation
import Synchronization

/// A bank ready to play, with every drum hit already resolved to a region, so the render thread
/// never looks anything up by name.
struct LoadedBank: Sendable {
    struct Hit: Sendable {
        var region: Int
        var detune: Double
        var accentDetune: Double
    }
    let bank: SampleBank
    /// Indexed by `DrumHit.ordinal`; nil where the bank has no sound for the hit.
    let hits: [Hit?]

    init(_ bank: SampleBank, drums: DrumMap?) {
        self.bank = bank
        hits = DrumHit.allCases.map { hit in
            guard let sound = drums?(hit), let region = bank.groups[sound.group] else { return nil }
            return Hit(region: region, detune: sound.detune, accentDetune: sound.accentDetune)
        }
    }
}

/// Where a loaded bank waits for the render thread to pick it up.
final class BankSlot: Sendable {
    private let drums: DrumMap?
    let loaded = Mutex<LoadedBank?>(nil)

    init(drums: DrumMap?) { self.drums = drums }

    /// Off the render thread: resolves the drum hits and hands the bank over.
    func store(_ bank: SampleBank) {
        let ready = LoadedBank(bank, drums: drums)
        loaded.withLock { $0 = ready }
    }

    var isLoaded: Bool { loaded.withLock { $0 != nil } }
}

/// Plays regions of a SampleBank: pitch by playback rate, loops for held notes, a linear release.
struct Sampler {
    private struct Voice {
        var region = 0
        var position = 0.0
        var rate = 1.0
        var gain: Float = 0
        var releaseIn = -1        // frames until release; -1 holds until the sample ends
        var fade: Float = 1       // 1 until released, then falls to 0
        var fadeStep: Float = 0
        var lowpassL = Biquad()
        var lowpassR = Biquad()
        var filtered = false
        var active = false
        var age = 0
    }

    private var voices = [Voice](repeating: Voice(), count: 32)
    private var clock = 0
    let sampleRate: Double

    init(sampleRate: Double) { self.sampleRate = sampleRate }

    /// Starts a region. `durationFrames` < 0 plays it to the end (drum hits).
    mutating func start(bank: SampleBank, region index: Int, midi: Double, detuneCents: Double, velocity: Float,
                        durationFrames: Int) {
        let region = bank.regions[index]
        let sample = bank.samples[region.sample]
        clock += 1
        let v = voices.firstIndex { !$0.active } ?? voices.indices.min { voices[$0].age < voices[$1].age }!
        let cents = (midi - region.pitch) * 100 + region.tuneCents + detuneCents
        let midiVelocity = clamp(Double(velocity) * 127, 1, 127).rounded()
        // smplr: velocity gain (v/127)^2 where velocity tracks, times the region's volume.
        let velocityGain = region.velocityTracks ? midiVelocity * midiVelocity / 16129 : 1
        voices[v] = Voice(region: index, position: 0, rate: pow(2, cents / 1200) * sample.sampleRate / sampleRate,
                          gain: Float(velocityGain * dbToGain(region.volumeDb)),
                          releaseIn: durationFrames < 0 ? -1 : max(1, durationFrames), fade: 1,
                          fadeStep: Float(1 / max(1, region.release * sampleRate)), active: true, age: clock)
        if let cutoff = region.lowpass {
            voices[v].lowpassL.set(.lowpass, frequency: cutoff, q: 0, sampleRate: sampleRate)
            voices[v].lowpassR.set(.lowpass, frequency: cutoff, q: 0, sampleRate: sampleRate)
            voices[v].filtered = true
        }
    }

    mutating func render(bank: SampleBank, gain: Float, left: UnsafeMutablePointer<Float>,
                         right: UnsafeMutablePointer<Float>, frames: Int) {
        voices.withUnsafeMutableBufferPointer { pool in
            for v in pool.indices where pool[v].active {
                let region = bank.regions[pool[v].region]
                let sample = bank.samples[region.sample]
                let end = Double(sample.frames - 1)
                for f in 0..<frames {
                    if pool[v].releaseIn > 0 {
                        pool[v].releaseIn -= 1
                        if pool[v].releaseIn == 0 { pool[v].releaseIn = -2 } // released
                    }
                    if pool[v].releaseIn == -2 {
                        pool[v].fade -= pool[v].fadeStep
                        if pool[v].fade <= 0 { pool[v].active = false; break }
                    }
                    if let loop = region.loop, pool[v].position >= loop.end {
                        pool[v].position -= loop.end - loop.start
                    }
                    if pool[v].position >= end { pool[v].active = false; break }
                    var (l, r) = sample.frame(at: pool[v].position)
                    pool[v].position += pool[v].rate
                    if pool[v].filtered {
                        l = pool[v].lowpassL.process(l)
                        r = pool[v].lowpassR.process(r)
                    }
                    let g = pool[v].gain * pool[v].fade * gain
                    left[f] += l * g
                    right[f] += r * g
                }
            }
        }
    }
}

/// An instrument with recordings: the bank arrives after loading; until then, and for any sound the bank
/// lacks, the synth patch plays.
final class SampledInstrument: InstrumentDSP {
    private let synth: InstrumentDSP
    private let part: SampledPart
    private let gain: Float
    private var sampler: Sampler
    /// Set off the render thread when loading finishes; picked up with a try-lock.
    let incoming: BankSlot
    private var loaded: LoadedBank?
    private var bank: SampleBank? { loaded?.bank }

    /// - Parameter matching: what to add to the recordings, in dB, so they are as loud as the synth patch.
    init(synth: InstrumentDSP, part: SampledPart, sampleRate: Double, matching: Double = 0) {
        self.synth = synth
        self.part = part
        incoming = BankSlot(drums: part.drums)
        gain = Float(part.level * channelGain(part.source) * dbToGain(matching))
        sampler = Sampler(sampleRate: sampleRate)
    }

    /// Whether recordings are playing (rather than the synth patch).
    var hasSamples: Bool { bank != nil }

    private func pickUpBank() {
        if loaded == nil, let ready = incoming.loaded.withLockIfAvailable({ $0 }) ?? nil { loaded = ready }
    }

    func note(midi: Int, velocity: Float, durationFrames: Int, index: Int) {
        pickUpBank()
        guard let bank, part.drums == nil, let region = bank.region(key: midi, velocity: Int(clamp(velocity * 127, 1, 127))) else {
            return synth.note(midi: midi, velocity: velocity, durationFrames: durationFrames, index: index)
        }
        sampler.start(bank: bank, region: region, midi: Double(midi), detuneCents: 0, velocity: velocity,
                      durationFrames: durationFrames)
    }

    func hit(_ hit: DrumHit, velocity: Float) {
        pickUpBank()
        guard let loaded, let sound = loaded.hits[hit.ordinal] else { return synth.hit(hit, velocity: velocity) }
        // Drum machines have one velocity layer, so keep soft hits audible: velocity only sets the gain.
        sampler.start(bank: loaded.bank, region: sound.region, midi: 60,
                      detuneCents: velocity > 0.85 ? sound.accentDetune : sound.detune,
                      velocity: 0.35 + velocity * 0.65, durationFrames: -1)
    }

    func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        pickUpBank()
        synth.render(left: left, right: right, frames: frames)
        if let bank { sampler.render(bank: bank, gain: gain, left: left, right: right, frames: frames) }
    }
}
