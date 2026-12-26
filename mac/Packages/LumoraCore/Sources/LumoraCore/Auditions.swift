// "Try a few": three versions of one thing, played in turn so they can be told apart by ear and one kept.
// What is tried is worked out here, from the song alone; the session holds a try that's under way.

import Foundation

/// What a few are tried of.
public enum AuditionSubject: Codable, Equatable, Hashable, Sendable {
    /// What a part plays: its pattern.
    case pattern(trackId: String)
    /// What a part sounds like: its instrument.
    case sound(trackId: String)
    /// The chord loop.
    case chords
    /// The drums' beat, with a bass line that goes with it.
    case groove
}

/// What was asked about trying a few.
public enum AuditionRequest: Codable, Equatable, Sendable {
    case start(AuditionSubject)
    /// Three more of the same.
    case more
    /// Keep one by its place: 0 is the first, -1 the last.
    case keep(Int)
    /// Keep the one that's playing.
    case keepPlaying
    /// Keep none: the song as it was.
    case keepNone
}

/// A few versions to choose between.
public struct Audition: Equatable, Sendable {
    public struct Option: Equatable, Sendable {
        /// What it is, in a word or two: "walking", "slap bass", "Dm → Bb → F → C".
        public var name: String
        public var ops: [Op]
    }

    public var subject: AuditionSubject
    /// What they are versions of, in the plural: "bass lines", "drum sounds", "chord loops", "grooves".
    public var title: String
    public var options: [Option]

    /// The bar line the next version comes in on, in steps, for one put in at `step`. It is a top of the loop,
    /// so every version is heard from its first bar, and about a pass away: the first, which comes in wherever
    /// the song happened to be, gets the rest of that pass as well when less than half of it is left.
    public static func nextTurn(after step: Int, loopBars: Int) -> Int {
        let loop = max(1, loopBars) * stepsPerBar, pass = passBars(loopBars: loopBars) * stepsPerBar
        let landing = (max(0, step) / stepsPerBar + 1) * stepsPerBar
        let top = (landing + pass) / loop * loop
        return top - landing < pass / 2 ? top + pass : top
    }

    /// How many bars each is played for: a pass of the loop, and more passes of a short one so there is time to hear it.
    public static func passBars(loopBars: Int) -> Int {
        let loop = max(1, loopBars)
        return loop * Int((4 / Double(loop)).rounded(.up))
    }
}

/// How many are tried at once.
public let auditionCount = 3

/// Three versions of `subject` that differ from each other and from the song as it is. `round` moves on to the
/// next three ("try some more"). Nil when there is nothing to try: no such part, or fewer than two other
/// versions of it.
public func audition(_ subject: AuditionSubject, in song: Song, round: Int = 0) -> Audition? {
    func some<T>(_ others: [T]) -> [T] {
        guard others.count > 1 else { return [] }
        let from = (round * auditionCount) % others.count
        return Array((others[from...] + others[..<from]).prefix(auditionCount))
    }
    func made(_ title: String, _ options: [Audition.Option]) -> Audition? {
        options.count > 1 ? Audition(subject: subject, title: title, options: options) : nil
    }
    switch subject {
    case .pattern(let id):
        guard let track = song.tracks.first(where: { $0.id == id }) else { return nil }
        // Its own steps count as a pattern of their own, so every listed pattern is another one then.
        let others = track.role.patterns.filter { $0 != .melody && ($0 != track.pattern || track.steps != nil) }
        return made(lines(track), some(others).map { pattern in
            Audition.Option(name: words(pattern.rawValue), ops: [Op(.updateTrack, track: track.with { $0.pattern = pattern; $0.steps = nil; $0.melodyId = nil })])
        })
    case .sound(let id):
        guard let track = song.tracks.first(where: { $0.id == id }) else { return nil }
        return made("\(track.id) sounds", some(track.role.instruments.filter { $0 != track.instrument }).map { instrument in
            Audition.Option(name: words(instrument.rawValue), ops: [Op(.updateTrack, track: track.with { $0.instrument = instrument })])
        })
    case .chords:
        let key = parseKey(song.key)
        let bars = max(1, song.loopBars / 4)
        let loops = (key.scale.contains(3) ? minorLoops : majorLoops).map { degrees in degrees.map { ChordSlot(chord: diatonicChord(key, degree: $0), bars: bars) } }
        return made("chord loops", some(loops.filter { $0.map(\.chord) != song.progression.map(\.chord) }).map { loop in
            Audition.Option(name: loop.map(\.chord).joined(separator: " → "), ops: [Op(.setProgression, progression: loop)])
        })
    case .groove:
        guard let drums = song.tracks.first(where: { $0.role == .drums }) else { return nil }
        let bass = song.tracks.first { $0.role == .bass && !$0.playsTake }
        return made("grooves", some(grooves.filter { $0.drums != drums.pattern }).map { groove in
            var ops = [Op(.updateTrack, track: drums.with { $0.pattern = groove.drums })]
            if let bass { ops.append(Op(.updateTrack, track: bass.with { $0.pattern = groove.bass; $0.steps = nil })) }
            return Audition.Option(name: words(groove.drums.rawValue), ops: ops)
        })
    }
}

