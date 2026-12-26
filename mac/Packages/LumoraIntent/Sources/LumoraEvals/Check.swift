// What a test case expects of an answer, written as short lines a person can read:
//   "darker or slower(20) or moreMinor"     one line passes if any of its alternatives does
//   "same(parts)"                           every line of a case must pass
//   "not up(any.fx.distortion)"
// Resources/README.md lists every check. A line is read into typed terms when the set loads, against the song
// its case starts from, so a misspelt check, field or part is refused then and can't quietly pass or fail.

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

    public init(description: String) { self.description = description }
}

/// Which parts a check is about: one by its id, every part of a role, or any or all of them.
enum Selector: Sendable, Equatable {
    case any, all
    case named(String)

    /// A word is a part's id in the song the case starts from, or a role (a part of that role may be added).
    init(_ word: String, in song: Song) throws(CheckError) {
        switch word {
        case "any": self = .any
        case "all": self = .all
        default:
            guard song.tracks.contains(where: { $0.id == word }) || Role(rawValue: word) != nil else {
                throw CheckError(description: "\(word) is neither a part of the starting song nor a role")
            }
            self = .named(word)
        }
    }

    func ids(in song: Song) -> [String] {
        switch self {
        case .any, .all: song.tracks.map(\.id)
        case .named(let word):
            song.tracks.contains { $0.id == word } ? [word] : song.tracks.filter { $0.role.rawValue == word }.map(\.id)
        }
    }
}

/// One of a part's values.
enum Field: Sendable, Equatable {
    case number(String)
    case text(String)

    private static let numbers: [String: @Sendable (Track) -> Double] = {
        var table: [String: @Sendable (Track) -> Double] = [
            "volume": { $0.volume }, "octave": { Double($0.octave) }, "transpose": { Double($0.transpose) },
            "humanize": { $0.humanize }, "swing": { $0.swing },
            "complexity": { $0.dials.complexity }, "intensity": { $0.dials.intensity }, "fills": { $0.dials.fills }, "feel": { $0.dials.feel },
            // A rate as notes to the bar: 1/16 is 16.
            "rate": { Double($0.rate.rawValue.dropFirst(2)) ?? 0 },
        ]
        for field in Fx.fields {
            let path = field.path
            nonisolated(unsafe) let unsafePath = path
            table["fx.\(field.name)"] = { $0.fx[keyPath: unsafePath] }
        }
        return table
    }()

    private static let texts: [String: @Sendable (Track) -> String] = [
        "instrument": { $0.instrument.rawValue }, "pattern": { $0.pattern.rawValue }, "role": { $0.role.rawValue },
        "muted": { $0.muted ? "true" : "false" }, "steps": { $0.steps ?? "none" }, "lyrics": { $0.lyrics ?? "none" },
        "melody": { $0.melodyId ?? "none" }, "rate": { $0.rate.rawValue },
    ]

    init(_ name: String, numeric: Bool = false) throws(CheckError) {
        if Self.numbers[name] != nil, numeric || Self.texts[name] == nil {
            self = .number(name)
        } else if Self.texts[name] != nil, !numeric {
            self = .text(name)
        } else {
            throw CheckError(description: numeric ? "a part has no number called \(name)" : "a part has no \(name)")
        }
    }

    func number(_ track: Track) -> Double? {
        if case .number(let name) = self { Self.numbers[name]!(track) } else { nil }
    }

    /// The value as a case writes it: a number without a trailing ".0".
    func text(_ track: Track) -> String {
        switch self {
        case .text(let name): return Self.texts[name]!(track)
        case .number(let name):
            let x = Self.numbers[name]!(track)
            return x == x.rounded() ? String(Int(x)) : String(x)
        }
    }
}

/// "bass.volume", "any.fx.reverb".
struct Path: Sendable, Equatable {
    var selector: Selector
    var field: Field

