// The producer talks back. Every change is named in plain words with the real term beside it ("Jazzier: added
// 7ths to the chords"), so the words a producer would use are learned by hearing them. And when words run out:
// "what can I say?" and "what's missing?".

import Foundation

/// One change: what it did to the music, and what a producer calls it.
public struct NamedChange: Equatable, Sendable {
    public var plain: String
    public var term: String
    public var line: String { "\(plain): \(term)" }
}

private func spoken(_ raw: String) -> String { raw.replacingOccurrences(of: "_", with: " ") }
private func percent(_ amount: Double) -> String { "\(Int((amount * 100).rounded()))%" }
private func whole(_ n: Double) -> String { n == n.rounded() ? String(Int(n)) : String(format: "%.1f", n) }

/// A number that can be turned up or down: the plain word for each way, and the term for the thing itself.
private struct Knob {
    var path: KeyPath<Track, Double>
    var up: String
    var down: String
    var term: String
}

private var knobs: [Knob] { [
    Knob(path: \.volume, up: "Louder", down: "Quieter", term: "volume"),
    Knob(path: \.swing, up: "Bouncier", down: "Straighter", term: "swing"),
    Knob(path: \.humanize, up: "Looser, more human", down: "Tighter, more like a machine", term: "humanize"),
    Knob(path: \.fx.reverb, up: "More space around it", down: "Drier, closer", term: "reverb"),
    Knob(path: \.fx.delay, up: "More echo", down: "Less echo", term: "delay"),
    Knob(path: \.fx.phaser, up: "More swirl", down: "Less swirl", term: "phaser"),
    Knob(path: \.fx.leslie, up: "More wobble", down: "Less wobble", term: "rotary speaker (leslie)"),
    Knob(path: \.fx.chorus, up: "Thicker, shimmering", down: "Thinner, plainer", term: "chorus"),
    Knob(path: \.fx.distortion, up: "Grittier", down: "Cleaner", term: "distortion"),
    Knob(path: \.fx.filter, up: "Brighter, more open", down: "Darker, more muffled", term: "low-pass filter"),
    Knob(path: \.dials.complexity, up: "Busier", down: "Simpler", term: "complexity (how many notes)"),
    Knob(path: \.dials.intensity, up: "Played harder", down: "Played more gently", term: "intensity (velocity)"),
    Knob(path: \.dials.fills, up: "More fills", down: "Fewer fills", term: "drum fills"),
    Knob(path: \.dials.feel, up: "More laid back", down: "Pushing ahead", term: "feel (behind or ahead of the beat)"),
] }

private let rateOrder: [Rate] = [.quarter, .eighth, .sixteenth, .thirtySecond]

/// What one part's change is called, before it's said whose it is.
private func changes(from old: Track, to new: Track) -> [NamedChange] {
    var out: [NamedChange] = []
    if old.instrument != new.instrument {
        out.append(NamedChange(plain: "A new sound", term: "instrument \(spoken(old.instrument.rawValue)) → \(spoken(new.instrument.rawValue))"))
    }
    if old.pattern != new.pattern {
        out.append(NamedChange(plain: "Plays a different part", term: "pattern \(spoken(old.pattern.rawValue)) → \(spoken(new.pattern.rawValue))"))
    }
    if old.steps != new.steps {
        out.append(NamedChange(plain: new.steps == nil ? "Back to its usual rhythm" : "A rhythm of its own", term: new.steps == nil ? "custom rhythm off" : "custom rhythm (step pattern)"))
    }
    if old.muted != new.muted { out.append(NamedChange(plain: new.muted ? "Silenced" : "Back in", term: new.muted ? "muted" : "unmuted")) }
    if old.octave != new.octave {
        let by = abs(new.octave - old.octave)
        out.append(NamedChange(plain: new.octave > old.octave ? "Higher" : "Lower", term: "\(new.octave > old.octave ? "up" : "down") \(by) octave\(by == 1 ? "" : "s")"))
    }
    if old.transpose != new.transpose {
        let by = new.transpose - old.transpose
        out.append(NamedChange(plain: by > 0 ? "The tune moves up" : "The tune moves down", term: "transposed \(by > 0 ? "+" : "")\(by) semitone\(abs(by) == 1 ? "" : "s")"))
    }
    if old.rate != new.rate, let was = rateOrder.firstIndex(of: old.rate), let now = rateOrder.firstIndex(of: new.rate) {
        out.append(NamedChange(plain: now > was ? "Quicker notes" : "Slower notes", term: "note rate \(old.rate.rawValue) → \(new.rate.rawValue)"))
    }
    if old.melodyId != new.melodyId {
        out.append(new.melodyId == nil ? NamedChange(plain: "No longer plays what was sung", term: "recorded take removed") : NamedChange(plain: "Plays what was sung", term: "recorded take"))
    }
    if old.lyrics != new.lyrics {
        out.append(new.lyrics == nil ? NamedChange(plain: "Sings the words it was sung with", term: "lyrics cleared") : NamedChange(plain: "New words", term: "lyrics"))
    }
    for knob in knobs {
        let (was, now) = (old[keyPath: knob.path], new[keyPath: knob.path])
        guard abs(now - was) > 0.01 else { continue }
        // The dials run both ways from the middle, where a percentage says little.
        let amount = knob.term.contains("(") ? "" : " \(percent(was)) → \(percent(now))"
        out.append(NamedChange(plain: now > was ? knob.up : knob.down, term: knob.term + amount))
    }
    return out
}

