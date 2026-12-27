import ClaudeForFoundationModels
import Foundation
import LumoraCore
import Testing
@testable import LumoraIntent

/// ClaudeTransport against a stub API: answers become intents, failures become IntentFailures.
@Suite struct TransportTests {
    private let request = IntentRequest(
        transcript: "make it disco",
        song: SongView(.empty()),
        takes: [],
        recent: [],
        library: LibraryView(current: "Untitled", saved: [])
    )

    private func send(status: Int = 200, _ response: Data) async throws(IntentFailure) -> IntentAnswer {
        let api: StubAPI
        do { api = try await StubAPI(status: status, response: response) } catch { throw .unreachable("stub: \(error)") }
        defer { api.stop() }
        return try await ClaudeTransport(.init(auth: .apiKey("test"), baseURL: api.baseURL, format: .full)).interpret(request)
    }

    @Test func `an answer becomes an intent`() async throws {
        let answer = try await send(StubAPI.message(text: #"{"reply":"Disco it is","ops":[{"action":"set_style","bpm":null,"key":null,"style":"disco","progression":null,"track":null,"track_id":null,"bars":null},{"action":"set_tempo","bpm":122,"key":null,"style":null,"progression":null,"track":null,"track_id":null,"bars":null}],"song_command":null}"#))
        #expect(answer.intent == Intent(reply: "Disco it is", ops: [Op(.setStyle, style: "disco"), Op(.setTempo, bpm: 122)], songCommand: nil))
        #expect(answer.model == "claude-opus-5-5")
        #expect(answer.usage?.output == 40)
    }

    @Test func `a whole track comes through`() async throws {
        let track = #"{"id":"organ","role":"chords","instrument":"organ","pattern":"sustained","octave":3,"transpose":0,"volume":0.6,"muted":false,"rate":"1/8","humanize":0,"swing":0,"steps":null,"melody_id":null,"lyrics":null,"fx":{"reverb":0.2,"delay":0,"phaser":0,"leslie":0.8,"chorus":0,"distortion":0,"filter":1}}"#
        let answer = try await send(StubAPI.message(text: #"{"reply":"Leslie on the organ","ops":[{"action":"update_track","bpm":null,"key":null,"style":null,"progression":null,"track":\#(track),"track_id":null,"bars":null}],"song_command":null}"#))
        let op = try #require(answer.intent.ops.first)
        #expect(op.track?.fx.leslie == 0.8)
        #expect(op.track?.steps == nil)
        #expect(op.track?.melodyId == nil)
        #expect(op.track?.rate == .eighth)
    }

    @Test func `a song command comes through`() async throws {
        let answer = try await send(StubAPI.message(text: #"{"reply":"Saved","ops":[],"song_command":{"action":"save","name":"Sunset Disco"}}"#))
        #expect(answer.intent.songCommand == SongCommand(.save, name: "Sunset Disco"))
    }

    @Test func `an answer outside the song format is refused`() async {
        await #expect(throws: IntentFailure.notAnIntent) {
            try await send(StubAPI.message(text: #"{"reply":"x","ops":[{"action":"dance","bpm":null,"key":null,"style":null,"progression":null,"track":null,"track_id":null,"bars":null}],"song_command":null}"#))
        }
    }

    @Test func `rejected credentials, rate limits and API errors say so`() async {
        await #expect(throws: IntentFailure.notAuthorized("Claude didn't accept the credentials")) {
            try await send(status: 401, StubAPI.error(type: "authentication_error", message: "invalid x-api-key"))
        }
        await #expect(throws: IntentFailure.rateLimited) {
            try await send(status: 429, StubAPI.error(type: "rate_limit_error", message: "slow down"))
        }
        await #expect(throws: IntentFailure.badRequest("too many unions")) {
            try await send(status: 400, StubAPI.error(type: "invalid_request_error", message: "too many unions"))
        }
        do {
            _ = try await send(status: 500, StubAPI.error(type: "api_error", message: "boom"))
            Issue.record("expected a failure")
        } catch {
            if case .api(let detail) = error {
                #expect(detail.contains("boom"))
            } else {
                Issue.record("got \(error)")
            }
        }
    }

    @Test func `no server is unreachable, not a crash`() async throws {
        let transport = ClaudeTransport(.init(auth: .apiKey("test"), baseURL: URL(string: "http://127.0.0.1:9")!, format: .full))
        await #expect(throws: IntentFailure.self) { try await transport.interpret(request) }
    }
}

@Suite struct ShapeTests {
    @Test func `an answer that leaves out a nullable field is refused, as zod refuses it`() {
        #expect(throws: (any Error).self) { try IntentShape.decode(#"{"reply":"","ops":[]}"#) }
    }

    @Test func `fields that are there are kept, nulls included`() throws {
        let json = #"{"reply":"x","ops":[],"song_command":{"action":"load","name":null}}"#
        let intent = try IntentShape.decode(json)
        #expect(intent.songCommand == SongCommand(.load, name: nil))
    }

    @Test func `the schema builds`() {
        _ = IntentShape.schema
    }
}

@Suite struct OrderedJSONTests {
    struct Sample: Encodable {
        var zebra = "z"
        var apple: Int64 = 3
        var small: UInt8 = 7
        var ratio: Float = 0.5
        var missing: String? = nil
        var list = [1, 2]
    }

    @Test func `keys keep their order, and every number type encodes`() throws {
        #expect(try OrderedJSON.encode(Sample()).text == #"{"zebra":"z","apple":3,"small":7,"ratio":0.5,"list":[1,2]}"#)
    }
}
