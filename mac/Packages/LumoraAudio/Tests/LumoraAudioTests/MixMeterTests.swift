import Foundation
import Testing
@testable import LumoraAudio

struct MixMeterTests {
    static func sine(_ hz: Double, amplitude: Double, seconds: Double = 3, sampleRate: Double = 48_000, phase: Double = 0) -> [Float] {
        (0..<Int(seconds * sampleRate)).map { Float(amplitude * sin(2 * .pi * hz * Double($0) / sampleRate + phase)) }
    }

    @Test func `a 997 Hz tone at -20 dBFS in both channels reads -20 LUFS`() throws {
        // BS.1770's own reference: K-weighting is 0 dB at 997 Hz once the -0.691 offset is counted.
        let tone = Self.sine(997, amplitude: pow(10, -20.0 / 20))
        let m = MixMeter.measure(left: tone, right: tone, sampleRate: 48_000)
        #expect(abs(try #require(m.loudness) - -20) < 0.1)
    }

    @Test func `the same tone reads the same at 44.1 kHz`() throws {
        let tone = Self.sine(997, amplitude: pow(10, -20.0 / 20), sampleRate: 44_100)
        let m = MixMeter.measure(left: tone, right: tone, sampleRate: 44_100)
        #expect(abs(try #require(m.loudness) - -20) < 0.1)
    }

    @Test func `one channel alone is 3 dB quieter`() throws {
        let tone = Self.sine(997, amplitude: 0.1)
        let both = try #require(MixMeter.measure(left: tone, right: tone, sampleRate: 48_000).loudness)
        let one = try #require(MixMeter.measure(left: tone, right: [Float](repeating: 0, count: tone.count), sampleRate: 48_000).loudness)
        #expect(abs((both - one) - 3.01) < 0.05)
    }

    @Test func `bass counts for less than its level, as an ear hears it`() throws {
        let low = Self.sine(50, amplitude: 0.1)
        let mid = Self.sine(997, amplitude: 0.1)
        let lowLoudness = try #require(MixMeter.measure(left: low, right: low, sampleRate: 48_000).loudness)
        let midLoudness = try #require(MixMeter.measure(left: mid, right: mid, sampleRate: 48_000).loudness)
        #expect(lowLoudness < midLoudness - 3)
    }

    /// Ungated, a gap as long as the tone would read 1.8 dB lower. Gated, only the blocks straddling its edges
    /// count, about 0.2 dB.
    @Test func `a silent gap doesn't pull the loudness down`() throws {
        let tone = Self.sine(997, amplitude: 0.1)
        let gap = [Float](repeating: 0, count: tone.count)
        let steady = try #require(MixMeter.measure(left: tone, right: tone, sampleRate: 48_000).loudness)
        let gapped = try #require(MixMeter.measure(left: tone + gap + tone, right: tone + gap + tone, sampleRate: 48_000).loudness)
        #expect(abs(steady - gapped) < 0.5)
    }

    @Test func `silence has no loudness and no peak`() {
        let quiet = [Float](repeating: 0, count: 48_000)
        let m = MixMeter.measure(left: quiet, right: quiet, sampleRate: 48_000)
        #expect(m.loudness == nil)
        #expect(m.truePeak == nil)
        #expect(m.samplePeak == nil)
        #expect(m.clippedSamples == 0)
    }

    @Test func `true peak finds the crest between samples`() throws {
        // A quarter-rate tone sampled 45 degrees off its crests: every sample is 0.707, the wave reaches 1.
        let tone = Self.sine(12_000, amplitude: 1, seconds: 0.5, phase: .pi / 4)
        let m = MixMeter.measure(left: tone, right: tone, sampleRate: 48_000)
        #expect(abs(try #require(m.samplePeak) - -3.01) < 0.05)
        #expect(abs(try #require(m.truePeak)) < 0.3)
    }

    @Test func `samples at full scale are counted`() {
        var x = Self.sine(440, amplitude: 0.5, seconds: 0.5)
        x[100] = 1
        x[200] = -1.2
        let m = MixMeter.measure(left: x, right: [Float](repeating: 0, count: x.count), sampleRate: 48_000)
        #expect(m.clippedSamples == 2)
    }

    @Test(arguments: [(60.0, "sub and bass"), (250.0, "low mids"), (1_000.0, "mids"), (3_500.0, "presence"), (10_000.0, "air")])
    func `a tone's energy lands in its own band`(hz: Double, band: String) throws {
        let tone = Self.sine(hz, amplitude: 0.2)
        let bands = MixMeter.measure(left: tone, right: tone, sampleRate: 48_000).bands
        let loudest = try #require(bands.max { ($0.share ?? -.infinity) < ($1.share ?? -.infinity) })
        #expect(loudest.name == band)
        #expect(try #require(loudest.share) > -1.5)
    }

    @Test func `a tone on the line between two bands counts half in each`() throws {
        let tone = Self.sine(500, amplitude: 0.1)
        let bands = MixMeter.measure(left: tone, right: tone, sampleRate: 48_000).bands
        let below = try #require(bands.first { $0.name == "low mids" }?.share)
        let above = try #require(bands.first { $0.name == "mids" }?.share)
        #expect(abs(below - above) < 1.5)
    }
}
