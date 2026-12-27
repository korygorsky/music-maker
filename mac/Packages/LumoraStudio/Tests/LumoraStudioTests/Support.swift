import Foundation
import LumoraAudio
import LumoraCore
import LumoraInput
import LumoraIntent
@testable import LumoraStudio

/// Time that moves only when a test says so.
@MainActor
final class ManualScheduler: LumoraCore.Scheduler {
    private(set) var now = 0.0
    private var queue: [(at: Double, id: Int, work: @MainActor () -> Void)] = []
    private var next = 0

    nonisolated init() {}

    func schedule(after delay: Duration, _ work: @escaping @MainActor () -> Void) -> ScheduledWork {
        next += 1
        let id = next
        queue.append((now + delay / .seconds(1), id, work))
        return ScheduledWork { [weak self] in self?.queue.removeAll { $0.id == id } }
    }

    func advance(by seconds: Double) {
        let end = now + seconds
        while let i = queue.indices.filter({ queue[$0].at <= end }).min(by: { queue[$0].at < queue[$1].at }) {
            let item = queue.remove(at: i)
            now = item.at
            item.work()
        }
        now = end
    }
}

/// Claude, saying what the test tells it to. Sentences it has no answer for fail, so the offline rules read them.
final class FakeClaude: IntentTransport {
    let answers: [String: Intent]
    /// Holds every answer until `release()`.
    private let gate: AsyncStream<Void>?
    private let open: AsyncStream<Void>.Continuation?

    init(_ answers: [String: Intent] = [:], waits: Bool = false) {
        self.answers = answers
        (gate, open) = waits ? { ($0.stream, $0.continuation) }(AsyncStream<Void>.makeStream()) : (nil, nil)
    }

    func release() { open?.finish() }

    func interpret(_ request: IntentRequest) async throws(IntentFailure) -> IntentAnswer {
        if let gate { for await _ in gate {} }
        guard let intent = answers[request.transcript] else { throw .unreachable("the network is down") }
        return IntentAnswer(intent: intent, model: "claude-test")
    }
}

/// A mic whose samples come from the test.
@MainActor
final class FakeMicDriver: MicDriver {
    final class Connection: MicConnection {
        let sampleRate: Double
        init(sampleRate: Double) { self.sampleRate = sampleRate }
        func close() {}
    }

    var onDevicesChanged: (@MainActor () -> Void)?
    var sampleRate = 48_000.0
    var error: MicError?
    /// Holds the mic half open (the permission prompt is up) until set to false.
    var isOpening = false
    private(set) var deliver: (@Sendable (MicSamples) -> Void)?

    func authorize() async -> Bool { true }
    func inputs() -> (defaultName: String?, devices: [MicInput]) { ("Test mic", [MicInput(id: "usb", label: "USB mic")]) }
    func open(_ id: String, deliver: @escaping @Sendable (MicSamples) -> Void,
              events: @escaping @MainActor (any MicConnection, MicEvent) -> Void) async throws -> any MicConnection {
        while isOpening { try await Task.sleep(for: .milliseconds(1)) }
        if let error { throw error }
        self.deliver = deliver
        return Connection(sampleRate: sampleRate)
    }
}

/// Speech recognition the test speaks through.
@MainActor
final class FakeRecognizer: Recognizer {
    final class Session: RecognitionSession {
        let report: @MainActor (RecognitionEvent) -> Void
        private let owner: FakeRecognizer
        init(_ owner: FakeRecognizer, _ report: @escaping @MainActor (RecognitionEvent) -> Void) { (self.owner, self.report) = (owner, report) }
        func start() { report(.started) }
        func stop() { if !owner.holdsEnd { report(.ended) } }
    }

    var isSupported = true
    /// Keeps sessions going after they're stopped, as the real one does until it has finished the last words.
    var holdsEnd = false
    private(set) var session: Session?

    func makeSession(onEvent: @escaping @MainActor (RecognitionEvent) -> Void) -> RecognitionSession {
        let session = Session(self, onEvent)
        self.session = session
        return session
    }

    func hear(_ text: String, isFinal: Bool = true) { session?.report(.result(text: text, isFinal: isFinal)) }
}

/// A disk that can fill up and be cleared again.
final class Disk: KeyValueStore {
    let kept = MemoryStore()
    var isFull = false

    func value(forKey key: String) throws -> String? { try kept.value(forKey: key) }
    func setValue(_ value: String, forKey key: String) throws {
        if isFull { throw StorageError.full }
        try kept.setValue(value, forKey: key)
    }
    func setAside(_ key: String) throws -> String { try kept.setAside(key) }
}

/// A whole studio on fakes, with the sound rendered into memory.
@MainActor
struct Rig {
    let store: KeyValueStore
    let engine: AudioEngine
    let mic = FakeMicDriver()
    let recognizer = FakeRecognizer()
    let scheduler = ManualScheduler()
    let studio: Studio

    /// Where this rig's exports go: its own folder, gone with the test's temporary files.
    let exports = FileManager.default.temporaryDirectory.appending(path: "lumora-test-exports-\(UUID().uuidString)", directoryHint: .isDirectory)

    init(store: KeyValueStore = MemoryStore(), claude: FakeClaude = FakeClaude()) throws {
        self.store = store
        engine = try AudioEngine(mode: .offline, library: nil)
        let (recognizer, scheduler) = (recognizer, scheduler)
        var parts = Studio.Parts(store: store, engine: engine, microphone: mic, recognizer: { _ in recognizer }, claude: claude,
                                 scheduler: scheduler, clock: { MainActor.assumeIsolated { scheduler.now } })
        parts.exports = exports
        studio = Studio(parts)
    }

    /// Lets work already under way (a sentence being read, the mic opening) finish.
    func settle(until done: @MainActor () -> Bool) async {
        for _ in 0..<2000 {
            if done() { return }
            try? await Task.sleep(for: .milliseconds(1))
        }
    }

    /// Says a sentence and waits until it's been handled.
    func say(_ text: String) async {
        let already = studio.stream.entries.filter { $0.isAnswer(to: text) }.count
        studio.submit(text)
        await settle { studio.stream.entries.filter { $0.isAnswer(to: text) }.count > already }
    }

    /// Moves the music and the clock on together.
    func play(_ seconds: Double) throws {
        _ = try engine.render(seconds: seconds)
        scheduler.advance(by: seconds)
    }
}

extension StreamLog.Entry {
    var text: String { tokens.map(\.text).joined() }

    /// The entry of a sentence that's been handled.
    func isAnswer(to sentence: String) -> Bool {
        fields.contains(StreamField("transcript", .string(sentence))) && !fields.contains(StreamField("intent", .raw("…")))
    }

    var event: StreamValue? { fields.first { $0.key == "event" }?.value }
}
