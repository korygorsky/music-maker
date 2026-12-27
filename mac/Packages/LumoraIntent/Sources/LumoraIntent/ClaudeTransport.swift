// Claude through Apple's Foundation Models framework and the Claude for Foundation Models package. In the
// `full` format it is the request the web app's server sent: the same model, effort, refusal fallbacks, system
// prompt, message and output schema. In the app it authenticates with App Attest: no API key ships and no
// proxy runs.

import ClaudeForFoundationModels
import Foundation
import FoundationModels
import LumoraCore
import Synchronization

/// How the long, unchanging part of each request (the instructions and the answer's shape, about 9,000 tokens)
/// is kept from being read afresh for every sentence.
///
/// The Claude package marks one thing for the API's prompt cache: the whole request. The API keeps what it
/// read up to the end of that request's last message, and a later request reads it back only if it begins with
/// exactly that. A new sentence never does, so with `.perSentence` nothing is ever read back.
public enum PromptCache: Sendable, Equatable {
    /// Each request is the instructions and the sentence: what the web app sent. Nothing is shared.
    case perSentence
    /// Each request begins with the same short message (`ClaudeTransport.opening`). `warm()` sends that much
    /// alone, once; every sentence for the next five minutes reads it back, and each one that does keeps it
    /// for five more. With `renews`, a sentence that found it gone sends it again for the next one.
    ///
    /// The cost of that: someone who speaks less than once in five minutes never reads it back, and pays for
    /// the instructions twice a sentence (once in the sentence, once in the opening sent after it). At a few
    /// cents a sentence and a dozen sentences an hour, that was judged worth the saving for everyone else.
    case shared(renews: Bool)

    var isShared: Bool { self != .perSentence }
}

public struct ClaudeTransport: IntentTransport {
    public struct Configuration: Sendable {
        public var model: ClaudeModel
        public var auth: AuthMode
        /// As the web app: low effort, since the loop keeps playing while Claude thinks.
        public var effort: ClaudeModel.Effort
        /// Where an answer is cut off. 2,000 is four times the longest answer the test set got in the compact
        /// format (456). Once in 83 Claude ran on to the limit with nothing in it, which at 8,000 was 52 seconds
        /// and 20 cents. The full format, which sends parts back whole, needs the 8,000.
        public var maxTokens: Int
        /// A backstop for one HTTP request, inside the package. The deadline the app keeps is the interpreter's
        /// (20 s for the whole wait), which cancels the request when it passes.
        public var timeout: TimeInterval
        public var baseURL: URL
        /// The shape Claude answers in.
        public var format: AnswerFormat
        public var cache: PromptCache

        public init(
            model: ClaudeModel = .opus5_5,
            auth: AuthMode,
            effort: ClaudeModel.Effort = .low,
            maxTokens: Int = 2000,
            timeout: TimeInterval = 30,
            baseURL: URL = ClaudeLanguageModel.defaultBaseURL,
            format: AnswerFormat = .compact,
            cache: PromptCache = .perSentence
        ) {
            self.model = model
            self.auth = auth
            self.effort = effort
            self.maxTokens = maxTokens
            self.timeout = timeout
            self.baseURL = baseURL
            self.format = format
            self.cache = cache
        }

        /// The shipping setup: the defaults, with App Attest under the client ID of Lumora's app integration in
        /// the Claude Console. The cache is shared: measured on the test set, the same answers for about half
        /// the cost a sentence and a little sooner (docs/ROADMAP.md, "Speed, measured").
        public static func appAttest(clientID: String) -> Configuration {
            Configuration(auth: .appAttest(clientID: clientID), cache: .shared(renews: true))
        }
    }

    public let configuration: Configuration
    private let languageModel: ClaudeLanguageModel
    /// Whether the opening is being sent again right now, so two sentences that both missed send it once.
    private let renewing = Flag()

    private final class Flag: Sendable {
        let busy = Mutex(false)
    }

    public init(_ configuration: Configuration) {
        self.configuration = configuration
        languageModel = ClaudeLanguageModel(
            name: configuration.model,
            auth: configuration.auth,
            fixedEffort: configuration.effort,
            // The web app's `fallbacks: "default"`: on a policy refusal the API retries with the model it
            // recommends for that area.
            fallbacks: .serverDefault,
            baseURL: configuration.baseURL,
            timeout: configuration.timeout
        )
    }

    /// Runs App Attest's first-run attestation now (a few seconds, once per install), so the first sentence
    /// doesn't wait for it; other credentials have nothing to run. With a shared cache it then sends the
    /// opening, behind this call: one small request per launch, whose failure is nobody's problem (the first
    /// sentence sends it again).
    public func prepare() async throws(IntentFailure) {
        do {
            try await languageModel.authenticateIfNeeded()
        } catch {
            throw Self.failure(error)
        }
        if configuration.cache.isShared { renew() }
    }

    /// What every request begins with when the cache is shared. It says nothing about the song: its job is to
    /// be the same every time. Changing a character of it, of the instructions or of the answer's shape starts a
    /// new cache.
    ///
    /// Nothing answers it. It used to be an exchange, answered with a made-up empty answer, and in the compact
    /// format Claude then answered 14 of the test set's 83 sentences with nothing too (4 without it).
    static let opening = "The session is starting. What follows is the next thing said."