/// "bass lines", "drum beats", "chords parts": what a part's patterns are called.
private func lines(_ track: Track) -> String {
    switch track.role.family {
    case .bass: "bass lines"
    case .drums: "drum beats"
    case .perc, .arp, .harmony, .melody: "\(track.id) parts"
    }
}

/// A pattern's or an instrument's name as words: "disco_octaves" is "disco octaves".
private func words(_ raw: String) -> String { raw.replacingOccurrences(of: "_", with: " ") }

// Loops everyone has heard, by the degree of the key each chord stands on (0 is the key's own chord).
private let majorLoops = [[0, 4, 5, 3], [0, 5, 3, 4], [5, 3, 0, 4], [0, 3, 4, 3], [1, 4, 0, 5], [0, 3, 5, 4]]
private let minorLoops = [[0, 5, 2, 6], [0, 6, 5, 6], [0, 3, 4, 0], [0, 5, 3, 4], [0, 2, 6, 3], [0, 3, 6, 2]]

/// Beats, each with a bass line that sits well under it.
private let grooves: [(drums: Pattern, bass: Pattern)] = [
    (.disco, .discoOctaves), (.breakbeat, .syncopated), (.halftime, .root), (.house, .offbeat), (.liveGroove, .live), (.fourOnFloor, .root),
]

// MARK: - The words

// Things that come in versions. "Give me a few more bars" isn't one of them.
private let versionNouns = "bass ?lines?|drums?|beats?|grooves?|feels?|rhythms?|chords?|loops?|progressions?|sounds?|instruments?|tones?|patterns?|parts?|lines?|options?|ideas?|versions?|variations?|alternatives?|ones"
// "Try a few bass lines", "show me some other chords", "give me three different grooves", "try a few". Said from
// the start, and asking for several: "give me some chords" asks for chords, and "a different beat" for one.
private let tryAFew = JSRegex(
    "^(?:can (?:you|we|i) |could (?:you|we|i) |let'?s |i(?:'d| would) like to |i want to |please )?"
        + "(?:try|hear|let me hear|show me|give me|play me|audition)(?: out)? "
        + "(?:(?:a few|a couple(?: of)?|three|3)(?: other| different| more)?|some (?:other|different)|some(?= (?:options|ideas|versions|variations|alternatives)))"
        + "(?: \\w+)?(?: (?:\(versionNouns)))?(?: (?:for|on|of|from) (?:the |my )?\\w+(?: \\w+)?)?(?: please)?[.!?]?$"
)
private let versionNoun = JSRegex("\\b(?:\(versionNouns))\\b|\\b(?:a few|a couple|three)(?: please)?[.!?]?$")
private let soundNoun = JSRegex("\\b(sounds?|instruments?|tones?)\\b")
private let chordLoopNoun = JSRegex("\\b(chords?|progressions?|chord loops?)\\b")
private let grooveNoun = JSRegex("\\b(grooves?|feels?|rhythms?)\\b")
// The roles a sentence can name, as the offline rules know them.
private let partWords: [(JSRegex, Role)] = [
    (JSRegex("\\bbass(?: ?lines?)?\\b"), .bass), (JSRegex("\\b(piano|keys|rhodes)\\b"), .keys), (JSRegex("\\barp\\w*"), .arp),
    (JSRegex("\\b(pad|strings?)\\b"), .pad), (JSRegex("\\b(?:drum\\w*|beats?|kit)\\b"), .drums), (JSRegex("\\b(lead|melody|top ?line)\\b"), .lead),
    (JSRegex("\\b(percussion|perc)\\b"), .perc), (JSRegex("\\b(chord|chords|harmony|synth|organ)\\b"), .chords),
]

