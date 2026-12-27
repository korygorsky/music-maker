// Against the real Claude API. Skipped unless LUMORA_LIVE=1. Costs a few cents a run.
//
// Credentials, first match wins (none is ever stored in the app or the repository):
//   LUMORA_LIVE_BEARER  a Console sign-in's access token: LUMORA_LIVE_BEARER=$(ant auth print-credentials --access-token)
//   ANTHROPIC_API_KEY   a Developer API key
// App Attest can't run here: it needs the signed app on real hardware, not `swift test`.
//
// Options:
//   LUMORA_LIVE_MODELS  comma-separated: opus5_5 (default), sonnet5_5, haiku5_5
//   LUMORA_LIVE_ROUNDS  times through the ten commands per model (default 1)
//   LUMORA_LIVE_OUT     write the measurements here as JSON
//   LUMORA_RECORD=1     save the first model's answers, as Claude wrote them, to Tests/LumoraIntentTests/Golden/answers.json

import ClaudeForFoundationModels
import Foundation
import FoundationModels
import LumoraCore
import Testing
@testable import LumoraIntent

enum Live {
    static let env = ProcessInfo.processInfo.environment
    static let enabled = env["LUMORA_LIVE"] == "1"

    static var auth: AuthMode? {
        if let bearer = env["LUMORA_LIVE_BEARER"], !bearer.isEmpty {
            // Straight to api.anthropic.com with the sign-in's token: the package sends the header as given.
            return .proxied(headers: ["Authorization": "Bearer \(bearer)"])
        }
        if let key = env["ANTHROPIC_API_KEY"], !key.isEmpty { return .apiKey(key) }
        return nil
    }

    static let modelsByName: [String: ClaudeModel] = ["opus5_5": .opus5_5, "sonnet5_5": .sonnet5_5, "haiku5_5": .haiku5_5]

    static func models() throws -> [ClaudeModel] {
        try (env["LUMORA_LIVE_MODELS"] ?? "opus5_5").split(separator: ",").map { name in
            let name = name.trimmingCharacters(in: .whitespaces)
            return try #require(modelsByName[name], "LUMORA_LIVE_MODELS: no model called \(name)")
        }
    }

    static var rounds: Int { Int(env["LUMORA_LIVE_ROUNDS"] ?? "") ?? 1 }

    /// Ten typical commands, in the order a session might say them; each is read against the song the last left.
    static let commands = [
        "make it disco",
        "D minor 7 two bars into F major 7 into G",
        "add a funky bassline",
        "give me some organ chords with a Leslie",
        "add a tambourine",
        "a bit faster",
        "add an arpeggiator sparkling on top",
        "make the drums more live",
        "nice",
        "save this as Sunset Disco",
    ]
}

@Suite(.enabled(if: Live.enabled), .serialized)
struct LiveTests {
    struct Measurement: Codable {
        var model: String
        var round: Int
        var sentence: String
        var ms: Double
        var answeredBy: String
        var inputTokens: Int
        var cachedInputTokens: Int
        var outputTokens: Int
        /// Claude wrote until it ran out of tokens.
        var ranAway: Bool
        var ops: Int
        var songCommand: String?
        /// The offline rules found something to do for this sentence.
        var rulesSettled: Bool
        /// ... and the song they'd have left is Claude's.
        var rulesSameSong: Bool
        var reply: String
    }

    struct StreamMeasurement: Codable {
        var sentence: String
        var firstTokenMs: Double?
        var firstOpMs: Double?
        var totalMs: Double
    }

    struct Recording: Codable {
        var transcript: String
        /// Claude's answer as it arrived.
        var answer: String
    }

    @Test func `Claude answers through the package`() async throws {
        let auth = try #require(Live.auth, "set LUMORA_LIVE_BEARER or ANTHROPIC_API_KEY")
        let interpreter = IntentInterpreter(transport: ClaudeTransport(.init(auth: auth, maxTokens: 8000, format: .full)))
        let answer = try await interpreter.check().get()
        #expect(answer.intent.ops.isEmpty)
    }

