// A song's form: the sections it plays through, in order. A section is the loop with some parts sitting out, so
// the fullest section (the chorus) is the loop itself and every other one is made by taking parts away. With no
// sections the loop is the whole song, as it was before there were any.

import Foundation

public struct Section: Codable, Equatable, Hashable, Sendable {
    /// What it's called: "intro", "verse", "chorus", "breakdown", "outro"... Two sections may share a name.
    public var name: String
    /// How long it lasts. It plays whole passes of the loop, so this rounds up to the loop's length.
    @WholeNumber public var bars: Int
    /// Ids of the tracks that sit out.
    public var silent: [String]

    public init(name: String, bars: Int, silent: [String] = []) {
        self.name = name
        self.bars = bars
        self.silent = silent
    }
}

/// A song's sections, in the order they play. There is always at least one: a song with none has no form.
public struct SongForm: Codable, Equatable, Hashable, Sendable {
    public var sections: [Section]
    /// The section to stay on while it's worked on, by its place in `sections`; nil plays the song through.
    @NullableWholeNumber public var looping: Int?

    public init(sections: [Section], looping: Int? = nil) {
        self.sections = sections
        self.looping = looping
    }
}

extension Song {
    /// The song's sections; none when it is one loop.
    public var sections: [Section] { form?.sections ?? [] }
}

public let maxSections = 32
public let maxSectionBars = 64
/// How long "a full song" runs when nobody says.
public let defaultSongSeconds: Double = 180

// MARK: - the form as it plays

/// A song's sections laid out in bars, ready to ask where a step falls. Every section starts at the top of the
/// loop, because each lasts whole passes of it; so the chords and sung lines under a step are the ones the
/// loop alone would play there, and a section only decides who plays.
public struct Timeline: Equatable, Sendable {
    public struct Span: Equatable, Sendable {
        public var name: String
        public var startBar: Int
        public var bars: Int
        public var silent: Set<String>
    }

    /// Where a step falls.
    public struct Place: Equatable, Sendable {
        public var index: Int
        public var span: Span
        public var barInSection: Int
        /// The section after this one, when this is the last bar before it. Nil while one section loops.
        public var leadsInto: Span?
    }

    public let spans: [Span]
    public let totalBars: Int
    /// The section being looped, if one is.
    public let looping: Int?

    /// Nil for a song with no sections.
    public init?(_ song: Song) {
        guard let form = song.form, !form.sections.isEmpty else { return nil }
        let loop = song.loopBars
        var start = 0
        var spans: [Span] = []
        for section in form.sections {
            let bars = max(1, (max(1, section.bars) + loop - 1) / loop) * loop
            spans.append(Span(name: section.name, startBar: start, bars: bars, silent: Set(section.silent)))
            start += bars
        }
        self.spans = spans
        totalBars = start
        looping = form.looping.flatMap { spans.indices.contains($0) ? $0 : nil }
    }

    /// The bars the song goes round: the section being looped, else all of them.
    public var played: Range<Int> {
        looping.map { spans[$0].startBar..<spans[$0].startBar + spans[$0].bars } ?? 0..<totalBars
    }

    public func place(at absStep: Int) -> Place {
        let bar = played.lowerBound + mod(absStep, played.count * stepsPerBar) / stepsPerBar
        if let looping {
            return Place(index: looping, span: spans[looping], barInSection: bar - spans[looping].startBar, leadsInto: nil)
        }
        let index = spans.firstIndex { bar < $0.startBar + $0.bars } ?? spans.count - 1
        let span = spans[index]
        let barIn = bar - span.startBar
        // A one-bar section has no room to lead anywhere, and a song of one section has nowhere to lead.
        let leads = barIn == span.bars - 1 && span.bars >= 2 && spans.count >= 2
        return Place(index: index, span: span, barInSection: barIn, leadsInto: leads ? spans[(index + 1) % spans.count] : nil)
    }
}

/// How long the song runs, played through once.
public func songSeconds(_ song: Song) -> Double {
    let bars = Timeline(song)?.totalBars ?? song.loopBars
    return Double(bars) * 240 / song.bpm
}

// MARK: - making sections safe

/// Sections as asked for, made safe to keep: named, a sensible length, and silencing tracks by id. A track may be
/// named by its id or by its role ("bass" silences every bass).
func sanitizeSections(_ raw: [Section], in song: Song, _ warnings: inout [String]) -> [Section] {
    raw.prefix(maxSections).map { section in
        let slugged = slug(section.name)
        let name = slugged.isEmpty ? "section" : slugged
        var silent: [String] = []
        for said in section.silent {
            let key = JS.lowercase(JS.trim(said))
            let ids = song.tracks.contains { $0.id == key } ? [key] : song.tracks.filter { $0.role.rawValue == key }.map(\.id)
            if ids.isEmpty { warnings.append("no track '\(said)' to leave out of the \(name)") }
            for id in ids where !silent.contains(id) { silent.append(id) }
        }
        return Section(name: name, bars: Int(clamp(Double(section.bars), 1, Double(maxSectionBars))), silent: silent)
    }
}

