// What a test case expects of an answer, written as short lines a person can read:
//   "darker or slower(15) or moreMinor"     one line passes if any of its alternatives does
//   "same(parts)"                           every line of a case must pass
//   "not up(any.fx.distortion)"
// docs: Resources/README.md lists every check.

import Foundation
import LumoraCore

/// A sentence's effect, as a check sees it.
public struct Outcome: Sendable {
    public var before: Song
    public var after: Song
    public var intent: Intent
    /// The take the answer asked to record.
    public var record: RecordRequest?

    public init(before: Song, intent: Intent, takes: [MelodyTake] = []) {
        self.before = before
        self.intent = intent
        let applied = applyOps(before, intent.ops, takes: takes)
        after = applied.song
        record = applied.record
    }
}

public struct CheckError: Error, CustomStringConvertible, Equatable {
    public var description: String
}

/// One line of a case's `expect`.
public struct Check: Sendable, Equatable, CustomStringConvertible {
    struct Term: Sendable, Equatable {
        var negated: Bool
        var name: String
        var arguments: [String]
    }

    public let description: String
    let alternatives: [Term]

    public init(_ line: String) throws(CheckError) {
        description = line
        var terms: [Term] = []
        for part in line.components(separatedBy: " or ") {
            var text = part.trimmingCharacters(in: .whitespaces)
            let negated = text.hasPrefix("not ")
            if negated { text = String(text.dropFirst(4)).trimmingCharacters(in: .whitespaces) }
            var arguments: [String] = []
            var name = text
            if let open = text.firstIndex(of: "(") {
                guard text.hasSuffix(")") else { throw CheckError(description: "“\(line)”: \(text) has no closing bracket") }
                name = String(text[..<open])
                arguments = text[text.index(after: open)..<text.index(before: text.endIndex)]
                    .split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
                if arguments == [""] { arguments = [] }
            }
            let term = Term(negated: negated, name: name, arguments: arguments)
            // Evaluating against an empty song finds a misspelt check or a wrong number of arguments.
            _ = try Self.holds(term, Outcome(before: .empty(), intent: Intent(reply: "", ops: [])))
            terms.append(term)
        }
        alternatives = terms
    }

    public func passes(_ outcome: Outcome) -> Bool {
        alternatives.contains { term in (try? Self.holds(term, outcome)) == !term.negated }
    }

    /// Whether the case this check belongs to expects a song command, or a take to be recorded.
    var expectsCommand: Bool { alternatives.contains { $0.name == "command" && !$0.negated } }
    var expectsRecord: Bool { alternatives.contains { ["record", "mayRecord"].contains($0.name) && !$0.negated } }

    // MARK: - the checks

