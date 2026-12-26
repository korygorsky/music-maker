// The open song as a document (src/app/songDocument.ts): which kept song it is, its name, and saving it as you
// go. Every song is kept (a song nobody has named is a draft), so switching songs or quitting loses nothing.

import Foundation

/// Runs work after a delay, on the main actor. The document uses it for its autosave; tests drive it by hand.
@MainActor
public protocol Scheduler: AnyObject {
    func schedule(after delay: Duration, _ work: @escaping @MainActor () -> Void) -> ScheduledWork
}

/// Work a Scheduler will run, unless cancelled first.
@MainActor
public final class ScheduledWork {
    private let onCancel: () -> Void
    public init(onCancel: @escaping () -> Void) { self.onCancel = onCancel }
    public func cancel() { onCancel() }
}

/// Runs work on the main actor after a real delay.
@MainActor
public final class MainActorScheduler: Scheduler {
    public init() {}

    public func schedule(after delay: Duration, _ work: @escaping @MainActor () -> Void) -> ScheduledWork {
        let task = Task { @MainActor in
            try? await Task.sleep(for: delay)
            if !Task.isCancelled { work() }
        }
        return ScheduledWork { task.cancel() }
    }
}

public enum NameResult: Equatable, Sendable {
    case ok(name: String)
    case failed(String)

    public var succeeded: Bool { if case .ok = self { true } else { false } }
}

@MainActor
public final class SongDocument {
    public static let autosaveDelay: Duration = .milliseconds(400)
    /// How long after a save failed to try again, if nothing else saves first.
    public static let retryDelay: Duration = .seconds(10)

    /// What the document tells the app.
    public struct Events {
        /// Another song (or a new one) is now open.
        public var onSwitch: @MainActor (SongDocument) -> Void
        /// Saving failed (said once, until a save works again), or a damaged list was moved aside.
        public var onStorageProblem: @MainActor (String) -> Void

        public init(onSwitch: @escaping @MainActor (SongDocument) -> Void, onStorageProblem: @escaping @MainActor (String) -> Void) {
            self.onSwitch = onSwitch
            self.onStorageProblem = onStorageProblem
        }
    }

    public private(set) var openId = newSongId()
    public private(set) var name: String
    public private(set) var draft = true

    private let library: SongLibrary
    private let session: Session
    private let events: Events
    private let scheduler: Scheduler
    private let now: () -> Date
    private var pending: ScheduledWork?
    private var kept: Contents? // the open song as it was last kept; nil if it never was
    private var owesOpenId = false // which song is open changed, and that isn't stored yet
    private var warned = false // saving fails, and that's been said

    /// What's kept of a song. It needs saving when this differs from what was kept, however it came to.
    private struct Contents: Equatable {
        var name: String
        var draft: Bool
        var song: Song
        var takes: [MelodyTake]
    }

    private var contents: Contents { Contents(name: name, draft: draft, song: session.song, takes: session.takes) }

    public init(library: SongLibrary, session: Session, events: Events, scheduler: Scheduler = MainActorScheduler(), now: @escaping () -> Date = Date.init) {
        self.library = library
        self.session = session
        self.events = events
        self.scheduler = scheduler
        self.now = now
        name = draftName(at: now())
        // Every edit is saved shortly after (edits come in bursts: one sentence can be several). Opening a song
        // isn't an edit, so it's never saved just for being opened or left.
        session.subscribe { [weak self] change in
            guard let self, change == .edit else { return }
            scheduleSave(after: Self.autosaveDelay)
        }
    }

    /// Opens the song that was open last time. Returns it, or nil when there was none worth reopening.
    @discardableResult
    public func resume() -> StoredSong? {
        guard let last = library.open(), !last.song.tracks.isEmpty else { return nil }
        show(last)
        return last
    }

    /// Saves now, if anything changed (also what the autosave does). An empty song that was never kept isn't
    /// worth a draft. A song that couldn't be saved still needs saving: it's tried again shortly, and by every
    /// later flush.
    @discardableResult
    public func flush() -> SaveResult {
        pending?.cancel()
        pending = nil
        let result = keep()
        if case .failed(let error) = result {
            warn("\(unsaved(error)). Lumora keeps trying.")
            scheduleSave(after: Self.retryDelay)
        } else {
            warned = false
        }
        storeOpenId()
        return result
    }

