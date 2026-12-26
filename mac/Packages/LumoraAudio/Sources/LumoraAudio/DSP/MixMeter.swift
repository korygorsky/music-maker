// What a finished mix measures: how loud it is as a listener hears it, how high it peaks, and where its
// energy sits. Used offline, on rendered audio: never on the audio thread.
//
// Loudness follows ITU-R BS.1770-4 (K-weighting, 400 ms blocks, the two gates), the measure streaming
// services level to. True peak is the peak of the signal oversampled four times, as BS.1770 Annex 2 asks.
import Accelerate
import AVFoundation
import Foundation

public struct MixMeasurement: Codable, Equatable, Sendable {
    public struct Band: Codable, Equatable, Sendable {
        public var name: String
        /// The band's top edge in Hz; nil for the highest band.
        public var upTo: Double?
        /// The band's share of the whole signal's energy, in dB (0 = all of it). Nil for silence.
        public var share: Double?
    }

    public var seconds: Double
    /// Integrated loudness in LUFS. Nil when nothing was loud enough to measure.
    public var loudness: Double?
    /// The oversampled peak in dBTP. Nil for silence.
    public var truePeak: Double?
    /// The highest sample in dBFS. Nil for silence.
    public var samplePeak: Double?
    /// Samples at or past full scale.
    public var clippedSamples: Int
    public var bands: [Band]
}

public enum MixMeter {
    /// The band edges the balance is reported in.
    public static let bandEdges: [(name: String, upTo: Double?)] = [
        ("sub and bass", 120), ("low mids", 500), ("mids", 2_000), ("presence", 6_000), ("air", nil),
    ]

    public static func measure(_ buffer: AVAudioPCMBuffer) -> MixMeasurement {
        let frames = Int(buffer.frameLength)
        guard let data = buffer.floatChannelData, frames > 0 else {
            return measure(left: [], right: [], sampleRate: buffer.format.sampleRate)
        }
        let left = Array(UnsafeBufferPointer(start: data[0], count: frames))
        let right = buffer.format.channelCount > 1 ? Array(UnsafeBufferPointer(start: data[1], count: frames)) : left
        return measure(left: left, right: right, sampleRate: buffer.format.sampleRate)
    }

    public static func measure(left: [Float], right: [Float], sampleRate: Double) -> MixMeasurement {
        precondition(left.count == right.count, "both channels must be the same length")
        let samplePeak = max(peak(left), peak(right))
        return MixMeasurement(
            seconds: Double(left.count) / sampleRate,
            loudness: loudness(left: left, right: right, sampleRate: sampleRate),
            truePeak: decibels(max(truePeak(left), truePeak(right))),
            samplePeak: decibels(samplePeak),
            clippedSamples: left.count { abs($0) >= 1 } + right.count { abs($0) >= 1 },
            bands: bands(left: left, right: right, sampleRate: sampleRate)
        )
    }

    // MARK: - loudness

    static func loudness(left: [Float], right: [Float], sampleRate: Double) -> Double? {
        let block = Int((0.4 * sampleRate).rounded())
        let hop = Int((0.1 * sampleRate).rounded())
        guard left.count >= block else { return nil }
        // Running sums of the weighted, squared signal, so each block's energy is one subtraction.
        let sums = [left, right].map { channel -> [Double] in
            var filters = KWeighting(sampleRate: sampleRate)
            var total = 0.0
            var running = [0.0]
            running.reserveCapacity(channel.count + 1)
            for x in channel {
                let y = filters.process(Double(x))
                total += y * y
                running.append(total)
            }
            return running
        }
        var blocks: [Double] = []
        var start = 0
        while start + block <= left.count {
            blocks.append(sums.reduce(0) { $0 + ($1[start + block] - $1[start]) / Double(block) })
            start += hop
        }
        func lufs(_ energy: Double) -> Double { -0.691 + 10 * log10(energy) }
        func mean(_ values: [Double]) -> Double { values.reduce(0, +) / Double(values.count) }

        let audible = blocks.filter { $0 > 0 && lufs($0) > -70 }
        guard !audible.isEmpty else { return nil }
        let relativeGate = lufs(mean(audible)) - 10
        let kept = audible.filter { lufs($0) > relativeGate }
        return kept.isEmpty ? nil : lufs(mean(kept))
    }

    /// The two filters of BS.1770's K-weighting, worked out for any sample rate (the standard prints them
    /// for 48 kHz only).
    private struct KWeighting {
        var shelf: Section
        var highPass: Section

