// How loud the music is right now, 0-1, for the visuals. It measures what the web app measured (meter() in
// main.ts): the average over 64 frequency bins of (dB + 100) / 70, from an AnalyserNode with a 128-sample FFT
// on the bus. An AnalyserNode is read once per animation frame and smooths over those reads, so this one
// takes a reading every 1/60 s of audio instead: the same audio always gives the same energy.
import Accelerate
import AVFoundation
import os
import Synchronization

/// Web Audio's AnalyserNode with fftSize 128 and smoothing 0.8, read at 60 Hz.
struct SpectrumEnergy {
    static let fftSize = 128
    static let bins = fftSize / 2
    static let smoothing: Float = 0.8

    private let transform: vDSP.DiscreteFourierTransform<Float>
    private let window: [Float]
    private let zeros = [Float](repeating: 0, count: fftSize)
    private var smoothed = [Float](repeating: 0, count: bins)

    init() throws {
        transform = try vDSP.DiscreteFourierTransform(count: Self.fftSize, direction: .forward, transformType: .complexComplex, ofType: Float.self)
        // The Blackman window the Web Audio spec gives.
        window = (0..<Self.fftSize).map { n in
            let x = 2 * Double.pi * Double(n) / Double(Self.fftSize)
            return Float(0.42 - 0.5 * cos(x) + 0.08 * cos(2 * x))
        }
    }

    /// Takes the latest `fftSize` samples (mono) and returns the energy.
    mutating func read(_ samples: [Float]) -> Double {
        let spectrum = transform.transform(real: vDSP.multiply(samples, window), imaginary: zeros)
        var sum = 0.0
        for k in 0..<Self.bins {
            let magnitude = hypot(spectrum.real[k], spectrum.imaginary[k]) / Float(Self.fftSize)
            smoothed[k] = Self.smoothing * smoothed[k] + (1 - Self.smoothing) * magnitude
            sum += max(0, (20 * log10(max(Double(smoothed[k]), 1e-12)) + 100) / 70)
        }
        return min(1, sum / Double(Self.bins))
    }
}

/// Follows the bus. The render thread copies every block it plays into a ring, and whoever asks for the energy
/// works out the readings since the last time. (A tap would be simpler, but it delivers 100 ms at a time however
/// little is asked for, so the energy would only move ten times a second.) The dip while someone sings is taken
/// back out, since the visuals follow the full mix (the web app measured ahead of its ducking).
final class EnergyMeter: Sendable {
    private struct State {
        var spectrum: SpectrumEnergy
        var ducker: Ducker
        /// The latest `fftSize` samples; `next` is the oldest, and the next to be replaced.
        var latest = [Float](repeating: 0, count: SpectrumEnergy.fftSize)
        var next = 0
        var untilReading: Int
        var energy = 0.0
        /// How far into the ring it has got.
        var heardTo: Int64 = 0
        /// Up to when the energy is worked out, on `clock`, while no sound comes.
        var quietTo = 0.0
    }

    /// Longer than any block of sound: when none has come for this long, the sound has stopped.
    static let longestBlock = 0.15
    private static let silence = [Float](repeating: 0, count: SpectrumEnergy.fftSize)

    private let ring = SampleRing()
    private let state: Mutex<State>
    private let duck: OSAllocatedUnfairLock<DuckPlan>
    private let samplesPerReading: Int
    private let clock: @Sendable () -> Double

    /// `clock` is seconds, on a clock that keeps going when the sound stops. (Rendering offline there's none: no
    /// time passes between renders.)
    init(sampleRate: Double, duck: OSAllocatedUnfairLock<DuckPlan>, clock: @escaping @Sendable () -> Double = { 0 }) throws {
        self.clock = clock
        let samplesPerReading = max(1, Int(sampleRate / 60))
        self.samplesPerReading = samplesPerReading
        self.duck = duck
        state = Mutex(State(spectrum: try SpectrumEnergy(), ducker: Ducker(sampleRate: sampleRate), untilReading: samplesPerReading))
    }