    /// Sends the instructions and the opening alone, so the API keeps them for the sentences that follow.
    /// Returns what it used: about 9,000 tokens written the first time, read back when they were still kept.
    @discardableResult
    public func warm() async throws(IntentFailure) -> TokenUsage {
        do {
            return Self.usage(try await session(after: []).respond(to: Self.opening, schema: configuration.format.schema, options: options))
        } catch {
            throw Self.failure(error)
        }
    }

    /// After a sentence that read nothing back, and at launch: sends the opening, behind the caller, for the
    /// next sentence. One at a time; a failure is left for the next sentence to notice.
    private func renew() {
        guard renewing.busy.withLock({ busy in
            defer { busy = true }
            return !busy
        }) else { return }
        Task {
            _ = try? await warm()
            renewing.busy.withLock { $0 = false }
        }
    }

    public func interpret(_ request: IntentRequest) async throws(IntentFailure) -> IntentAnswer {
        try await respond(to: request).answer
    }

    /// The answer, with Claude's JSON as it arrived (the live tests record it).
    func respond(to request: IntentRequest) async throws(IntentFailure) -> (answer: IntentAnswer, json: String) {
        let message = try Self.message(for: request)
        let response: LanguageModelSession.Response<GeneratedContent>
        do {
            response = try await makeSession().respond(to: message, schema: configuration.format.schema, options: options)
        } catch {
            throw Self.failure(error)
        }
        let usage = Self.usage(response)
        if configuration.cache == .shared(renews: true), usage.cachedInput == 0 { renew() }
        let json = response.rawContent.jsonString
        let read: (intent: Intent, notes: [String])
        do {
            read = try configuration.format.decode(json, song: request.song)
        } catch {
            throw .notAnIntent
        }
        let answer = IntentAnswer(
            intent: read.intent,
            notes: read.notes,
            model: Self.answeringModel(response, asked: configuration.model.id),
            usage: usage
        )
        return (answer, json)
    }

    /// A fresh session per sentence: each request carries its own context, as the web app's does. With a shared
    /// cache it begins with the opening; the sentence follows it in the same message.
    func makeSession() -> LanguageModelSession {
        session(after: configuration.cache.isShared ? [.prompt(.init(segments: [.text(.init(content: Self.opening))]))] : [])
    }

    /// A session under the instructions, with this much already said. The warm-up and every sentence are made
    /// here, so what they send can differ only in their messages.
    private func session(after said: [Transcript.Entry]) -> LanguageModelSession {
        let instructions = Transcript.Instructions(segments: [.text(.init(content: configuration.format.instructions))], toolDefinitions: [])
        return LanguageModelSession(model: languageModel, transcript: Transcript(entries: [.instructions(instructions)] + said))
    }

    private static func usage(_ response: LanguageModelSession.Response<GeneratedContent>) -> TokenUsage {
        let usage = response.usage
        return TokenUsage(input: usage.input.totalTokenCount, cachedInput: usage.input.cachedTokenCount, output: usage.output.totalTokenCount)
    }

    var options: GenerationOptions {
        GenerationOptions(maximumResponseTokens: configuration.maxTokens)
    }

    /// The sentence's message, once the request is known to be in bounds.
    static func message(for request: IntentRequest) throws(IntentFailure) -> String {
        try validate(request)
        do {
            return try IntentPrompt.userMessage(request)
        } catch {
            throw .outOfBounds(String(describing: error))
        }
    }

    /// The web server checked each request against IntentRequestSchema before calling Claude; LumoraCore's
    /// decoding checks the same limits.
    static func validate(_ request: IntentRequest) throws(IntentFailure) {
        do {
            _ = try JSONDecoder().decode(IntentRequest.self, from: JSONEncoder().encode(request))
        } catch {
            throw .outOfBounds(String(describing: error))
        }
    }

    /// The fallback model's id when one took over after a refusal, else the model asked.
    private static func answeringModel(_ response: LanguageModelSession.Response<GeneratedContent>, asked: String) -> String {
        for entry in response.transcriptEntries.reversed() {
            if case .response(let answer) = entry, let handover = answer.claudeHandovers.last {
                return handover.toModelID
            }
        }
        return asked
    }

    static func failure(_ error: any Error) -> IntentFailure {
        switch error {
        case ClaudeError.missingCredential:
            return .notAuthorized("Claude didn't accept the credentials")
        case ClaudeError.attestationUnsupported:
            return .attestation("App Attest doesn't work on this Mac, so Claude can't be reached")
        case ClaudeError.attestationFailed:
            return .attestation("App Attest didn't get a Claude credential for this copy of Lumora")
        case LanguageModelError.rateLimited:
            return .rateLimited
        case LanguageModelError.timeout:
            return .timedOut
        case LanguageModelError.refusal, LanguageModelError.guardrailViolation:
            return .unusableAnswer("Claude declined that one")
        case is DecodingError:
            return .notAnIntent
        case let url as URLError:
            return url.code == .timedOut ? .timedOut : .unreachable(url.localizedDescription)
        default:
            // The package's own API error type isn't public; its description is "<type>: <message>".
            let description = error.localizedDescription
            if let detail = description.dropping(prefix: "invalid_request_error: ") { return .badRequest(detail) }
            if let detail = description.dropping(prefix: "permission_error: ") { return .notAuthorized(detail) }
            return .api(description)
        }
    }
}

private extension String {
    func dropping(prefix: String) -> String? {
        hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil
    }
}
