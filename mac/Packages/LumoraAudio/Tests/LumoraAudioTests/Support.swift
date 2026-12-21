import AVFoundation
@testable import LumoraAudio

/// Measurements on rendered audio.
enum Measure {
    static func rms(_ x: ArraySlice<Float>) -> Double {
        guard !x.isEmpty else { return 0 }
        return (x.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(x.count)).squareRoot()
    }

    static func peak(_ x: ArraySlice<Float>) -> Float { x.reduce(0) { max($0, abs($1)) } }

    static func dB(_ x: Double) -> Double { 20 * log10(max(x, 1e-12)) }

    /// Starts of sounds: the first sample above `level` after at least `gap` samples below it.
    /// The default level finds the very first sample of a note in a dry render, where the
    /// silence between notes is exact zeros.
    static func onsets(_ x: [Float], level: Float = 1e-6, gap: Int = 2_000) -> [Int] {
        var out: [Int] = []
        var quietRun = gap
        for (i, v) in x.enumerated() {
            if abs(v) > level {
                if quietRun >= gap { out.append(i) }
                quietRun = 0
            } else {
                quietRun += 1
            }
        }
        return out
    }

    /// Energy above `hz` relative to the total (a crude brightness), from first differences.
    static func brightness(_ x: ArraySlice<Float>) -> Double {
        let diffs = zip(x.dropFirst(), x).map { $0 - $1 }
        return rms(diffs[...]) / max(rms(x), 1e-12)
    }
}

extension AVAudioPCMBuffer {
    func channel(_ c: Int) -> [Float] {
        Array(UnsafeBufferPointer(start: floatChannelData![c], count: Int(frameLength)))
    }

    var mono: [Float] { zip(channel(0), channel(1)).map { ($0 + $1) / 2 } }
}

/// Renders one instrument's DSP directly (no engine): what it plays for `events`, then its tail.
func renderDSP(_ dsp: InstrumentDSP, sampleRate: Double = 48_000, seconds: Double = 1.5,
               play: (InstrumentDSP) -> Void) -> (left: [Float], right: [Float]) {
    let frames = Int(seconds * sampleRate)
    var left = [Float](repeating: 0, count: frames)
    var right = [Float](repeating: 0, count: frames)
    play(dsp)
    left.withUnsafeMutableBufferPointer { l in
        right.withUnsafeMutableBufferPointer { r in
            var at = 0
            while at < frames {
                let n = min(512, frames - at)
                dsp.render(left: l.baseAddress! + at, right: r.baseAddress! + at, frames: n)
                at += n
            }
        }
    }
    return (left, right)
}

/// An offline engine with no sample library, so every instrument is its synth patch.
@MainActor
func offlineEngine(_ tracks: [TrackSettings], bpm: Double = 120, library: SampleLibrary? = nil,
                   source: @escaping StepSource) throws -> AudioEngine {
    let engine = try AudioEngine(mode: .offline, sampleRate: 48_000, library: library)
    engine.setStepSource(source)
    engine.bpm = bpm
    engine.setTracks(tracks)
    return engine
}
