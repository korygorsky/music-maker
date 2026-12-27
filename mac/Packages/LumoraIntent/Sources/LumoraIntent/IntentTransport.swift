// The seam between the interpreter and Claude. The app uses ClaudeTransport; tests use a fake that replays
// recorded answers, so they run without a network or App Attest.

import Foundation
import LumoraCore

/// Asks a model what one sentence means.
public protocol IntentTransport: Sendable {
    /// Claude's reading of the request, or an IntentFailure saying why there is none.
    func interpret(_ request: IntentRequest) async throws(IntentFailure) -> IntentAnswer
}

/// What came back for one sentence.
public struct IntentAnswer: Equatable, Sendable {
    public var intent: Intent
    /// What in Claude's answer couldn't be used and was left out: a part that isn't there, a value that isn't one.
    public var notes: [String]
    /// The model that answered: the one asked for, or the fallback that took over after a refusal.
    public var model: String
    public var usage: TokenUsage?

    public init(intent: Intent, notes: [String] = [], model: String, usage: TokenUsage? = nil) {
        self.intent = intent
        self.notes = notes
        self.model = model
        self.usage = usage
    }
}

public struct TokenUsage: Equatable, Sendable {
    public var input: Int
    /// The part of `input` read from the prompt cache.
    public var cachedInput: Int
    public var output: Int

    public init(input: Int, cachedInput: Int, output: Int) {
        self.input = input
        self.cachedInput = cachedInput
        self.output = output
    }

    static func + (a: TokenUsage, b: TokenUsage) -> TokenUsage {
        TokenUsage(input: a.input + b.input, cachedInput: a.cachedInput + b.cachedInput, output: a.output + b.output)
    }
}

func + (a: TokenUsage?, b: TokenUsage?) -> TokenUsage? {
    guard let a, let b else { return a ?? b }
    return a + b
}

extension Intent {
    /// No edit, no song command and not a word of reply.
    var saysNothing: Bool { ops.isEmpty && songCommand == nil && reply.isEmpty }
}

/// Why Claude gave no answer. `message` is what the app shows ("Claude unavailable (…)").
public enum IntentFailure: Error, Equatable, Sendable {
    /// The request is out of bounds (an empty or over-long sentence, too many takes), so it wasn't sent.
    case outOfBounds(String)
    /// The API refused the request (HTTP 400).
    case badRequest(String)
    /// No credential, or the API refused the one sent.
    case notAuthorized(String)
    /// App Attest can't run here, or didn't produce a credential.
    case attestation(String)
    case rateLimited
    case timedOut
    /// Claude declined, or answered with something that isn't an intent.
    case unusableAnswer(String)

    static let notAnIntent = IntentFailure.unusableAnswer("Claude's answer didn't match the song format")
    /// The API answered with an error.
    case api(String)
    /// No network, or something else outside the API.
    case unreachable(String)

    public var message: String {
        switch self {
        case .outOfBounds(let detail): "too much to send to Claude: \(detail)"
        case .badRequest(let detail): "Claude rejected the request: \(detail)"
        case .notAuthorized(let detail): detail
        case .attestation(let detail): detail
        case .rateLimited: "rate limited, using offline rules for now"
        case .timedOut: "Claude took too long"
        case .unusableAnswer(let detail): detail
        case .api(let detail): "Claude API error: \(detail)"
        case .unreachable(let detail): detail
        }
    }
}
