// Running the test set against something that answers sentences (the offline rules, or Claude through a
// transport), and adding up what came of it.

import Foundation
import LumoraCore
import LumoraIntent

/// One answer to one sentence.
public struct EvalAnswer: Sendable {
    public var intent: Intent?
    /// Why there was no answer.
    public var problem: String?
    public var usage: TokenUsage?

    public init(intent: Intent?, problem: String? = nil, usage: TokenUsage? = nil) {
        self.intent = intent
        self.problem = problem
        self.usage = usage
    }
}

public typealias Answerer = @Sendable (_ sentence: String, _ context: SpeechContext) async -> EvalAnswer

public enum Answerers {
    /// The offline rules.
    public static let rules: Answerer = { sentence, context in
        let local = LocalContext(takes: context.takes, lastTrackId: context.lastTrackId, library: context.library)
        return EvalAnswer(intent: parseLocally(sentence, song: context.song, context: local))
    }

    /// Claude alone: a failure is a failed round, not a fall back to the rules.
    public static func claude(_ transport: any IntentTransport) -> Answerer {
        { sentence, context in
            do {
                let answer = try await transport.interpret(context.request(for: sentence))
                return EvalAnswer(intent: answer.intent, usage: answer.usage)
            } catch {
                return EvalAnswer(intent: nil, problem: (error as? IntentFailure)?.message ?? "\(error)")
            }
        }
    }
}

/// USD per million tokens.
public struct Price: Sendable, Codable {
    public var input: Double
    public var cachedInput: Double
    public var output: Double

    public init(input: Double, cachedInput: Double, output: Double) {
        self.input = input
        self.cachedInput = cachedInput
        self.output = output
    }

    /// From platform.claude.com/docs/en/about-claude/pricing, read 2026-12-26. Input that wasn't read from the
    /// cache is charged here at the cache-write rate, the dearest it can be, so the total never reads low.
    public static let byModel: [String: Price] = [
        "claude-opus-5-5": Price(input: 5, cachedInput: 0.20, output: 20),
        "claude-sonnet-5-5": Price(input: 2.50, cachedInput: 0.10, output: 10),
        "claude-haiku-5-5": Price(input: 0.125, cachedInput: 0.01, output: 0.50),
    ]

    public func cost(_ usage: TokenUsage) -> Double {
        (Double(usage.input - usage.cachedInput) * input + Double(usage.cachedInput) * cachedInput + Double(usage.output) * output) / 1_000_000
    }
}

public struct EvalReport: Codable, Sendable {
    public struct Round: Codable, Sendable {
        public var passed: Bool
        /// The checks that didn't hold, as written.
        public var failed: [String]
        public var problem: String?
        public var ms: Double
        public var reply: String
        public var ops: [String]
        public var inputTokens: Int
        public var cachedInputTokens: Int
        public var outputTokens: Int
        /// The answer itself, so a saved report can be scored again after a check changes, without paying twice.
        public var answer: Intent?
    }

    public struct CaseResult: Codable, Sendable {
        public var id: String
        public var group: String
        public var held: Bool
        public var say: String
        public var rounds: [Round]
        /// Passed in most of its rounds.
        public var passed: Bool
    }

    public struct Tally: Codable, Sendable, Equatable {
        public var passed: Int
        public var total: Int
    }

    public var answeredBy: String
    public var rounds: Int
    public var cases: [CaseResult]
    public var cost: Double
    /// The run stopped early because the next call might have gone over the cap.
    public var stoppedAtCap: Bool

    public var groups: [(name: String, tally: Tally)] {
        var order: [String] = []
        var tallies: [String: Tally] = [:]
        for c in cases {
            if tallies[c.group] == nil { order.append(c.group) }
            tallies[c.group, default: Tally(passed: 0, total: 0)].total += 1
            if c.passed { tallies[c.group]!.passed += 1 }
        }
        return order.map { ($0, tallies[$0]!) }
    }

    public var passed: Int { cases.count(where: \.passed) }

