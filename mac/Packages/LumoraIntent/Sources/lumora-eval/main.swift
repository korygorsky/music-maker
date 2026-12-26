// Runs the test set and says how it went.
//   swift run lumora-eval                          the offline rules: free, no network
//   swift run lumora-eval --models opus5_5         Claude; needs LUMORA_LIVE_BEARER or ANTHROPIC_API_KEY
//       [--rounds 3] [--cap 4.00] [--group feelings] [--case feel-01] [--out report.json] [--show-held]
//   swift run lumora-eval --keep-baseline          also writes the pass counts into Resources/baseline.json
//   swift run lumora-eval --kory [--models opus5_5] says the sentences in Resources/kory.txt and prints what each did
//   swift run lumora-eval song "make it disco" "bring in a bass line"     prints the song those sentences make,
//                                                                         to paste into cases.json as a start
// Every Claude run is added to eval-spend.jsonl beside Package.swift, and a run that could take the total past
// --budget (20 USD unless given) doesn't start.
import ClaudeForFoundationModels
import Foundation
import LumoraCore
import LumoraEvals
import LumoraIntent

struct Usage: Error, CustomStringConvertible { var description: String }

let package = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let ledger = package.appending(path: "eval-spend.jsonl")
let baselineFile = package.appending(path: "Sources/LumoraEvals/Resources/baseline.json")
let models: [String: ClaudeModel] = ["opus5_5": .opus5_5, "sonnet5_5": .sonnet5_5, "haiku5_5": .haiku5_5]

struct Spend: Codable {
    var day: String
    var model: String
    var calls: Int
    var inputTokens: Int
    var outputTokens: Int
    var usd: Double
    var why: String
}

func spentSoFar() -> Double {
    guard let text = try? String(contentsOf: ledger, encoding: .utf8) else { return 0 }
    return text.split(separator: "\n").compactMap { try? JSONDecoder().decode(Spend.self, from: Data($0.utf8)) }.reduce(0) { $0 + $1.usd }
}

func note(_ spend: Spend) throws {
    let line = String(decoding: try JSONEncoder().encode(spend), as: UTF8.self) + "\n"
    let all = ((try? String(contentsOf: ledger, encoding: .utf8)) ?? "") + line
    try all.write(to: ledger, atomically: true, encoding: .utf8)
}

