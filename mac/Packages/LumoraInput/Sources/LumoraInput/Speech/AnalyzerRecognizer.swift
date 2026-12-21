// Speech recognition on this Mac with SpeechAnalyzer: the spike's SpeechBridge (mac/Lumora/SpeechBridge.swift)
// without the web view. Each session listens to a `SpeechAudio` source (the mic, or a file in tests) and reports
// unfinished words as they change and finished phrases once the recognizer settles on them.
@preconcurrency import AVFoundation
import Speech

/// SpeechAnalyzer behind the `Recognizer` protocol, for `SpeechInput`.
@MainActor
public final class AnalyzerRecognizer: Recognizer {
    private let locale: Locale
    private let audio: @MainActor () -> SpeechAudio

    /// `audio` makes the source for each session: `MicrophoneSpeechAudio` in the app, `FileSpeechAudio` in tests.
    public init(locale: Locale = .current, audio: @escaping @MainActor () -> SpeechAudio) {
        self.locale = locale
        self.audio = audio
    }

    public var isSupported: Bool { SpeechTranscriber.isAvailable }

    public func makeSession() -> RecognitionSession { AnalyzerSession(locale: locale, audio: audio()) }
}

/// One session, as `SpeechInput` sees it. Events arrive on the main actor, in order.
@MainActor
final class AnalyzerSession: RecognitionSession {
    var onStart: (() -> Void)?
    var onResult: ((String, Bool) -> Void)?
    var onError: ((RecognitionError) -> Void)?
    var onEnd: (() -> Void)?
    private let session: SpeechSession
    private var started = false

    init(locale: Locale, audio: SpeechAudio) {
        let events = AsyncStream<SpeechEvent>.makeStream()
        session = SpeechSession(locale: locale, audio: audio) { events.continuation.yield($0) }
        // One consumer, so the events keep their order on the way to the main actor.
        Task { @MainActor [weak self] in
            for await event in events.stream {
                guard let self else { return }
                switch event {
                case .started: onStart?()
                case let .result(text, isFinal): onResult?(text, isFinal)
                case let .error(error): onError?(error)
                case .ended:
                    onEnd?()
                    events.continuation.finish()
                }
            }
        }
    }

    func start() throws {
        guard !started else { throw RecognitionError.failed("This session has already started") }
        started = true
        Task { await session.run() }
    }

    func stop() {
        Task { await session.stop() }
    }
}

/// What a session reports, in the order it happens.
enum SpeechEvent: Sendable {
    case started
    case result(text: String, isFinal: Bool)
    case error(RecognitionError)
    case ended
}

/// Where a session's audio comes from.
public protocol SpeechAudio: AnyObject, Sendable {
    /// Starts sending audio, converted to `format`, into the recognizer. Throws `MicError.denied` when the mic
    /// isn't allowed.
    func start(format: AVAudioFormat, into input: AsyncStream<AnalyzerInput>.Continuation) async throws
    func stop() async
}

/// One recognition session, from start until it's stopped (or something fails).
actor SpeechSession {
    private let locale: Locale
    private let audio: SpeechAudio
    private let emit: @Sendable (SpeechEvent) -> Void
    private var analyzer: SpeechAnalyzer?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var stopped = false

    init(locale: Locale, audio: SpeechAudio, emit: @escaping @Sendable (SpeechEvent) -> Void) {
        self.locale = locale
        self.audio = audio
        self.emit = emit
    }

    func run() async {
        defer { emit(.ended) }
        do {
            guard SpeechTranscriber.isAvailable else { return emit(.error(.unavailable("Speech recognition isn't available on this Mac"))) }
            guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
                return emit(.error(.unavailable("No on-device speech model for \(locale.identifier)")))
            }
            let transcriber = SpeechTranscriber(locale: supported, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
            // The language model is downloaded once (by the system, shared with other apps), then kept.
            if let install = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await install.downloadAndInstall()
            }
            guard !stopped else { return }
            let analyzer = SpeechAnalyzer(modules: [transcriber], options: .init(priority: .userInitiated, modelRetention: .processLifetime))
            let context = AnalysisContext()
            context.contextualStrings[.general] = MusicVocabulary.phrases
            try await analyzer.setContext(context)
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
                return emit(.error(.unavailable("No audio format the recognizer accepts")))
            }
            try await analyzer.prepareToAnalyze(in: format)
            guard !stopped else { return }
            let (stream, input) = AsyncStream<AnalyzerInput>.makeStream()
            self.analyzer = analyzer
            self.input = input
            do {
                try await audio.start(format: format, into: input)
            } catch MicError.denied {
                return emit(.error(.notAllowed))
            }
            if stopped { input.finish() } // stopped while the audio was opening
            try await analyzer.start(inputSequence: stream)
            emit(.started)
            for try await result in transcriber.results {
                emit(.result(text: String(result.text.characters), isFinal: result.isFinal))
            }
        } catch {
            emit(.error(.failed(error.localizedDescription)))
        }
        await audio.stop()
    }

    /// Stops listening; whatever was heard is finalized and reported before the session ends.
    func stop() async {
        guard !stopped else { return }
        stopped = true
        await audio.stop()
        input?.finish()
        try? await analyzer?.finalizeAndFinishThroughEndOfInput()
    }
}

