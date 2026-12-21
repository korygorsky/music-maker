// Spike tool: how loud the mic hears the room, with or without Apple's voice processing (echo cancellation,
// noise suppression, gain control), optionally while this engine plays a file through the speakers.
@preconcurrency import AVFoundation

struct MicLevel: Codable, Sendable {
    /// Average level over the measured stretch, dBFS.
    var rmsDBFS: Double
    /// Share of ~85 ms windows louder than the pitch tracker's voice threshold (src/input/pitch.ts
    /// MIN_VOICE_LEVEL, RMS 0.004, about -48 dBFS): bleed the tracker would mistake for singing.
    var overVoiceThreshold: Double
    var windows: Int
    var channels: Int
    var sampleRate: Double
}

enum MicMeter {
    static let voiceThreshold: Float = 0.004

    static func measure(seconds: Double, warmup: Double = 1, voiceProcessing: Bool, play: URL? = nil, record: URL? = nil) async throws -> MicLevel {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        if voiceProcessing {
            try input.setVoiceProcessingEnabled(true)
            // Duck other apps' audio (the web view's music) as little as voice processing allows.
            input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
        }
        if let play {
            let player = AVAudioPlayerNode()
            let buffer = try loadNormalized(play, targetDBFS: -20)
            engine.attach(player)
            try engine.connect(player, to: engine.mainMixerNode, format: buffer.format)
            player.scheduleBuffer(buffer, at: nil, options: .loops, completionHandler: nil)
            try startEngine(engine)
            try player.playAudio()
        } else {
            _ = engine.mainMixerNode // voice processing needs the output side running too
            try startEngine(engine)
        }

        let format = input.outputFormat(forBus: 0)
        let meter = Accumulator(skipFrames: Int(warmup * format.sampleRate))
        let writer = try record.map { try AVAudioFile(forWriting: $0, settings: format.settings) }
        let file = writer
        try input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
            meter.add(buffer)
            try? file?.write(from: buffer)
        }
        try await Task.sleep(for: .seconds(warmup + seconds))
        input.removeTap(onBus: 0)
        engine.stop()
        if voiceProcessing { try? input.setVoiceProcessingEnabled(false) }
        return meter.level(channels: Int(format.channelCount), sampleRate: format.sampleRate)
    }

    private static func startEngine(_ engine: AVAudioEngine) throws {
        engine.prepare()
        try engine.start()
    }

    /// Loads a file and scales it to an average level, so a quiet recording still plays at music level.
    private static func loadNormalized(_ url: URL, targetDBFS: Double) throws -> AVAudioPCMBuffer {
        let file = try AVAudioFile(forReading: url)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { throw AudioError.noConverter }
        try file.read(into: buffer)
        let rms = Accumulator.rms(buffer)
        guard rms > 0, let channels = buffer.floatChannelData else { return buffer }
        var gain = Float(pow(10, targetDBFS / 20)) / rms
        var peak: Float = 0
        for c in 0..<Int(buffer.format.channelCount) {
            for i in 0..<Int(buffer.frameLength) { peak = max(peak, abs(channels[c][i])) }
        }
        gain = min(gain, 0.9 / max(peak, 1e-6))
        for c in 0..<Int(buffer.format.channelCount) {
            for i in 0..<Int(buffer.frameLength) { channels[c][i] *= gain }
        }
        return buffer
    }
}

/// Sums levels from the audio thread.
private final class Accumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var skip: Int
    private var sumSquares = 0.0
    private var windows = 0
    private var loud = 0

    init(skipFrames: Int) { skip = skipFrames }

    func add(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        if skip > 0 {
            skip -= Int(buffer.frameLength)
            return
        }
        let rms = Self.rms(buffer, channel: 0)
        sumSquares += Double(rms * rms)
        windows += 1
        if rms > MicMeter.voiceThreshold { loud += 1 }
    }

    func level(channels: Int, sampleRate: Double) -> MicLevel {
        lock.lock()
        defer { lock.unlock() }
        let rms = windows > 0 ? (sumSquares / Double(windows)).squareRoot() : 0
        return MicLevel(
            rmsDBFS: rms > 0 ? (20 * log10(rms) * 10).rounded() / 10 : -200,
            overVoiceThreshold: windows > 0 ? (Double(loud) / Double(windows) * 100).rounded() / 100 : 0,
            windows: windows, channels: channels, sampleRate: sampleRate
        )
    }

    static func rms(_ buffer: AVAudioPCMBuffer, channel: Int? = nil) -> Float {
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return 0 }
        let channels = channel.map { [$0] } ?? Array(0..<Int(buffer.format.channelCount))
        var sum: Float = 0
        for c in channels {
            for i in 0..<Int(buffer.frameLength) { sum += data[c][i] * data[c][i] }
        }
        return (sum / Float(Int(buffer.frameLength) * channels.count)).squareRoot()
    }
}