    private static func holds(_ term: Term, _ o: Outcome) throws(CheckError) -> Bool {
        let a = term.arguments
        func bad(_ why: String) -> CheckError { CheckError(description: "\(term.name)(\(a.joined(separator: ", "))): \(why)") }
        func count(_ range: ClosedRange<Int>) throws(CheckError) {
            guard range.contains(a.count) else { throw bad("takes \(range.lowerBound == range.upperBound ? "\(range.lowerBound)" : "\(range.lowerBound) to \(range.upperBound)") values") }
        }
        func number(_ i: Int) throws(CheckError) -> Double {
            guard let n = Double(a[i]) else { throw bad("\(a[i]) isn't a number") }
            return n
        }

        switch term.name {
        // Restraint.
        case "nothing":
            try count(0...0)
            return o.after == o.before && o.intent.songCommand == nil && o.record == nil
        case "edits":
            try count(1...1)
            return try Double(o.intent.ops.count) <= number(0)
        case "same", "changed":
            try count(1...16)
            for thing in a {
                let same = try Self.same(thing, o, bad)
                if same != (term.name == "same") { return false }
            }
            return true
        case "only":
            // Every part not named is as it was; nothing else came or went.
            try count(1...16)
            let named = Set(a.flatMap { Self.ids($0, in: o.before) + Self.ids($0, in: o.after) })
            let allowNew = a.contains("new")
            for track in o.before.tracks where !named.contains(track.id) {
                guard o.after.tracks.first(where: { $0.id == track.id }) == track else { return false }
            }
            let came = o.after.tracks.filter { t in !o.before.tracks.contains { $0.id == t.id } && !named.contains(t.id) }
            return allowNew || came.isEmpty

        // Tempo, key and chords.
        case "faster", "slower":
            try count(0...1)
            let change = (o.after.bpm - o.before.bpm) / o.before.bpm * 100 * (term.name == "faster" ? 1 : -1)
            let most = try a.isEmpty ? Double.infinity : number(0)
            return change > 0.01 && change <= most
        case "bpm":
            try count(1...2)
            let low = try number(0)
            return try (low...(a.count == 2 ? number(1) : low)).contains(o.after.bpm)
        case "key":
            try count(1...8)
            let key = parseKey(o.after.key)
            return a.contains { let wanted = parseKey($0); return wanted.tonic == key.tonic && wanted.mode == key.mode }
        case "mode":
            try count(1...6)
            for word in a where Mode(rawValue: word) == nil { throw bad("\(word) isn't a mode") }
            return a.contains(parseKey(o.after.key).mode.rawValue)
        case "darker", "brighter":
            try count(0...0)
            let change = Self.brightness(o.after.key) - Self.brightness(o.before.key)
            return term.name == "brighter" ? change > 0 : change < 0
        case "moreMinor", "lessMinor":
            try count(0...0)
            let change = Self.minorShare(o.after) - Self.minorShare(o.before)
            return term.name == "moreMinor" ? change > 0.01 : change < -0.01
        case "chords":
            // "Dm7:2, Fmaj7, G": each chord and how many bars it lasts (1 when not said).
            try count(1...32)
            var wanted: [(Chord, Int)] = []
            for item in a {
                let parts = item.split(separator: ":")
                guard let chord = parts.first.flatMap({ parseChord(String($0)) }), let bars = parts.count == 2 ? Int(parts[1]) : 1 else { throw bad("\(item) isn't a chord") }
                wanted.append((chord, bars))
            }
            let got = o.after.progression.map { (parseChord($0.chord), $0.bars) }
            return got.count == wanted.count && zip(got, wanted).allSatisfy { g, w in
                g.0?.root == w.0.root && g.0?.intervals == w.0.intervals && g.0?.bass == w.0.bass && g.1 == w.1
            }
        case "loopBars":
            try count(1...2)
            let low = try Int(number(0))
            return try (low...(a.count == 2 ? Int(number(1)) : low)).contains(o.after.loopBars)
        case "style":
            try count(1...8)
            return a.contains { o.after.style.lowercased().contains($0.lowercased()) }
        case "playing", "stopped":
            try count(0...0)
            return o.after.playing == (term.name == "playing")

        // Parts.
        case "has":
            try count(1...1)
            return !Self.ids(a[0], in: o.after).isEmpty
        case "added":
            // A part of this role (or "any") that wasn't there before.
            try count(1...1)
            let before = Set(o.before.tracks.map(\.id))
            let pool = a[0] == "any" ? o.after.tracks.map(\.id) : Self.ids(a[0], in: o.after)
            return pool.contains { !before.contains($0) }
        case "adds":
            try count(1...1)
            let before = Set(o.before.tracks.map(\.id))
            return try Double(o.after.tracks.filter { !before.contains($0.id) }.count) == number(0)
        case "gone":
            // Not heard any more: taken out, or muted.
            try count(1...1)
            guard !Self.ids(a[0], in: o.before).isEmpty else { return false }
            return !o.after.tracks.contains { Self.ids(a[0], in: o.after).contains($0.id) && !$0.muted }
        case "heard":
            try count(1...1)
            return o.after.tracks.contains { Self.ids(a[0], in: o.after).contains($0.id) && !$0.muted }
        case "is":
            // is(bass.instrument, live_bass, slap_bass): the value is one of those.
            try count(2...16)
            let values = try Self.values(a[0], in: o.after, bad)
            return values.contains { value in a.dropFirst().contains { $0 == value.text } }
        case "up", "down":
            try count(1...1)
            let pairs = try Self.changes(a[0], o, bad)
            let rose = pairs.map { $0.after - $0.before > 0.0001 }, fell = pairs.map { $0.before - $0.after > 0.0001 }
            let moved = term.name == "up" ? rose : fell
            return a[0].hasPrefix("all.") ? !moved.isEmpty && moved.allSatisfy { $0 } : moved.contains(true)
        case "between":
            try count(3...3)
            let range = try number(1)...number(2)
            let values = try Self.values(a[0], in: o.after, bad).compactMap(\.number)
            return !values.isEmpty && values.allSatisfy(range.contains)

        // The song's sections.
        case "sections":
            try count(1...2)
            let low = try Int(number(0))
            return try (low...(a.count == 2 ? Int(number(1)) : low)).contains(o.after.sections.count)
        case "section":
            try count(1...1)
            return o.after.sections.contains { $0.name.lowercased().contains(a[0].lowercased()) }
        case "silentIn", "heardIn":
            // silentIn(verse, bass): the bass sits out of every verse.
            try count(2...2)
            let sections = o.after.sections.filter { $0.name.lowercased().contains(a[0].lowercased()) }
            let ids = Self.ids(a[1], in: o.after)
            guard !sections.isEmpty, !ids.isEmpty else { return false }
            return sections.allSatisfy { section in ids.allSatisfy { section.silent.contains($0) == (term.name == "silentIn") } }
        case "seconds":
            try count(2...2)
            let range = try number(0)...number(1)
            return !o.after.sections.isEmpty && range.contains(songSeconds(o.after))
        case "looping":
            try count(1...1)
            guard let form = o.after.form, let index = form.looping, form.sections.indices.contains(index) else { return false }
            return form.sections[index].name.lowercased().contains(a[0].lowercased())

        // Saving and opening songs, and singing.
        case "command":
            try count(1...2)
            guard let kind = SongCommand.Kind(rawValue: a[0]) else { throw bad("\(a[0]) isn't save, load or new") }
            guard let command = o.intent.songCommand, command.action == kind else { return false }
            return a.count == 1 || (command.name ?? "").caseInsensitiveCompare(a[1]) == .orderedSame
        case "record":
            try count(1...1)
            guard let record = o.record else { return false }
            return a[0] == "any" || Self.ids(a[0], in: o.after).contains(record.trackId)
        case "mayRecord":
            // Asking to record a take is fine here, and so is not asking.
            try count(0...0)
            return true
        case "reply":
            // reply(12): something is said, in at most that many words.
            try count(1...1)
            let words = o.intent.reply.split(whereSeparator: \.isWhitespace).count
            let most = try number(0)
            return words > 0 && Double(words) <= most
        default:
            throw CheckError(description: "there is no check called \(term.name)")
        }
    }