// MARK: - Audio sources

/// The app's microphone (whichever input is picked there), converted for the recognizer. Muting the mic makes
/// this silent too.
public final class MicrophoneSpeechAudio: SpeechAudio, @unchecked Sendable {
    private let microphone: Microphone
    private let lock = NSLock()
    private var listening: MicSubscription?

    public init(microphone: Microphone) { self.microphone = microphone }

    public func start(format: AVAudioFormat, into input: AsyncStream<AnalyzerInput>.Continuation) async throws {
        do {
            try await microphone.open()
        } catch MicError.denied {
            throw MicError.denied
        }
        let converter = SampleConverter(to: format)
        let subscription = microphone.listen { samples in
            if let buffer = converter.convert(samples.samples, sampleRate: samples.sampleRate) { input.yield(AnalyzerInput(buffer: buffer)) }
        }
        lock.withLock { listening = subscription }
    }

    public func stop() async {
        lock.withLock {
            listening?.cancel()
            listening = nil
        }
    }
}

/// The system's default input on an engine of its own, as the spike had it. Picks no device and ignores the
/// app's mute; `MicrophoneSpeechAudio` is the one the app should use.
public final class DefaultInputSpeechAudio: SpeechAudio, @unchecked Sendable {
    private let engine = AVAudioEngine()

    public init() {}

    public func start(format: AVAudioFormat, into input: AsyncStream<AnalyzerInput>.Continuation) async throws {
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw MicError.denied }
        let node = engine.inputNode
        let micFormat = node.outputFormat(forBus: 0)
        guard micFormat.sampleRate > 0 else { throw MicError.noInput }
        let converter = SampleConverter(to: format)
        try node.installAudioTap(onBus: 0, bufferSize: 4096, format: micFormat) { buffer, _ in
            if let converted = converter.convert(monoSamples(buffer), sampleRate: micFormat.sampleRate) { input.yield(AnalyzerInput(buffer: converted)) }
        }
        engine.prepare()
        try engine.start()
    }

    public func stop() async {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }
}

/// An audio file played into the recognizer, then silence, as a mic would hear it: in real time, or as fast as the
/// recognizer takes it (for tests).
public final class FileSpeechAudio: SpeechAudio, @unchecked Sendable {
    private let audio: AudioFileSamples
    private let trailingSilence: Double
    private let realTime: Bool
    private var feeder: Task<Void, Never>?
    public var duration: Double { Double(audio.samples.count) / audio.sampleRate }

    public init(url: URL, trailingSilence: Double = 1.5, realTime: Bool = false) throws {
        audio = try AudioFileSamples(contentsOf: url)
        self.trailingSilence = trailingSilence
        self.realTime = realTime
    }

    public func start(format: AVAudioFormat, into input: AsyncStream<AnalyzerInput>.Continuation) async throws {
        let converter = SampleConverter(to: format)
        let samples = audio.samples + [Float](repeating: 0, count: Int(trailingSilence * audio.sampleRate))
        let rate = audio.sampleRate
        let realTime = self.realTime
        let chunk = Int(rate / 10) // 100 ms, like a mic tap
        feeder = Task.detached {
            let started = ContinuousClock.now
            var at = 0
            while !Task.isCancelled, at < samples.count {
                let piece = Array(samples[at..<min(samples.count, at + chunk)])
                if let buffer = converter.convert(piece, sampleRate: rate) { input.yield(AnalyzerInput(buffer: buffer)) }
                at += piece.count
                if realTime { try? await Task.sleep(until: started + .seconds(Double(at) / rate), clock: .continuous) }
                else { await Task.yield() }
            }
        }
    }

    public func stop() async { feeder?.cancel() }
}

/// Mono Float32 samples to the recognizer's format (rate, channels, sample type), keeping the resampler's state
/// from one buffer to the next.
final class SampleConverter: @unchecked Sendable {
    private let format: AVAudioFormat
    private var converter: AVAudioConverter?
    private var from = 0.0
    private let lock = NSLock()

    init(to format: AVAudioFormat) { self.format = format }

    func convert(_ samples: [Float], sampleRate: Double) -> AVAudioPCMBuffer? {
        lock.withLock {
            guard !samples.isEmpty,
                  let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
                  let buffer = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(samples.count)) else { return nil }
            buffer.frameLength = AVAudioFrameCount(samples.count)
            samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
            if converter == nil || from != sampleRate {
                converter = AVAudioConverter(from: source, to: format)
                from = sampleRate
            }
            guard let converter else { return nil }
            let capacity = AVAudioFrameCount((Double(samples.count) * format.sampleRate / sampleRate).rounded(.up)) + 16
            guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
            nonisolated(unsafe) var consumed = false
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if consumed {
                    status.pointee = .noDataNow
                    return nil
                }
                consumed = true
                status.pointee = .haveData
                return buffer
            }
            return error == nil && out.frameLength > 0 ? out : nil
        }
    }
}
