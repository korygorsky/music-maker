// Every golden case must come out of LumoraCore as the same JSON. The cases and their first answers came from
// the web app this replaced; `LUMORA_RECORD=1 swift test` writes LumoraCore's answers over the ones that differ.

import Foundation
import GoldenRecorder
import Testing
@testable import LumoraCore

private let takes: [MelodyTake] = Golden.ops.at("takes").decoded()

private func takeSet(_ name: String) -> [MelodyTake] {
    switch name {
    case "none": []
    case "one": [takes[0]]
    default: takes
    }
}

private func optional<T: Encodable>(_ value: T?) -> JSONValue { value.map(json) ?? .null }

@Suite("Golden: theory", .saves(Golden.theory.file))
struct TheoryGoldenTests {
    let g = Golden.theory

    @Test func chords() {
        for c in g.at("chords").array {
            let symbol = c.at("symbol").string
            expectSame(optional(parseChord(symbol)), c.at("chord"), "parseChord(\(symbol.debugDescription))")
        }
    }

    @Test func keys() {
        for c in g.at("keys").array {
            let text = c.at("text").string
            let key = parseKey(text)
            expectSame(json(key), c.at("key"), "parseKey(\(text.debugDescription))")
            expectSame(json(keyName(key)), c.at("name"), "keyName(parseKey(\(text.debugDescription)))")
        }
    }

    @Test func pitchClasses() {
        for c in g.at("pitchClasses").array {
            let name = c.at("name").string
            expectSame(optional(parsePitchClass(name)), c.at("pc"), "parsePitchClass(\(name.debugDescription))")
        }
    }

    @Test func keyChangesMoveChords() {
        let chords = g.at("moveChords").array[0].array.map(\.string)
        for c in g.at("moves").array {
            let from = c.at("from").string, to = c.at("to").string
            let move = chordMover(from: parseKey(from), to: parseKey(to))
            expectSame(json(chords.map(move)), c.at("out"), "\(from) → \(to)")
        }
    }

    @Test func voicings() {
        for c in g.at("voicings").array {
            let names = c.at("chords").array.map(\.string)
            let center = c.at("center").int
            var previous: [Int]?
            let led = names.map { name in
                let v = voiceChord(parseChord(name)!, center: center, previous: previous)
                previous = v
                return v
            }
            let alone = names.map { voiceChord(parseChord($0)!, center: center, previous: nil) }
            expectSame(json(led), c.at("led"), "led \(names) at \(center)")
            expectSame(json(alone), c.at("alone"), "alone \(names) at \(center)")
        }
        for c in g.at("chordNotes").array {
            let notes = chordNotes(parseChord(c.at("chord").string)!, octave: c.at("octave").int)
            expectSame(json(notes), c.at("notes"), "chordNotes \(c.at("chord").string) \(c.at("octave").int)")
        }
    }

    @Test func names() {
        for c in g.at("midiNames").array { expectSame(json(midiName(c.at("midi").int)), c.at("name"), "midiName(\(c.at("midi").int))") }
        for c in g.at("pitchClassNames").array { expectSame(json(pitchClassName(c.at("pc").int)), c.at("name"), "pitchClassName(\(c.at("pc").int))") }
        for c in g.at("spellings").array {
            let key = parseKey(c.at("key").string)
            expectSame(json((0..<12).map { spellPitchClass($0, in: key) }), c.at("names"), "spellings in \(c.at("key").string)")
        }
    }

    /// Math.pow and Math.log2 round differently from Darwin's pow and log2 in the last bit, so these are
    /// compared to within a millionth of a cent. (A record run leaves the numbers that are that close alone.)
    @Test func frequencies() {
        for c in g.at("hz").array {
            expectClose(midiToHz(c.at("midi").number), c.at("hz"), { abs(1200 * log2($0 / $1)) < 1e-6 }, "midiToHz(\(c.at("midi").int))")
        }
        for c in g.at("toMidi").array {
            expectClose(hzToMidi(c.at("hz").number), c.at("midi"), { abs($0 - $1) < 1e-8 }, "hzToMidi(\(c.at("hz").number))")
        }
    }
}

@Suite("Golden: song ops", .saves(Golden.ops.file))
struct OpsGoldenTests {
    let g = Golden.ops
    var songs: [String: Song] {
        Dictionary(uniqueKeysWithValues: g.at("songs").members.map { ($0.key, $0.value.decoded(Song.self)) })
    }

