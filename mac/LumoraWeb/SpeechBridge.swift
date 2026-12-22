// Speech to text on this Mac with SpeechAnalyzer, for the page's SpeechRecognition (SpeechPolyfill.js).
// The page starts and stops sessions; each session listens to the default mic and sends back what it hears,
// unfinished words as they change and finished phrases once the recognizer settles on them.
@preconcurrency import AVFoundation
import Speech

/// What a session reports, in the order it happens.
enum SpeechEvent: Sendable {
    case started
    case result(text: String, isFinal: Bool)
    case error(code: String, message: String)
    case ended
}

@MainActor
final class SpeechBridge {
    static let messageName = "lumoraSpeech"

    /// Evaluates a script in the page.
    var post: (String) -> Void = { _ in }
    /// Every event, for the spike harnesses.
    var observe: ((Int, SpeechEvent) -> Void)?
    private var session: (id: Int, task: SpeechSession)?

    func handle(_ body: Any) {
        guard let message = body as? [String: Any], let type = message["type"] as? String,
              let id = (message["id"] as? NSNumber)?.intValue else { return }
        switch type {
        case "start":
            let lang = message["lang"] as? String ?? "en-US"
            start(id: id, locale: Locale(identifier: lang))
        case "stop":
            if session?.id == id { Task { await session?.task.stop() } }
        default:
            break
        }
    }

    private func start(id: Int, locale: Locale) {
        let previous = session?.task
        let task = SpeechSession(locale: locale, audio: MicrophoneAudio()) { [weak self] event in
            Task { @MainActor in self?.deliver(id, event) }
        }
        session = (id, task)
        Task {
            await previous?.stop()
            await task.run()
        }
    }

    private func deliver(_ id: Int, _ event: SpeechEvent) {
        observe?(id, event)
        switch event {
        case .started:
            post("window.__lumoraSpeech?.started(\(id))")
        case let .result(text, isFinal):
            post("window.__lumoraSpeech?.result(\(id), \(json(text)), \(isFinal))")
        case let .error(code, message):
            post("window.__lumoraSpeech?.error(\(id), \(json(code)), \(json(message)))")
        case .ended:
            if session?.id == id { session = nil }
            post("window.__lumoraSpeech?.ended(\(id))")
        }
    }

    private func json(_ s: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [s])) ?? Data("[\"\"]".utf8)
        return String(decoding: data, as: UTF8.self).dropFirst().dropLast().description
    }
}

/// Words the recognizer should expect: chord names, instruments and effects people ask for.
enum MusicVocabulary {
    static let phrases = [
        "D minor 7", "F major 7", "Dm7", "Fmaj7", "Am9", "C sharp", "B flat", "sus2", "major 7th", "minor 7th",
        "BPM", "bassline", "bass line", "arpeggiator", "arp", "Leslie", "phaser", "chorus", "reverb", "delay",
        "tambourine", "shaker", "cowbell", "conga", "clap", "hi-hat", "four on the floor", "house piano",
        "Wurlitzer", "organ", "strings", "brass", "slap bass", "synth", "lead line", "disco", "lo-fi",
    ]
}

/// Where a session's audio comes from: the mic, or a file (Spikes.swift).
protocol SpeechAudio: AnyObject, Sendable {
    func start(format: AVAudioFormat, into input: AsyncStream<AnalyzerInput>.Continuation) throws
    func stop()
}

/// One recognition session, from start until the page stops it (or something fails).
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
        func step(_ s: String) { if ProcessInfo.processInfo.environment["LUMORA_TRACE"] != nil { FileHandle.standardError.write(Data("[speech] \(s)\n".utf8)) } }
        step("run")
        do {
            guard SpeechTranscriber.isAvailable else { return emit(.error(code: "service-not-allowed", message: "Speech recognition isn't available on this Mac")) }
            guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
                return emit(.error(code: "language-not-supported", message: "No on-device model for \(locale.identifier)"))
            }
            step("locale \(supported.identifier)")
            let transcriber = SpeechTranscriber(
                locale: supported,
                transcriptionOptions: [],
                reportingOptions: [.volatileResults, .fastResults],
                attributeOptions: []
            )
            // The language model is downloaded once (by the system, shared with other apps), then kept.
            if let install = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await install.downloadAndInstall()
            }
            step("assets ready")
            guard !stopped else { return }
            let analyzer = SpeechAnalyzer(modules: [transcriber], options: .init(priority: .userInitiated, modelRetention: .processLifetime))
            let context = AnalysisContext()
            context.contextualStrings[.general] = MusicVocabulary.phrases
            try await analyzer.setContext(context)
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
                return emit(.error(code: "audio-capture", message: "No audio format the recognizer accepts"))
            }
            step("format \(format)")
            try await analyzer.prepareToAnalyze(in: format)
            step("prepared")
            let (stream, input) = AsyncStream<AnalyzerInput>.makeStream()
            self.analyzer = analyzer
            self.input = input
            try audio.start(format: format, into: input)
            step("audio started")
            try await analyzer.start(inputSequence: stream)
            emit(.started)
            step("analyzer started")
            for try await result in transcriber.results {
                emit(.result(text: String(result.text.characters), isFinal: result.isFinal))
            }
        } catch {
            step("error \(error)")
            emit(.error(code: "audio-capture", message: error.localizedDescription))
        }
        audio.stop()
    }

    /// Stops listening; whatever was heard is finalized and reported before the session ends.
    func stop() async {
        guard !stopped else { return }
        stopped = true
        audio.stop()
        input?.finish()
        try? await analyzer?.finalizeAndFinishThroughEndOfInput()
    }
}

/// The default input device, converted to the format the recognizer wants.
final class MicrophoneAudio: SpeechAudio, @unchecked Sendable {
    private let engine = AVAudioEngine()

    func start(format: AVAudioFormat, into input: AsyncStream<AnalyzerInput>.Continuation) throws {
        let node = engine.inputNode
        let micFormat = node.outputFormat(forBus: 0)
        guard let converter = AVAudioConverter(from: micFormat, to: format) else { throw AudioError.noConverter }
        try node.installTap(onBus: 0, bufferSize: 4096, format: micFormat) { buffer, _ in
            if let converted = convert(buffer, with: converter, to: format) { input.yield(AnalyzerInput(buffer: converted)) }
        }
        engine.prepare()
        try engine.start()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }
}

enum AudioError: Error { case noConverter }

/// Converts one buffer to another format (sample rate, channels, sample type).
func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
    let ratio = format.sampleRate / buffer.format.sampleRate
    let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 16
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