func printSong(_ sentences: [String]) throws {
    var song = Song.empty()
    for sentence in sentences {
        let intent = parseLocally(sentence, song: song, context: LocalContext(takes: [], lastTrackId: nil, library: LibraryView(current: "", saved: [])))
        guard !intent.ops.isEmpty else { throw Usage(description: "the offline rules found nothing to do for “\(sentence)”") }
        song = applyOps(song, intent.ops, takes: []).song
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    print(String(decoding: try encoder.encode(song), as: UTF8.self))
}

func show(_ report: EvalReport, showHeld: Bool) {
    print("\n\(report.answeredBy): \(report.passed) of \(report.cases.count) cases passed\(report.rounds > 1 ? " (most of \(report.rounds) rounds)" : "")")
    for group in report.groups { print("  \(group.name.padding(toLength: 12, withPad: " ", startingAt: 0)) \(group.tally.passed)/\(group.tally.total)") }
    let failed = report.cases.filter { !$0.passed }
    for c in failed where showHeld || !c.held {
        print("  ✗ \(c.id) “\(c.say)”")
        for (i, round) in c.rounds.enumerated() where !round.passed {
            print("      round \(i + 1): \(round.problem ?? round.failed.joined(separator: "; "))  ← \(round.ops.joined(separator: ", ")) “\(round.reply)”")
        }
    }
    let held = report.cases.filter(\.held)
    if !held.isEmpty, !showHeld { print("  held out: \(held.count(where: \.passed)) of \(held.count) passed (not listed; --show-held lists them)") }
    if report.inputTokens > 0 {
        print(String(format: "  median %.0f ms, slowest %.0f ms · %d tokens in, %d out · $%.2f", report.medianMs, report.slowestMs, report.inputTokens, report.outputTokens, report.cost))
    }
    if report.stoppedAtCap { print("  stopped early at the spending cap: \(report.cases.count) cases were run") }
}

func run() async throws {
    var arguments = Array(CommandLine.arguments.dropFirst())[...]
    if arguments.first == "song" { return try printSong(Array(arguments.dropFirst())) }

    var modelNames: [String] = [], rounds = 1, cap = 4.0, budget = 20.0, group: String?, only: String?, out: String?
    var showHeld = false, keepBaseline = false, kory = false, why = "a run"
    func value(_ flag: String) throws -> String {
        guard let next = arguments.popFirst() else { throw Usage(description: "\(flag) needs a value") }
        return next
    }
    func number(_ flag: String) throws -> Double {
        guard let n = Double(try value(flag)), n > 0 else { throw Usage(description: "\(flag) needs a number above 0") }
        return n
    }
    while let argument = arguments.popFirst() {
        switch argument {
        case "--models": modelNames = try value(argument).split(separator: ",").map(String.init)
        case "--rounds": rounds = Int(try number(argument))
        case "--cap": cap = try number(argument)
        case "--budget": budget = try number(argument)
        case "--group": group = try value(argument)
        case "--case": only = try value(argument)
        case "--out": out = try value(argument)
        case "--why": why = try value(argument)
        case "--show-held": showHeld = true
        case "--kory": kory = true
        case "--keep-baseline": keepBaseline = true
        default: throw Usage(description: "don't know what to do with \(argument)")
        }
    }

    var set = try EvalSet.bundled()
    if kory {
        // Unscored: each sentence only has to be answered, and what it did is printed to read.
        set.cases = try set.korysSentences()
        guard !set.cases.isEmpty else { throw Usage(description: "kory.txt has no sentences yet") }
        showHeld = true
    }
    let cases = set.cases.filter { (group == nil || $0.group == group) && (only == nil || $0.id == only) }
    guard !cases.isEmpty else { throw Usage(description: "no case matches; the groups are \(set.groups.joined(separator: ", "))") }
    var reports: [EvalReport] = []

    if modelNames.isEmpty {
        reports.append(await EvalRunner.run(set, cases: cases, answeredBy: "rules", answer: Answerers.rules))
    } else {
        let env = ProcessInfo.processInfo.environment
        let auth: AuthMode
        if let bearer = env["LUMORA_LIVE_BEARER"], !bearer.isEmpty {
            auth = .proxied(headers: ["Authorization": "Bearer \(bearer)"])
        } else if let key = env["ANTHROPIC_API_KEY"], !key.isEmpty {
            auth = .apiKey(key)
        } else {
            throw Usage(description: "set LUMORA_LIVE_BEARER or ANTHROPIC_API_KEY to ask Claude")
        }
        for name in modelNames {
            guard let model = models[name], let price = Price.byModel[model.id] else { throw Usage(description: "no model called \(name): \(models.keys.sorted().joined(separator: ", "))") }
            let spent = spentSoFar()
            guard spent + cap <= budget else {
                throw Usage(description: String(format: "$%.2f of the $%.2f budget is spent; a run capped at $%.2f doesn't fit. Lower --cap.", spent, budget, cap))
            }
            let transport = ClaudeTransport(.init(model: model, auth: auth))
            let report = await EvalRunner.run(set, cases: cases, answeredBy: model.id, rounds: rounds, price: price, cap: cap, answer: Answerers.claude(transport)) { c, round in
                FileHandle.standardError.write(Data("\(round.passed ? "✓" : "✗") \(c.held ? "(held)" : c.id) \(Int(round.ms)) ms\n".utf8))
            }
            let calls = report.cases.reduce(0) { $0 + $1.rounds.count }
            try note(Spend(day: Date.now.formatted(.iso8601.year().month().day()), model: model.id, calls: calls, inputTokens: report.inputTokens, outputTokens: report.outputTokens, usd: report.cost, why: why))
            reports.append(report)
        }
    }

    for report in reports {
        if kory {
            for c in report.cases { for round in c.rounds { print("“\(c.say)” → \(round.problem ?? round.ops.joined(separator: ", "))  “\(round.reply)”") } }
        } else {
            show(report, showHeld: showHeld)
        }
    }
    if !modelNames.isEmpty { print(String(format: "\nspent on the test set so far: $%.2f of $%.2f", spentSoFar(), budget)) }

    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    if let out { try encoder.encode(reports).write(to: URL(filePath: out)) }

    var baseline = (try? JSONDecoder().decode(EvalBaseline.self, from: Data(contentsOf: baselineFile))) ?? EvalBaseline(passed: [:])
    if keepBaseline {
        guard group == nil, only == nil, !kory else { throw Usage(description: "--keep-baseline needs the whole set, not one group or case") }
        for report in reports where !report.stoppedAtCap { baseline.passed[report.answeredBy] = Dictionary(uniqueKeysWithValues: report.groups.map { ($0.name, $0.tally.passed) }) }
        try (encoder.encode(baseline) + Data("\n".utf8)).write(to: baselineFile)
        print("baseline kept in \(baselineFile.path)")
    } else if group == nil, only == nil, !kory {
        // The rules give the same answer every time, so they may not fall at all; Claude may by one case.
        let fallen = reports.flatMap { report in baseline.fallen(report, slack: report.answeredBy == "rules" ? 0 : 1).map { "\(report.answeredBy) \($0)" } }
        if !fallen.isEmpty {
            print("\nbelow the baseline:")
            for line in fallen { print("  \(line)") }
            exit(1)
        }
    }
}

do {
    try await run()
} catch let usage as Usage {
    FileHandle.standardError.write(Data("lumora-eval: \(usage)\n".utf8))
    exit(64)
} catch {
    FileHandle.standardError.write(Data("lumora-eval: \(error)\n".utf8))
    exit(1)
}