    @Test func applyingOps() throws {
        let songs = songs
        let cases = g.at("cases").array
        #expect(cases.count > 400)
        for c in cases {
            let name = c.at("name").string
            let before = songs[c.at("song").string]!
            let ops: [Op] = try c.at("ops").decode()
            let result = applyOps(before, ops, takes: takeSet(c.at("takes").string))
            expectSame(json(result), c.at("result"), name)
            let described = JSONValue.array(ops.map { describeOp($0, before: before, after: result.song) })
            expectSame(described, c.at("described"), ordered: true, "\(name): described")
        }
    }

    @Test func helpers() {
        let songs = songs
        for c in g.at("helpers").array {
            let name = c.at("song").string
            let song = songs[name]!
            expectSame(json(song.loopBars), c.at("loopBars"), "\(name) loopBars")
            expectSame(json(song.tracks.map { attachTake(song, trackId: $0.id, takeId: "take9").tracks }), c.at("attach"), "\(name) attach")
            expectSame(json(attachTake(song, trackId: "nope", takeId: "take9").tracks), c.at("attachMissing"), "\(name) attach missing")
            expectSame(json(song.tracks.map { toggleMuted(song, trackId: $0.id).tracks.map(\.muted) }), c.at("toggleMuted"), "\(name) toggleMuted")
            expectSame(json(togglePlaying(song).playing), c.at("togglePlaying"), "\(name) togglePlaying")
            let found = ["bass", "BASS", " drums ", "tambourine", "perc", "lead", "nope", ""].map { findTrack(in: song, $0)?.id }
            expectSame(json(found), c.at("find"), "\(name) find")
            let ids = ["bass", "drums", "Lead!", "", "tambourine", "chords"].map { uniqueId(in: song, base: $0) }
            expectSame(json(ids), c.at("uniqueIds"), "\(name) uniqueId")
        }
    }

    @Test func madeTracks() {
        expectSame(json(Role.allCases.map { Track($0) }), g.at("madeTracks"), "makeTrack for every role")
        let made = [
            Track(.arp).with { $0.fx.reverb = 0.9 },
            Track(.pad, id: "strings").with {
                $0.instrument = .strings
                $0.volume = 0.2
            },
            Track(.vocal).with {
                $0.melodyId = "take1"
                $0.lyrics = "hey"
                $0.transpose = 12
            },
        ]
        expectSame(json(made), g.at("madeWith"), "makeTrack with overrides")
    }

    @Test func lyricsAndSummaries() {
        let tracks = [
            Track(.vocal).with { $0.melodyId = "take1" },
            Track(.vocal).with {
                $0.melodyId = "take1"
                $0.lyrics = "own words"
            },
            Track(.vocal).with { $0.melodyId = "take3" },
            Track(.vocal).with { $0.melodyId = "nope" },
            Track(.vocal),
            Track(.vocal).with { $0.lyrics = "" },
        ]
        expectSame(json(tracks.map { $0.sungLyrics(takes: takes) }), g.at("lyrics"), "trackLyrics")
        expectSame(json(takes.map(TakeSummary.init)), g.at("summaries"), "summarizeTake")
        expectSame(json(takes), g.at("takes"), "takes round-trip")
    }
}

@Suite("Golden: patterns", .saves(Golden.patterns.file))
struct PatternsGoldenTests {
    let g = Golden.patterns
    var songs: [String: Song] {
        Dictionary(uniqueKeysWithValues: g.at("songs").members.map { ($0.key, $0.value.decoded(Song.self)) })
    }

    /// The steps the generator asked about: two loops, a stretch far in, and before the start.
    private func steps(_ song: Song) -> [Int] {
        let loop = song.loopBars * stepsPerBar
        return Array(0..<loop * 2) + Array(10000..<10024) + Array(123456..<123476) + [-1, -17]
    }

    @Test func playback() {
        let songs = songs
        let cases = g.at("playback").array
        #expect(cases.count > 300)
        for c in cases {
            let name = c.at("song").string
            let song = songs[name]!
            let track: Track = c.at("track").decoded()
            // The track plays in its song, as in the app, so the arrangement works it out up front.
            var withTrack = song
            withTrack.tracks = [track]
            let arrangement = Arrangement(song: withTrack, takes: takes)
            let events = steps(song).compactMap { step -> JSONValue? in
                let events = arrangement.events(for: track, at: step)
                return events.isEmpty ? nil : .array([.number(Double(step)), json(events)])
            }
            expectSame(.array(events), c.at("events"), "\(track.id) (\(track.pattern.rawValue)) on \(name)")
            // A track from outside the song (it has none, so that's certain), worked out step by step, plays the
            // same at every step. The free function the web app calls is that path in one call; it builds an
            // Arrangement each time, so two steps are enough to show it's wired up.
            var bare = song
            bare.tracks = []
            let outside = Arrangement(song: bare, takes: takes)
            #expect(steps(song).allSatisfy { outside.events(for: track, at: $0) == arrangement.events(for: track, at: $0) })
            #expect(steps(song).prefix(2).allSatisfy { eventsAt(track, song: song, absStep: $0, takes: takes) == arrangement.events(for: track, at: $0) })
        }
    }

