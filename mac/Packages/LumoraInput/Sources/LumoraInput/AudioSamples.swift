// Audio buffers as the mono Float32 samples the pitch tracker and the recognizer take.
import AVFoundation

/// Mono Float32 samples from an audio file (channels averaged), as the mic would deliver them.
public struct AudioFileSamples: Sendable {
    public let samples: [Float]
    public let sampleRate: Double

    public init(contentsOf url: URL) throws {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        sampleRate = file.processingFormat.sampleRate
        samples = monoSamples(try file.read(frameCount: AVAudioFrameCount(file.length)))
    }
}

/// The buffer's samples as one channel: the first channel as is, or all of them averaged. Only Float32 channels
/// count (the mic and `AudioFileSamples` deliver nothing else).
func monoSamples(_ buffer: AVReadOnlyAudioPCMBuffer) -> [Float] {
    let count = buffer.frameLength
    let channels = Int(buffer.format.channelCount)
    var mono = [Float](repeating: 0, count: count)
    var used = 0
    for c in 0..<channels {
        guard case let .float(span) = buffer.channelData(c) else { continue }
        used += 1
        for i in 0..<min(count, span.count) { mono[i] += span[i] }
    }
    if used > 1 {
        let scale = 1 / Float(used)
        for i in 0..<count { mono[i] *= scale }
    }
    return mono
}
