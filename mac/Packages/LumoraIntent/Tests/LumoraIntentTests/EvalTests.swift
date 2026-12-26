import Foundation
import LumoraCore
import LumoraEvals
import LumoraIntent
import Testing

struct EvalTests {
    static let loop = Song(
        bpm: 120, key: "C major", style: "pop", progression: [ChordSlot(chord: "C", bars: 2), ChordSlot(chord: "Am", bars: 2)],
        tracks: [track("bass", .bass, .synthBass, .root), track("keys", .keys, .housePiano, .houseStabs)], playing: true
    )

    static func track(_ id: String, _ role: Role, _ instrument: Instrument, _ pattern: LumoraCore.Pattern) -> Track {
        Track(id: id, role: role, instrument: instrument, pattern: pattern, steps: nil, octave: 3, transpose: 0, volume: 0.5, muted: false, rate: .eighth, humanize: 0, swing: 0, fx: Fx(), melodyId: nil, lyrics: nil)
    }

    /// Whether a check holds after the edits.
    static func holds(_ line: String, _ ops: [Op] = [], command: SongCommand? = nil, reply: String = "Done") throws -> Bool {
        try Check(line, for: loop).passes(Outcome(before: loop, intent: Intent(reply: reply, ops: ops, songCommand: command)))
    }

    static func bass(_ change: (inout Track) -> Void) -> Op {
        var t = loop.tracks[0]
        change(&t)
        return Op(.updateTrack, track: t)
    }

    @Test func `a line holds when any alternative does, and not turns one round`() throws {
        #expect(try Self.holds("faster or slower", [Op(.setTempo, bpm: 110)]))
        #expect(try !Self.holds("faster or brighter", [Op(.setTempo, bpm: 110)]))
        #expect(try Self.holds("not faster", [Op(.setTempo, bpm: 110)]))
        #expect(try Self.holds("slower(10)", [Op(.setTempo, bpm: 110)]))
        #expect(try !Self.holds("slower(5)", [Op(.setTempo, bpm: 110)]))
    }

    @Test func `direction on the key and the chords`() throws {
        #expect(try Self.holds("darker", [Op(.setKey, key: "C minor")]))
        #expect(try Self.holds("brighter", [Op(.setKey, key: "C lydian")]))
        #expect(try !Self.holds("darker", [Op(.setKey, key: "G major")]))
        #expect(try Self.holds("key(C minor, A minor)", [Op(.setKey, key: "A minor")]))
        let sad = [Op(.setProgression, progression: [ChordSlot(chord: "Am", bars: 2), ChordSlot(chord: "Dm7", bars: 2)])]
        #expect(try Self.holds("moreMinor", sad))
        #expect(try Self.holds("chords(Am:2, Dm7:2)", sad))
        #expect(try !Self.holds("chords(Am, Dm7)", sad))
    }

    @Test func `scope: only the part that was named`() throws {
        let louder = Self.bass { $0.volume = 0.7 }
        #expect(try Self.holds("up(bass.volume)", [louder]))
        #expect(try Self.holds("only(bass)", [louder]))
        #expect(try !Self.holds("only(keys)", [louder]))
        #expect(try Self.holds("same(keys, bpm, chords, parts)", [louder]))
        #expect(try !Self.holds("same(bass.volume)", [louder]))
        #expect(try Self.holds("is(bass.pattern, walking, root)", [louder]))
        #expect(try !Self.holds("up(all.volume)", [louder]))
        #expect(try Self.holds("up(any.volume)", [louder]))
    }

    @Test func `restraint: parts that come and go`() throws {
        let pad = Op(.addTrack, track: Self.track("pad", .pad, .pad, .sustained))
        #expect(try Self.holds("added(pad)", [pad]))
        #expect(try Self.holds("adds(1)", [pad]))
        #expect(try !Self.holds("same(parts)", [pad]))
        #expect(try !Self.holds("only(bass)", [pad]))
        #expect(try Self.holds("only(pad)", [pad]))
        #expect(try Self.holds("gone(bass)", [Op(.removeTrack, trackId: "bass")]))
        #expect(try Self.holds("gone(bass)", [Self.bass { $0.muted = true }]))
        #expect(try Self.holds("heard(bass)"))
        #expect(try Self.holds("nothing"))
        #expect(try !Self.holds("nothing", [pad]))
        #expect(try Self.holds("edits(1)", [pad]))
    }

    @Test func `song commands and replies`() throws {
        #expect(try Self.holds("command(save, sunset disco)", command: SongCommand(.save, name: "Sunset Disco")))
        #expect(try !Self.holds("command(load)", command: SongCommand(.save, name: "Sunset Disco")))
        #expect(try !Self.holds("nothing", command: SongCommand(.new)))
        #expect(try Self.holds("reply(3)", reply: "Nice one"))
        #expect(try !Self.holds("reply(3)", reply: ""))
    }

    @Test func `a misspelt check, field or part is refused when the set is read`() {
        for line in ["lowder(bass.volume)", "up(bass.loudness)", "up(bass)", "bpm(fast)", "mode(sad)", "faster(10", "up(bas.volume)",
                     "same(tempo)", "not gone(drumz)", "up(bass.instrument)", "between(bass.octave, 6, 5)", "key(H minor)", "only(new)"] {
            #expect(throws: CheckError.self, "\(line)") { try Check(line, for: Self.loop) }
        }
        // A role nobody plays yet is fine: a part of it may be added.
        #expect(throws: Never.self) { try Check("added(pad)", for: Self.loop) }
    }