private func joining(_ role: Role) -> String {
    switch role {
    case .drums: "Drums come in"
    case .bass: "A bass line comes in"
    case .chords: "Chords come in"
    case .keys: "Keys come in"
    case .pad: "A soft bed underneath"
    case .arp: "Running notes on top"
    case .lead: "A tune on top"
    case .vocal: "A voice comes in"
    case .perc: "Percussion comes in"
    }
}

/// The letter a chord is built on: "Bb" of "Bbmaj7/D".
private func chordRoot(_ symbol: String) -> Substring {
    symbol.prefix(symbol.dropFirst().first.map { $0 == "b" || $0 == "#" } == true ? 2 : 1)
}

private func isRich(_ symbol: String) -> Bool { symbol.contains { "79".contains($0) } || symbol.contains("11") || symbol.contains("13") }

private func chordChange(from old: [ChordSlot], to new: [ChordSlot]) -> NamedChange {
    let loop = new.map(\.chord).joined(separator: " → ")
    if old.map(\.chord) == new.map(\.chord) {
        let (was, now) = (old.reduce(0) { $0 + $1.bars }, new.reduce(0) { $0 + $1.bars })
        return NamedChange(plain: now > was ? "The chords last longer" : now < was ? "The chords change sooner" : "The chords are timed differently", term: "chord lengths \(new.map { String($0.bars) }.joined(separator: ", ")) bars")
    }
    if old.count == new.count, zip(old, new).allSatisfy({ chordRoot($0.chord) == chordRoot($1.chord) }) {
        let (was, now) = (old.filter { isRich($0.chord) }.count, new.filter { isRich($0.chord) }.count)
        if now > was { return NamedChange(plain: "Jazzier", term: "added 7ths to the chords (\(loop))") }
        if now < was { return NamedChange(plain: "Plainer", term: "chords back to triads (\(loop))") }
    }
    return NamedChange(plain: "New chords", term: "chord progression \(loop)")
}

private func keyChange(from old: String, to new: String) -> NamedChange {
    let (was, now) = (parseKey(old), parseKey(new))
    let term = "key \(keyName(was)) → \(keyName(now))"
    // Only on the same home note: C major to A minor is the same notes, and nothing gets sadder.
    if was.tonic == now.tonic, let a = modesByBrightness.firstIndex(of: was.mode), let b = modesByBrightness.firstIndex(of: now.mode), a != b {
        // Minor and below is where sad lives; the rest is a shade.
        let plain = b > a ? (was.mode == .minor && now.mode == .major ? "Happier" : "Brighter") : (was.mode == .major && now.mode == .minor ? "Sadder" : "Darker")
        return NamedChange(plain: plain, term: term)
    }
    return NamedChange(plain: "The whole song moves to new notes", term: term)
}

