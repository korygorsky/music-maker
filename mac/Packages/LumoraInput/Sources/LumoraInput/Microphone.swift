// The microphone (src/input/microphone.ts): which input is open, whether it's muted, and what it hears. Everything
// that listens to the mic (the recorder, the meter, speech if it's fed from here) goes through it, and hears about
// every change, however it came about: opened at start or by a first recording, another input picked, one
// unplugged, muted.
//
// The input is raw: no voice processing. Headphones are assumed, so nothing needs echo cancellation, and Apple's
// voice processing hangs or fails with a USB mic and the built-in speakers.
import Foundation
import LumoraCore
import Synchronization

/// An input to choose from. `defaultInputID` is the system's default input, whatever that is at the moment.
public struct MicInput: Equatable, Hashable, Sendable {
    public var id: String
    public var label: String

    public init(id: String, label: String) {
        self.id = id
        self.label = label
    }
}

public let defaultInputID = "default"

/// Why the mic can't be opened.
public enum MicError: Error, Equatable, Sendable, CustomStringConvertible {
    /// Lumora isn't allowed to use the microphone.
    case denied
    /// There's no input to open.
    case noInput
    /// The input asked for isn't there any more (unplugged since it was picked).
    case inputGone
    /// Opening it failed some other way.
    case failed(String)

    public var description: String {
        switch self {
        case .denied: "Lumora isn't allowed to use the microphone. Turn it on in System Settings › Privacy & Security › Microphone."
        case .noInput: "No microphone"
        case .inputGone: "That input isn't connected"
        case let .failed(message): message
        }
    }
}

public struct MicStatus: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case closed
        case open(deviceID: String, inputs: [MicInput], sampleRate: Double)
        case blocked(MicError)
    }

    public var state: State
    public var muted: Bool

    public init(state: State, muted: Bool) {
        self.state = state
        self.muted = muted
    }
}

/// Samples from the open input: mono, at the input's own rate.
public struct MicSamples: Sendable {
    public var samples: [Float]
    public var sampleRate: Double
    /// When the first sample was captured, in seconds on the host clock (`hostSeconds()`).
    public var hostTime: Double

    public init(samples: [Float], sampleRate: Double, hostTime: Double) {
        self.samples = samples
        self.sampleRate = sampleRate
        self.hostTime = hostTime
    }
}

/// The platform side: listing inputs and opening one. `SystemMicDriver` is the real one; tests use a fake.
@MainActor
public protocol MicDriver: AnyObject {
    /// Asks for microphone access if it hasn't been decided. False when it's denied.
    func authorize() async -> Bool
    /// The device the system default stands for right now, and the inputs that can be picked by name.
    func inputs() -> (defaultName: String?, devices: [MicInput])
    /// Opens an input (`defaultInputID` for the system default). `deliver` gets its samples, from an audio thread.
    /// `ended` is called if the input goes away while open. Throws `MicError`.
    func open(_ id: String, deliver: @escaping @Sendable (MicSamples) -> Void, ended: @escaping @MainActor () -> Void) async throws -> any MicConnection
    /// Called when inputs are plugged in or removed.
    var onDevicesChanged: (@MainActor () -> Void)? { get set }
}

/// An open input.
@MainActor
public protocol MicConnection: AnyObject {
    var sampleRate: Double { get }
    func close()
}

/// A way to stop hearing something. Stops when cancelled or released.
public final class MicSubscription: Sendable {
    private let stop: Mutex<(@Sendable () -> Void)?>

    init(_ stop: @escaping @Sendable () -> Void) { self.stop = Mutex(stop) }
    deinit { cancel() }

    public func cancel() {
        let stop = self.stop.withLock { s in
            defer { s = nil }
            return s
        }
        stop?()
    }
}

@MainActor
public final class Microphone {
    static let choiceKey = "music-maker.mic"

    private let store: KeyValueStore
    private let driver: MicDriver
    private var connection: (any MicConnection)?
    private var deviceID = defaultInputID
    private var inputs: [MicInput] = []
    private var blocked: MicError?
    private var queue: Task<Void, Never>? // opens run one at a time, in the order asked for
    private var listeners: [UUID: (MicStatus) -> Void] = [:]
    private var levelListeners: [UUID: (Double) -> Void] = [:]
    private let hub = SampleHub()

    public init(store: KeyValueStore, driver: MicDriver = SystemMicDriver()) {
        self.store = store
        self.driver = driver
        driver.onDevicesChanged = { [weak self] in self?.devicesChanged() }
        hub.setOnLevel { [weak self] level in
            Task { @MainActor in self?.levelChanged(level) }
        }
    }

    /// Hear about every change, starting with how things stand now.
    public func subscribe(_ listener: @escaping (MicStatus) -> Void) -> MicSubscription {
        let id = UUID()
        listeners[id] = listener
        listener(status)
        return MicSubscription { [weak self] in Task { @MainActor in self?.listeners[id] = nil } }
    }

    /// Hear the input's level, 0-1 for a meter (see `levelMeter`), about every 10 ms while it's open.
    public func subscribeLevel(_ listener: @escaping (Double) -> Void) -> MicSubscription {
        let id = UUID()
        levelListeners[id] = listener
        return MicSubscription { [weak self] in Task { @MainActor in self?.levelListeners[id] = nil } }
    }

    /// Hear the samples themselves, on the audio thread that captured them (keep it quick). Muted, they're silence.
    public nonisolated func listen(_ sink: @escaping @Sendable (MicSamples) -> Void) -> MicSubscription {
        let id = hub.add(sink)
        return MicSubscription { [hub] in hub.remove(id) }
    }

