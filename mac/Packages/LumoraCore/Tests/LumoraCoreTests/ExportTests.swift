import Testing
@testable import LumoraCore

struct ExportWordsTests {
    @Test(arguments: [
        "export it", "Export.", "export the song", "export this as an mp3", "render it as a file", "save it as an audio file",
        "Export it, please.", "OK, export it", "save this as an mp3 file", "export the song as an MP3 file", "export this song", "export it now",
        "export it for me", "can I export it?", "how do I export it?", "I wanna export it", "give me the file", "make it a file", "share it with my friends",
        "Could you share it, please?", "send it to my phone", "save it as a file",
        "make it an mp3", "give me a file I can send", "can you export it?", "I'd like to export this", "send it to a friend", "download it", "share it",
        "turn it into an mp3", "save this as an mp3",
    ])
    func `asks for the song as a file`(line: String) { #expect(asksForExport(line)) }

    @Test(arguments: [
        "save it", "save this as sunset", "save this as export", "send the bass to the back", "make it a song", "make it sadder", "share the melody between the keys and the arp",
        "render the drums louder", "export quality drums", "bounce", "bounce it", "let's bounce", "share", "render it", "export it and make it louder",
        "save it as an audio file called sunset", "make it a file of drums", "send it", "give me a disco beat", "turn it into an organ", "download more drums", "what can I say?",
    ])
    func `and what doesn't`(line: String) { #expect(!asksForExport(line)) }
}