    @Test func chords() {
        let songs = songs
        for c in g.at("chords").array {
            let name = c.at("song").string
            let song = songs[name]!
            let at = steps(song).map { step -> JSONValue in
                guard let at = chordAt(song, absStep: step) else { return .null }
                return .object([
                    JSONMember("step", .number(Double(step))),
                    JSONMember("chord", .string(at.slot.chord)),
                    JSONMember("bars", .number(Double(at.slot.bars))),
                    JSONMember("slotIndex", .number(Double(at.slotIndex))),
                    JSONMember("barInSlot", .number(Double(at.barInSlot))),
                    JSONMember("next", .string(at.next.symbol)),
                ])
            }
            expectSame(.array(at), c.at("at"), "chordAt on \(name)")
        }
    }

    @Test func registerShifts() {
        for c in g.at("shifts").array {
            let role = Role(rawValue: c.at("role").string)!
            let octave = c.at("octave").int
            let take = takes.first { $0.id == c.at("take").string }!
            let shift = registerShift(Track(role).with { $0.octave = octave }, take)
            expectSame(json(shift), c.at("shift"), "registerShift \(role) octave \(octave) \(take.id)")
        }
    }

    @Test func hashes() {
        for c in g.at("hashes").array {
            let x = c.array
            let n = x[0].int, salt = x[1].int
            expectSame(.number(hash(n, salt)), x[2], "hash(\(n), \(salt))")
        }
    }
}

@Suite("Golden: the offline rules", .saves(Golden.parser.file))
struct ParserGoldenTests {
    let g = Golden.parser
    var library: LibraryView { g.at("library").decoded() }

    @Test func sentencesInEveryContext() throws {
        let library = library
        struct Context {
            var song: Song
            var takes: [MelodyTake]
            var lastTrackId: String?
        }
        var contexts: [String: Context] = [:]
        for m in g.at("contexts").members {
            contexts[m.key] = Context(song: m.value.at("song").decoded(), takes: m.value.at("takes").decoded(), lastTrackId: m.value.at("lastTrackId").optionalString)
        }
        let cases = g.at("cases").array
        #expect(cases.count > 1000)
        for c in cases {
            let ctx = contexts[c.at("context").string]!
            let transcript = c.at("transcript").string
            let label = "\(transcript.debugDescription) in \(c.at("context").string)"
            let intent = parseLocally(transcript, song: ctx.song, context: LocalContext(takes: ctx.takes, lastTrackId: ctx.lastTrackId, library: library))
            expectSame(json(intent), c.at("intent"), label)
            let result = applyOps(ctx.song, intent.ops, takes: ctx.takes)
            let applied = c.at("applied")
            expectSame(optional(result.record), applied.at("record"), "\(label): record")
            expectSame(json(result.warnings), applied.at("warnings"), "\(label): warnings")
            expectSame(json(result.song.tracks.map(\.id)), applied.at("tracks"), "\(label): tracks")
            let described = JSONValue.array(intent.ops.map { describeOp($0, before: ctx.song, after: result.song) })
            expectSame(described, c.at("described"), ordered: true, "\(label): described")
        }
    }

    /// Conversations replayed sentence by sentence, as the app does.
    @Test func sessions() {
        let library = library
        for s in g.at("sessions").array {
            let ids = Set(s.at("takes").array.map(\.string))
            // One session sang its own take1 (the video's); the rest use the shared takes.
            let sung = ids == ["take1"] ? [sungTake] : takes.filter { ids.contains($0.id) }
            var song = Song.empty()
            var lastTrackId: String?
            for step in s.at("steps").array {
                let line = step.at("line").string
                let before = song
                let intent = parseLocally(line, song: song, context: LocalContext(takes: sung, lastTrackId: lastTrackId, library: library))
                let result = applyOps(song, intent.ops, takes: sung)
                song = result.song
                lastTrackId = intent.ops.compactMap { $0.track?.id }.filter { !$0.isEmpty }.last ?? lastTrackId
                expectSame(json(intent), step.at("intent"), line)
                expectSame(json(result), step.at("result"), "\(line): result")
                let described = JSONValue.array(intent.ops.map { describeOp($0, before: before, after: result.song) })
                expectSame(described, step.at("described"), ordered: true, "\(line): described")
            }
        }
    }