    public var status: MicStatus {
        if let connection {
            return MicStatus(state: .open(deviceID: deviceID, inputs: inputs, sampleRate: connection.sampleRate), muted: isMuted)
        }
        if let blocked { return MicStatus(state: .blocked(blocked), muted: isMuted) }
        return MicStatus(state: .closed, muted: isMuted)
    }

    public var isMuted: Bool { hub.muted }

    /// The open input's sample rate, if one is open.
    public var sampleRate: Double? { connection?.sampleRate }

    /// Opens the input picked last time (or the default), unless the mic is already open. Throws if none opens.
    public func open() async throws {
        try await enqueue { [self] in
            if connection == nil { try await openDevice(remembered(), remember: false) }
        }
    }

    /// Switches to an input and remembers it. Takes effect at once, mid-recording too: listeners stay, only what
    /// feeds them changes. Falls back to the default if that input is gone. Switches run in the order asked for,
    /// so the last one picked is the one that ends up open. If it fails, the input in use stays.
    public func use(_ id: String) async throws {
        try await enqueue { [self] in try await openDevice(id, remember: true) }
    }

    /// Mute: the mic stays open (so unmuting is instant) but everything it hears is silence.
    public func setMuted(_ muted: Bool) {
        hub.muted = muted
        emit()
    }

    /// Lets go of the input. `open()` opens it again.
    public func close() {
        connection?.close()
        connection = nil
        emit()
    }

    private func remembered() -> String {
        ((try? store.value(forKey: Self.choiceKey)) ?? nil) ?? defaultInputID
    }

    private func enqueue(_ job: @escaping @MainActor () async throws -> Void) async throws {
        let previous = queue
        let run = Task { @MainActor in
            await previous?.value
            try await job()
        }
        queue = Task { _ = try? await run.value }
        try await run.value
    }

    private func openDevice(_ id: String, remember: Bool) async throws {
        let opened: (any MicConnection, String)
        do {
            guard await driver.authorize() else { throw MicError.denied }
            do {
                opened = (try await connect(id), id)
            } catch MicError.inputGone where id != defaultInputID {
                opened = (try await connect(defaultInputID), defaultInputID) // unplugged since it was picked
            }
        } catch {
            // Nothing open: the mic is blocked. Something open: it stays, and the menu goes back to it.
            if connection == nil { blocked = error as? MicError ?? .failed(String(describing: error)) }
            emit()
            throw error
        }
        connection?.close()
        connection = opened.0
        deviceID = opened.1
        blocked = nil
        if remember {
            // Storage full or blocked: the pick works, it just isn't remembered.
            try? store.setValue(opened.1, forKey: Self.choiceKey)
        }
        inputs = listInputs()
        emit()
    }

    private func connect(_ id: String) async throws -> any MicConnection {
        let made = ConnectionRef()
        let connection = try await driver.open(id, deliver: { [hub] samples in hub.send(samples) }, ended: { [weak self] in
            guard let self, let connection = made.connection else { return }
            lost(connection)
        })
        made.connection = connection
        return connection
    }

    /// The input in use went away (unplugged, taken by another app): let go of it, then try the default.
    private func lost(_ gone: any MicConnection) {
        guard connection === gone else { return }
        gone.close()
        connection = nil
        Task { try? await enqueue { [self] in try await openDevice(defaultInputID, remember: false) } } // a failure shows as NO MIC
    }

    private func devicesChanged() {
        guard let connection else { return }
        inputs = listInputs()
        // The input in use disappeared without saying so: fall back to the default.
        if deviceID != defaultInputID, !inputs.contains(where: { $0.id == deviceID }) {
            lost(connection)
            return
        }
        emit()
    }

    /// The inputs, the system default first, with readable names.
    private func listInputs() -> [MicInput] {
        let (defaultName, devices) = driver.inputs()
        let label = defaultName.map { "System default: \($0)" } ?? "System default"
        return [MicInput(id: defaultInputID, label: label)] + devices.filter { $0.id != defaultInputID }
    }

    private func emit() {
        let status = self.status
        for listener in listeners.values { listener(status) }
    }

    private func levelChanged(_ level: Double) {
        let meter = levelMeter(level)
        for listener in levelListeners.values { listener(meter) }
    }
}

/// Hands each buffer to everyone listening, from the audio thread, as silence while muted.
final class SampleHub: Sendable {
    private struct State {
        var sinks: [UUID: @Sendable (MicSamples) -> Void] = [:]
        var muted = false
        var onLevel: (@Sendable (Double) -> Void)?
    }

    private let state = Mutex(State())

    func setOnLevel(_ onLevel: @escaping @Sendable (Double) -> Void) { state.withLock { $0.onLevel = onLevel } }

    var muted: Bool {
        get { state.withLock { $0.muted } }
        set { state.withLock { $0.muted = newValue } }
    }

    func add(_ sink: @escaping @Sendable (MicSamples) -> Void) -> UUID {
        let id = UUID()
        state.withLock { $0.sinks[id] = sink }
        return id
    }

    func remove(_ id: UUID) { state.withLock { _ = $0.sinks.removeValue(forKey: id) } }

    func send(_ samples: MicSamples) {
        let (sinks, muted, onLevel) = state.withLock { (Array($0.sinks.values), $0.muted, $0.onLevel) }
        var heard = samples
        if muted { heard.samples = [Float](repeating: 0, count: samples.samples.count) }
        onLevel?(muted ? 0 : rms(heard.samples))
        for sink in sinks { sink(heard) }
    }
}

/// Seconds on the host clock (mach absolute time), the clock audio buffers are stamped with.
public func hostSeconds() -> Double {
    Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9
}

/// Lets an input's `ended` callback name the connection it belongs to, which only exists once it's open.
@MainActor
private final class ConnectionRef {
    weak var connection: (any MicConnection)?
}
