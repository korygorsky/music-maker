import Testing
@testable import LumoraCore

struct ExportWordsTests {
    @Test(arguments: [
        "export it", "Export.", "export the song", "export this as an mp3", "bounce it", "render it please", "save it as an audio file",
        "make it an mp3", "give me a file I can send", "can you export it?", "I'd like to export this", "send it to a friend", "download it", "share it",
        "turn it into an mp3", "save this as an mp3",
    ])
    func `asks for the song as a file`(line: String) { #expect(asksForExport(line)) }

    @Test(arguments: [
        "save it", "save this as sunset", "save this as export", "send the bass to the back", "make it a song", "make it sadder", "share the melody between the keys and the arp",
        "render the drums louder", "export quality drums", "give me a disco beat", "turn it into an organ", "download more drums", "what can I say?",
    ])
    func `and what doesn't`(line: String) { #expect(!asksForExport(line)) }
}
