// Ported from src/app/library.test.ts, src/app/session.test.ts, src/input/tapTempo.test.ts and
// src/ui/describe.test.ts.

import Foundation
import Testing
@testable import LumoraCore

private let sungTake = take("take1", bars: 2, startBar: 4, notes: [MelodyNote(step: 0, len: 2, midi: 62, velocity: 0.8)], lyrics: "hey")

private func entry(_ id: String, _ name: String, _ savedAt: Double, draft: Bool = false, bpm: Double = 120) -> StoredSong {
    var song = Song.empty()
    song.bpm = bpm
    return StoredSong(id: id, name: name, draft: draft, savedAt: savedAt, song: song, takes: [])
}

/// A store whose writes always fail, as a full disk does.
private final class FullStore: KeyValueStore {
    func value(forKey key: String) throws -> String? { nil }
    func setValue(_ value: String, forKey key: String) throws { throw StorageError.full }
    func setAside(_ key: String) throws -> String { throw StorageError.full }
}

@Suite("Song library")
struct LibraryTests {
    @Test func keepsSongsNewestFirstAndReplacesById() {
        let library = SongLibrary(store: MemoryStore())
        _ = library.put(entry("a", "Disco jam", 1))
        _ = library.put(entry("b", "Lofi", 2))
        _ = library.put(entry("a", "Disco jam", 3, bpm: 124))
        #expect(library.list().map(\.id) == ["a", "b"])
        #expect(library.list().map(\.song.bpm) == [124, 120])
    }

    @Test func remembersTheOpenSongWithItsTakes() {
        let store = MemoryStore()
        var song = entry("a", "Draft", 1, draft: true)
        song.takes = [sungTake]
        _ = SongLibrary(store: store).put(song)
        _ = SongLibrary(store: store).setOpen("a")
        #expect(SongLibrary(store: store).open() == song)
    }

    @Test func neverRemovesASongBecauseAnotherHasItsName() {
        let library = SongLibrary(store: MemoryStore())
        _ = library.put(entry("a", "Disco jam", 1))
        _ = library.put(entry("b", "Disco jam", 2))
        #expect(library.list().map(\.id) == ["b", "a"])
        #expect(library.find(named: " disco JAM")?.id == "b")
    }

    @Test func refusesANameThatIsntTidied() {
        let library = SongLibrary(store: MemoryStore())
        #expect(!library.put(entry("a", " padded ", 1)).succeeded)
        #expect(!library.put(entry("b", String(repeating: "x", count: 61), 1)).succeeded)
    }

    @Test func showsTheAINamedSongsFirstWithinTheLimit() {
        let library = SongLibrary(store: MemoryStore())
        _ = library.put(entry("n", "Named", 1))
        for i in 0..<5 { _ = library.put(entry("d\(i)", "Draft \(i)", Double(10 + i), draft: true)) }
        #expect(library.view(current: "Draft 4") == LibraryView(current: "Draft 4", saved: ["Named", "Draft 4", "Draft 3", "Draft 2", "Draft 1", "Draft 0"]))
    }

    @Test func keepsOnlyTheNewestDraftsAndEveryNamedSong() {
        let library = SongLibrary(store: MemoryStore())
        _ = library.put(entry("named", "Keeper", 0))
        for i in 1...(SongLibrary.maxDrafts + 3) { _ = library.put(entry("d\(i)", "Draft \(i)", Double(i), draft: true)) }
        let kept = library.list()
        #expect(kept.filter(\.draft).count == SongLibrary.maxDrafts)
        #expect(!kept.contains { $0.id == "d1" })
        #expect(kept.contains { $0.id == "named" })
    }

    @Test func deletesById() {
        let library = SongLibrary(store: MemoryStore())
        _ = library.put(entry("a", "A", 1))
        _ = library.put(entry("b", "B", 2))
        _ = library.delete("a")
        #expect(library.list().map(\.name) == ["B"])
    }

