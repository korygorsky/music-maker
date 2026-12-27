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

    @Test func `an answer with nothing in it, to a sentence the rules can read, is asked for once more`() async {
        // Claude now and then answers a request with nothing; asked again it answers.
        let flaky = ReplayTransport(["make it disco": .answers([.reply(""), disco])])
        let result = await IntentInterpreter(transport: flaky).interpret("make it disco", context: context)
        #expect(result.intent == disco && result.answeredByClaude && flaky.requests.count == 2)

        // Nothing twice is Claude's answer: it isn't asked a third time, and the rules' reading isn't used.
        let twice = ReplayTransport(otherwise: .answer(.reply("")))
        let nothing = await IntentInterpreter(transport: twice).interpret("make it disco", context: context)
        #expect(nothing.intent.saysNothing && nothing.answeredByClaude && twice.requests.count == 2)

        // When the second ask fails, the rules' reading is used, and says why.
        let once = ReplayTransport(["make it disco": .answers([.reply("")])], otherwise: .failure(.rateLimited))
        let fallen = await IntentInterpreter(transport: once).interpret("make it disco", context: context)
        #expect(once.requests.count == 2 && !fallen.answeredByClaude && fallen.problem == IntentFailure.rateLimited.message)
        #expect(fallen.intent.ops.contains { $0.action == .setStyle })

        // The second ask has what is left of the one wait, not a wait of its own.
        let slow = ReplayTransport(["make it disco": .answers([.reply("")])], otherwise: .slow(.seconds(30), disco))
        let started = ContinuousClock.now
        let late = await IntentInterpreter(transport: slow, timeout: .milliseconds(200)).interpret("make it disco", context: context)
        #expect(late.problem == "Claude took too long" && ContinuousClock.now - started < .seconds(5))
    }

    @Test func `nothing is an answer when the rules see nothing to do either, or when there's a word of reply`() async {
        // "nice" is answered with nothing, rightly: one ask.
        let quiet = ReplayTransport(otherwise: .answer(.reply("")))
        let nice = await IntentInterpreter(transport: quiet).interpret("nice", context: context)
        #expect(nice.intent.saysNothing && nice.answeredByClaude && quiet.requests.count == 1)

        // A reply alone is an answer, and so is a song command, whatever the rules make of the sentence.
        for answer in [Intent.reply("Already disco"), Intent(reply: "", ops: [], songCommand: SongCommand(.undo, name: nil))] {
            let said = ReplayTransport(otherwise: .answer(answer))
            let result = await IntentInterpreter(transport: said).interpret("make it disco", context: context)
            #expect(result.intent == answer && said.requests.count == 1)
        }
    }

    @Test func `what Claude's answer had that couldn't be used comes back with it`() async throws {
        let api = try await StubAPI(response: StubAPI.message(text: #"{"reply":"Wobbly","ops":[{"do":"set","on":"gong","set":[{"field":"volume","to":"0.5"}],"chords":[],"sections":[]}],"command":{"do":"none","name":""}}"#))
        defer { api.stop() }
        let configuration = ClaudeTransport.Configuration(auth: .apiKey("test"), baseURL: api.baseURL)
        let result = await IntentInterpreter(transport: ClaudeTransport(configuration)).interpret("turn the gong down", context: context)
        #expect(result.answeredByClaude && result.intent.ops.isEmpty && result.notes == ["no part called gong"])
        // What the app asks with is the default: compact, cut off at 2,000 tokens, and for the app a shared cache.
        #expect(configuration.format == .compact && configuration.maxTokens == 2000)
        #expect(ClaudeTransport.Configuration.appAttest(clientID: "x").cache == .shared(renews: true))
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
            let transport = ClaudeTransport(.init(auth: .apiKey("test"), baseURL: api.baseURL, format: .full))
            let result = await IntentInterpreter(transport: transport).interpret(recorded.transcript, context: context)
            #expect(result.answeredByClaude, "“\(recorded.transcript)”: \(result.problem ?? "")")
        }
    }
}