private func formChange(from old: Song, to new: Song) -> NamedChange? {
    func shape(_ song: Song) -> String { (Timeline(song)?.spans ?? []).map { "\(spoken($0.name)) \($0.bars)" }.joined(separator: ", ") }
    guard old.form != new.form else { return nil }
    guard let form = new.form else { return NamedChange(plain: "Back to one loop", term: "arrangement cleared") }
    guard let before = old.form else { return NamedChange(plain: "Now a whole song", term: "arrangement: \(shape(new))") }
    if before.sections == form.sections {
        guard let staying = form.looping, form.sections.indices.contains(staying) else { return NamedChange(plain: "Plays all the way through again", term: "section loop off") }
        return NamedChange(plain: "Stays on the \(spoken(form.sections[staying].name))", term: "looping one section")
    }
    return NamedChange(plain: "A new shape for the song", term: "arrangement: \(shape(new))")
}

/// Everything that differs between two versions of a song, each difference named. Empty when nothing does.
public func nameChanges(from old: Song, to new: Song) -> [NamedChange] {
    var out: [NamedChange] = []
    // From nothing, the tempo and key aren't changes anyone heard: the parts are what's new.
    let fromNothing = old.tracks.isEmpty && !new.tracks.isEmpty
    if abs(new.bpm - old.bpm) >= 0.5, !fromNothing {
        out.append(NamedChange(plain: new.bpm > old.bpm ? "Faster" : "Slower", term: "tempo \(whole(old.bpm)) → \(whole(new.bpm)) BPM"))
    }
    if parseKey(old.key) != parseKey(new.key), !fromNothing { out.append(keyChange(from: old.key, to: new.key)) }
    if old.style != new.style { out.append(NamedChange(plain: "A different feel all round", term: "style \(spoken(new.style))")) }
    if old.progression != new.progression, !fromNothing { out.append(chordChange(from: old.progression, to: new.progression)) }
    for gone in old.tracks where !new.tracks.contains(where: { $0.id == gone.id }) {
        out.append(NamedChange(plain: "No more \(gone.id)", term: "track removed"))
    }
    var shared: [(change: NamedChange, parts: [String])] = []
    for track in new.tracks {
        guard let was = old.tracks.first(where: { $0.id == track.id }) else {
            out.append(NamedChange(plain: joining(track.role), term: "\(track.role.rawValue) track: \(spoken(track.instrument.rawValue)), \(spoken(track.pattern.rawValue)) pattern"))
            continue
        }
        for change in changes(from: was, to: track) {
            if let at = shared.firstIndex(where: { $0.change == change }) { shared[at].parts.append(track.id) } else { shared.append((change, [track.id])) }
        }
    }
    // The same thing done to every part is said once.
    let everyPart = new.tracks.count > 1 ? new.tracks.map(\.id) : []
    out += shared.map { NamedChange(plain: "\($0.change.plain) (\($0.parts == everyPart ? "every part" : $0.parts.joined(separator: ", ")))", term: $0.change.term) }
    if let form = formChange(from: old, to: new) { out.append(form) }
    return out
}

// MARK: - When words run out

/// One thing the song could use, and the words that would add it.
public struct Suggestion: Equatable, Sendable {
    public var finding: String
    public var say: String
    public var line: String { "\(finding). Try saying “\(say)”" }
}

/// "What's missing?": the first thing a producer would notice isn't there.
public func whatsMissing(in song: Song) -> Suggestion {
    if song.tracks.isEmpty { return Suggestion(finding: "There's nothing playing yet. Say how it should feel", say: feelings[0].example) }
    let layers: [(roles: [Role], finding: String, say: String)] = [
        ([.drums], "Nothing is keeping time: there are no drums", "add some drums"),
        ([.bass], "The bottom is empty: there's no bass", "add a bass line"),
        ([.chords, .keys, .pad], "The middle is empty: nothing is playing the chords", "add some chords"),
        ([.lead, .arp, .vocal], "There's no tune on top", "add an arp"),
    ]
    for layer in layers {
        let parts = song.tracks.filter { layer.roles.contains($0.role) }
        if parts.isEmpty { return Suggestion(finding: layer.finding, say: layer.say) }
        // There but silenced is not missing: adding it again would do nothing.
        if parts.allSatisfy(\.muted) { return Suggestion(finding: "The \(parts[0].id) is there, but silenced", say: "unmute the \(parts[0].id)") }
    }
    if song.form == nil { return Suggestion(finding: "It's one loop going round, with no beginning or end", say: "make it a song") }
    if song.tracks.allSatisfy({ $0.dials == Dials() }), let drums = song.tracks.first(where: { $0.role == .drums && !$0.muted }) {
        return Suggestion(finding: "Every part is there, and every part plays it safe", say: "make the \(drums.id) busier")
    }
    return Suggestion(finding: "Nothing is missing. From here it's taste", say: "try a few grooves")
}