    @Test func skipsAnythingStoredThatIsntASong() throws {
        let store = MemoryStore()
        let library = SongLibrary(store: store)
        _ = library.put(entry("a", "Good", 1))
        let good = try #require(store.data[SongLibrary.songsKey])
        store.data[SongLibrary.songsKey] = String(good.dropLast()) + #",{"id":"x","name":"Bad","song":{"bpm":"fast"}}]"#
        store.data[SongLibrary.openKey] = "{not json"
        #expect(library.list().map(\.name) == ["Good"])
        #expect(library.open() == nil)
    }

    @Test func keepsAnEntryItCantReadThroughEverySave() throws {
        let store = MemoryStore()
        let library = SongLibrary(store: store)
        _ = library.put(entry("a", "Good", 1))
        let newer = #"{"id":"x","name":"From a newer Lumora","song":{"bpm":"fast"},"n":1.5}"#
        store.data[SongLibrary.songsKey] = String(try #require(store.data[SongLibrary.songsKey]).dropLast()) + ",\(newer)]"
        #expect(library.check() == "1 song can't be read by this version of Lumora. It's still kept, but not shown.")
        #expect(library.put(entry("b", "Another", 2)) == .ok)
        #expect(library.delete("a") == .ok)
        #expect(library.list().map(\.name) == ["Another"])
        #expect(store.data[SongLibrary.songsKey]?.contains(newer) == true)
    }

    @Test func leavesTheOtherSongsAsTheyWereWhenOneIsSaved() throws {
        let store = MemoryStore()
        _ = SongLibrary(store: store).put(entry("a", "Older", 1))
        let newer = String(try #require(store.data[SongLibrary.songsKey]).dropFirst().dropLast(2)) + #", "mood":"late","n":9007199254740993,"half":"\ud83c"}"#
        store.data[SongLibrary.songsKey] = "[\(newer)]"
        let library = SongLibrary(store: store)
        #expect(library.list().map(\.name) == ["Older"]) // a field this version doesn't know is no reason not to read it
        #expect(library.put(entry("b", "Newer", 2)) == .ok)
        #expect(library.put(entry("b", "Newer", 3)) == .ok)
        let text = try #require(store.data[SongLibrary.songsKey])
        #expect(text.contains(newer))
    }

    @Test func noticesAChangeOnlyInHowAnAccentIsWritten() {
        let store = MemoryStore()
        let library = SongLibrary(store: store)
        _ = library.put(entry("a", "Caf\u{e9}", 1))
        store.data[SongLibrary.songsKey]!.replace("\u{e9}", with: "e\u{301}")
        #expect(library.list().map { Array($0.name.unicodeScalars).count } == [5])
    }

    @Test func seesWhatAnotherLumoraKeptInTheSameFolder() {
        let store = MemoryStore()
        let (one, other) = (SongLibrary(store: store), SongLibrary(store: store))
        _ = one.put(entry("a", "A", 1))
        _ = other.put(entry("b", "B", 2))
        _ = one.put(entry("c", "C", 3))
        #expect(one.list().map(\.id) == ["c", "b", "a"])
        #expect(one.list() == other.list() && other.list() == SongLibrary(store: store).list())
    }

    @Test(arguments: ["", "[{\"id\":\"a\",\"na", "{}"])
    func neverWritesOverAListItCantRead(stored: String) {
        let store = MemoryStore([SongLibrary.songsKey: stored])
        let library = SongLibrary(store: store)
        #expect(library.list().isEmpty)
        #expect(library.put(entry("b", "New", 2)) == .failed("Can't read the songs already kept"))
        #expect(!library.delete("a").succeeded)
        #expect(store.data[SongLibrary.songsKey] == stored)

        // At launch it's moved aside, and songs can be kept again.
        #expect(library.check()?.hasPrefix("Your saved songs can't be read, so Lumora starts a new list.") == true)
        #expect(library.check() == nil)
        #expect(library.put(entry("b", "New", 2)) == .ok)
        #expect(library.list().map(\.name) == ["New"])
        #expect(store.data.values.contains(stored))
    }

    @Test func reportsAFullStoreInsteadOfThrowing() {
        #expect(SongLibrary(store: FullStore()).put(entry("a", "A", 1)) == .failed("The disk is full"))
    }

    // Not in the web app: the Mac reads songs a browser kept, and keeps them in files.

    @Test func importsTheWebAppsSongs() {
        let webStore = MemoryStore()
        let web = SongLibrary(store: webStore)
        _ = web.put(entry("a", "Disco jam", 1))
        _ = web.put(entry("b", "Lofi", 2))
        let library = SongLibrary(store: MemoryStore())
        _ = library.put(entry("b", "Lofi, edited on the Mac", 3))
        let exported = webStore.data[SongLibrary.songsKey]!
        #expect(library.importWebSongs(exported) == 1) // the Mac's own copy of b wins
        #expect(library.list().map(\.name) == ["Lofi, edited on the Mac", "Disco jam"])
        #expect(library.importWebSongs("not json") == 0)
    }

    @Test func keepsSongsInJSONFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LumoraCoreTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = JSONFileStore(directory: folder)
        #expect(try store.value(forKey: "music-maker.songs") == nil)
        _ = SongLibrary(store: store).put(entry("a", "Disco jam", 1))
        _ = SongLibrary(store: store).setOpen("a")
        let reopened = SongLibrary(store: JSONFileStore(directory: folder))
        #expect(reopened.open()?.name == "Disco jam")
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("music-maker.songs.json").path))
    }

    @Test func movesADamagedFileAsideAndLeavesOneItCantOpenAlone() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LumoraCoreTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("music-maker.songs.json")
        let library = SongLibrary(store: JSONFileStore(directory: folder))
        let garbage = Data([0xFF, 0xFE, 0x00, 0xC3]) // not UTF-8
        try garbage.write(to: file)
        #expect(!library.put(entry("a", "New", 1)).succeeded)
        #expect(try Data(contentsOf: file) == garbage)
        let said = try #require(library.check())
        let aside = try #require(said.range(of: "is kept: ").map { String(said[$0.upperBound...]) })
        #expect(try Data(contentsOf: URL(filePath: aside)) == garbage)
        #expect(library.put(entry("a", "New", 1)) == .ok)

        // Not damaged, just not ours to read right now: it stays where it is.
        let kept = try Data(contentsOf: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        #expect(library.check() == "Your saved songs can't be opened. Songs won't be kept until that's fixed.")
        #expect(!library.put(entry("b", "Another", 2)).succeeded)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #expect(try Data(contentsOf: file) == kept)
        #expect(library.put(entry("b", "Another", 2)) == .ok)
        #expect(library.list().map(\.name) == ["Another", "New"])
    }
}

