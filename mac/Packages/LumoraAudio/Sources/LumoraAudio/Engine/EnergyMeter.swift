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

/// Follows the bus through a tap. The dip while someone sings is taken back out, since the visuals follow the
/// full mix (the web app measured ahead of its ducking).
final class EnergyMeter: Sendable {
    private struct State {
        var spectrum: SpectrumEnergy
        var ducker: Ducker
        /// The latest `fftSize` samples; `next` is the oldest, and the next to be replaced.
        var ring = [Float](repeating: 0, count: SpectrumEnergy.fftSize)
        var next = 0
        var untilReading: Int
    }

    private let state: Mutex<State>
    private let duck: OSAllocatedUnfairLock<DuckPlan>
    private let samplesPerReading: Int
    private let energy = Atomic<UInt64>(0) // a Double's bits

    init(sampleRate: Double, duck: OSAllocatedUnfairLock<DuckPlan>) throws {
        let samplesPerReading = max(1, Int(sampleRate / 60))
        self.samplesPerReading = samplesPerReading
        self.duck = duck
        state = Mutex(State(spectrum: try SpectrumEnergy(), ducker: Ducker(sampleRate: sampleRate), untilReading: samplesPerReading))
    }

    var value: Double { Double(bitPattern: energy.load(ordering: .relaxed)) }

    /// One buffer from the bus. `start` is its first sample's time on the audio clock.
    func hear(_ samples: [Float], start: Int64) {
        let plan = duck.withLock { $0 }
        state.withLock { s in
            s.ducker.plan = plan
            for (i, sample) in samples.enumerated() {
                s.ring[s.next] = sample / Float(s.ducker.next(at: start + Int64(i)))
                s.next = (s.next + 1) % SpectrumEnergy.fftSize
                s.untilReading -= 1
                guard s.untilReading == 0 else { continue }
                s.untilReading = samplesPerReading
                let reading = s.spectrum.read(Array(s.ring[s.next...] + s.ring[..<s.next]))
                energy.store(reading.bitPattern, ordering: .relaxed)
            }
        }
    }

    /// The tap's buffers, averaged down to mono as an AnalyserNode does.
    func hear(_ buffer: AVReadOnlyAudioPCMBuffer, at time: AVAudioTime) {
        guard time.isSampleTimeValid, case .float(let left) = buffer.channelData(0), case .float(let right) = buffer.channelData(1) else { return }
        hear((0..<buffer.frameLength).map { (left[$0] + right[$0]) / 2 }, start: time.sampleTime)
    }
}
