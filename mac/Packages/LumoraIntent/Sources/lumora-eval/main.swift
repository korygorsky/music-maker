// Runs the test set and says how it went.
//   swift run lumora-eval                          the offline rules: free, no network
//   swift run lumora-eval --models opus5_5         Claude; needs LUMORA_LIVE_BEARER or ANTHROPIC_API_KEY
//       [--format full] [--warm] [--rounds 3] [--cap 4.00] [--group feelings] [--case feel-01] [--out report.json] [--show-held]
//   swift run lumora-eval --keep-baseline          also writes the pass counts into Resources/baseline.json
//   swift run lumora-eval --rescore report.json    checks a saved run's answers again; asks nobody, costs nothing
//   swift run lumora-eval --kory [--models opus5_5] says the sentences in Resources/kory.txt and prints what each did
//   swift run lumora-eval song "make it disco" "bring in a bass line"     prints the song those sentences make,
//                                                                         to paste into cases.json as a start
// Every call to Claude is written to ~/Library/Application Support/LumoraDev/eval-spend.jsonl as it's made, one
// file for every checkout, and a run that could take the total past --budget (25 USD unless given) doesn't start.
import ClaudeForFoundationModels
import Foundation
import LumoraCore
import LumoraEvals
import LumoraIntent

struct Usage: Error, CustomStringConvertible { var description: String }

let baselineFile = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "LumoraEvals/Resources/baseline.json")
let modelsByName: [String: ClaudeModel] = ["opus5_5": .opus5_5, "sonnet5_5": .sonnet5_5, "haiku5_5": .haiku5_5]

/// What was asked for, checked before anything runs or is paid for.
struct Options {
    var models: [(model: ClaudeModel, price: Price)] = []
    var rounds = 1
    var cap = 4.0
    var budget = 25.0
    var group: String?
    var only: String?
    var out: String?
    var rescore: String?
    var why = "a run"
    var showHeld = false
    var keepBaseline = false
    var kory = false
    var format = AnswerFormat.compact
    /// Begin every request with the same opening, sent once first, so the instructions are read from the cache.
    var warm = false

    var wholeSet: Bool { group == nil && only == nil && !kory }

    init(_ arguments: [String]) throws {
        var rest = arguments[...]
        func value(_ flag: String) throws -> String {
            guard let next = rest.popFirst() else { throw Usage(description: "\(flag) needs a value") }
            return next
        }
        func number(_ flag: String) throws -> Double {
            guard let n = Double(try value(flag)), n > 0 else { throw Usage(description: "\(flag) needs a number above 0") }
            return n
        }
        while let argument = rest.popFirst() {
            switch argument {
            case "--models":
                models = try value(argument).split(separator: ",").map { name in
                    guard let model = modelsByName[String(name)], let price = Price.byModel[model.id] else {
                        throw Usage(description: "no model called \(name): \(modelsByName.keys.sorted().joined(separator: ", "))")
                    }
                    return (model, price)
                }
            case "--rounds":
                guard let n = Int(try value(argument)), n > 0 else { throw Usage(description: "--rounds needs a whole number above 0") }
                rounds = n
            case "--cap": cap = try number(argument)
            case "--budget": budget = try number(argument)
            case "--group": group = try value(argument)
            case "--case": only = try value(argument)
            case "--out": out = try value(argument)
            case "--rescore": rescore = try value(argument)
            case "--why": why = try value(argument)
            case "--show-held": showHeld = true
            case "--keep-baseline": keepBaseline = true
            case "--kory": kory = true
            case "--warm": warm = true
            case "--format":
                guard let chosen = AnswerFormat(rawValue: try value(argument)) else { throw Usage(description: "--format is full or compact") }
                format = chosen
            default: throw Usage(description: "don't know what to do with \(argument)")
            }
        }
        if keepBaseline, !wholeSet { throw Usage(description: "--keep-baseline needs the whole set, not one group, one case or --kory") }
        if rescore != nil, !models.isEmpty { throw Usage(description: "--rescore asks nobody; leave --models out") }
    }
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
    for c in report.cases where !c.passed && (showHeld || !c.held) {
        print("  ✗ \(c.id) “\(c.say)”")
        for (i, round) in c.rounds.enumerated() where !round.passed {
            print("      round \(i + 1): \(round.problem ?? round.failed.joined(separator: "; "))  ← \(round.ops.joined(separator: ", ")) “\(round.reply)”")
            if let notes = round.notes, !notes.isEmpty { print("        left out: \(notes.joined(separator: "; "))") }
        }
    }
    let held = report.cases.filter(\.held)
    if !held.isEmpty, !showHeld { print("  held out: \(held.count(where: \.passed)) of \(held.count) passed (not listed; --show-held lists them)") }
    if report.inputTokens > 0 {
        print(String(format: "  median %.0f ms, slowest %.0f ms · %d tokens in (%d from the cache), %d out · $%.2f", report.medianMs, report.slowestMs, report.inputTokens, report.cachedInputTokens, report.outputTokens, report.cost))
    }
    if report.unanswered > 0 { print("  \(report.unanswered) of \(report.calls) rounds got no answer") }
    if report.stoppedAtCap { print("  stopped early at the spending cap") }
}