@Suite("Session")
@MainActor
struct SessionTests {
    private func blankTake(_ id: String) -> MelodyTake { take(id, bars: 1) }

    @Test func roundsATappedTempoAndOnlyReportsRealChanges() {
        var changes = 0
        let session = Session()
        session.subscribe { _ in changes += 1 }
        session.setTempo(123.6)
        #expect(session.song.bpm == 124)
        session.setTempo(124.2) // still 124
        #expect(changes == 1)
    }

    @Test func keepsATappedTempoWithinTheSameLimitsAsASpokenOne() {
        let session = Session()
        session.setTempo(30)
        #expect(session.song.bpm == 60)
        session.setTempo(400)
        #expect(session.song.bpm == 200)
    }

    @Test func loadingBringsItsTakesForgetsTheOldConversationAndPlays() {
        let session = Session()
        session.apply(said: "faster", intent: Intent(reply: "ok", ops: []))
        var song = Song.empty()
        song.bpm = 90
        song.playing = false
        session.load(song, takes: [blankTake("take1"), blankTake("take3")])
        #expect(session.song.bpm == 90 && session.song.playing)
        #expect(session.takes.map(\.id) == ["take1", "take3"])
        #expect(session.recent.isEmpty)
        #expect(session.lastTrackId == nil)
    }