    init(_ text: String, in song: Song, numeric: Bool = false) throws(CheckError) {
        let parts = text.split(separator: ".", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { throw CheckError(description: "\(text) should read part.field, like bass.volume") }
        selector = try Selector(parts[0], in: song)
        field = try Field(parts[1], numeric: numeric)
    }

    /// The field before and after, on each part the path names that was there both times.
    func pairs(_ o: Outcome) -> [(before: Track, after: Track)] {
        let ids = Set(selector.ids(in: o.before)).intersection(selector.ids(in: o.after))
        return o.before.tracks.filter { ids.contains($0.id) }.map { was in (was, o.after.tracks.first { $0.id == was.id }!) }
    }

    /// Whether the parts' moves satisfy the path: every part for "all", else at least one.
    func holds(_ o: Outcome, _ moved: (Track, Track) -> Bool) -> Bool {
        let moves = pairs(o).map { moved($0.before, $0.after) }
        return selector == .all ? !moves.isEmpty && moves.allSatisfy { $0 } : moves.contains(true)
    }
}

/// Something `same` and `changed` can be asked about.
enum Thing: Sendable, Equatable {
    case bpm, key, style, chords, parts, form, playing
    case part(Selector)
    case path(Path)

    init(_ word: String, in song: Song) throws(CheckError) {
        switch word {
        case "bpm": self = .bpm
        case "key": self = .key
        case "style": self = .style
        // The loop's chords. The chords part is "part:chords".
        case "chords": self = .chords
        case "parts": self = .parts
        case "form": self = .form
        case "playing": self = .playing
        default:
            if word.hasPrefix("part:") {
                self = .part(try Selector(String(word.dropFirst(5)), in: song))
            } else if word.contains(".") {
                self = .path(try Path(word, in: song))
            } else {
                self = .part(try Selector(word, in: song))
            }
        }
    }

    /// Nil when there's nothing to compare: the part isn't there both times.
    func same(_ o: Outcome) -> Bool? {
        switch self {
        case .bpm: return o.after.bpm == o.before.bpm
        case .key: return parseKey(o.after.key) == parseKey(o.before.key)
        case .style: return o.after.style == o.before.style
        case .chords: return o.after.progression == o.before.progression
        case .parts: return Set(o.after.tracks.map(\.id)) == Set(o.before.tracks.map(\.id))
        case .form: return o.after.form == o.before.form
        case .playing: return o.after.playing == o.before.playing
        case .part(let selector):
            let ids = Set(selector.ids(in: o.before) + selector.ids(in: o.after))
            guard !ids.isEmpty else { return nil }
            return ids.allSatisfy { id in o.before.tracks.first { $0.id == id } == o.after.tracks.first { $0.id == id } }
        case .path(let path):
            let pairs = path.pairs(o)
            guard !pairs.isEmpty else { return nil }
            return pairs.allSatisfy { path.field.text($0.before) == path.field.text($0.after) }
        }
    }
}

/// One alternative of a line, read and checked.
enum Term: Sendable, Equatable {
    case nothing, mayRecord, playing, stopped
    case edits(Int)
    case same([Thing]), changed([Thing])
    case only([Selector])
    case tempo(faster: Bool, mostPercent: Double)
    case bpm(ClosedRange<Double>)
    case key([Key]), mode([Mode])
    case brightness(up: Bool), minorShare(up: Bool), sharedSwing(up: Bool), richness(up: Bool)
    case chords([Chord?])
    case loopBars(ClosedRange<Int>), style([String])
    case has(Selector), added(Selector), adds(Int), gone(Selector), heard(Selector)
    case isOneOf(Path, [String])
    case moved(Path, up: Bool)
    case between(Path, ClosedRange<Double>)
    case sections(ClosedRange<Int>), section(String), seconds(ClosedRange<Double>), looping(String)
    case inSection(String, Selector, silent: Bool)
    case command(SongCommand.Kind, name: String?)
    case record(Selector)
    case reply(mostWords: Int)

    // MARK: - reading