    @Test func `a check about a part that isn't there doesn't pass by default`() throws {
        let gone = [Op(.removeTrack, trackId: "bass")]
        #expect(try !Self.holds("same(bass.volume)", gone))
        #expect(try !Self.holds("changed(bass.pattern)", gone))
        #expect(try !Self.holds("changed(any.pattern)", gone))
        #expect(try !Self.holds("same(pad)"))
        #expect(try !Self.holds("gone(pad)"))
        #expect(try Self.holds("is(bass.octave, 3)"))
        #expect(try Self.holds("chords(C, C, Am:2)"))
    }

    @Test func `only also keeps the tempo, key, chords and sections`() throws {
        let louder = Self.bass { $0.volume = 0.7 }
        #expect(try !Self.holds("only(bass)", [louder, Op(.setTempo, bpm: 130)]))
        #expect(try !Self.holds("only(bass)", [louder, Op(.setKey, key: "D major")]))
        #expect(try Self.holds("same(part:keys)", [louder]))
    }

    @Test func `the set reads, and a third of it is held out`() throws {
        let set = try EvalSet.bundled()
        #expect(set.cases.count >= 60)
        let held = set.cases.count(where: \.held)
        #expect(held * 4 >= set.cases.count && held * 2 <= set.cases.count)
        _ = try set.korysSentences()
    }

    /// The gate for the offline rules: they answer the same way every time, so no group may fall at all.
    @Test func `the offline rules pass at least what the baseline says`() async throws {
        let report = await EvalRunner.run(try EvalSet.bundled(), answeredBy: "rules", answer: Answerers.rules)
        #expect(try EvalBaseline.bundled().verdict(on: report, slack: 0) == .held)
    }

    static func report(_ name: String, passing: Int, of total: Int = 4, problem: String? = nil, stopped: Bool = false) -> EvalReport {
        let cases = (0..<total).map { i in
            EvalReport.CaseResult(id: "c\(i)", group: "g", held: false, say: "", rounds: [
                .init(passed: i < passing, failed: [], problem: i == 0 ? problem : nil, ms: 1, inputTokens: 0, cachedInputTokens: 0, outputTokens: 0, cost: 0.25, answer: nil),
            ])
        }
        return EvalReport(answeredBy: name, rounds: 1, cases: cases, stoppedAtCap: stopped)
    }

    @Test func `a run is held to the baseline, with slack only where asked`() {
        let baseline = EvalBaseline(passed: ["rules": ["g": 3], "claude": ["g": 3, "h": 2]])
        #expect(baseline.verdict(on: Self.report("rules", passing: 3), slack: 0) == .held)
        #expect(baseline.verdict(on: Self.report("rules", passing: 2), slack: 1) == .held)
        #expect(baseline.verdict(on: Self.report("rules", passing: 2), slack: 0) != .held)
        #expect(baseline.verdict(on: Self.report("someone", passing: 0), slack: 0) == .noBaseline)
        #expect(baseline.verdict(on: Self.report("rules", passing: 4, stopped: true), slack: 0) == .incomplete)
        // A group the baseline has and the run doesn't is a fall, not a pass.
        #expect(baseline.verdict(on: Self.report("claude", passing: 3), slack: 1) != .held)
    }

    @Test func `a baseline is only kept from a whole run`() throws {
        var baseline = EvalBaseline()
        #expect(throws: CheckError.self) { try baseline.keep(Self.report("claude", passing: 0, problem: "no network")) }
        #expect(throws: CheckError.self) { try baseline.keep(Self.report("claude", passing: 2, stopped: true)) }
        try baseline.keep(Self.report("claude", passing: 2))
        #expect(baseline.passed == ["claude": ["g": 2]])
    }

    @Test func `a run stops before its cap, and counts a call that failed`() async throws {
        let set = try EvalSet.bundled()
        let price = Price(input: 5, cachedInput: 0.2, output: 20)
        let failing: Answerer = { _, _ in EvalAnswer(intent: nil, problem: "no network") }
        let report = await EvalRunner.run(set, answeredBy: "claude", price: price, cap: 3.5 * price.failedCall, answer: failing)
        #expect(report.stoppedAtCap)
        #expect(report.calls == 3)
        #expect(abs(report.cost - 3 * price.failedCall) < 1e-9)
        #expect(!report.complete)
    }

    @Test func `the ledger adds up, and a line it can't read stops it`() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "lumora-ledger-\(UUID().uuidString)/spend.jsonl")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let ledger = SpendLedger(file: file)
        #expect(try ledger.total() == 0)
        try ledger.add(.init(day: "2026-12-26", model: "m", usd: 0.25, why: "a test"))
        try ledger.add(.init(day: "2026-12-26", model: "m", usd: 0.5, why: "a test"))
        #expect(try ledger.total() == 0.75)
        try Data("<<<<<<< HEAD\n".utf8).write(to: file)
        #expect(throws: CheckError.self) { try ledger.total() }
    }

    @Test func `a saved run can be scored again`() async throws {
        let set = try EvalSet.bundled()
        let first = await EvalRunner.run(set, answeredBy: "rules", answer: Answerers.rules)
        var changed = first
        for i in changed.cases.indices { for j in changed.cases[i].rounds.indices { changed.cases[i].rounds[j].passed = false } }
        #expect(changed.rescored(with: set).passed == first.passed)
    }

    @Test func `the price of a call counts uncached input at the dearest rate`() {
        let price = Price(input: 5, cachedInput: 0.2, output: 20)
        #expect(abs(price.cost(.init(input: 1_000_000, cachedInput: 400_000, output: 100_000)) - (3 + 0.08 + 2)) < 1e-9)
    }
}
