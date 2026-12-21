import Foundation
import LumoraCore
import Testing
@testable import LumoraIntent

/// src/intent/client.ts: Claude's answer when there is one, the offline rules (and why) when there isn't.
@Suite struct InterpreterTests {
    private let context = SpeechContext(song: .empty(), takes: [], recent: [], lastTrackId: nil, library: LibraryView(current: "Untitled", saved: []))
    private let disco = Intent.reply("Disco it is", [Op(.setStyle, style: "disco"), Op(.setTempo, bpm: 122)])

    @Test func `Claude's answer is used when there is one`() async {
        let transport = ReplayTransport(["make it disco": .answer(disco)])
        let result = await IntentInterpreter(transport: transport).interpret("make it disco", context: context)
        #expect(result.answeredByClaude)
        #expect(result.intent == disco)
        #expect(result.model == "claude-opus-5-5")
        #expect(result.problem == nil)
        #expect(result.via.hasPrefix("claude-opus-5-5 · "))
    }

    @Test func `when Claude can't answer, the offline rules do, and say why`() async {
        let transport = ReplayTransport(otherwise: .failure(.unreachable("The Internet connection appears to be offline.")))
        let result = await IntentInterpreter(transport: transport).interpret("make it disco", context: context)
        #expect(result.answeredByClaude == false)
        #expect(result.via == "offline rules")
        #expect(result.problem == "The Internet connection appears to be offline.")
        #expect(result.intent == parseLocally("make it disco", song: .empty(), context: LocalContext(takes: [], lastTrackId: nil, library: context.library)))
        #expect(result.intent.ops.contains { $0.action == .setStyle && $0.style == "disco" })
    }

    @Test func `a slow answer is given up on`() async {
        let transport = ReplayTransport(otherwise: .slow(.seconds(30), disco))
        let started = ContinuousClock.now
        let result = await IntentInterpreter(transport: transport, timeout: .milliseconds(50)).interpret("make it disco", context: context)
        #expect(result.answeredByClaude == false)
        #expect(result.problem == "Claude took too long")
        #expect(ContinuousClock.now - started < .seconds(5))
    }

    @Test func `rules first: what the rules know never waits for Claude`() async {
        let transport = ReplayTransport(otherwise: .answer(disco))
        let result = await IntentInterpreter(transport: transport, order: .rulesFirst).interpret("make it disco", context: context)
        #expect(result.answeredByClaude == false)
        #expect(result.problem == nil)
        #expect(transport.requests.isEmpty)
    }

    @Test func `rules first: what the rules find nothing in goes to Claude`() async {
        let organ = Intent.reply("Leslie on the organ")
        let transport = ReplayTransport(["give it that churchy wobble": .answer(organ)])
        let result = await IntentInterpreter(transport: transport, order: .rulesFirst).interpret("give it that churchy wobble", context: context)
        #expect(result.answeredByClaude)
        #expect(result.intent == organ)
    }

    @Test func `rules first: a song command counts as settled`() async {
        let transport = ReplayTransport(otherwise: .answer(disco))
        let result = await IntentInterpreter(transport: transport, order: .rulesFirst).interpret("new song", context: context)
        #expect(result.intent.songCommand?.action == .new)
        #expect(transport.requests.isEmpty)
    }

    @Test func `check sends one tiny request`() async {
        let transport = ReplayTransport(["nice": .answer(.reply(""))])
        let result = await IntentInterpreter(transport: transport).check()
        #expect((try? result.get())?.model == "claude-opus-5-5")
        #expect(transport.requests.map(\.transcript) == ["nice"])
        #expect(transport.requests.first?.song.tracks.isEmpty == true)
    }

    @Test func `Claude's recorded answers read as intents, through the real transport`() async throws {
        let answers = try RecordedAnswer.all()
        try #require(answers.count == 10, "Golden/answers.json: run the live tests with LUMORA_RECORD=1")
        for recorded in answers {
            let api = try await StubAPI(response: StubAPI.message(text: recorded.answer))
            defer { api.stop() }
            let transport = ClaudeTransport(.init(auth: .apiKey("test"), baseURL: api.baseURL))
            let result = await IntentInterpreter(transport: transport).interpret(recorded.transcript, context: context)
            #expect(result.answeredByClaude, "“\(recorded.transcript)”: \(result.problem ?? "")")
        }
    }
}
