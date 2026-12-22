// Stand-ins for the microphone, for runs where the real one must stay closed: a recording played as if it were
// being said into the mic, or no mic at all.
import Foundation
import LumoraInput

/// Plays an audio file as the mic, in real time, with silence around it.
@MainActor
public final class FileMicDriver: MicDriver {
    public var onDevicesChanged: (@MainActor () -> Void)?
    private let audio: AudioFileSamples
    private let name: String

    public init(file: URL) throws {
        audio = try AudioFileSamples(contentsOf: file)
        name = file.lastPathComponent
    }

    public func authorize() async -> Bool { true }
    public func inputs() -> (defaultName: String?, devices: [MicInput]) { (name, []) }

    public func open(_ id: String, deliver: @escaping @Sendable (MicSamples) -> Void,
                     events: @escaping @MainActor (any MicConnection, MicEvent) -> Void) async throws -> any MicConnection {
        FileMicConnection(audio: audio, deliver: deliver)
    }
}

@MainActor
private final class FileMicConnection: MicConnection {
    /// The mic opens before speech recognition is up, so the file waits a moment: its first words would be missed.
    private nonisolated static let leadSeconds = 2.0

    let sampleRate: Double
    private let player: Task<Void, Never>

    init(audio: AudioFileSamples, deliver: @escaping @Sendable (MicSamples) -> Void) {
        let rate = audio.sampleRate
        sampleRate = rate
        player = Task.detached(priority: .userInitiated) {
            let started = hostSeconds()
            let chunk = Int(rate / 100) // 10 ms, as the mic's tap
            let lead = Int(Self.leadSeconds * rate)
            var at = 0
            while !Task.isCancelled {
                // Each buffer arrives once it's been "recorded", however late the last wake-up was.
                let due = started + Double(at + chunk) / rate
                let wait = due - hostSeconds()
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                let heard = (at - lead..<at - lead + chunk).map { audio.samples.indices.contains($0) ? audio.samples[$0] : 0 }
                deliver(MicSamples(samples: heard, sampleRate: rate,
                                   hostTime: started + Double(at) / rate))
                at += chunk
            }
        }
    }

    func close() { player.cancel() }
}

/// No microphone: opening it always fails, and nothing asks for permission.
@MainActor
public final class NoMicDriver: MicDriver {
    public var onDevicesChanged: (@MainActor () -> Void)?
    public init() {}
    public func authorize() async -> Bool { true }
    public func inputs() -> (defaultName: String?, devices: [MicInput]) { (nil, []) }
    public func open(_ id: String, deliver: @escaping @Sendable (MicSamples) -> Void,
                     events: @escaping @MainActor (any MicConnection, MicEvent) -> Void) async throws -> any MicConnection {
        throw MicError.failed("Lumora was started without one (--no-mic)")
    }
}