    init(_ name: String, _ a: [String], in song: Song) throws(CheckError) {
        func count(_ range: ClosedRange<Int>) throws(CheckError) {
            guard range.contains(a.count) else {
                throw CheckError(description: "takes \(range.lowerBound == range.upperBound ? "\(range.lowerBound)" : "\(range.lowerBound) to \(range.upperBound)") values")
            }
        }
        func number(_ i: Int) throws(CheckError) -> Double {
            guard let n = Double(a[i]) else { throw CheckError(description: "\(a[i]) isn't a number") }
            return n
        }
        func whole(_ i: Int) throws(CheckError) -> Int {
            guard let n = Int(a[i]), n >= 0 else { throw CheckError(description: "\(a[i]) isn't a whole number") }
            return n
        }
        /// One value, or a low and a high.
        func range(from i: Int) throws(CheckError) -> ClosedRange<Double> {
            let low = try number(i), high = try a.count > i + 1 ? number(i + 1) : low
            guard low <= high else { throw CheckError(description: "\(a[i]) is above \(a[i + 1])") }
            return low...high
        }
        func wholeRange() throws(CheckError) -> ClosedRange<Int> {
            let r = try range(from: 0)
            return Int(r.lowerBound)...Int(r.upperBound)
        }
        func selector(_ i: Int) throws(CheckError) -> Selector { try Selector(a[i], in: song) }

        switch name {
        case "nothing": try count(0...0); self = .nothing
        case "mayRecord": try count(0...0); self = .mayRecord
        case "playing": try count(0...0); self = .playing
        case "stopped": try count(0...0); self = .stopped
        case "edits": try count(1...1); self = .edits(try whole(0))
        case "same", "changed":
            try count(1...16)
            var things: [Thing] = []
            for word in a { things.append(try Thing(word, in: song)) }
            self = name == "same" ? .same(things) : .changed(things)
        case "only":
            try count(1...16)
            var selectors: [Selector] = []
            for word in a { selectors.append(try Selector(word, in: song)) }
            self = .only(selectors)
        case "faster", "slower":
            try count(0...1)
            self = .tempo(faster: name == "faster", mostPercent: try a.isEmpty ? .infinity : number(0))
        case "bpm": try count(1...2); self = .bpm(try range(from: 0))
        case "key":
            try count(1...8)
            var keys: [Key] = []
            for word in a {
                let parts = word.split(separator: " ")
                guard parts.count == 2, parsePitchClass(String(parts[0])) != nil, Mode(rawValue: String(parts[1])) != nil else {
                    throw CheckError(description: "\(word) isn't a key like F# minor")
                }
                keys.append(parseKey(word))
            }
            self = .key(keys)
        case "mode":
            try count(1...6)
            var modes: [Mode] = []
            for word in a {
                guard let mode = Mode(rawValue: word) else { throw CheckError(description: "\(word) isn't a mode") }
                modes.append(mode)
            }
            self = .mode(modes)
        case "darker", "brighter": try count(0...0); self = .brightness(up: name == "brighter")
        case "moreMinor", "lessMinor": try count(0...0); self = .minorShare(up: name == "moreMinor")
        case "moreSwing", "lessSwing": try count(0...0); self = .sharedSwing(up: name == "moreSwing")
        case "richer", "plainer": try count(0...0); self = .richness(up: name == "richer")
        case "chords":
            // "Dm7:2, Fmaj7, G": each chord and how many bars it lasts (1 when not said), kept bar by bar.
            try count(1...32)
            var bars: [Chord?] = []
            for item in a {
                let parts = item.split(separator: ":")
                guard let chord = parts.first.flatMap({ parseChord(String($0)) }), let length = parts.count == 2 ? Int(parts[1]) : 1, length > 0 else {
                    throw CheckError(description: "\(item) isn't a chord")
                }
                bars += Array(repeating: chord, count: length)
            }
            self = .chords(bars)
        case "loopBars": try count(1...2); self = .loopBars(try wholeRange())
        case "style": try count(1...8); self = .style(a.map { $0.lowercased() })
        case "has": try count(1...1); self = .has(try selector(0))
        case "added": try count(1...1); self = .added(try selector(0))
        case "adds": try count(1...1); self = .adds(try whole(0))
        case "gone": try count(1...1); self = .gone(try selector(0))
        case "heard": try count(1...1); self = .heard(try selector(0))
        case "is": try count(2...16); self = .isOneOf(try Path(a[0], in: song), Array(a.dropFirst()))
        case "up", "down": try count(1...1); self = .moved(try Path(a[0], in: song, numeric: true), up: name == "up")
        case "between": try count(3...3); self = .between(try Path(a[0], in: song, numeric: true), try range(from: 1))
        case "sections": try count(1...2); self = .sections(try wholeRange())
        case "section": try count(1...1); self = .section(a[0].lowercased())
        case "seconds": try count(2...2); self = .seconds(try range(from: 0))
        case "looping": try count(1...1); self = .looping(a[0].lowercased())
        case "silentIn", "heardIn": try count(2...2); self = .inSection(a[0].lowercased(), try selector(1), silent: name == "silentIn")
        case "command":
            try count(1...2)
            guard let kind = SongCommand.Kind(rawValue: a[0]) else { throw CheckError(description: "\(a[0]) isn't save, load or new") }
            self = .command(kind, name: a.count == 2 ? a[1] : nil)
        case "record": try count(1...1); self = .record(try selector(0))
        case "reply": try count(1...1); self = .reply(mostWords: try whole(0))
        default: throw CheckError(description: "there is no check called \(name)")
        }
    }