/// Keeps a song's form true to its tracks, after any edit: a section can't leave out a track that's gone, and
/// something plays in every section (the part silenced last comes back in). No sections left means no form.
func tidyForm(_ song: inout Song, _ warnings: inout [String]) {
    guard var form = song.form else { return }
    let ids = Set(song.tracks.map(\.id))
    let audible = Set(song.tracks.filter { !$0.muted }.map(\.id))
    for i in form.sections.indices {
        var silent = form.sections[i].silent.filter(ids.contains)
        // Of the parts that can be heard: bringing a muted one back in would change nothing.
        if !audible.isEmpty, audible.isSubset(of: silent), let back = silent.lastIndex(where: audible.contains) {
            warnings.append("nothing would play in the \(form.sections[i].name), so \(silent[back]) stays in")
            silent.remove(at: back)
        }
        form.sections[i].silent = silent
    }
    if let looping = form.looping, !form.sections.indices.contains(looping) { form.looping = nil }
    song.form = form.sections.isEmpty ? nil : form
}

/// The section a name means: the first called that, or with a number the second, third... ("verse 2").
public func sectionIndex(_ said: String, in sections: [Section]) -> Int? {
    let name = slug(said)
    if let first = sections.firstIndex(where: { $0.name == name }) { return first }
    guard let m = numberedName.exec(name), let base = m[1], let n = m[2].flatMap({ Int($0) }), n >= 1 else { return nil }
    let called = sections.indices.filter { sections[$0].name == base }
    return n <= called.count ? called[n - 1] : nil
}

private let numberedName = JSRegex("^(.+?)_?(\\d+)$")

// MARK: - a song from a loop

/// The sections a form is built from, and which kinds of part each leaves out. The chorus leaves out nothing.
private enum Kind: String {
    case intro, verse, chorus, breakdown, outro

    /// Families that sit out, most dispensable first.
    var leavesOut: [Family] {
        switch self {
        case .intro, .outro: [.melody, .bass, .arp]
        case .verse: [.arp, .perc]
        case .chorus: []
        case .breakdown: [.drums, .perc, .bass]
        }
    }
}

/// Forms from short to long, in phrases (eight bars, for a four-bar loop).
private let forms: [[(Kind, Int)]] = [
    [(.intro, 1), (.verse, 1), (.chorus, 1), (.outro, 1)],
    [(.intro, 1), (.verse, 1), (.chorus, 1), (.verse, 1), (.chorus, 1), (.breakdown, 1), (.chorus, 1), (.outro, 1)],
    [(.intro, 1), (.verse, 2), (.chorus, 1), (.verse, 2), (.chorus, 1), (.breakdown, 1), (.chorus, 1), (.outro, 1)],
    [(.intro, 1), (.verse, 2), (.chorus, 2), (.verse, 2), (.chorus, 2), (.breakdown, 1), (.chorus, 2), (.outro, 1)],
    [(.intro, 1), (.verse, 3), (.chorus, 2), (.verse, 3), (.chorus, 2), (.breakdown, 1), (.chorus, 2), (.outro, 1)],
    [(.intro, 2), (.verse, 3), (.chorus, 3), (.verse, 3), (.chorus, 3), (.breakdown, 2), (.chorus, 3), (.outro, 2)],
    [(.intro, 2), (.verse, 4), (.chorus, 4), (.verse, 4), (.chorus, 4), (.breakdown, 2), (.chorus, 4), (.outro, 2)],
]

/// Turns the loop into a song about `seconds` long: intro, verses, choruses, a breakdown and an outro, each the
/// loop with parts taken away. Empty when nothing is playing to arrange.
public func arrangeSong(_ song: Song, seconds: Double = defaultSongSeconds) -> [Section] {
    let playing = song.tracks.filter { !$0.muted }
    guard !playing.isEmpty else { return [] }
    // A phrase is whole passes of the loop, eight bars or more.
    let loop = song.loopBars
    let phrase = loop * max(1, Int((8 / Double(loop)).rounded(.up)))
    let wanted = clamp(seconds, 20, 900) * song.bpm / 240 / Double(phrase)
    let form = forms.min { abs(Double(phrases($0)) - wanted) < abs(Double(phrases($1)) - wanted) } ?? forms[0]
    return form.map { kind, count in
        Section(name: kind.rawValue, bars: count * phrase, silent: silent(in: kind, of: playing))
    }
}

private func phrases(_ form: [(Kind, Int)]) -> Int { form.reduce(0) { $0 + $1.1 } }

/// The tracks that sit out of a section. Something always plays: a kind of part is only left out while another
/// kind is still in. A verse that would come out the same as the chorus gives up one more part, so the chorus
/// arrives as a lift.
private func silent(in kind: Kind, of tracks: [Track]) -> [String] {
    var out: Set<String> = []
    for family in kind.leavesOut {
        let ids = tracks.filter { $0.role.family == family }.map(\.id)
        if out.count + ids.count < tracks.count { out.formUnion(ids) }
    }
    if kind == .verse, out.isEmpty, tracks.count > 1, let spare = spareInVerse(tracks) { out.insert(spare.id) }
    return tracks.map(\.id).filter(out.contains)
}

/// The part a verse can best do without when it has no arp or percussion to lose: a pad, a second harmony
/// part, or a lead that doubles a singer.
private func spareInVerse(_ tracks: [Track]) -> Track? {
    let harmony = tracks.filter { $0.role.family == .harmony }
    if harmony.count > 1 { return harmony.first { $0.role == .pad } ?? harmony.last }
    if tracks.contains(where: { $0.role == .vocal }) { return tracks.first { $0.role == .lead } }
    return nil
}
