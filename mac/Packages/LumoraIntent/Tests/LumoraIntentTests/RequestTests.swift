import ClaudeForFoundationModels
import Foundation
import LumoraCore
import Testing
@testable import LumoraIntent

/// The request matches what the web app's server/intent.ts sends (Golden/requests.json).
@Suite struct RequestTests {
    @Test func `the system prompt is the web app's, character for character`() throws {
        for golden in try GoldenRequest.all() {
            #expect(IntentPrompt.system == golden.systemText)
        }
    }

    @Test func `the message for a sentence is the web app's, character for character`() throws {
        for golden in try GoldenRequest.all() {
            #expect(try IntentPrompt.userMessage(golden.request()) == golden.userMessage, "\(golden.transcript)")
        }
    }

    @Test func `the interpreter builds the web client's request from what the app holds`() async throws {
        for golden in try GoldenRequest.all() {
            let transport = ReplayTransport(otherwise: .answer(.reply("ok")))
            _ = await IntentInterpreter(transport: transport).interpret(golden.transcript, context: try golden.context())
            let sent = try #require(transport.requests.first)
            #expect(try IntentPrompt.userMessage(sent) == golden.userMessage, "\(golden.transcript)")
        }
    }

    @Test func `only the last six exchanges go to Claude`() async throws {
        let recent = (1...9).map { Exchange(said: "sentence \($0)", reply: "") }
        let context = SpeechContext(song: .empty(), takes: [], recent: recent, lastTrackId: nil, library: LibraryView(current: "Untitled", saved: []))
        let transport = ReplayTransport(otherwise: .answer(.reply("")))
        _ = await IntentInterpreter(transport: transport).interpret("nice", context: context)
        #expect(transport.requests.first?.recent.map(\.said) == (4...9).map { "sentence \($0)" })
    }

    @Test func `the schema is the web app's, said the way Foundation Models can`() async throws {
        let golden = try #require(try GoldenRequest.all().first)
        let sent = try await wireRequest(answer: #"{"reply":"","ops":[],"song_command":null}"#)
        let format = try #require((sent["output_config"] as? [String: Any])?["format"] as? [String: Any])
        #expect(format["type"] as? String == "json_schema")
        let ours = resolvingRefs(try #require(format["schema"]))
        let web = asFoundationModelsSaysIt(resolvingRefs(golden.outputSchema))
        let diff = differences(web, ours)
        #expect(diff.isEmpty, "\(diff.joined(separator: "\n"))")
    }

    @Test func `the rest of the request is the web app's: model, effort, fallbacks, limits, prompt`() async throws {
        let golden = try #require(try GoldenRequest.all().last)
        let sent = try await wireRequest(answer: #"{"reply":"","ops":[],"song_command":null}"#, request: golden.request())
        #expect(sent["model"] as? String == golden.sent["model"] as? String)
        #expect(sent["max_tokens"] as? Int == golden.sent["max_tokens"] as? Int)
        #expect(sent["fallbacks"] as? String == "default")
        #expect((sent["output_config"] as? [String: Any])?["effort"] as? String == "low")
        // The web app marks its system block for caching; the package caches the prompt automatically.
        #expect(sent["cache_control"] as? [String: String] == ["type": "ephemeral"])
        #expect(systemText(sent) == golden.systemText)
        let messages = try #require(sent["messages"] as? [[String: Any]])
        #expect(messages.count == 1)
        #expect(messages.first?["role"] as? String == "user")
        #expect(text(of: messages.first?["content"]) == golden.userMessage)
    }

    @Test func `an out-of-bounds request never leaves the Mac`() async throws {
        let api = try await StubAPI(response: StubAPI.message(text: #"{"reply":"","ops":[],"song_command":null}"#))
        defer { api.stop() }
        let transport = ClaudeTransport(.init(auth: .apiKey("test"), baseURL: api.baseURL))
        var request = try #require(try GoldenRequest.all().first).request()
        request.transcript = String(repeating: "x", count: 2001)
        do {
            _ = try await transport.interpret(request)
            Issue.record("expected a failure")
        } catch {
            guard case .outOfBounds = error else { Issue.record("got \(error)"); return }
        }
        #expect(api.requests.isEmpty)
    }

    // MARK: -

    /// Sends one request through ClaudeTransport to a stub API and returns the body it received.
    private func wireRequest(answer: String, request: IntentRequest? = nil) async throws -> [String: Any] {
        let api = try await StubAPI(response: StubAPI.message(text: answer))
        defer { api.stop() }
        let transport = ClaudeTransport(.init(auth: .apiKey("test"), baseURL: api.baseURL))
        _ = try await transport.interpret(try request ?? GoldenRequest.all()[0].request())
        let body = try #require(api.requests.first)
        return try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
    }

    private func systemText(_ body: [String: Any]) -> String? {
        if let text = body["system"] as? String { return text }
        return text(of: body["system"])
    }

    /// The text of a message's content, whether a string or text blocks.
    private func text(of content: Any?) -> String? {
        if let text = content as? String { return text }
        guard let blocks = content as? [[String: Any]] else { return nil }
        return blocks.compactMap { $0["text"] as? String }.joined()
    }
}
