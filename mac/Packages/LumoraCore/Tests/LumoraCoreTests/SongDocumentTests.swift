// Ported from src/app/songDocument.test.ts. A hand-driven clock stands in for vitest's fake timers.

import Foundation
import Testing
@testable import LumoraCore

/// A clock and scheduler that only move when told to.
@MainActor
private final class FakeTime: Scheduler {
    private(set) var now = Date(timeIntervalSince1970: 1_766_246_400)
    private var pending: [(due: Date, id: Int, work: @MainActor () -> Void)] = []
    private var nextId = 0

    func schedule(after delay: Duration, _ work: @escaping @MainActor () -> Void) -> ScheduledWork {
        let id = nextId
        nextId += 1
        let seconds = Double(delay.components.seconds) + Double(delay.components.attoseconds) / 1e18
        pending.append((now.addingTimeInterval(seconds), id, work))
        return ScheduledWork { [weak self] in self?.pending.removeAll { $0.id == id } }
    }

    /// Moves time on, running whatever falls due, in order.
    func advance(milliseconds: Double) {
        let end = now.addingTimeInterval(milliseconds / 1000)
        while let next = pending.filter({ $0.due <= end }).min(by: { $0.due < $1.due }) {
            pending.removeAll { $0.id == next.id }
            now = next.due
            next.work()
        }
        now = end
    }
}

@MainActor
private struct Setup {
    let store: MemoryStore
    let library: SongLibrary
    let session = Session()
    let time = FakeTime()
    let doc: SongDocument
    let switches: Box

    final class Box {
        var names: [String] = []
        var problems: [String] = []
    }

    init(store: MemoryStore = MemoryStore()) {
        self.store = store
        library = SongLibrary(store: store)
        let switches = Box()
        self.switches = switches
        let time = time
        doc = SongDocument(
            library: library, session: session,
            events: .init(onSwitch: { switches.names.append($0.name) }, onStorageProblem: { switches.problems.append($0) }),
            scheduler: time, now: { time.now })
    }

    func addBass() {
        var song = session.song
        song.tracks.append(Track(.bass, id: "bass"))
        session.replaceSong(song)
    }
}

/// A store whose writes always fail.
private final class FullStore: KeyValueStore {
    func value(forKey key: String) throws -> String? { nil }
    func setValue(_ value: String, forKey key: String) throws { throw StorageError.full }
    func setAside(_ key: String) throws -> String { throw StorageError.full }
}

@Suite("Song document")
@MainActor
struct SongDocumentTests {
    @Test func savesANewSongAsADraftShortlyAfterItChanges() {
        let s = Setup()
        s.addBass()
        #expect(s.library.list().isEmpty)
        s.time.advance(milliseconds: 500)
        let kept = s.library.list()
        #expect(kept.count == 1)
        #expect(kept.first?.id == s.doc.openId && kept.first?.draft == true && kept.first?.song.tracks.map(\.id) == ["bass"])
        #expect(s.doc.name.hasPrefix("Draft · "))
    }

    @Test func doesntKeepAnEmptySong() {
        let s = Setup()
        s.doc.flush()
        #expect(s.library.list().isEmpty)
    }

    @Test func startingANewSongKeepsTheOldOne() {
        let s = Setup()
        s.addBass()
        let first = s.doc.openId
        s.doc.startNew() // no wait for the autosave: switching saves first
        #expect(s.session.song.tracks.isEmpty)
        #expect(s.library.get(first)?.song.tracks.count == 1)
    }

    @Test func namingADraftMakesItASavedSongInPlace() {
        let s = Setup()
        s.addBass()
        s.time.advance(milliseconds: 500)
        #expect(s.doc.save("  Night Drive ") == .ok(name: "Night Drive"))
        let kept = s.library.list()
        #expect(kept.count == 1)
        #expect(kept.first?.id == s.doc.openId && kept.first?.name == "Night Drive" && kept.first?.draft == false)
    }

    @Test func reopensTheSongThatWasOpenAfterARelaunch() {
        let first = Setup()
        first.addBass()
        first.doc.save("Night Drive")
        let again = Setup(store: first.store)
        #expect(again.doc.resume()?.name == "Night Drive")
        #expect(again.session.song.tracks.count == 1)
        #expect(again.doc.openId == first.doc.openId)
    }

