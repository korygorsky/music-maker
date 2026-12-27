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
    /// What in the answer couldn't be used and was left out.
    public var notes: [String]

    public init(intent: Intent?, problem: String? = nil, usage: TokenUsage? = nil, notes: [String] = []) {
        self.notes = notes
        self.intent = intent
        self.problem = problem
        self.usage = usage
    }
}

public typealias Answerer = @Sendable (_ sentence: String, _ context: SpeechContext) async -> EvalAnswer

public enum Answerers {
    /// The offline rules.
    public static let rules: Answerer = { sentence, context in
        let local = LocalContext(takes: context.takes, lastTrackId: context.pointedPart ?? context.lastTrackId, library: context.library)
        return EvalAnswer(intent: parseLocally(sentence, song: context.song, context: local))
    }

    /// Claude alone: a failure is a failed round, not a fall back to the rules.
    public static func claude(_ transport: any IntentTransport) -> Answerer {
        { sentence, context in
            do {
                let answer = try await transport.interpret(context.request(for: sentence))
                return EvalAnswer(intent: answer.intent, usage: answer.usage, notes: answer.notes)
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

    /// What a call that failed is taken to have cost: it may have been answered and paid for before it failed,
    /// and its token counts are lost with it.
    public var failedCall: Double { cost(TokenUsage(input: 12_000, cachedInput: 0, output: 2_000)) }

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
        public var inputTokens: Int
        public var cachedInputTokens: Int
        public var outputTokens: Int
        /// USD, counted high.
        public var cost: Double
        /// The answer itself, so a saved report can be scored again after a check changes without paying twice.
        public var answer: Intent?
        /// What in the answer couldn't be used and was left out; nil in reports saved before this was kept.
        public var notes: [String]?

        public init(passed: Bool, failed: [String], problem: String?, ms: Double, inputTokens: Int, cachedInputTokens: Int, outputTokens: Int, cost: Double, answer: Intent?, notes: [String]? = nil) {
            self.notes = notes
            self.passed = passed
            self.failed = failed
            self.problem = problem
            self.ms = ms
            self.inputTokens = inputTokens
            self.cachedInputTokens = cachedInputTokens
            self.outputTokens = outputTokens
            self.cost = cost
            self.answer = answer
        }

        public var reply: String { answer?.reply ?? "" }
        /// The edits in a few words: "update_track bass".
        public var ops: [String] {
            guard let answer else { return [] }
            return answer.ops.map { op in [op.action.rawValue, op.track?.id ?? op.trackId].compactMap { $0 }.joined(separator: " ") }
                + (answer.songCommand.map { ["\($0.action.rawValue) \($0.name ?? "")"] } ?? [])
        }
    }

    public struct CaseResult: Codable, Sendable {
        public var id: String
        public var group: String
        public var held: Bool
        public var say: String
        public var rounds: [Round]

        public init(id: String, group: String, held: Bool, say: String, rounds: [Round]) {
            self.id = id
            self.group = group
            self.held = held
            self.say = say
            self.rounds = rounds
        }

        /// Passed in most of its rounds.
        public var passed: Bool { rounds.count(where: \.passed) * 2 > rounds.count }
    }

    public struct Tally: Codable, Sendable, Equatable {
        public var passed: Int
        public var total: Int
    }

    public var answeredBy: String
    public var rounds: Int
    public var cases: [CaseResult]
    /// The run stopped early because the next call might have gone over the cap.
    public var stoppedAtCap: Bool

    public init(answeredBy: String, rounds: Int, cases: [CaseResult], stoppedAtCap: Bool) {
        self.answeredBy = answeredBy
        self.rounds = rounds
        self.cases = cases
        self.stoppedAtCap = stoppedAtCap
    }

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
    private var allRounds: [Round] { cases.flatMap(\.rounds) }
    public var calls: Int { allRounds.count }
    /// Rounds with no answer at all: no network, a refusal, a sign-in that ran out.
    public var unanswered: Int { allRounds.count(where: { $0.problem != nil }) }
    /// Every case was asked and answered every round: the only kind of run a baseline may be kept from.
    public var complete: Bool { !stoppedAtCap && unanswered == 0 }
    public var cost: Double { allRounds.reduce(0) { $0 + $1.cost } }
    public var outputTokens: Int { allRounds.reduce(0) { $0 + $1.outputTokens } }
    public var inputTokens: Int { allRounds.reduce(0) { $0 + $1.inputTokens } }
    public var cachedInputTokens: Int { allRounds.reduce(0) { $0 + $1.cachedInputTokens } }

    private var times: [Double] { allRounds.filter { $0.problem == nil }.map(\.ms).sorted() }
    public var medianMs: Double { times.isEmpty ? 0 : times[times.count / 2] }
    public var slowestMs: Double { times.last ?? 0 }

    /// The same answers, checked again against the set as it is now. Cases no longer in the set are dropped.
    public func rescored(with set: EvalSet) -> EvalReport {
        var again = self
        again.cases = cases.compactMap { result in
            guard let c = set.cases.first(where: { $0.id == result.id }) else { return nil }
            var result = result
            result.group = c.group
            result.held = c.held
            for i in result.rounds.indices {
                guard let answer = result.rounds[i].answer else { continue }
                result.rounds[i].failed = c.failing(answer, in: set)
                result.rounds[i].passed = result.rounds[i].failed.isEmpty
            }
            return result
        }
        return again
    }
}

extension EvalCase {
    /// The checks an answer doesn't meet, as written.
    func failing(_ answer: Intent, in set: EvalSet) -> [String] {
        let outcome = Outcome(before: set.context(for: self).song, intent: answer)
        return checks.filter { !$0.passes(outcome) }.map(\.description)
    }
}

public enum EvalRunner {
    /// Says every case's sentence `rounds` times. A case passes when most of its rounds do.
    /// - Parameters:
    ///   - price: what the answers cost, to stop before `cap` (USD) is passed; nil for answers that cost nothing.
    ///   - afterEach: called after each round, before the next is asked: where spending is written down.
    public static func run(
        _ set: EvalSet, cases: [EvalCase]? = nil, answeredBy name: String, rounds: Int = 1, price: Price? = nil, cap: Double = .infinity,
        answer: Answerer, afterEach: ((EvalCase, EvalReport.Round) throws -> Void)? = nil
    ) async rethrows -> EvalReport {
        var report = EvalReport(answeredBy: name, rounds: rounds, cases: [], stoppedAtCap: false)
        var spent = 0.0, dearest = price?.failedCall ?? 0
        let clock = ContinuousClock()
        for c in cases ?? set.cases {
            var result = EvalReport.CaseResult(id: c.id, group: c.group, held: c.held, say: c.say, rounds: [])
            for _ in 0..<rounds {
                // Leave room for a call as dear as the dearest so far.
                guard spent + dearest <= cap else {
                    report.stoppedAtCap = true
                    if !result.rounds.isEmpty { report.cases.append(result) }
                    return report
                }
                let context = set.context(for: c)
                let started = clock.now
                let answered = await answer(c.say, context)
                let elapsed = clock.now - started
                var cost = 0.0
                if let price { cost = answered.usage.map(price.cost) ?? price.failedCall }
                spent += cost
                dearest = max(dearest, cost)
                let failed = answered.intent.map { c.failing($0, in: set) } ?? []
                let round = EvalReport.Round(
                    passed: answered.intent != nil && failed.isEmpty, failed: failed, problem: answered.problem,
                    ms: Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15,
                    inputTokens: answered.usage?.input ?? 0, cachedInputTokens: answered.usage?.cachedInput ?? 0,
                    outputTokens: answered.usage?.output ?? 0, cost: cost, answer: answered.intent, notes: answered.notes
                )
                result.rounds.append(round)
                try afterEach?(c, round)
            }
            report.cases.append(result)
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

    public enum Verdict: Equatable, Sendable {
        /// Nothing was kept for whoever answered, so there's nothing to hold the run to.
        case noBaseline
        /// Not every case was answered every round: not comparable.
        case incomplete
        case held
        case fell([String])
    }

    /// Holds a whole-set run to the baseline. A group may be `slack` cases below it, and the total `slack`
    /// below the kept total: so the rules, which answer the same every time, get 0, and Claude gets 1.
    public func verdict(on report: EvalReport, slack: Int) -> Verdict {
        guard let kept = passed[report.answeredBy] else { return .noBaseline }
        guard report.complete else { return .incomplete }
        var lines: [String] = []
        let now = Dictionary(uniqueKeysWithValues: report.groups.map { ($0.name, $0.tally) })
        for (group, was) in kept.sorted(by: { $0.key < $1.key }) {
            guard let tally = now[group] else { lines.append("\(group): no cases were run, the baseline is \(was)"); continue }
            if tally.passed < was - slack { lines.append("\(group): \(tally.passed) of \(tally.total) passed, the baseline is \(was)") }
        }
        let total = kept.values.reduce(0, +)
        if report.passed < total - slack { lines.append("in all: \(report.passed) passed, the baseline is \(total)") }
        return lines.isEmpty ? .held : .fell(lines)
    }

    /// Keeps a run's counts. Refuses a run that isn't whole.
    public mutating func keep(_ report: EvalReport) throws(CheckError) {
        guard report.complete else {
            throw CheckError(description: "\(report.answeredBy): not kept, the run \(report.stoppedAtCap ? "stopped at its cap" : "had \(report.unanswered) rounds with no answer")")
        }
        passed[report.answeredBy] = Dictionary(uniqueKeysWithValues: report.groups.map { ($0.name, $0.tally.passed) })
    }
}

/// What has been spent asking Claude, one line a call, in one file for every checkout on this Mac: the budget is
/// one sum, whichever branch spends it.
public struct SpendLedger: Sendable {
    public struct Line: Codable, Sendable {
        public var day: String
        public var model: String
        public var usd: Double
        public var why: String

        public init(day: String, model: String, usd: Double, why: String) {
            self.day = day
            self.model = model
            self.usd = usd
            self.why = why
        }
    }

    public let file: URL

    public init(file: URL) { self.file = file }

    public static var shared: SpendLedger {
        SpendLedger(file: URL.applicationSupportDirectory.appending(path: "LumoraDev/eval-spend.jsonl"))
    }

    /// Throws on a line that can't be read: a ledger that can't be added up counts as full, not as empty.
    public func total() throws -> Double {
        guard FileManager.default.fileExists(atPath: file.path) else { return 0 }
        return try String(contentsOf: file, encoding: .utf8).split(separator: "\n").reduce(0) { sum, line in
            guard let read = try? JSONDecoder().decode(Line.self, from: Data(line.utf8)) else {
                throw CheckError(description: "\(file.path) has a line that can't be read: \(line.prefix(80))")
            }
            return sum + read.usd
        }
    }

    public func add(_ line: Line) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: file.path) { try Data().write(to: file) }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: JSONEncoder().encode(line) + Data("\n".utf8))
    }
}