func claudeAuth() throws -> AuthMode {
    let env = ProcessInfo.processInfo.environment
    if let bearer = env["LUMORA_LIVE_BEARER"], !bearer.isEmpty { return .proxied(headers: ["Authorization": "Bearer \(bearer)"]) }
    if let key = env["ANTHROPIC_API_KEY"], !key.isEmpty { return .apiKey(key) }
    throw Usage(description: "set LUMORA_LIVE_BEARER or ANTHROPIC_API_KEY to ask Claude")
}

/// The baseline as kept. A file that's there and can't be read stops the run: it isn't "no baseline".
func readBaseline() throws -> EvalBaseline {
    guard FileManager.default.fileExists(atPath: baselineFile.path) else { return EvalBaseline() }
    do {
        return try JSONDecoder().decode(EvalBaseline.self, from: Data(contentsOf: baselineFile))
    } catch {
        throw Usage(description: "\(baselineFile.path) can't be read: \(error)")
    }
}

func run() async throws {
    let arguments = Array(CommandLine.arguments.dropFirst())
    if arguments.first == "song" { return try printSong(Array(arguments.dropFirst())) }
    let options = try Options(arguments)

    var set = try EvalSet.bundled()
    if options.kory {
        // Unscored: each sentence only has to be answered, and what it did is printed to read.
        set.cases = try set.korysSentences()
        guard !set.cases.isEmpty else { throw Usage(description: "kory.txt has no sentences yet") }
    }
    let cases = set.cases.filter { (options.group == nil || $0.group == options.group) && (options.only == nil || $0.id == options.only) }
    guard !cases.isEmpty else { throw Usage(description: "no case matches; the groups are \(set.groups.joined(separator: ", "))") }
    var baseline = try readBaseline()
    let ledger = SpendLedger.shared
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

    var reports: [EvalReport] = []
    if let saved = options.rescore {
        reports = try JSONDecoder().decode([EvalReport].self, from: Data(contentsOf: URL(filePath: saved))).map { $0.rescored(with: set) }
    } else if options.models.isEmpty {
        reports = [await EvalRunner.run(set, cases: cases, answeredBy: "rules", answer: Answerers.rules)]
    } else {
        let auth = try claudeAuth()
        let spent = try ledger.total()
        let most = options.cap * Double(options.models.count)
        guard spent + most <= options.budget else {
            throw Usage(description: String(format: "$%.2f of the $%.2f budget is spent; runs capped at $%.2f in all don't fit. Lower --cap.", spent, options.budget, most))
        }
        let day = Date.now.formatted(.iso8601.year().month().day())
        for (model, price) in options.models {
            let transport = ClaudeTransport(.init(model: model, auth: auth, maxTokens: options.format == .full ? 8000 : 2000, format: options.format, cache: options.warm ? .shared(renews: false) : .perSentence))
            let name = ([model.id] + (options.format == .full ? [] : [options.format.rawValue]) + (options.warm ? ["warm"] : [])).joined(separator: " ")
            if options.warm {
                // Charged like a sentence: Price already takes input that wasn't read from the cache as written to it.
                let usage: TokenUsage
                do { usage = try await transport.warm() } catch {
                    try ledger.add(.init(day: day, model: model.id, usd: price.failedCall, why: "\(options.why) (warming the cache, failed)"))
                    throw error
                }
                try ledger.add(.init(day: day, model: model.id, usd: price.cost(usage), why: "\(options.why) (warming the cache)"))
            }
            let report = try await EvalRunner.run(set, cases: cases, answeredBy: name, rounds: options.rounds, price: price, cap: options.cap, answer: Answerers.claude(transport)) { c, round in
                // Written before the next call is made, so a run that's stopped has still been counted.
                try ledger.add(.init(day: day, model: model.id, usd: round.cost, why: options.why))
                FileHandle.standardError.write(Data("\(round.passed ? "✓" : "✗") \(c.held ? "(held)" : c.id) \(Int(round.ms)) ms\n".utf8))
            }
            reports.append(report)
            // Saved after each model, so a later failure doesn't lose answers that were paid for.
            if let out = options.out { try encoder.encode(reports).write(to: URL(filePath: out)) }
        }
    }

    for report in reports {
        if options.kory {
            for c in report.cases { for round in c.rounds { print("“\(c.say)” → \(round.problem ?? round.ops.joined(separator: ", "))  “\(round.reply)”") } }
        } else {
            show(report, showHeld: options.showHeld)
        }
    }
    if !options.models.isEmpty { print(String(format: "\nspent on the test set so far: $%.2f of $%.2f", try ledger.total(), options.budget)) }
    if let out = options.out { try encoder.encode(reports).write(to: URL(filePath: out)) }
    guard options.wholeSet else { return }

    if options.keepBaseline {
        for report in reports { try baseline.keep(report) }
        try (encoder.encode(baseline) + Data("\n".utf8)).write(to: baselineFile)
        print("baseline kept for \(reports.map(\.answeredBy).joined(separator: ", ")) in \(baselineFile.path)")
        return
    }
    var fell = false
    for report in reports {
        // The rules give the same answer every time, so they may not fall at all; Claude may by one case.
        switch baseline.verdict(on: report, slack: report.answeredBy == "rules" ? 0 : 1) {
        case .held: break
        case .noBaseline: print("\n\(report.answeredBy): no baseline is kept, so this run was held to nothing")
        case .incomplete: print("\n\(report.answeredBy): not every round was answered, so this run wasn't held to the baseline")
        case .fell(let lines):
            fell = true
            print("\n\(report.answeredBy) is below the baseline:")
            for line in lines { print("  \(line)") }
        }
    }
    if fell { exit(1) }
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