    @Test func openingAnotherSongSavesToTheRightOneAfterwards() {
        let s = Setup()
        s.addBass()
        s.doc.save("A")
        let a = s.doc.openId
        s.doc.startNew()
        s.addBass()
        s.doc.save("B")
        s.doc.open(a)
        s.session.setTempo(90)
        s.time.advance(milliseconds: 500)
        #expect(s.library.get(a)?.song.bpm == 90)
        #expect(s.library.find(named: "B")?.song.bpm == 120)
    }

    @Test func wontDeleteTheOpenSong() {
        let s = Setup()
        s.addBass()
        s.doc.flush()
        #expect(!s.doc.delete(s.doc.openId).succeeded)
    }

    @Test func wontTakeANameAnotherSongHasSoSavingNeverDeletesASong() {
        let s = Setup()
        s.addBass()
        s.doc.save("Night Drive")
        s.doc.startNew()
        s.addBass()
        #expect(s.doc.save("night drive") == .failed("There's already a song called “Night Drive”"))
        s.doc.flush()
        #expect(s.library.list().map(\.name).sorted() == [s.doc.name, "Night Drive"].sorted())
    }

    @Test func saveItKeepsANamedSongAndAsksADraftForAName() {
        let s = Setup()
        s.addBass()
        #expect(!s.doc.save(nil).succeeded)
        s.doc.save("Night Drive")
        #expect(s.doc.save(nil) == .ok(name: "Night Drive"))
    }

    @Test func cutsLongNamesToFit() {
        let s = Setup()
        s.addBass()
        guard case .ok(let name) = s.doc.save(String(repeating: "x", count: 500)) else {
            Issue.record("not saved")
            return
        }
        #expect(name.count == 60)
    }

    @Test func opensASongAsItsStoredNowAndRefusesOneThatsGone() {
        let s = Setup()
        s.addBass()
        s.doc.save("A")
        let a = s.doc.openId
        s.doc.startNew()
        s.addBass()
        s.doc.flush()
        let b = s.doc.openId
        s.doc.open(a)
        _ = s.library.delete(b)
        #expect(s.doc.open(b) == .failed("That song isn't kept any more"))
        #expect(s.doc.openId == a)
    }

    @Test func openingASongDoesntCountAsChangingIt() {
        let s = Setup()
        s.addBass()
        s.doc.save("A")
        let a = s.doc.openId
        let savedAt = s.library.get(a)!.savedAt
        s.doc.startNew()
        s.time.advance(milliseconds: 5000)
        s.doc.open(a)
        s.time.advance(milliseconds: 5000)
        s.doc.flush() // the window closes, or the app quits
        s.doc.startNew() // and leaving it
        #expect(s.library.get(a)!.savedAt == savedAt)
    }

    @Test func afterStartingANewSongARelaunchOpensTheNewOneNotTheOld() {
        let first = Setup()
        first.addBass()
        first.doc.save("Old")
        first.doc.startNew()
        #expect(Setup(store: first.store).doc.resume() == nil)
    }

    // Not in the web app's tests.

    @Test func tellsOfAStorageProblemOnceWithTheMacsWords() {
        let library = SongLibrary(store: FullStore())
        let session = Session()
        var problems: [String] = []
        let doc = SongDocument(library: library, session: session, events: .init(onSwitch: { _ in }, onStorageProblem: { problems.append($0) }), scheduler: FakeTime())
        var song = Song.empty()
        song.tracks = [Track(.bass)]
        session.replaceSong(song)
        doc.flush()
        session.setTempo(90)
        doc.flush()
        #expect(problems == ["The disk is full: songs won't be kept after Lumora quits."])
    }

    @Test func savesWithTheTimeInWholeMilliseconds() {
        let s = Setup()
        s.addBass()
        let start = s.time.now.timeIntervalSince1970 * 1000
        s.time.advance(milliseconds: 1000) // the autosave runs 400 ms in
        let savedAt = s.library.list().first?.savedAt ?? 0
        #expect(savedAt == savedAt.rounded(.down))
        #expect(abs(savedAt - (start + 400)) <= 1)
        #expect(s.switches.names.isEmpty)
        s.doc.startNew()
        #expect(s.switches.names.count == 1)
    }
}