    /// The energy now, 0-1. Not for the render thread: it takes a lock and allocates.
    var value: Double {
        let plan = duck.withLock { $0 }
        return state.withLock { s in
            let end = ring.end
            if end == s.heardTo { return fall(&s) }
            s.quietTo = clock() + Self.longestBlock
            // After a long time without being asked, only the latest stretch matters. The audio clock can also
            // start over, on another device.
            if end < s.heardTo || end - s.heardTo > SampleRing.readable { s.heardTo = max(0, end - SampleRing.readable) }
            s.ducker.plan = plan
            for time in s.heardTo..<end {
                s.latest[s.next] = ring[time] / Float(s.ducker.next(at: time))
                s.next = (s.next + 1) % SpectrumEnergy.fftSize
                s.untilReading -= 1
                guard s.untilReading == 0 else { continue }
                s.untilReading = samplesPerReading
                s.energy = s.spectrum.read(Array(s.latest[s.next...] + s.latest[..<s.next]))
            }
            s.heardTo = end
            return s.energy
        }
    }

    /// With no sound coming at all, not even silence (the device is gone, say), the energy falls as it would have
    /// in silence.
    private func fall(_ s: inout State) -> Double {
        let now = clock()
        while s.energy > 0, s.quietTo + 1 / 60 <= now {
            s.energy = s.spectrum.read(Self.silence)
            s.quietTo += 1 / 60
        }
        return s.energy
    }

    /// Hears everything `unit` puts out, from now on.
    func listen(to unit: AVAudioUnit) throws {
        let status = unit.withAudioUnit { (au: borrowing AudioUnit) in
            AudioUnitAddRenderNotify(au, Self.rendered, Unmanaged.passUnretained(ring).toOpaque())
        }
        guard status == noErr else { throw AudioEngineError.meter(status) }
        // The unit can outlive this meter by a block or two; the ring has to live as long as it does.
        objc_setAssociatedObject(unit, Unmanaged.passUnretained(ring).toOpaque(), ring, .OBJC_ASSOCIATION_RETAIN)
    }

    /// Called on the render thread before and after each block.
    private static let rendered: AURenderCallback = { ring, flags, timestamp, _, frames, data in
        guard flags.pointee.contains(.unitRenderAction_PostRender), let data else { return noErr }
        let channels = UnsafeMutableAudioBufferListPointer(data)
        guard channels.count == 2, let left = channels[0].mData, let right = channels[1].mData else { return noErr }
        Unmanaged<SampleRing>.fromOpaque(ring).takeUnretainedValue().write(
            left.assumingMemoryBound(to: Float.self), right.assumingMemoryBound(to: Float.self),
            count: Int(frames), at: Int64(timestamp.pointee.mSampleTime))
        return noErr
    }

    /// Mono samples straight in, as the render thread would write them.
    func hear(_ samples: [Float], start: Int64) {
        samples.withUnsafeBufferPointer { ring.write($0.baseAddress!, $0.baseAddress!, count: $0.count, at: start) }
    }
}

/// The latest second or so of the bus, kept by sample time: written by the render thread, read by another,
/// without a lock. Averaged down to mono, as an AnalyserNode does.
final class SampleRing: @unchecked Sendable {
    static let capacity = 1 << 16
    /// How far back a reader may go without running into the writer.
    static let readable = Int64(capacity / 2)

    private let samples = UnsafeMutablePointer<Float>.allocate(capacity: capacity)
    private let written = Atomic<Int64>(0)

    init() { samples.initialize(repeating: 0, count: Self.capacity) }
    deinit { samples.deallocate() }

    /// The time just after the newest sample.
    var end: Int64 { written.load(ordering: .acquiring) }

    subscript(time: Int64) -> Float { samples[Int(time) & (Self.capacity - 1)] }

    func write(_ left: UnsafePointer<Float>, _ right: UnsafePointer<Float>, count: Int, at start: Int64) {
        for i in 0..<count { samples[(Int(start) + i) & (Self.capacity - 1)] = (left[i] + right[i]) / 2 }
        written.store(start + Int64(count), ordering: .releasing)
    }
}
