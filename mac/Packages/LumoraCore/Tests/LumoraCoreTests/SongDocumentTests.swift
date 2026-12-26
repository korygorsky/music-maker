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
private struct Setup<Store: KeyValueStore> {
    let store: Store
    let library: SongLibrary
    let session = Session()
    let time = FakeTime()
    let doc: SongDocument
    let switches: Box

    final class Box {
        var names: [String] = []
        var problems: [String] = []
    }

    init(store: Store) {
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

/// A disk that can fill up and be cleared again.
private final class Disk: KeyValueStore {
    let kept = MemoryStore()
    var isFull = false
    /// Files that can't be written even when there's room.
    var locked: Set<String> = []

    func value(forKey key: String) throws -> String? { try kept.value(forKey: key) }
    func setValue(_ value: String, forKey key: String) throws {
        if isFull || locked.contains(key) { throw StorageError.full }
        try kept.setValue(value, forKey: key)
    }
    func setAside(_ key: String) throws -> String { try kept.setAside(key) }
}

extension Setup where Store == MemoryStore {
    init() { self.init(store: MemoryStore()) }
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

    @Test func tellsOfAStorageProblemOnceUntilSavingWorksAgain() {
        let s = Setup(store: Disk())
        let problem = "The disk is full: “\(s.doc.name)” isn't saved yet. Lumora keeps trying."
        s.store.isFull = true
        s.addBass()
        #expect(s.doc.flush() == .failed("The disk is full"))
        s.session.setTempo(90)
        s.doc.flush()
        #expect(s.switches.problems == [problem])
        s.store.isFull = false
        #expect(s.doc.flush() == .ok)
        s.store.isFull = true
        s.session.setTempo(100)
        s.doc.flush()
        #expect(s.switches.problems == [problem, problem])
    }

    @Test func aSongThatCouldntBeSavedIsSavedByTheNextFlush() {
        let s = Setup(store: Disk())
        s.store.isFull = true
        s.addBass()
        s.time.advance(milliseconds: 500) // the autosave fails
        #expect(s.library.list().isEmpty)
        s.store.isFull = false
        s.doc.flush() // quitting, with nothing edited since
        #expect(s.library.list().map(\.song) == [s.session.song])
        #expect(Setup(store: s.store).doc.resume()?.id == s.doc.openId)
    }

    @Test func aSongThatCouldntBeSavedIsTriedAgainByItself() {
        let s = Setup(store: Disk())
        s.store.isFull = true
        s.addBass()
        s.time.advance(milliseconds: 25_000)
        #expect(s.library.list().isEmpty)
        s.store.isFull = false
        s.time.advance(milliseconds: 10_000)
        let kept = s.library.list()
        #expect(kept.map(\.song) == [s.session.song])
        s.time.advance(milliseconds: 60_000) // and then left alone
        #expect(s.library.list() == kept)
    }

    @Test func aSongThatCantBeSavedStaysOpen() {
        let s = Setup(store: Disk())
        s.addBass()
        s.doc.save("A")
        let a = s.doc.openId
        s.doc.startNew()
        s.addBass()
        s.doc.save("B")
        let b = s.doc.openId
        s.session.setTempo(90)
        s.store.isFull = true
        let refused = NameResult.failed("The disk is full, so “B” stays open until it's saved")
        #expect(s.doc.open(a) == refused)
        #expect(s.doc.startNew() == refused)
        #expect(s.doc.openId == b && s.session.song.bpm == 90)
        s.store.isFull = false
        #expect(s.doc.open(a) == .ok(name: "A"))
        #expect(s.library.get(b)?.song.bpm == 90)
    }

    @Test func notRememberingWhichSongIsOpenBlocksNothingAndIsMadeUpFor() {
        let s = Setup(store: Disk())
        s.addBass()
        s.doc.save("A")
        let a = s.doc.openId
        s.store.locked = [SongLibrary.openKey]
        #expect(s.doc.startNew().succeeded)
        s.addBass()
        #expect(s.doc.save("B") == .ok(name: "B"))
        #expect(s.doc.open(a).succeeded)
        #expect(s.doc.startNew().succeeded)
        #expect(s.doc.open(s.library.find(named: "B")!.id).succeeded)
        #expect(s.switches.problems.isEmpty)
        #expect(s.library.open()?.name == "A")
        s.store.locked = []
        s.doc.flush() // nothing to save, but this is still owed
        #expect(s.library.open()?.name == "B")
    }

    @Test func aFailedSaveIsToldEvenAfterRememberingTheOpenSongFailed() {
        let s = Setup(store: Disk())
        s.addBass()
        s.doc.save("A")
        let a = s.doc.openId
        s.doc.startNew()
        s.store.isFull = true
        #expect(s.doc.open(a).succeeded) // nothing to save, so nothing is lost
        #expect(s.switches.problems.isEmpty)
        s.session.setTempo(90)
        s.time.advance(milliseconds: 500)
        #expect(s.switches.problems == ["The disk is full: “A” isn't saved yet. Lumora keeps trying."])
    }

    @Test func anEditThatChangesNothingIsntSaved() {
        let s = Setup(store: Disk())
        s.addBass()
        s.doc.save("A")
        let a = s.doc.openId
        s.doc.startNew()
        s.addBass()
        s.doc.save("B")
        s.store.isFull = true
        s.session.replaceSong(s.session.song) // as a sentence with no edits does ("load A")
        #expect(s.doc.open(a) == .ok(name: "A"))
        #expect(s.switches.problems.isEmpty)
    }

    @Test func aListDamagedWhileTheAppRunsIsMovedAsideSoTheSongIsKept() {
        let s = Setup(store: Disk())
        s.addBass()
        s.doc.save("A")
        s.store.kept.data[SongLibrary.songsKey] = "[{\"id\":\"a\",\"na"
        s.session.setTempo(90)
        #expect(s.doc.flush() == .ok)
        #expect(s.library.list().map(\.song.bpm) == [90])
        #expect(s.store.kept.data.values.contains("[{\"id\":\"a\",\"na"))
        #expect(s.switches.problems.count == 1 && s.switches.problems[0].contains("The old one is kept"))
    }

    /// What can happen to the list behind an open song that has no changes.
    enum Loss: CaseIterable { case damaged, deletedElsewhere }

    @Test(arguments: Loss.allCases)
    func anUnchangedSongIsKeptAgainIfItsNoLongerStored(_ loss: Loss) {
        let ways: [(SongDocument) -> Bool] = [{ $0.save("B").succeeded }, { $0.save(nil).succeeded }, { $0.startNew().succeeded }, { $0.flush().succeeded }]
        for leave in ways {
            let s = Setup(store: Disk())
            s.addBass()
            s.doc.save("B")
            let song = s.session.song
            switch loss {
            case .damaged: s.store.kept.data[SongLibrary.songsKey] = "[{\"id"
            case .deletedElsewhere: _ = SongLibrary(store: s.store).delete(s.doc.openId)
            }
            #expect(leave(s.doc))
            #expect(s.library.find(named: "B")?.song == song)
            #expect(s.switches.problems.count == (loss == .damaged ? 1 : 0))
        }
    }

    @Test func takingOutTheLastTrackOfAKeptSongIsSaved() {
        let s = Setup(store: Disk())
        s.addBass()
        s.doc.save("A")
        var empty = s.session.song
        empty.tracks = []
        s.session.replaceSong(empty)
        s.store.isFull = true
        #expect(!s.doc.flush().succeeded)
        s.store.isFull = false
        #expect(s.doc.flush() == .ok)
        #expect(s.library.list().map(\.song.tracks.count) == [0])
    }

    @Test func aNameThatCouldntBeSavedIsKeptOnceSavingWorks() {
        let s = Setup(store: Disk())
        s.addBass()
        s.store.isFull = true
        #expect(s.doc.save("Night Drive") == .failed("The disk is full: “Night Drive” isn't saved yet"))
        #expect(s.doc.save(nil) == .failed("The disk is full: “Night Drive” isn't saved yet"))
        s.store.isFull = false
        #expect(s.doc.save(nil) == .ok(name: "Night Drive"))
        #expect(s.library.list().map(\.name) == ["Night Drive"])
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