// What can be said once a few are playing. Whole sentences only, so a longer request is still read as itself; and
// more than a stray word, since the mic is open over music.
private let ack = "(?:ok(?:ay)?,? |yes,? |yeah,? |no,? )?"
private let choose = "(?:i(?:'d| would)? like |i(?:'ll| will) take |i (?:want|prefer) |let'?s (?:go with|keep|use|have) |go with |keep |use |take )"
private let keepByPlace = JSRegex(
    "^\(ack)\(choose)?(?:(?:the )?(first|second|third|last|1st|2nd|3rd)(?: one| option| version)?|(?:the )?(?:number|option|version) (one|two|three|1|2|3))(?: please)?[.!]?$"
)
private let keepPlaying = JSRegex(
    "^\(ack)(?:\(choose)(?:that|this|it)(?: one)?|(?:that|this) one|that's (?:it|the one))(?: please)?[.!]?$|^(?:yes|yeah|ok|okay|perfect|stop there)(?: please)?[.!]?$"
)
private let keepNoneWords = JSRegex("^(?:no,? )?(?:none(?: of (?:them|those|these))?|neither|never ?mind|forget it|(?:the )?original|(?:the )?way it was|as it was|how it was)[.!]?$")
private let moreWords = JSRegex("^(?:try |show me |give me |play me |hear )?(?:some |a few |three )?(?:more|others|other ones|different ones|another three)(?: please)?[.!]?$")
private let places = ["first": 0, "1st": 0, "one": 0, "1": 0, "second": 1, "2nd": 1, "two": 1, "2": 1, "third": 2, "3rd": 2, "three": 2, "3": 2, "last": -1]
/// How a place is said: "the second one".
public func placeWord(_ place: Int) -> String { ["first", "second", "third"][min(max(place, 0), 2)] }

/// "Try a few …", and while a few are playing, "the second one", "that one", "none of them", "some more". The
/// app's own to carry out: Claude is never asked.
public func parseAudition(_ transcript: String, song: Song, lastTrackId: String?, isTrying: Bool) -> AuditionRequest? {
    let text = JSRegex("[’']").replace(JS.lowercase(JS.trim(transcript)), with: "'", all: true)
    if isTrying {
        if let found = keepByPlace.exec(text), let place = (found[1] ?? found[2]).flatMap({ places[$0] }) { return .keep(place) }
        if keepPlaying.test(text) { return .keepPlaying }
        if keepNoneWords.test(text) { return .keepNone }
        if moreWords.test(text) { return .more }
    }
    guard !song.tracks.isEmpty, tryAFew.test(text), versionNoun.test(text) else { return nil }
    let named = partWords.first { $0.0.test(text) }?.1
    let part = named.flatMap { role in song.tracks.first { $0.role == role } }
    let last = lastTrackId.flatMap { id in song.tracks.first { $0.id == id } }
    if soundNoun.test(text) {
        // A part that was named and isn't there is not some other part's sound.
        guard let of = named == nil ? last : part else { return nil }
        return .start(.sound(trackId: of.id))
    }
    // "A few chords" is the loop; "a few sounds for the chords" was the chords part's sound, above.
    if chordLoopNoun.test(text) { return .start(.chords) }
    if grooveNoun.test(text) { return song.tracks.contains { $0.role == .drums } ? .start(.groove) : nil }
    if named != nil, part == nil { return nil }
    if let of = part ?? last, !of.playsTake { return .start(.pattern(trackId: of.id)) }
    return .start(song.tracks.contains { $0.role == .drums } ? .groove : .chords)
}