    private func keep() -> SaveResult {
        let contents = contents
        if kept == nil, contents.song.tracks.isEmpty, contents.takes.isEmpty { return .ok }
        // Unchanged, and still there: the list can be damaged, or changed by another Lumora, after it was kept.
        if contents == kept, library.get(openId) != nil { return .ok }
        let savedAt = (now().timeIntervalSince1970 * 1000).rounded(.down)
        let entry = StoredSong(id: openId, name: name, draft: draft, savedAt: savedAt, song: contents.song, takes: contents.takes)
        var result = library.put(entry)
        // A list damaged since launch would refuse this song for good.
        if !result.succeeded, let moved = library.setDamagedListAside() {
            events.onStorageProblem(moved)
            result = library.put(entry)
        }
        if result.succeeded {
            kept = contents
            owesOpenId = true
        }
        return result
    }

    /// Remembers which song is open. If that fails no song is lost, only the next launch opens another one, so it's
    /// not worth a word: every later flush tries again.
    private func storeOpenId() {
        if owesOpenId { owesOpenId = !library.setOpen(openId).succeeded }
    }

    /// Saves the open song, under a new name if one is given (a draft becomes a named song). A name another
    /// song already has is refused rather than replacing that song. If saving fails, the song has its new name all
    /// the same, and is kept under it once saving works.
    @discardableResult
    public func save(_ raw: String?) -> NameResult {
        guard let raw else {
            if draft { return .failed("Kept as a draft. Say “save this as …” to name it.") }
            return saved()
        }
        guard let tidy = songName(raw) else { return .failed("Give the song a name") }
        if let taken = library.find(named: tidy), taken.id != openId { return .failed("There's already a song called “\(taken.name)”") }
        name = tidy
        draft = false
        return saved()
    }

    private func saved() -> NameResult {
        switch flush() {
        case .ok: .ok(name: name)
        case .failed(let error): .failed(unsaved(error))
        }
    }

    /// What to say of the open song when saving it failed.
    public func unsaved(_ error: String) -> String { "\(error): “\(name)” isn't saved yet" }

    /// Opens a kept song by id, as it is stored now. The one that was open stays kept as it was; if it can't be
    /// saved, it stays open, or its last changes would be lost.
    @discardableResult
    public func open(_ id: String) -> NameResult {
        if id == openId { return .ok(name: name) }
        if case .failed(let error) = flush() { return staysOpen(error) }
        guard let stored = library.get(id) else { return .failed("That song isn't kept any more") }
        show(stored)
        return .ok(name: stored.name)
    }

    /// Starts an empty song. The one that was open stays kept, and the next launch opens the new one. As with
    /// opening another song, one that can't be saved stays open.
    @discardableResult
    public func startNew() -> NameResult {
        if case .failed(let error) = flush() { return staysOpen(error) }
        openId = newSongId()
        name = draftName(at: now())
        draft = true
        session.load(.empty(), takes: [])
        switched(kept: nil)
        return .ok(name: name)
    }

    private func staysOpen(_ error: String) -> NameResult { .failed("\(error), so “\(name)” stays open until it's saved") }

    /// Deletes a kept song; not the open one, which would just be saved again.
    public func delete(_ id: String) -> SaveResult {
        if id == openId { return .failed("That song is open. Open another one first.") }
        return library.delete(id)
    }

    private func scheduleSave(after delay: Duration) {
        pending?.cancel()
        pending = scheduler.schedule(after: delay) { [weak self] in self?.flush() }
    }

    private func show(_ stored: StoredSong) {
        openId = stored.id
        name = stored.name
        draft = stored.draft
        session.load(stored.song, takes: stored.takes)
        switched(kept: contents)
    }

    private func switched(kept: Contents?) {
        self.kept = kept
        owesOpenId = true
        storeOpenId()
        events.onSwitch(self)
    }

    private func warn(_ problem: String) {
        guard !warned else { return }
        warned = true
        events.onStorageProblem(problem)
    }
}
