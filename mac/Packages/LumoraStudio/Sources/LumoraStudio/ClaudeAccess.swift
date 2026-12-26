// How the app reaches Claude: App Attest with Lumora's client ID from the Claude Console. Until there is one,
// every sentence goes to the offline rules, and the first says why (the Producer's one notice).
import LumoraCore
import LumoraIntent
import OSLog

/// The way to Claude for a client ID (`clid_…`), or a stand-in that says there's no client ID.
public func claudeTransport(clientID: String) -> any IntentTransport {
    guard !clientID.isEmpty else { return NoClientID() }
    let claude = ClaudeTransport(.appAttest(clientID: clientID))
    // The first run's attestation takes a few seconds: do it now, not on the first sentence, and have Claude
    // read the instructions once so the first sentence doesn't wait for that either. A failure shows
    // up again, with its reason, when a sentence is said.
    Task {
        do throws(IntentFailure) { try await claude.prepare() } catch {
            Logger.studio.warning("App Attest: \(error.message, privacy: .public)")
        }
    }
    return claude
}

struct NoClientID: IntentTransport {
    func interpret(_ request: IntentRequest) async throws(IntentFailure) -> IntentAnswer {
        throw .notAuthorized("this copy of Lumora has no Claude client ID yet")
    }
}

extension Logger {
    static let studio = Logger(subsystem: "ca.gorsky.lumora", category: "studio")
}