    @Test func numbersNewTakesAfterTheLoadedOnes() {
        let session = Session()
        session.load(.empty(), takes: [blankTake("take1"), blankTake("take3")])
        let added = session.addTake(RecordedMelody(bars: 1, startBar: 0, notes: []), trackId: "lead")
        #expect(added.take.id == "take4")
    }

    @Test func mutesAndBringsBackOneTrackAsAnEditAndIgnoresTracksThatArentThere() {
        let session = Session()
        var song = Song.empty()
        song.tracks = [Track(.drums, id: "drums"), Track(.bass, id: "bass")]
        session.replaceSong(song)
        var changes: [SessionChange] = []
        session.subscribe { changes.append($0) }
        #expect(session.toggleTrack("drums") == true)
        #expect(session.song.tracks.map(\.muted) == [true, false])
        #expect(session.toggleTrack("drums") == false)
        #expect(session.toggleTrack("lead") == nil)
        #expect(changes == [.edit, .edit])
    }

    // Not in the web app's tests: the words for a take arrive after it, and only count for that take.

    @Test func wordsLandOnTheTakeTheyWereSungFor() {
        let session = Session()
        let first = session.addTake(RecordedMelody(bars: 1, startBar: 0, notes: []), trackId: "lead")
        let withWords = session.setLyrics(first, "hello moon")
        #expect(session.takes[0].lyrics == "hello moon")
        #expect(session.setLyrics(first, "again") == nil) // that take has its words
        #expect(session.takes[0].lyrics == "hello moon")
        if let withWords { session.setLyrics(withWords, "hello moon and stars") } // unless more came
        #expect(session.takes[0].lyrics == "hello moon and stars")

        let late = session.addTake(RecordedMelody(bars: 1, startBar: 0, notes: []), trackId: "lead")
        session.load(.empty(), takes: [blankTake("take2")]) // another song with a take of the same id
        session.setLyrics(late, "too late")
        #expect(session.takes[0].lyrics == "")
    }
}

@Suite("Tap tempo")
struct TapTempoTests {
    /// Taps `count` times, `gap` ms apart, starting at `from`; returns the last reading and the last tap's time.
    private func tapRun(_ tapper: inout TapTempo, _ count: Int, _ gap: Double, from: Double = 0) -> (reading: TapTempo.Reading?, last: Double) {
        var reading: TapTempo.Reading?
        for i in 0..<count { reading = tapper.tap(at: from + Double(i) * gap) }
        return (reading, from + Double(count - 1) * gap)
    }

    private func reading(_ bpm: Double, _ taps: Int) -> TapTempo.Reading { .init(bpm: bpm, taps: taps) }

    @Test func needsTwoTapsForATempo() {
        var tapper = TapTempo()
        #expect(tapper.tap(at: 0) == nil)
        #expect(tapper.tap(at: 500) == reading(120, 2))
    }

    @Test func averagesUnevenTaps() {
        var tapper = TapTempo()
        // Gaps of 480, 520, 500: average 500 ms, 120 BPM.
        for t in [0.0, 480, 1000] { _ = tapper.tap(at: t) }
        #expect(abs(tapper.tap(at: 1500)!.bpm - 120) < 0.005)
    }

    @Test func keepsOnlyTheLastTenTaps() {
        var tapper = TapTempo()
        _ = tapRun(&tapper, 6, 600) // 100 BPM: taps at 0 ... 3000
        let run = tapRun(&tapper, TapTempo.window, 500, from: 3500) // then 120 BPM: the slow taps drop out
        #expect(run.reading == reading(120, TapTempo.window))
    }

