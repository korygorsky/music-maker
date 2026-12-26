import Foundation
import LumoraCore
import Testing
@testable import LumoraIntent

struct CompactAnswerTests {
    static let song = Song(
        bpm: 122, key: "D minor", style: "disco", progression: [ChordSlot(chord: "Dm7", bars: 2), ChordSlot(chord: "G", bars: 2)],
        tracks: [Track(.bass), Track(.keys).with { $0.fx.reverb = 0.2 }], playing: true
    )

    /// The song after an answer in the compact format, and what was skipped.
    static func after(_ ops: String, command: String = #"{"do":"none","name":""}"#) throws -> (song: Song, intent: Intent, skipped: [String]) {
        let json = #"{"reply":"ok","ops":["# + ops + #"],"command":"# + command + "}"
        let read = try JSONDecoder().decode(CompactAnswer.self, from: Data(json.utf8)).intent(for: SongView(song))
        return (applyOps(song, read.intent.ops, takes: []).song, read.intent, read.skipped)
    }

    static func op(_ verb: String, on: String, set: String = "", chords: String = "", sections: String = "") -> String {
        #"{"do":"\#(verb)","on":"\#(on)","set":[\#(set)],"chords":[\#(chords)],"sections":[\#(sections)]}"#
    }

    static func change(_ field: String, _ to: String) -> String { #"{"field":"\#(field)","to":"\#(to)"}"# }

    @Test func `a change to a part changes that field and nothing else`() throws {
        let result = try Self.after(Self.op("set", on: "keys", set: Self.change("fx.reverb", "0.6") + "," + Self.change("volume", "0.3")))
        let keys = try #require(result.song.tracks.first { $0.id == "keys" })
        #expect(keys == Self.song.tracks[1].with { $0.fx.reverb = 0.6; $0.volume = 0.3 })
        #expect(result.song.tracks[0] == Self.song.tracks[0])
        #expect(result.skipped.isEmpty)
    }

    @Test func `two edits to one part build on each other`() throws {
        let result = try Self.after(Self.op("set", on: "bass", set: Self.change("pattern", "walking")) + "," + Self.op("set", on: "bass", set: Self.change("octave", "3")))
        let bass = try #require(result.song.tracks.first { $0.id == "bass" })
        #expect(bass.pattern == .walking)
        #expect(bass.octave == 3)
    }

    @Test func `a new part gets its role's defaults, and the style's drums`() throws {
        let result = try Self.after(Self.op("add", on: "drums") + "," + Self.op("add", on: "arp2", set: Self.change("role", "arp") + "," + Self.change("octave", "6")) + "," + Self.op("add", on: "tambourine"))
        #expect(result.song.tracks.first { $0.id == "drums" }?.pattern == .disco)
        #expect(result.song.tracks.first { $0.id == "arp2" } == Track(.arp, id: "arp2").with { $0.octave = 6 })
        #expect(result.song.tracks.first { $0.id == "tambourine" }?.role == .perc)
        #expect(result.song.tracks.first { $0.id == "tambourine" }?.instrument == .tambourine)
    }

    @Test func `the song's own values, chords and sections`() throws {
        let result = try Self.after(
            Self.op("set", on: "song", set: Self.change("bpm", "110") + "," + Self.change("style", "house")) + ","
                + Self.op("chords", on: "song", chords: #"{"chord":"Am","bars":2},{"chord":"F","bars":2}"#) + ","
                + Self.op("sections", on: "song", sections: #"{"name":"verse","bars":4,"silent":["bass"]},{"name":"chorus","bars":4,"silent":[]}"#)
        )
        #expect(result.song.bpm == 110)
        #expect(result.song.style == "house")
        #expect(result.song.progression.map(\.chord) == ["Am", "F"])
        #expect(result.song.sections.map(\.name) == ["verse", "chorus"])
        #expect(result.song.sections[0].silent == ["bass"])
    }

    @Test func `remove, record, arrange, loop, play and stop`() throws {
        #expect(try Self.after(Self.op("remove", on: "bass")).song.tracks.map(\.id) == ["keys"])
        #expect(try Self.after(Self.op("record", on: "keys", set: Self.change("bars", "2"))).intent.ops == [Op(.recordMelody, trackId: "keys", bars: 2)])
        #expect(try Self.after(Self.op("arrange", on: "song", set: Self.change("seconds", "120"))).intent.ops == [Op(.arrangeSong, seconds: 120)])
        #expect(try Self.after(Self.op("arrange", on: "song")).intent.ops == [Op(.arrangeSong)])
        #expect(try Self.after(Self.op("loop", on: "chorus")).intent.ops == [Op(.loopSection, section: "chorus")])
        #expect(try Self.after(Self.op("loop", on: "song")).intent.ops == [Op(.loopSection)])
        #expect(try !Self.after(Self.op("stop", on: "song")).song.playing)
    }

    @Test func `what can't be read is skipped and named, and the rest still applies`() throws {
        let result = try Self.after(
            Self.op("set", on: "strings", set: Self.change("volume", "0.9")) + ","
                + Self.op("set", on: "bass", set: Self.change("instrument", "tuba") + "," + Self.change("volume", "loud") + "," + Self.change("muted", "true"))
        )
        #expect(result.skipped == ["no part called strings", "bass: instrument tuba", "bass: volume loud"])
        #expect(result.song.tracks.first { $0.id == "bass" }?.muted == true)
        #expect(result.song.tracks.first { $0.id == "bass" }?.instrument == Self.song.tracks[0].instrument)
    }

    @Test func `text that can be cleared`() throws {
        let result = try Self.after(Self.op("set", on: "keys", set: Self.change("steps", "x---x---x---x---")) + "," + Self.op("set", on: "keys", set: Self.change("steps", "none")))
        #expect(result.song.tracks.first { $0.id == "keys" }?.steps == nil)
    }

    @Test func `song commands`() throws {
        #expect(try Self.after("", command: #"{"do":"save","name":"Sunset Disco"}"#).intent.songCommand == SongCommand(.save, name: "Sunset Disco"))
        #expect(try Self.after("", command: #"{"do":"save","name":""}"#).intent.songCommand == SongCommand(.save))
        #expect(try Self.after("").intent.songCommand == nil)
    }

    @Test func `the compact schema builds, has no nullable field, and names every field a part has`() throws {
        let sent = String(decoding: try JSONEncoder().encode(IntentShape.compactSchema), as: UTF8.self)
        #expect(!sent.contains("\"null\""))
        for field in CompactAnswer.trackFields { #expect(sent.contains("\"\(field)\"")) }
        // Every field of a part can be set: none was added to Track without being added here.
        var track = Track(.keys)
        for field in CompactAnswer.trackFields where field != "role" {
            let to = ["instrument": "organ", "pattern": "stabs", "rate": "1/16", "muted": "true", "steps": "x...", "melody": "take1", "lyrics": "la"][field] ?? "0.5"
            #expect(CompactAnswer.apply(.init(field: field, to: to), to: &track), "\(field)")
        }
    }

    @Test func `the compact prompt keeps the advice and drops the old format's words`() {
        let prompt = IntentPrompt.system(.compact)
        #expect(prompt.contains("How to hear requests:"))
        for word in ["update_track", "set_progression", "melody_id", "song_command", "set_sections", "add_track"] { #expect(!prompt.contains(word), "\(word)") }
        #expect(IntentPrompt.system(.full) == IntentPrompt.system)
    }
}
