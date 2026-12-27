import ClaudeForFoundationModels
import Foundation
import GoldenRecorder
import LumoraCore
import Testing
@testable import LumoraIntent

/// The request matches Golden/requests.json, which began as what the web app's server/intent.ts sent.
/// `LUMORA_RECORD=1 swift test` rewrites the parts of it that no longer match (see GoldenRequest).
@Suite(.saves(GoldenRequest.file)) struct RequestTests {
    @Test func `the system prompt is the golden one, character for character`() throws {
        for golden in try GoldenRequest.all() {
            golden.expect(IntentPrompt.system == golden.systemText, sent: "system", 0, "text", is: .string(IntentPrompt.system))
        }
    }

    @Test func `the message for a sentence is the golden one, character for character`() throws {
        for golden in try GoldenRequest.all() {
            let message = try IntentPrompt.userMessage(golden.request())
            golden.expect(message == golden.userMessage, sent: "messages", 0, "content", is: .string(message), "\(golden.transcript)")
        }
    }

    @Test func `the interpreter builds the golden request from what the app holds`() async throws {
        for golden in try GoldenRequest.all() {
            let transport = ReplayTransport(otherwise: .answer(.reply("ok")))
            _ = await IntentInterpreter(transport: transport).interpret(golden.transcript, context: try golden.context())
            let message = try IntentPrompt.userMessage(try #require(transport.requests.first))
            golden.expect(message == golden.userMessage, sent: "messages", 0, "content", is: .string(message), "\(golden.transcript)")
        }
    }

    @Test func `only the last six exchanges go to Claude`() async throws {
        let recent = (1...9).map { Exchange(said: "sentence \($0)", reply: "") }
        let context = SpeechContext(song: .empty(), takes: [], recent: recent, lastTrackId: nil, library: LibraryView(current: "Untitled", saved: []))
        let transport = ReplayTransport(otherwise: .answer(.reply("")))
        _ = await IntentInterpreter(transport: transport).interpret("nice", context: context)
        #expect(transport.requests.first?.recent.map(\.said) == (4...9).map { "sentence \($0)" })
    }

    /// The golden schema is written the web app's way (`$ref`s, enums without a type, the TypeScript SDK's
    /// integer-range notes), so it is compared as Foundation Models says it. A record run writes the schema
    /// Swift sent, which reads the same either way.
    @Test func `the schema is the golden one, said the way Foundation Models can`() async throws {
        for golden in try GoldenRequest.all() {
            let wire = try await wireRequest(answer: #"{"reply":"","ops":[],"song_command":null}"#, request: golden.request())
            let format = try #require((wire.body["output_config"] as? [String: Any])?["format"] as? [String: Any])
            #expect(format["type"] as? String == "json_schema")
            let ours = resolvingRefs(try #require(format["schema"]))
            let theirs = asFoundationModelsSaysIt(resolvingRefs(golden.outputSchema))
            let diff = differences(theirs, ours)
            let sent = wire.ordered["output_config"]?["format"]?["schema"] ?? .null
            golden.expect(diff.isEmpty, sent: "output_config", "format", "schema", is: sent, "\(diff.joined(separator: "\n"))")
        }
    }

    @Test func `the rest of the request is the golden one: model, effort, fallbacks, limits, prompt`() async throws {
        for golden in try GoldenRequest.all() {
            let wire = try await wireRequest(answer: #"{"reply":"","ops":[],"song_command":null}"#, request: golden.request())
            let sent = wire.body
            golden.expect(sent["model"] as? String == golden.sent["model"] as? String, sent: "model", is: wire.ordered["model"] ?? .null)
            golden.expect(sent["max_tokens"] as? Int == golden.sent["max_tokens"] as? Int, sent: "max_tokens", is: wire.ordered["max_tokens"] ?? .null)
            #expect(sent["fallbacks"] as? String == "default")
            #expect((sent["output_config"] as? [String: Any])?["effort"] as? String == "low")
            // The golden request marks its system block for caching; the package caches the prompt automatically.
            #expect(sent["cache_control"] as? [String: String] == ["type": "ephemeral"])
            let system = try #require(systemText(sent))
            golden.expect(system == golden.systemText, sent: "system", 0, "text", is: .string(system))
            let messages = try #require(sent["messages"] as? [[String: Any]])
            #expect(messages.count == 1)
            #expect(messages.first?["role"] as? String == "user")
            let message = try #require(text(of: messages.first?["content"]))
            golden.expect(message == golden.userMessage, sent: "messages", 0, "content", is: .string(message))
        }
    }

    @Test func `an out-of-bounds request never leaves the Mac`() async throws {
        let api = try await StubAPI(response: StubAPI.message(text: #"{"reply":"","ops":[],"song_command":null}"#))
        defer { api.stop() }
        let transport = ClaudeTransport(.init(auth: .apiKey("test"), baseURL: api.baseURL, format: .full))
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

    // MARK: The shared cache

    private func messages(_ body: Data) throws -> [[String: Any]] {
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        return try #require(object["messages"] as? [[String: Any]])
    }

    @Test(arguments: AnswerFormat.allCases)
    func `with a shared cache every sentence begins with the same opening, under the same instructions`(format: AnswerFormat) async throws {
        let api = try await StubAPI(response: StubAPI.message(text: #"{"reply":"","ops":[],"song_command":null,"command":{"do":"none","name":""}}"#))
        defer { api.stop() }
        let transport = ClaudeTransport(.init(auth: .apiKey("test"), baseURL: api.baseURL, format: format, cache: .shared(renews: false)))
        try await transport.warm()
        let golden = try GoldenRequest.all()
        for one in golden.prefix(2) { _ = try await transport.interpret(one.request()) }
        #expect(api.requests.count == 3)

        let bodies = try api.requests.map { try #require(try JSONSerialization.jsonObject(with: $0) as? [String: Any]) }
        // Everything but the messages is what the cache holds, with the opening: the same bytes in all three,
        // or nothing is ever read back.
        #expect(Set(bodies.compactMap(systemText)) == [format.instructions])
        func bytes(_ value: Any?) throws -> Data { try JSONSerialization.data(withJSONObject: try #require(value), options: .sortedKeys) }
        #expect(Set(try bodies.map { try bytes($0.filter { $0.key != "messages" }) }).count == 1)

        // Warming is the opening alone. A sentence is one message from the speaker in two blocks: that opening,
        // then the sentence. Nothing answers the opening: a made-up empty answer there taught Claude to answer
        // sentences with nothing.
        func blocks(_ body: Data) throws -> [[String: Any]] {
            let sent = try messages(body)
            #expect(sent.count == 1 && sent.first?["role"] as? String == "user")
            return try #require(sent.first?["content"] as? [[String: Any]])
        }
        let kept = try blocks(api.requests[0])
        #expect(kept.map { $0["text"] as? String } == [ClaudeTransport.opening])
        for (body, one) in zip(api.requests.dropFirst(), golden) {
            let sent = try blocks(body)
            #expect(sent.map { $0["text"] as? String } == [ClaudeTransport.opening, one.userMessage])
            #expect(NSDictionary(dictionary: try #require(sent.first)) == NSDictionary(dictionary: kept[0]))
        }
    }

    @Test func `a sentence that read nothing from the cache sends the opening again, once, for the next`() async throws {
        // This stub reports nothing read from the cache, as the API does once five quiet minutes have passed.
        let api = try await StubAPI(response: StubAPI.message(text: #"{"reply":"","ops":[],"song_command":null}"#, cacheRead: 0))
        defer { api.stop() }
        let request = try #require(try GoldenRequest.all().first).request()

        let renewing = ClaudeTransport(.init(auth: .apiKey("test"), baseURL: api.baseURL, format: .full, cache: .shared(renews: true)))
        _ = try await renewing.interpret(request)
        for _ in 0..<200 where api.requests.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(api.requests.count == 2)
        #expect(try messages(api.requests[1]).count == 1)

        // Two that miss at once send it once between them.
        let slow = try await StubAPI(response: StubAPI.message(text: #"{"reply":"","ops":[],"song_command":null}"#, cacheRead: 0))
        defer { slow.stop() }
        let both = ClaudeTransport(.init(auth: .apiKey("test"), baseURL: slow.baseURL, format: .full, cache: .shared(renews: true)))
        async let first = both.interpret(request), second = both.interpret(request)
        _ = try await (first, second)
        try await Task.sleep(for: .milliseconds(300))
        #expect((3...4).contains(slow.requests.count)) // four only if the first renewal finished before the second missed
        try await both.prepare() // at launch too, behind the call
        for _ in 0..<200 where slow.requests.count < 4 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(try messages(try #require(slow.requests.last)).count == 1)

        // Not when it was told not to, and not when the cache was read.
        let before = api.requests.count
        _ = try await ClaudeTransport(.init(auth: .apiKey("test"), baseURL: api.baseURL, format: .full, cache: .shared(renews: false))).interpret(request)
        let read = try await StubAPI(response: StubAPI.message(text: #"{"reply":"","ops":[],"song_command":null}"#))
        defer { read.stop() }
        _ = try await ClaudeTransport(.init(auth: .apiKey("test"), baseURL: read.baseURL, format: .full, cache: .shared(renews: true))).interpret(request)
        try await Task.sleep(for: .milliseconds(200))
        #expect(api.requests.count == before + 1 && read.requests.count == 1)
    }

    // MARK: -

    /// Sends one request through ClaudeTransport to a stub API and returns the body it received: as a
    /// dictionary to compare, and with its keys in the order they were sent, for a record run to write.
    private func wireRequest(answer: String, request: IntentRequest) async throws -> (body: [String: Any], ordered: JSONValue) {
        let api = try await StubAPI(response: StubAPI.message(text: answer))
        defer { api.stop() }
        let transport = ClaudeTransport(.init(auth: .apiKey("test"), maxTokens: 8000, baseURL: api.baseURL, format: .full))
        _ = try await transport.interpret(request)
        let body = try #require(api.requests.first)
        return (try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any]), try JSONValue(parsing: body))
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

/// The form's fields can't be null in Claude's answer (three more nullable fields made its grammar too large
/// for the API to accept), so an empty value is read as "not used".
@Suite struct FormFieldTests {
    private func ops(_ fields: String) throws -> [Op] {
        try IntentShape.decode(#"{"reply":"ok","ops":[{"bpm":null,"key":null,"style":null,"progression":null,"track":null,"track_id":null,"bars":null,\#(fields)}],"song_command":null}"#).ops
    }

    @Test func `an empty form field is one the op doesn't use`() throws {
        #expect(try ops(#""action":"set_tempo","sections":[],"seconds":0,"section":"""#) == [Op(.setTempo)])
        #expect(try ops(#""action":"arrange_song","sections":[],"seconds":0,"section":"""#) == [Op(.arrangeSong)])
        #expect(try ops(#""action":"arrange_song","sections":[],"seconds":150,"section":"""#) == [Op(.arrangeSong, seconds: 150)])
        #expect(try ops(#""action":"loop_section","sections":[],"seconds":0,"section":"verse 2""#) == [Op(.loopSection, section: "verse 2")])
        #expect(try ops(#""action":"loop_section","sections":[],"seconds":0,"section":"""#) == [Op(.loopSection, section: nil)])
        // For set_sections, [] is an answer: back to one loop.
        #expect(try ops(#""action":"set_sections","sections":[],"seconds":0,"section":"""#) == [Op(.setSections, sections: [])])
    }

    @Test func `no more of the answer's fields may be null than Claude accepted before sections`() throws {
        let sent = String(decoding: try JSONEncoder().encode(IntentShape.schema), as: UTF8.self)
        #expect(sent.components(separatedBy: #""type":"null""#).count - 1 == 12)
    }
}