    // MARK: - checking

    func holds(_ o: Outcome) -> Bool {
        let cameIds = o.after.tracks.map(\.id).filter { id in !o.before.tracks.contains { $0.id == id } }
        func unmuted(_ selector: Selector) -> Bool {
            let ids = selector.ids(in: o.after)
            return o.after.tracks.contains { ids.contains($0.id) && !$0.muted }
        }

        switch self {
        case .nothing: return o.after == o.before && o.intent.songCommand == nil && o.record == nil
        case .mayRecord: return true
        case .playing: return o.after.playing
        case .stopped: return !o.after.playing
        case .edits(let most): return o.intent.ops.count <= most
        case .same(let things): return things.allSatisfy { $0.same(o) == true }
        case .changed(let things): return things.allSatisfy { $0.same(o) == false }
        case .only(let selectors):
            // The parts not named are as they were, none came but a named one, and the song around them (its
            // tempo, key, chords and sections) is as it was.
            let named = Set(selectors.flatMap { $0.ids(in: o.before) + $0.ids(in: o.after) })
            let others = o.before.tracks.filter { !named.contains($0.id) }
            guard others.allSatisfy({ was in o.after.tracks.first { $0.id == was.id } == was }) else { return false }
            guard cameIds.allSatisfy(named.contains) else { return false }
            return [Thing.bpm, .key, .chords, .form].allSatisfy { $0.same(o) == true }
        case .tempo(let faster, let most):
            let change = (o.after.bpm - o.before.bpm) / o.before.bpm * 100 * (faster ? 1 : -1)
            return change > 0.01 && change <= most
        case .bpm(let range): return range.contains(o.after.bpm)
        case .key(let keys):
            let key = parseKey(o.after.key)
            return keys.contains { $0.tonic == key.tonic && $0.mode == key.mode }
        case .mode(let modes): return modes.contains(parseKey(o.after.key).mode)
        case .brightness(let up):
            let change = Self.brightness(o.after.key) - Self.brightness(o.before.key)
            return up ? change > 0 : change < 0
        case .minorShare(let up):
            let change = Self.minorShare(o.after) - Self.minorShare(o.before)
            return up ? change > 0.01 : change < -0.01
        case .sharedSwing(let up):
            // Every part that was there swings more (or less) than it did, and they all swing alike.
            let changes = o.before.tracks.compactMap { was in o.after.tracks.first { $0.id == was.id }.map { $0.swing - was.swing } }
            let alike = Set(o.after.tracks.map(\.swing)).count == 1
            return alike && !changes.isEmpty && changes.allSatisfy { up ? $0 > 0.01 : $0 < -0.01 }
        case .richness(let up):
            // The same roots, bar for bar, with more notes in the chords, or fewer.
            let roots: (Song) -> [Int?] = { $0.progression.flatMap { slot in Array(repeating: parseChord(slot.chord)?.root, count: slot.bars) } }
            let change = Self.richness(o.after) - Self.richness(o.before)
            return roots(o.after) == roots(o.before) && (up ? change > 0 : change < 0)
        case .chords(let wanted):
            let got = o.after.progression.flatMap { slot in Array(repeating: parseChord(slot.chord), count: slot.bars) }
            return got.count == wanted.count && zip(got, wanted).allSatisfy { g, w in
                g != nil && g?.root == w?.root && g?.intervals == w?.intervals && g?.bass == w?.bass
            }
        case .loopBars(let range): return range.contains(o.after.loopBars)
        case .style(let words): return words.contains { o.after.style.lowercased().contains($0) }
        case .has(let selector): return !selector.ids(in: o.after).isEmpty
        case .added(let selector): return selector.ids(in: o.after).contains { cameIds.contains($0) }
        case .adds(let count): return cameIds.count == count
        case .gone(let selector):
            // Not heard any more: taken out, or muted. It has to have been there.
            return !selector.ids(in: o.before).isEmpty && !unmuted(selector)
        case .heard(let selector): return unmuted(selector)
        case .isOneOf(let path, let values):
            let ids = path.selector.ids(in: o.after)
            let found = o.after.tracks.filter { ids.contains($0.id) }.map { path.field.text($0) }
            return found.contains { value in
                values.contains { $0 == value || (Double($0) != nil && Double($0) == Double(value)) }
            }
        case .moved(let path, let up):
            return path.holds(o) { was, now in
                guard let x = path.field.number(was), let y = path.field.number(now) else { return false }
                return up ? y - x > 0.0001 : x - y > 0.0001
            }
        case .between(let path, let range):
            let ids = path.selector.ids(in: o.after)
            let values = o.after.tracks.filter { ids.contains($0.id) }.compactMap { path.field.number($0) }
            return !values.isEmpty && values.allSatisfy(range.contains)
        case .sections(let range): return range.contains(o.after.sections.count)
        case .section(let name): return o.after.sections.contains { $0.name.lowercased().contains(name) }
        case .seconds(let range): return !o.after.sections.isEmpty && range.contains(songSeconds(o.after))
        case .looping(let name):
            guard let form = o.after.form, let index = form.looping, form.sections.indices.contains(index) else { return false }
            return form.sections[index].name.lowercased().contains(name)
        case .inSection(let name, let selector, let silent):
            let sections = o.after.sections.filter { $0.name.lowercased().contains(name) }
            let ids = selector.ids(in: o.after)
            guard !sections.isEmpty, !ids.isEmpty else { return false }
            return sections.allSatisfy { section in ids.allSatisfy { section.silent.contains($0) == silent } }
        case .command(let kind, let name):
            guard let command = o.intent.songCommand, command.action == kind else { return false }
            return name == nil || (command.name ?? "").caseInsensitiveCompare(name!) == .orderedSame
        case .record(let selector):
            guard let record = o.record else { return false }
            return selector.ids(in: o.after).contains(record.trackId)
        case .reply(let most):
            let words = o.intent.reply.split(whereSeparator: \.isWhitespace).count
            return words > 0 && words <= most
        }
    }

