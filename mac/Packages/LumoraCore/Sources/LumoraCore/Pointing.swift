// Pointing: click a part or a section, then speak. What's pointed at is what "it", "this" and "here" mean, and
// stays so until it's clicked again or something else is.

import Foundation

public enum Pointed: Equatable, Sendable {
    /// A part, by its track's id.
    case part(String)
    /// A section, by its place in the song.
    case section(Int)

    /// Still in the song: the part hasn't been removed, the section still exists.
    func isThere(in song: Song) -> Bool {
        switch self {
        case .part(let id): song.tracks.contains { $0.id == id }
        case .section(let index): song.sections.indices.contains(index)
        }
    }
}

/// How an edit names a section: "verse", or "verse 2" for the second one called that.
public func sectionName(_ index: Int, in song: Song) -> String {
    let name = song.sections[index].name
    let nth = song.sections[...index].filter { $0.name == name }.count
    return nth > 1 ? "\(name) \(nth)" : name
}

/// Whether a sentence says which part it's about ("the bass", "piano"): then that part is meant, wherever the
/// pointing is.
public func namesAPart(_ transcript: String) -> Bool {
    let text = normalized(transcript)
    return roleWords.contains { $0.0.test(text) }
}

// "Loop this", "stay here": a whole sentence, about the place and nothing else.
private let loopHere = JSRegex("^(?:please )?(?:loop|repeat|stay on|stay|keep (?:it )?on|work on|keep playing)(?: (?:this|that|it|here|this (?:part|section|bit)|on this))?(?: please)?[.!]?$")
private let bringBack = JSRegex("\\b(?:unmute|bring|add|put)\\b")

/// What a sentence means when a section is pointed at and the sentence names none: "drop the bass" leaves it out
/// of that section, "bring the bass back" puts it back in, "loop this" stays on it. Nil when the sentence isn't
/// about the section, and it is then read as it always was.
public func parsePointed(_ transcript: String, song: Song, section index: Int) -> Intent? {
    guard song.sections.indices.contains(index) else { return nil }
    let text = normalized(transcript)
    let section = song.sections[index]
    let spoken = section.name.replacingOccurrences(of: "_", with: " ")
    // A section that's named is the one that's meant, pointed at or not.
    let words = Set(text.split { !$0.isLetter }.map(String.init))
    guard !song.sections.contains(where: { words.contains($0.name.replacingOccurrences(of: "_", with: " ")) }), !words.contains("song"), !words.contains("everywhere") else { return nil }
    if loopHere.test(text) {
        return Intent(reply: "Looping the \(spoken)", ops: [Op(.loopSection, section: sectionName(index, in: song))])
    }
    let named = roleWords.filter { $0.0.test(text) }.flatMap { word in song.tracks.filter { $0.role == word.1 }.map(\.id) }
    guard !named.isEmpty else { return nil }
    var sections = song.sections
    if removeWords.test(text) {
        let leaving = named.filter { !section.silent.contains($0) }
        guard !leaving.isEmpty else { return Intent(reply: "The \(named.joined(separator: ", ")) already sits out the \(spoken)", ops: []) }
        sections[index].silent += leaving
        return Intent(reply: "\(leaving.joined(separator: ", ")) out of the \(spoken)", ops: [Op(.setSections, sections: sections)])
    }
    let returning = named.filter(section.silent.contains)
    if bringBack.test(text), !returning.isEmpty {
        sections[index].silent.removeAll(where: returning.contains)
        return Intent(reply: "\(returning.joined(separator: ", ")) back in the \(spoken)", ops: [Op(.setSections, sections: sections)])
    }
    return nil
}