/// A few things that could be said right now, the likeliest first: what "you could say" shows, and the answer to
/// "what can I say?". Every one is a sentence the offline rules understand. `it` is the part "it" means: the one
/// pointed at, else the one changed last.
public func youCouldSay(_ song: Song, it: String?, pointed: Pointed? = nil, isTrying: Bool) -> [String] {
    let it = pointed?.part ?? it
    if isTrying { return ["the second one", "none of them", "some more"] }
    // Nothing yet: a feeling is enough to start from, and so is one part.
    if song.tracks.isEmpty { return [feelings[0].example, feelings[1].example, "give me a disco beat"] }
    let part = it.flatMap { id in song.tracks.first { $0.id == id } } ?? song.tracks[0]
    // "A few chords" is the chord loop, whatever the chords part plays.
    let aFew = part.role == .chords ? "try a few chords" : part.playsTake ? nil : audition(.pattern(trackId: part.id), in: song).map { "try a few \($0.title)" }
    var out: [String]
    switch pointed {
    case .section(let index) where song.sections.indices.contains(index):
        // About the place: stay on it, and who plays in it.
        let silent = song.sections[index].silent.first { id in song.tracks.contains { $0.id == id } }
        let playing = song.tracks.last { !song.sections[index].silent.contains($0.id) }
        out = [song.form?.looping == index ? "play the whole song" : "loop this"]
        out += [silent.map { "bring the \($0) back" }, playing.map { "drop the \($0.id)" }].compactMap { $0 }
    case .part:
        // About the part: it is "it".
        out = [aFew, "make it louder", part.dials.complexity > 0 ? "make it simpler" : "make it busier"].compactMap { $0 }
    default:
        out = [whatsMissing(in: song).say] + [aFew].compactMap { $0 }
    }
    out.append([.major, .lydian].contains(parseKey(song.key).mode) ? "make it sadder" : "make it happier")
    out.append(song.bpm < 150 ? "make it faster" : "make it slower")
    var seen = Set<String>()
    return Array(out.filter { seen.insert($0).inserted }.prefix(3))
}

/// A question about the app itself, which the app answers.
public enum Question: Equatable, Sendable {
    /// "What can I say?"
    case whatToSay
    /// "What's missing?"
    case whatsMissing
}

private let whatToSayWords = JSRegex(
    "^(?:help(?: me(?: out)?)?|i need help|what(?: else)? (?:can|could|should|do) i (?:say|ask|do)(?: here| now| next| to you)?|what can you (?:do|understand)|what are (?:my|the) options|i don'?t know what to (?:say|ask|do)(?: next)?|how does this work)[?.!]?$"
)
private let whatsMissingWords = JSRegex(
    "^(?:what(?:'s| is)(?: it)? missing|is (?:anything|something) missing|what am i missing|what(?:'s| is) next|what next|what now|now what|what else|give me an idea|what do you suggest|what should we add|what does (?:it|this|the song) need|what (?:should|could|can) i (?:add|try)(?: next)?|what would you (?:add|do|try|suggest)|any (?:ideas|suggestions)|suggest something|i'?m stuck|it needs something)[?.!]?$"
)

public func parseQuestion(_ transcript: String) -> Question? {
    let text = normalized(transcript)
    if whatToSayWords.test(text) { return .whatToSay }
    if whatsMissingWords.test(text) { return .whatsMissing }
    return nil
}