    /// Modes from darkest to brightest.
    private static func brightness(_ key: String) -> Int {
        modesByBrightness.firstIndex(of: parseKey(key).mode) ?? 0
    }

    /// How many notes the loop's chords have, bar by bar.
    private static func richness(_ song: Song) -> Int {
        song.progression.reduce(0) { $0 + (parseChord($1.chord)?.intervals.count ?? 0) * $1.bars }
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

/// One line of a case's `expect`.
public struct Check: Sendable, Equatable, CustomStringConvertible {
    public let description: String
    let alternatives: [(negated: Bool, term: Term)]

    /// Reads a line for a case that starts from `song`. Throws on a check, field or part that doesn't exist.
    public init(_ line: String, for song: Song) throws(CheckError) {
        description = line
        var read: [(Bool, Term)] = []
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
            do {
                read.append((negated, try Term(name, arguments, in: song)))
            } catch {
                throw CheckError(description: "“\(line)”: \(text): \(error.description)")
            }
        }
        alternatives = read
    }

    public func passes(_ outcome: Outcome) -> Bool {
        alternatives.contains { $0.term.holds(outcome) != $0.negated }
    }

    public static func == (a: Check, b: Check) -> Bool { a.description == b.description }

    /// Whether the case this check belongs to expects a song command, or allows a take to be recorded.
    var expectsCommand: Bool { alternatives.contains { if case .command = $0.term { !$0.negated } else { false } } }
    var allowsRecord: Bool {
        alternatives.contains { alternative in
            switch alternative.term {
            case .record, .mayRecord: !alternative.negated
            default: false
            }
        }
    }
}