    // MARK: - reading the song

    /// The ids a word names: a part's id, every part of a role, or "any"/"all"/"new" (handled by the caller).
    private static func ids(_ word: String, in song: Song) -> [String] {
        if song.tracks.contains(where: { $0.id == word }) { return [word] }
        return song.tracks.filter { $0.role.rawValue == word }.map(\.id)
    }

    private static func same(_ thing: String, _ o: Outcome, _ bad: (String) -> CheckError) throws(CheckError) -> Bool {
        switch thing {
        case "bpm": return o.after.bpm == o.before.bpm
        case "key": return parseKey(o.after.key) == parseKey(o.before.key)
        case "style": return o.after.style == o.before.style
        case "chords": return o.after.progression == o.before.progression
        case "parts": return Set(o.after.tracks.map(\.id)) == Set(o.before.tracks.map(\.id))
        case "form": return o.after.form == o.before.form
        case "playing": return o.after.playing == o.before.playing
        default:
            if thing.contains(".") {
                let pairs = try values(thing, in: o.before, bad), now = try values(thing, in: o.after, bad)
                return pairs == now
            }
            let ids = Set(Self.ids(thing, in: o.before) + Self.ids(thing, in: o.after))
            guard !ids.isEmpty else { return true }
            return ids.allSatisfy { id in o.before.tracks.first { $0.id == id } == o.after.tracks.first { $0.id == id } }
        }
    }