    /// The take the video's session sang (cases.ts's sungTake): its notes and words are in the golden contexts.
    private var sungTake: MelodyTake { g.at("contexts").at("video").at("takes").array[0].decoded() }

    @Test func progressionsAndSongCommands() {
        let library = library
        for c in g.at("progressions").array {
            let t = c.array[0].string
            expectSame(optional(extractProgression(t)), c.array[1], "extractProgression(\(t.debugDescription))")
        }
        for c in g.at("songCommands").array {
            let t = c.array[0].string
            expectSame(optional(parseSongCommand(t, library: library)), c.array[1], "parseSongCommand(\(t.debugDescription))")
        }
    }
}

@Suite("Golden: validation", .saves(Golden.validation.file))
struct ValidationGoldenTests {
    let g = Golden.validation

    private func decode(_ schema: String, _ input: JSONValue) -> JSONValue? {
        func attempt<T: Codable>(_ type: T.Type) -> JSONValue? { (try? input.decode(T.self)).map(orderedJSON) }
        switch schema {
        case "Fx": return attempt(Fx.self)
        case "ChordSlot": return attempt(ChordSlot.self)
        case "Track": return attempt(Track.self)
        case "Song": return attempt(Song.self)
        case "Op": return attempt(Op.self)
        case "SongCommand": return attempt(SongCommand.self)
        case "Intent": return attempt(Intent.self)
        case "MelodyNote": return attempt(MelodyNote.self)
        case "MelodyTake": return attempt(MelodyTake.self)
        case "TakeSummary": return attempt(TakeSummary.self)
        case "Exchange": return attempt(Exchange.self)
        case "LibraryView": return attempt(LibraryView.self)
        case "IntentRequest": return attempt(IntentRequest.self)
        case "IntentResponse": return attempt(IntentResponse.self)
        default: fatalError("unknown schema \(schema)")
        }
    }

    /// What each schema accepts, and what it makes of it (null when it refuses). First recorded from zod.
    @Test func schemasAcceptWhatZodAccepts() {
        let cases = g.at("cases").array
        #expect(cases.count > 500)
        for c in cases {
            let schema = c.at("schema").string
            let input = c.at("input")
            let decoded = decode(schema, input.value)
            let label = "\(schema) \(input.value.text.prefix(400))"
            expectSame(.bool(decoded != nil), c.at("ok"), "\(label): ok")
            expectSame(decoded ?? .null, c.at("output"), ordered: true, label)
        }
    }

    @Test func storedSongsReadBack() {
        for c in g.at("stored").array {
            let input = c.at("input")
            let store = MemoryStore([SongLibrary.songsKey: JSONValue.array([input.value]).text])
            let kept = SongLibrary(store: store).list()
            let label = String(input.value.text.prefix(400))
            #expect(kept.count <= 1, "\(label)")
            expectSame(.bool(!kept.isEmpty), c.at("kept"), "\(label): kept")
            expectSame(kept.first.map(orderedJSON) ?? .null, c.at("output"), ordered: true, label)
        }
    }
}

@Suite("Golden: tap tempo and song names", .saves(Golden.misc.file))
struct MiscGoldenTests {
    let g = Golden.misc

    @Test func taps() {
        for c in g.at("taps").array {
            var tapper = TapTempo()
            // A time of -1 is a reset; a tap reads null until there's a tempo to tell.
            for (time, expected) in zip(c.at("times").array, c.at("readings").array) {
                let reading: JSONValue
                if time.number == -1 {
                    tapper.reset()
                    reading = .string("reset")
                } else if let tempo = tapper.tap(at: time.number) {
                    reading = .object([JSONMember("bpm", .number(tempo.bpm)), JSONMember("taps", .number(Double(tempo.taps)))])
                } else {
                    reading = .null
                }
                expectSame(reading, expected, "tap at \(time.number)")
            }
        }
    }

    @Test func songNames() {
        for c in g.at("names").array {
            let raw = c.array[0].string
            expectSame(optional(songName(raw)), c.array[1], "songName(\(raw.debugDescription))")
        }
    }
}
