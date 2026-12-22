import Foundation
import LumoraCore
@testable import LumoraInput
import Testing
@testable import LumoraStudio

@MainActor
@Suite("Panels")
struct PanelTests {
    let scheduler = ManualScheduler()

    @Test("an entry prints as the web app's stream does")
    func streamPrinting() {
        let log = StreamLog(scheduler: scheduler, clock: { scheduler.now })
        let id = log.push(StreamField("t", .raw("1.50s")), StreamField("event", "voice.prompt"), StreamField("intent", .raw("…")))
        #expect(log.entries[0].text == "{\n  \"t\": 1.50s,\n  \"event\": \"voice.prompt\",\n  \"intent\": …\n}")
        // Filling in keeps a field's place; new ones go last.
        log.fill(id, StreamField("intent", .json(.object([JSONMember("action", .string("compose.set_progression")), JSONMember("bars", .array([.number(2), .number(1)]))]))),
                 StreamField("via", "offline rules"))
        #expect(log.entries[0].text == """
        {
          "t": 1.50s,
          "event": "voice.prompt",
          "intent": { "action": "compose.set_progression", "bars": [2, 1] },
          "via": "offline rules"
        }
        """)
        #expect(log.entries[0].tokens.first { $0.text == "\"voice.prompt\"" }?.kind == .string)
        #expect(log.entries[0].tokens.first { $0.text == "\"event\"" }?.kind == .key)
        #expect(log.entries[0].tokens.first { $0.text == "1.50s" }?.kind == .number)
    }

    @Test("a list of objects prints one to a line")
    func streamLists() {
        let edits: StreamValue = .list([.json(.object([JSONMember("action", .string("a"))])), .json(.object([JSONMember("muted", .bool(true)), JSONMember("bpm", .number(121.5))]))])
        #expect(StreamPrinter.block([StreamField("intent", edits)]).map(\.text).joined() == """
        {
          "intent": [
            { "action": "a" },
            { "muted": true, "bpm": 121.5 }
          ]
        }
        """)
    }

    @Test("the stream keeps the newest 18 entries, each highlighted for a moment")
    func streamLimit() {
        let log = StreamLog(scheduler: scheduler, clock: { scheduler.now })
        for i in 0..<25 { log.push(StreamField("i", .number(i))) }
        #expect(log.entries.count == 18)
        #expect(log.entries.first?.fields == [StreamField("i", .number(7))])
        #expect(log.entries.filter(\.isFresh).count == 18)
        scheduler.advance(by: 1.3)
        #expect(log.entries.filter(\.isFresh).isEmpty)
    }

    @Test("the header shows the song and the last eight seconds")
    func streamHeader() {
        let log = StreamLog(scheduler: scheduler, clock: { scheduler.now })
        scheduler.advance(by: 75.9)
        log.showSession(.empty())
        #expect(log.header.map(\.text).joined() == #"{ "session": "C minor", "bpm": 120, "style": "none", "window": "00:01:07-00:01:15", "stream": "live" }"#)
    }

    @Test("tapping shows the estimate settle, sets the tempo, and reports the run once it stops")
    func taps() {
        let button = TapButton(scheduler: scheduler)
        var tempos: [Double] = [], runs: [TapTempo.Reading] = []
        button.onTempo = { tempos.append($0) }
        button.onRunEnd = { runs.append($0) }
        button.showTempo(118)
        #expect(button.tempo == "118" && button.count == "")
        button.tap(at: 10)
        #expect(button.count == "· 1" && tempos.isEmpty)
        button.tap(at: 10.5)
        button.tap(at: 11)
        #expect(button.tempo == "120.0" && button.count == "· 3/10" && button.beats == 3)
        #expect(tempos == [120, 120])
        button.showTempo(120) // the song following along doesn't cut the run short
        #expect(button.tempo == "120.0")
        scheduler.advance(by: 2.1)
        #expect(runs.map(\.bpm) == [120] && runs.map(\.taps) == [3])
        #expect(button.tempo == "120" && button.count == "")
    }

    @Test("another song drops a run of taps without reporting it")
    func tapsReset() {
        let button = TapButton(scheduler: scheduler)
        var ended = false
        button.onRunEnd = { _ in ended = true }
        button.tap(at: 1)
        button.tap(at: 1.5)
        button.reset()
        scheduler.advance(by: 5)
        #expect(!ended && button.count == "")
    }

    @Test("the note display words a reading as the web app does, and keeps the last one while nobody sings")
    func hud() {
        let hud = NoteHud()
        hud.show()
        #expect(hud.isVisible && hud.isSilent)
        hud.update(LiveReading(midi: 58, hz: 233.4, cents: -12, level: 0.634, noteSeconds: 0.256, beat: "1/8"))
        #expect(!hud.isSilent)
        #expect(hud.display == NoteHud.Display(letter: "A#", octave: "3", duration: "0.26s", durationDetail: "256 ms · 1/8 BEAT", held: 0.256,
                                               frequency: "233.4 Hz", midi: "#58", level: "63%", cents: "-12¢", needle: 0.38))
        hud.update(nil)
        #expect(hud.isSilent && hud.display.letter == "A#")
    }

    @Test("chips point out the effects that matter")
    func badges() {
        var track = Track(.keys)
        track.fx = Fx(reverb: 0.9, delay: 0.9, phaser: 0.04, leslie: 0.5, chorus: 0, distortion: 0.2, filter: 0.5)
        track.humanize = 0.4
        #expect(TrackChip.badges(track) == ["leslie", "distortion", "filter", "live"])
        track.fx = Fx()
        track.humanize = 0
        #expect(TrackChip.badges(track).isEmpty)
    }

    @Test("a song's chips keep their identity as it changes")
    func chips() {
        let chips = TrackChips()
        var song = Song.empty()
        song.tracks = [Track(.chords), Track(.bass)]
        chips.show(song)
        let bass = chips.chips[1]
        song.tracks = [song.tracks[1].with { $0.muted = true }, Track(.drums)]
        chips.show(song)
        #expect(chips.chips.map(\.id) == ["bass", "drums"])
        #expect(chips.chips[0] === bass && bass.isMuted)
        chips.flash("bass")
        chips.flash("gone")
        #expect(bass.hits == 1 && chips.chips[1].hits == 0)
    }

    @Test("a saved song is described by its key, tempo, tracks and age", arguments: [
        (0.0, "just now"), (180, "3 min ago"), (7200, "2 h ago"), (90_000, "yesterday"), (400_000, "5 days ago"),
    ])
    func savedSongs(seconds: Double, age: String) {
        var song = Song.empty()
        song.tracks = [Track(.bass)]
        let saved = StoredSong(id: "1", name: "x", draft: false, savedAt: 1_000_000, song: song, takes: [])
        #expect(describeSaved(saved, now: Date(timeIntervalSince1970: 1000 + seconds)) == "C minor · 120 BPM · 1 track · saved \(age)")
    }
}

@Suite("Keyboard shortcuts")
struct ShortcutTests {
    @Test("the web app's keys do what they did", arguments: [
        (KeyPress(.space), Shortcut.holdToTalk), (KeyPress(.enter), .focusTextEntry), (KeyPress(.character("/")), .focusTextEntry),
        (KeyPress(.character("m")), .toggleListenMode), (KeyPress(.character("m"), shift: true), .toggleMute),
        (KeyPress(.character("h")), .toggleOverlays), (KeyPress(.character("f")), .toggleFullScreen), (KeyPress(.character("p")), .togglePlaying),
        (KeyPress(.character("t")), .tapTempo), (KeyPress(.character("s")), .openSongs), (KeyPress(.character("r")), .sing), (KeyPress(.escape), .cancelTake),
    ])
    func onStage(press: KeyPress, shortcut: Shortcut) {
        #expect(Shortcut(press, focus: .stage) == shortcut)
        // Held down, a key acts once.
        #expect(Shortcut(KeyPress(press.key, shift: press.shift, isRepeat: true), focus: .stage) == .held)
        // While typing or in the songs panel, only Escape is ours.
        #expect(Shortcut(press, focus: .textEntry) == (press.key == .escape ? .leaveTextEntry : nil))
        #expect(Shortcut(press, focus: .songsPanel) == (press.key == .escape ? .closeSongs : nil))
        // On a button reached with Tab, Space is the button's; the rest still work.
        #expect(Shortcut(press, focus: .control) == (press.key == .space ? nil : shortcut))
    }

    @Test("other keys are left alone")
    func others() {
        #expect(Shortcut(KeyPress(.character("z")), focus: .stage) == nil)
    }
}

@Suite("Launch options")
struct LaunchOptionsTests {
    @Test("the plain launch plays through the speakers, listens to the mic and keeps songs in the usual place")
    func defaults() throws { // AppKit's own arguments start with one dash
        let options = try LaunchOptions(["-NSDocumentRevisionsDebugMode", "YES"])
        #expect(!options.isSilent && options.mic == .system && options.dataFolder == nil && options.report == nil)
    }

    @Test("the checking flags")
    func flags() throws {
        let options = try LaunchOptions(["--silent", "--data", "/tmp/songs", "--mic-file", "/tmp/a.wav", "--report", "/tmp/r.json"])
        #expect(options.isSilent)
        #expect(options.mic == .file(URL(filePath: "/tmp/a.wav")))
        #expect(options.dataFolder == URL(filePath: "/tmp/songs"))
        #expect(options.report == URL(filePath: "/tmp/r.json"))
        #expect(try LaunchOptions(["--no-mic"]).mic == .none)
        // Without its path a flag can't be guessed at: the app would use the real mic or the real songs.
        for flag in ["--data", "--mic-file", "--report"] {
            #expect(throws: LaunchOptions.BadFlag.missingPath(flag)) { try LaunchOptions(["--silent", flag]) }
            #expect(throws: LaunchOptions.BadFlag.missingPath(flag)) { try LaunchOptions([flag, "--silent"]) }
        }
        // Nor can a mistyped one be skipped, for the same reason.
        for flag in ["--no-mci", "--Silent", "--data=/tmp/songs", "--"] {
            #expect(throws: LaunchOptions.BadFlag.unknown(flag)) { try LaunchOptions(["--silent", flag]) }
        }
    }
}