    private static let plainFields: Set = ["volume", "octave", "transpose", "humanize", "swing", "rate", "instrument", "pattern", "role", "muted", "steps", "lyrics", "melody"]

    struct Value: Equatable {
        var id: String
        var text: String
        var number: Double?
    }

    /// "bass.volume", "any.fx.reverb", "all.volume", "new.instrument": the value on each part the first word names.
    private static func values(_ path: String, in song: Song, _ bad: (String) -> CheckError) throws(CheckError) -> [Value] {
        let parts = path.split(separator: ".", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { throw bad("\(path) should read part.field, like bass.volume") }
        guard plainFields.contains(parts[1]) || Fx.fields.contains(where: { "fx.\($0.name)" == parts[1] }) else { throw bad("a part has no \(parts[1])") }
        let tracks = ["any", "all", "new"].contains(parts[0]) ? song.tracks : song.tracks.filter { ids(parts[0], in: song).contains($0.id) }
        var out: [Value] = []
        for track in tracks {
            func n(_ x: Double) -> Value { Value(id: track.id, text: String(x), number: x) }
            func s(_ x: String) -> Value { Value(id: track.id, text: x, number: nil) }
            switch parts[1] {
            case "volume": out.append(n(track.volume))
            case "octave": out.append(n(Double(track.octave)))
            case "transpose": out.append(n(Double(track.transpose)))
            case "humanize": out.append(n(track.humanize))
            case "swing": out.append(n(track.swing))
            case "rate": out.append(Value(id: track.id, text: track.rate.rawValue, number: Double(track.rate.rawValue.dropFirst(2))))
            case "instrument": out.append(s(track.instrument.rawValue))
            case "pattern": out.append(s(track.pattern.rawValue))
            case "role": out.append(s(track.role.rawValue))
            case "muted": out.append(s(track.muted ? "true" : "false"))
            case "steps": out.append(s(track.steps ?? "none"))
            case "lyrics": out.append(s(track.lyrics ?? "none"))
            case "melody": out.append(s(track.melodyId ?? "none"))
            default:
                if let field = Fx.fields.first(where: { "fx.\($0.name)" == parts[1] }) { out.append(n(track.fx[keyPath: field.path])) }
            }
        }
        return out
    }

    /// A number before and after, for each part the path names that was there both times ("new": only parts
    /// that weren't, measured against nothing, so they never count as a move).
    private static func changes(_ path: String, _ o: Outcome, _ bad: (String) -> CheckError) throws(CheckError) -> [(before: Double, after: Double)] {
        let before = try values(path, in: o.before, bad), after = try values(path, in: o.after, bad)
        return after.compactMap { now in
            guard let was = before.first(where: { $0.id == now.id }), let x = was.number, let y = now.number else { return nil }
            return (x, y)
        }
    }

    /// Modes from darkest to brightest.
    private static func brightness(_ key: String) -> Int {
        [Mode.phrygian, .minor, .dorian, .mixolydian, .major, .lydian].firstIndex(of: parseKey(key).mode) ?? 0
    }

    /// The share of the loop's bars spent on a minor or diminished chord.
    private static func minorShare(_ song: Song) -> Double {
        let total = song.progression.reduce(0) { $0 + $1.bars }
        guard total > 0 else { return 0 }
        let minor = song.progression.reduce(0) { sum, slot in
            guard let third = parseChord(slot.chord)?.intervals.dropFirst().first else { return sum }
            return sum + (third == 3 ? slot.bars : 0)
        }
        return Double(minor) / Double(total)
    }
}
