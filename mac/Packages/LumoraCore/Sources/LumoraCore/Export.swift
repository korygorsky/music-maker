// "Export it": the song as a file to keep or send. A whole sentence, so "save it" stays keeping the song in
// Songs, and "send the bass to the back" stays a change.

import Foundation

private let exportWords = JSRegex(
    "^(?:please |can you |could you |let s |lets |i want to |i d like to )?(?:"
        + "(?:export|bounce|render|download|share)(?: (?:it|this|that|the song|my song|the track|the whole (?:thing|song)))?(?: (?:as|to) (?:an? )?(?:audio file|audio|file|mp3|m4a|wav))?"
        + "|(?:save|make|give me|get me|turn)(?: (?:it|this|that|the song|my song))?(?: (?:as|into|to))? (?:an? )?(?:audio file|mp3|m4a|wav|file i can (?:send|share))"
        + "|send (?:it|this|the song) to (?:a friend|someone|my (?:phone|friends?))"
        + ")(?: please)?[.!?]?$")

/// Whether a sentence asks for the song as a file.
public func asksForExport(_ transcript: String) -> Bool {
    exportWords.test(normalized(transcript).replacingOccurrences(of: "'", with: " "))
}
