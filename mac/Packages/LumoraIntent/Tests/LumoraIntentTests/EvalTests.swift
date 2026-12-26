import Foundation
import LumoraCore
import LumoraEvals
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
        try Check(line).passes(Outcome(before: loop, intent: Intent(reply: reply, ops: ops, songCommand: command)))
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

    @Test func `a misspelt check is refused when the set is read`() {
        #expect(throws: CheckError.self) { try Check("lowder(bass.volume)") }
        #expect(throws: CheckError.self) { try Check("up(bass.loudness)") }
        #expect(throws: CheckError.self) { try Check("up(bass)") }
        #expect(throws: CheckError.self) { try Check("bpm(fast)") }
        #expect(throws: CheckError.self) { try Check("mode(sad)") }
        #expect(throws: CheckError.self) { try Check("faster(10") }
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
        let baseline = try EvalBaseline.bundled()
        #expect(baseline.passed["rules"] != nil, "baseline.json has no line for the rules")
        #expect(baseline.fallen(report, slack: 0) == [])
    }

    @Test func `the price of a call counts uncached input at the dearest rate`() {
        let price = Price(input: 5, cachedInput: 0.2, output: 20)
        #expect(abs(price.cost(.init(input: 1_000_000, cachedInput: 400_000, output: 100_000)) - (3 + 0.08 + 2)) < 1e-9)
    }
}
