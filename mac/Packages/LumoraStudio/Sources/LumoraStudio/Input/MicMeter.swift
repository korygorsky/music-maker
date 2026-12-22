// The mic meter (src/ui/micMeter.ts): a live waveform of what the mic hears, so you can see at a glance whether
// it's picking you up, and the menu that picks the input. It follows the Microphone, so it's right however the
// mic was opened, switched or muted.
import LumoraInput
import Observation
import Synchronization

@MainActor
@Observable
public final class MicMeter {
    public enum State: Sendable {
        case off, quiet, hearing, muted
        /// The mic wouldn't open.
        case blocked
    }

    public private(set) var state = State.off
    public private(set) var inputs: [MicInput] = []
    public private(set) var inputID = defaultInputID
    public private(set) var help = "What the microphone hears"
    /// What it's hearing, for drawing.
    public nonisolated let trace = MicTrace()

    @ObservationIgnored private let mic: Microphone
    @ObservationIgnored private let onError: (String) -> Void
    @ObservationIgnored private var subscriptions: [MicSubscription] = []

    init(microphone: Microphone, onError: @escaping (String) -> Void) {
        mic = microphone
        self.onError = onError
        subscriptions = [
            mic.subscribe { [weak self] in self?.show($0) },
            mic.listen { [trace] in trace.push($0.samples) },
            mic.subscribeLevel { [weak self] _ in self?.listen() }, // about every 10 ms
        ]
    }

    /// Switches to an input. If it won't open, the mic keeps the one it had, and the menu shows that one again.
    public func pick(_ id: String) {
        Task {
            do { try await mic.use(id) } catch { onError("Couldn't open that microphone: \(error)") }
        }
    }

    private func show(_ status: MicStatus) {
        switch status.state {
        case .open(let id, let inputs, _):
            self.inputs = inputs
            inputID = id
            help = "Microphone: \(inputs.first { $0.id == id }?.label ?? "system default"). Pick another from the menu."
            set(status.muted ? .muted : .quiet)
        case .closed:
            help = "What the microphone hears"
            set(.off)
        case .blocked(let error):
            help = "The microphone isn't available: \(error)"
            set(.blocked)
        }
    }

    private func listen() {
        guard state == .quiet || state == .hearing else { return }
        set(rms(trace.latest) >= minVoiceLevel ? .hearing : .quiet)
    }

    private func set(_ state: State) { if self.state != state { self.state = state } }
}

/// The last 2048 samples the mic heard, written on its audio thread and read to draw.
public final class MicTrace: Sendable {
    public static let length = 2048
    private let samples = Mutex([Float](repeating: 0, count: length))

    /// Oldest first.
    public var latest: [Float] { samples.withLock { $0 } }

    func push(_ new: [Float]) {
        samples.withLock { all in
            let new = new.suffix(Self.length)
            all.removeFirst(new.count)
            all.append(contentsOf: new)
        }
    }
}
