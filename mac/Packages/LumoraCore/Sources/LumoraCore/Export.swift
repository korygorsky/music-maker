// "Export it": the song as a file to keep or send. A whole sentence, so "save it" stays keeping the song in
// Songs, and "send the bass to the back" stays a change.

import Foundation

private let thing = "(?:it|this|that|the song|this song|my song|the track|the whole (?:thing|song))"
private let format = "(?:an? |the )?(?:audio file|audio|file|mp3|m4a|wav)(?: file)?"
private let after = "(?: (?:now|for me|please|so i can (?:send|share) it|i can (?:send|share)|with (?:a friend|someone|my (?:friends?|family|mom|dad))|to (?:a friend|someone|my (?:phone|friends?|family|mom|dad))))*"
private let exportWords = JSRegex(
    "^(?:(?:ok|okay|now|please|and|so|hey) )*(?:can (?:you|i|we) |could (?:you|i|we) |how do i |let s |lets |i want to |i wanna |i d like to |i would like to )?(?:"
        + "(?:export|download)(?: \(thing))?(?: (?:as|to) \(format))?"
        + "|share \(thing)|send \(thing)(?= (?:to|with) )"
        + "|render \(thing) (?:as|to) \(format)"
        + "|(?:save|make|turn) \(thing)(?: (?:as|into|to))? \(format)"
        + "|(?:give|get) me (?:an? |the )?(?:audio file|file|mp3|m4a|wav)"
        + ")\(after)$")

/// Whether a sentence asks for the song as a file. Only when that is all it asks: "export it and make it louder"
/// is read as any other sentence.
public func asksForExport(_ transcript: String) -> Bool {
    // Speech recognition adds commas and a question mark as it pleases.
    let words = normalized(transcript).split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    return exportWords.test(words)
}

extension Song {
    /// Something would be heard: there's a part, and not every part is silenced.
    public var hasSomethingToHear: Bool { tracks.contains { !$0.muted } }
}