    @Test func `sentence to intent, timed`() async throws {
        let auth = try #require(Live.auth, "set LUMORA_LIVE_BEARER or ANTHROPIC_API_KEY")
        let models = try Live.models()
        var measurements: [Measurement] = []
        var streams: [StreamMeasurement] = []
        var recorded: [Recording] = []
        var coldStarts: [String: Double] = [:]

        for model in models {
            let transport = ClaudeTransport(.init(model: model, auth: auth, maxTokens: 8000, format: .full))
            // The first call after a quiet spell pays for compiling the schema's grammar and opening the
            // connection; it's reported apart from the ten.
            let cold = ContinuousClock.now
            _ = try await transport.interpret(SpeechContext.empty.request(for: "nice"))
            coldStarts[model.id] = Self.ms(ContinuousClock.now - cold)

            for round in 1...Live.rounds {
                var context = SpeechContext.empty
                for sentence in Live.commands {
                    let started = ContinuousClock.now
                    let (answer, json) = try await transport.respond(to: context.request(for: sentence))
                    let elapsed = Self.ms(ContinuousClock.now - started)

                    let local = LocalContext(takes: [], lastTrackId: nil, library: context.library)
                    let rules = parseLocally(sentence, song: context.song, context: local)
                    let claudeSong = applyOps(context.song, answer.intent.ops, takes: []).song
                    let rulesSong = applyOps(context.song, rules.ops, takes: []).song
                    let output = answer.usage?.output ?? 0
                    let command = answer.intent.songCommand.map { "\($0.action.rawValue) \($0.name ?? "null")" }
                    measurements.append(Measurement(
                        model: model.id,
                        round: round,
                        sentence: sentence,
                        ms: elapsed,
                        answeredBy: answer.model,
                        inputTokens: answer.usage?.input ?? 0,
                        cachedInputTokens: answer.usage?.cachedInput ?? 0,
                        outputTokens: output,
                        ranAway: output >= transport.configuration.maxTokens,
                        ops: answer.intent.ops.count,
                        songCommand: command,
                        rulesSettled: !rules.ops.isEmpty || rules.songCommand != nil,
                        rulesSameSong: rulesSong == claudeSong && rules.songCommand?.action == answer.intent.songCommand?.action,
                        reply: answer.intent.reply
                    ))
                    if model == models.first, round == 1 { recorded.append(Recording(transcript: sentence, answer: json)) }
                    print("[live] \(model.id) r\(round) \(Int(elapsed)) ms  in \(answer.usage?.input ?? 0) (cached \(answer.usage?.cachedInput ?? 0)) out \(output)  “\(sentence)” → \(answer.intent.reply)\(command.map { " [\($0)]" } ?? "")")
                    context.song = claudeSong
                    context.recent.append(Exchange(said: sentence, reply: answer.intent.reply))
                }
            }

            // Streaming: when the first op could be applied, against waiting for the whole answer.
            if model == models.first {
                var context = SpeechContext.empty
                for sentence in Live.commands {
                    let (measurement, intent) = try await Self.streamed(context.request(for: sentence), transport: transport)
                    streams.append(measurement)
                    context.song = applyOps(context.song, intent.ops, takes: []).song
                    context.recent.append(Exchange(said: sentence, reply: intent.reply))
                }
            }
        }

        Self.report(measurements, streams: streams, coldStarts: coldStarts)
        if let out = Live.env["LUMORA_LIVE_OUT"] {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            struct Report: Codable { var coldStartMs: [String: Double]; var measurements: [Measurement]; var streaming: [StreamMeasurement] }
            try encoder.encode(Report(coldStartMs: coldStarts, measurements: measurements, streaming: streams)).write(to: URL(fileURLWithPath: out))
        }
        if Live.env["LUMORA_RECORD"] == "1", !recorded.isEmpty {
            let golden = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("../LumoraIntentTests/Golden/answers.json").standardizedFileURL
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(recorded).write(to: golden)
        }
        #expect(measurements.filter(\.ranAway).isEmpty, "answers that ran to the token limit")
    }

    // MARK: -

    /// The transport's request, streamed: when the first text arrived, when the first op was complete, when it ended.
    static func streamed(_ request: IntentRequest, transport: ClaudeTransport) async throws -> (StreamMeasurement, Intent) {
        let message = try ClaudeTransport.message(for: request)
        let started = ContinuousClock.now
        var firstToken: Double?
        var firstOp: Double?
        var last: GeneratedContent?
        let stream = transport.makeSession().streamResponse(to: message, schema: IntentShape.schema, options: transport.options)
        for try await snapshot in stream {
            let now = ms(ContinuousClock.now - started)
            firstToken = firstToken ?? now
            if firstOp == nil, completeOps(in: snapshot.rawContent) > 0 { firstOp = now }
            last = snapshot.rawContent
        }
        let total = ms(ContinuousClock.now - started)
        let intent = try IntentShape.decode(try #require(last).jsonString)
        print("[stream] first text \(Int(firstToken ?? -1)) ms, first op \(Int(firstOp ?? -1)) ms, done \(Int(total)) ms  “\(request.transcript)”")
        let measurement = StreamMeasurement(sentence: request.transcript, firstTokenMs: firstToken, firstOpMs: firstOp, totalMs: total)
        return (measurement, intent)
    }

    static func completeOps(in content: GeneratedContent) -> Int {
        guard case .structure(let properties, _) = content.kind, let ops = properties["ops"], case .array(let items) = ops.kind else { return 0 }
        return items.filter(\.isComplete).count
    }

    static func ms(_ duration: Duration) -> Double { duration / .milliseconds(1) }

    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return .nan }
        let sorted = values.sorted()
        return sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
    }

    static func report(_ all: [Measurement], streams: [StreamMeasurement], coldStarts: [String: Double]) {
        for model in Set(all.map(\.model)).sorted() {
            let runs = all.filter { $0.model == model }
            guard let slowest = runs.max(by: { $0.ms < $1.ms }) else { continue }
            let cached = runs.map(\.cachedInputTokens).reduce(0, +)
            let input = runs.map(\.inputTokens).reduce(0, +)
            let output = runs.map(\.outputTokens).reduce(0, +)
            print("[summary] \(model): median \(Int(median(runs.map(\.ms)))) ms, slowest \(Int(slowest.ms)) ms (“\(slowest.sentence)”), cold start \(Int(coldStarts[model] ?? 0)) ms, \(cached)/\(input) input tokens from cache, \(output) output tokens, \(runs.filter(\.ranAway).count) ran away")
        }
        if let first = all.first {
            let settled = all.filter { $0.model == first.model && $0.round == 1 }
            print("[summary] rules settle \(settled.filter(\.rulesSettled).count)/\(settled.count), same song as Claude \(settled.filter(\.rulesSameSong).count)")
        }
        if !streams.isEmpty {
            print("[summary] streaming: median first op \(Int(median(streams.compactMap(\.firstOpMs)))) ms vs median whole answer \(Int(median(streams.map(\.totalMs)))) ms")
        }
    }
}