    @Test func startsOverAfterAPause() {
        var tapper = TapTempo()
        let first = tapRun(&tapper, 5, 400) // 150 BPM
        let after = first.last + TapTempo.resetMilliseconds + 1
        #expect(tapper.tap(at: after) == nil)
        #expect(tapper.tap(at: after + 1000) == reading(60, 2))
    }

    @Test func ignoresADoublePress() {
        var tapper = TapTempo()
        _ = tapper.tap(at: 0)
        _ = tapper.tap(at: 500)
        #expect(tapper.tap(at: 520) == reading(120, 2))
        #expect(tapper.tap(at: 1000) == reading(120, 3))
    }
}

@Suite("describeOp")
struct DescribeTests {
    @Test func survivesATrackOpWithNoTrack() { // the schema allows it
        let song = Song.empty()
        #expect(describeOp(Op(.addTrack), before: song, after: song)["skipped"] == .string("no track given"))
        #expect(describeOp(Op(.updateTrack), before: song, after: song)["skipped"] == .string("no track given"))
    }

    @Test func namesANewPartTheWayTheVideosOverlayDid() {
        let song = Song.empty()
        let op = Op(.addTrack, track: track(.bass) {
            $0.instrument = .liveBass
            $0.pattern = .live
        })
        #expect(describeOp(op, before: song, after: song) == .object([
            JSONMember("action", .string("compose.generate_bassline")),
            JSONMember("inst", .string("live_bass")),
            JSONMember("pattern", .string("live")),
        ]))
    }

    @Test func showsOnlyWhatChangedInAnUpdate() {
        let organ = track(.chords) { $0.instrument = .organ }
        var before = Song.empty()
        before.tracks = [organ]
        let op = Op(.updateTrack, track: organ.with { $0.fx.leslie = 0.75 })
        #expect(describeOp(op, before: before, after: before) == .object([
            JSONMember("action", .string("sound.update")),
            JSONMember("track", .string("chords")),
            JSONMember("fx", .object([JSONMember("leslie", .number(0.75))])),
        ]))
    }
}

@Suite("JSONValue")
struct JSONValueTests {
    @Test func keepsKeyOrderBothWays() throws {
        let text = #"{"z":1,"a":[true,null,"é\n🎹"],"m":{"y":-0.5,"b":1e+22}}"#
        let value = try JSONValue(parsing: Data(text.utf8))
        #expect(value.text == #"{"z":1,"a":[true,null,"é\n🎹"],"m":{"y":-0.5,"b":1e+22}}"#)
        #expect(try JSONValue(parsing: Data(#""\ud83c\udfb9""#.utf8)) == .string("🎹"))
    }

    @Test func givesAnArraysItemsAsTheyWereWritten() throws {
        let items = try JSONValue.items(parsing: Data(#" [ {"n": 1.50} ,"a,]", [ ] , 9007199254740993 ] "#.utf8))
        #expect(items.map(\.text) == [#"{"n": 1.50}"#, #""a,]""#, "[ ]", "9007199254740993"])
        #expect(items.map(\.value) == [.object([JSONMember("n", .number(1.5))]), .string("a,]"), .array([]), .number(9_007_199_254_740_992)])
        #expect(try JSONValue.items(parsing: Data("[]".utf8)).isEmpty)
        for text in ["{}", "[1", "[1] x", "", "1"] {
            #expect(throws: JSONValue.ParseError.self) { try JSONValue.items(parsing: Data(text.utf8)) }
        }
    }

    @Test(arguments: ["", "tru", "nul", "[1,", "{\"a\":1", "{\"a\" 1}", "\"open", "[1] x", "-", "\"\\q\"", "\"\\u12\""])
    func refusesMalformedText(_ text: String) {
        #expect(throws: JSONValue.ParseError.self) { try JSONValue(parsing: Data(text.utf8)) }
    }
}
