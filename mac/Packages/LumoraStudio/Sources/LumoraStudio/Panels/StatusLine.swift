// The status line (StatusLine in src/ui/overlays.ts): the pill, the live caption and the answer that fades.
import LumoraInput
import Observation

@MainActor
@Observable
public final class StatusLine {
    public enum Kind: Sendable { case idle, listening, thinking, recording, warn }

    /// An answer on screen. A new id shows it again, even if it says the same thing.
    public struct Answer: Equatable, Sendable {
        public let id: Int
        public let text: String
    }

    public private(set) var text = ""
    public private(set) var kind = Kind.idle
    /// Words as they're heard.
    public private(set) var caption = ""
    public private(set) var answer: Answer?

    func set(_ text: String, _ kind: Kind) {
        // Set every 12 ms during a take, mostly to the same thing: only a change redraws.
        if self.text != text { self.text = text }
        if self.kind != kind { self.kind = kind }
    }

    func hear(_ words: String) { caption = words }

    func answer(_ text: String) {
        guard !text.isEmpty else { return }
        answer = Answer(id: (answer?.id ?? 0) + 1, text: text)
    }

    func show(_ state: ListenState, started: Bool) {
        switch state {
        case .listening: set("LISTENING", .listening)
        case .idle: set("HOLD SPACE TO TALK", .idle)
        case .off: set(started ? "MIC OFF · PRESS M" : "PRESS START", .idle)
        case .muted: set("MIC MUTED · SHIFT+M", .warn)
        case .blocked: set("MIC BLOCKED · TYPE BELOW", .warn)
        case .unsupported: set("NO SPEECH RECOGNITION ON THIS MAC · TYPE BELOW", .warn)
        }
    }
}