    private var times: [Double] { cases.flatMap { $0.rounds.filter { $0.problem == nil }.map(\.ms) }.sorted() }
    public var medianMs: Double { times.isEmpty ? 0 : times[times.count / 2] }
    public var slowestMs: Double { times.last ?? 0 }
    public var outputTokens: Int { cases.reduce(0) { $0 + $1.rounds.reduce(0) { $0 + $1.outputTokens } } }
    public var inputTokens: Int { cases.reduce(0) { $0 + $1.rounds.reduce(0) { $0 + $1.inputTokens } } }
}

public enum EvalRunner {
    /// Says every case's sentence `rounds` times. A case passes when most of its rounds do.
    /// - Parameters:
    ///   - price: what the answers cost, to stop before `cap` (USD) is passed; nil for answers that cost nothing.
    ///   - progress: called after each round.
    public static func run(
        _ set: EvalSet, cases: [EvalCase]? = nil, answeredBy name: String, rounds: Int = 1, price: Price? = nil, cap: Double = .infinity,
        answer: Answerer, progress: (@Sendable (EvalCase, EvalReport.Round) -> Void)? = nil
    ) async -> EvalReport {
        var report = EvalReport(answeredBy: name, rounds: rounds, cases: [], cost: 0, stoppedAtCap: false)
        var dearest = 0.0
        let clock = ContinuousClock()
        for c in cases ?? set.cases {
            var results: [EvalReport.Round] = []
            for _ in 0..<rounds {
                // Leave room for a call as dear as the dearest so far, twice over.
                guard report.cost + 2 * dearest <= cap else {
                    report.stoppedAtCap = true
                    return report
                }
                let context = set.context(for: c)
                let started = clock.now
                let answered = await answer(c.say, context)
                let ms = Double((clock.now - started).components.attoseconds) / 1e15 + Double((clock.now - started).components.seconds) * 1000
                var round = EvalReport.Round(
                    passed: false, failed: [], problem: answered.problem, ms: ms, reply: answered.intent?.reply ?? "", ops: [],
                    inputTokens: answered.usage?.input ?? 0, cachedInputTokens: answered.usage?.cachedInput ?? 0, outputTokens: answered.usage?.output ?? 0, answer: answered.intent
                )
                if let intent = answered.intent {
                    let outcome = Outcome(before: context.song, intent: intent)
                    round.failed = c.checks.filter { !$0.passes(outcome) }.map(\.description)
                    round.passed = round.failed.isEmpty
                    round.ops = intent.ops.map { op in [op.action.rawValue, op.track?.id ?? op.trackId].compactMap { $0 }.joined(separator: " ") }
                        + (intent.songCommand.map { ["\($0.action.rawValue) \($0.name ?? "")"] } ?? [])
                }
                if let price, let usage = answered.usage {
                    let cost = price.cost(usage)
                    report.cost += cost
                    dearest = max(dearest, cost)
                }
                progress?(c, round)
                results.append(round)
            }
            report.cases.append(.init(id: c.id, group: c.group, held: c.held, say: c.say, rounds: results, passed: results.count(where: \.passed) * 2 > results.count))
        }
        return report
    }
}

/// The pass counts a change is held to, by who answered and then by group.
public struct EvalBaseline: Codable, Sendable, Equatable {
    public var passed: [String: [String: Int]]

    public init(passed: [String: [String: Int]] = [:]) { self.passed = passed }

    public static func bundled() throws -> EvalBaseline {
        guard let url = Bundle.module.url(forResource: "baseline", withExtension: "json", subdirectory: "Resources") else { throw CheckError(description: "baseline.json is not in the bundle") }
        return try JSONDecoder().decode(EvalBaseline.self, from: Data(contentsOf: url))
    }

    /// The groups that did worse than the baseline allows: more than `slack` cases below it.
    public func fallen(_ report: EvalReport, slack: Int) -> [String] {
        guard let kept = passed[report.answeredBy] else { return [] }
        return report.groups.compactMap { group in
            guard let was = kept[group.name], group.tally.passed < was - slack else { return nil }
            return "\(group.name): \(group.tally.passed) of \(group.tally.total) passed, the baseline is \(was)"
        }
    }
}