        init(sampleRate: Double) {
            do {
                let k = tan(.pi * 1681.974450955533 / sampleRate)
                let q = 0.7071752369554196
                let vh = pow(10, 3.999843853973347 / 20)
                let vb = pow(vh, 0.4996667741545416)
                let a0 = 1 + k / q + k * k
                shelf = Section(
                    b0: (vh + vb * k / q + k * k) / a0, b1: 2 * (k * k - vh) / a0, b2: (vh - vb * k / q + k * k) / a0,
                    a1: 2 * (k * k - 1) / a0, a2: (1 - k / q + k * k) / a0
                )
            }
            do {
                let k = tan(.pi * 38.13547087602444 / sampleRate)
                let q = 0.5003270373238773
                let a0 = 1 + k / q + k * k
                highPass = Section(b0: 1, b1: -2, b2: 1, a1: 2 * (k * k - 1) / a0, a2: (1 - k / q + k * k) / a0)
            }
        }

        mutating func process(_ x: Double) -> Double { highPass.process(shelf.process(x)) }
    }

    /// A second-order filter in double precision (the engine's `Biquad` is single, for the audio thread).
    private struct Section {
        var b0, b1, b2, a1, a2: Double
        var z1 = 0.0, z2 = 0.0

        mutating func process(_ x: Double) -> Double {
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            return y
        }

        /// A Butterworth low-pass.
        static func lowPass(_ frequency: Double, sampleRate: Double) -> Section {
            let k = tan(.pi * frequency / sampleRate)
            let q = 0.5.squareRoot()
            let a0 = 1 + k / q + k * k
            return Section(b0: k * k / a0, b1: 2 * k * k / a0, b2: k * k / a0, a1: 2 * (k * k - 1) / a0, a2: (1 - k / q + k * k) / a0)
        }
    }

    // MARK: - peaks

    private static func peak(_ x: [Float]) -> Double { Double(x.reduce(0) { max($0, abs($1)) }) }

    private static func decibels(_ linear: Double) -> Double? { linear > 0 ? 20 * log10(linear) : nil }

    /// Taps each side of the point being estimated.
    private static let reach = 6
    /// The three points between two samples, each as a windowed-sinc filter over the samples around it.
    private static let betweenSamples: [[Float]] = (1...3).map { phase in
        let offset = Double(phase) / 4
        return (-reach + 1...reach).map { tap in
            let t = Double(tap) - offset
            let window = 0.5 + 0.5 * cos(.pi * t / Double(reach))
            return Float((t == 0 ? 1 : sin(.pi * t) / (.pi * t)) * window)
        }
    }

    static func truePeak(_ x: [Float]) -> Double {
        var highest = peak(x)
        let taps = 2 * reach
        guard x.count >= taps else { return highest }
        var between = [Float](repeating: 0, count: x.count - taps + 1)
        for filter in betweenSamples {
            // Each output is the filter laid over the twelve samples around one gap.
            vDSP_conv(x, 1, filter, 1, &between, 1, vDSP_Length(between.count), vDSP_Length(taps))
            var most: Float = 0
            vDSP_maxmgv(between, 1, &most, vDSP_Length(between.count))
            highest = max(highest, Double(most))
        }
        return highest
    }

    // MARK: - balance

    static func bands(left: [Float], right: [Float], sampleRate: Double) -> [MixMeasurement.Band] {
        // The energy under each crossover, through two low-passes in a row; a band is what lies between two
        // of them. Measured on the two channels separately, so wide parts count in full.
        let crossovers = bandEdges.compactMap(\.upTo).filter { $0 < sampleRate / 2 }
        var under = [Double](repeating: 0, count: crossovers.count)
        var whole = 0.0
        for channel in [left, right] {
            var filters = crossovers.map { edge in (Section.lowPass(edge, sampleRate: sampleRate), Section.lowPass(edge, sampleRate: sampleRate)) }
            for sample in channel {
                let x = Double(sample)
                whole += x * x
                for i in filters.indices {
                    let through = filters[i].1.process(filters[i].0.process(x))
                    under[i] += through * through
                }
            }
        }
        let tops = under + [whole]
        return bandEdges.enumerated().map { i, edge in
            guard i < tops.count, whole > 0 else { return MixMeasurement.Band(name: edge.name, upTo: edge.upTo, share: nil) }
            let energy = tops[i] - (i > 0 ? tops[i - 1] : 0)
            return MixMeasurement.Band(name: edge.name, upTo: edge.upTo, share: energy > 0 ? 10 * log10(energy / whole) : nil)
        }
    }
}
