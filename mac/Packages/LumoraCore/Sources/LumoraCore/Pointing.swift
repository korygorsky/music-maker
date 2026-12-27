// Pointing: click a part or a section, then speak. What's pointed at is what "it", "this" and "here" mean, and
// stays so until it's clicked again or something else is.

import Foundation

public enum Pointed: Equatable, Sendable {
    /// A part, by its track's id.
    case part(String)
    /// A section, by its place in the song.
    case section(Int)

    public var part: String? { if case .part(let id) = self { id } else { nil } }
    public var section: Int? { if case .section(let index) = self { index } else { nil } }

    /// Still in the song: the part hasn't been removed, the section still exists.
    func isThere(in song: Song) -> Bool {
        switch self {
        case .part(let id): song.tracks.contains { $0.id == id }
        case .section(let index): song.sections.indices.contains(index)
        }
    }
}

/// How an edit names a section: "verse", or "verse 2" for the second one called that.
func sectionName(_ index: Int, in song: Song) -> String {
    let name = song.sections[index].name
    let nth = song.sections[...index].filter { $0.name == name }.count
    return nth > 1 ? "\(name) \(nth)" : name
}

private let itWords = JSRegex("\\b(?:it|its|this|that|them)\\b")

/// A sentence as Claude is sent it while a part is pointed at: told which part, unless the sentence says which
/// part it's about itself ("make the bass louder") and has no "it" in it. "Turn it into an organ" names a sound,
/// not the part.
public func said(_ transcript: String, pointingAt part: String) -> String {
    let text = normalized(transcript)
    if roleWords.contains(where: { $0.0.test(text) }), !itWords.test(text) { return transcript }
    return "\(transcript) (said while pointing at the \(part) part)"
}

// Each of these is a whole sentence, about the place and nothing else: anything more ("drop the bass an octave",
// "cut the reverb on the bass", "drop the bass from the whole song") is read as it always was.
private let here = "(?: here| in here| in this (?:part|section|bit|one)| from here| from this (?:part|section|bit|one))?"
private let ending = "(?: please)?[.!]?$"
private let parts = "((?:(?:,? and |, )?(?:the |that |those )?[a-z]+(?: line| part)?)+?)"
private let loopHere = JSRegex("^(?:please )?(?:loop|(?:loop|repeat|stay on|keep (?:it )?on|work on) (?:this|that|it|here|this (?:part|section|bit|one))|stay here)" + ending)
private let dropHere = JSRegex("^(?:please )?(?:remove|drop|kill|lose|get rid of|cut|mute|take out|no) \(parts)(?: out)?\(here)" + ending)
private let takeOutHere = JSRegex("^(?:please )?take \(parts) out\(here)" + ending)
private let backHere = JSRegex("^(?:please )?(?:unmute|bring back|bring|add|put) \(parts)(?: back)?(?: in)?\(here)" + ending)
private let partFiller = JSRegex("\\b(?:and|the|that|those|line|part)\\b|,")

/// The song's parts a phrase names, when it names parts and nothing else: "the bass and the drums".
private func partsNamed(_ phrase: String?, in song: Song) -> [String] {
    // "Drop the beat" asks for the drums, if anything.
    guard var rest = phrase, !rest.contains("beat") else { return [] }
    var named: [String] = []
    for (word, role) in roleWords where word.test(rest) {
        rest = word.replace(rest, with: " ", all: true)
        named += song.tracks.filter { $0.role == role }.map(\.id)
    }
    return JS.trim(partFiller.replace(rest, with: " ", all: true)).isEmpty ? named : []
}

/// What a sentence means when a section is pointed at: "drop the bass" leaves it out of that section, "bring the
/// bass back" puts it back in, "loop this" stays on it. Nil when the sentence is about anything more than that,
/// and it is then read as it always was.
public func parsePointed(_ transcript: String, song: Song, section index: Int) -> Intent? {
    guard song.sections.indices.contains(index) else { return nil }
    let text = normalized(transcript)
    let section = song.sections[index]
    let spoken = section.name.replacingOccurrences(of: "_", with: " ")
    if loopHere.test(text) {
        return Intent(reply: "Looping the \(spoken)", ops: [Op(.loopSection, section: sectionName(index, in: song))])
    }
    var sections = song.sections
    let leaving = partsNamed((dropHere.exec(text) ?? takeOutHere.exec(text))?[1], in: song)
    if !leaving.isEmpty {
        guard leaving.contains(where: { !section.silent.contains($0) }) else {
            return Intent(reply: "The \(leaving.joined(separator: ", ")) already sits out the \(spoken)", ops: [])
        }
        sections[index].silent += leaving.filter { !section.silent.contains($0) }
        // A section is never left with nothing playing, so say what really went.
        let ops = [Op(.setSections, sections: sections)]
        let left = applyOps(song, ops, takes: []).song.sections[index].silent.filter { leaving.contains($0) && !section.silent.contains($0) }
        guard !left.isEmpty else { return Intent(reply: "Nothing else plays in the \(spoken), so the \(leaving.joined(separator: ", ")) stays", ops: []) }
        return Intent(reply: "\(left.joined(separator: ", ")) out of the \(spoken)", ops: ops)
    }
    let returning = partsNamed(backHere.exec(text)?[1], in: song).filter(section.silent.contains)
    guard !returning.isEmpty else { return nil }
    sections[index].silent.removeAll(where: returning.contains)
    return Intent(reply: "\(returning.joined(separator: ", ")) back in the \(spoken)", ops: [Op(.setSections, sections: sections)])
}
