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

    /// What the document tells the app.
    public struct Events {
        /// Another song (or a new one) is now open.
        public var onSwitch: @MainActor (SongDocument) -> Void
        /// Saving failed; said once, since it will keep failing.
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
    private var dirty = false // edited since it was last kept
    private var warned = false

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
            dirty = true
            scheduleSave()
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
    /// worth a draft.
    public func flush() {
        pending?.cancel()
        pending = nil
        guard dirty else { return }
        dirty = false
        let song = session.song
        let takes = session.takes
        if song.tracks.isEmpty, takes.isEmpty, library.get(openId) == nil { return }
        let savedAt = (now().timeIntervalSince1970 * 1000).rounded(.down)
        report(library.put(StoredSong(id: openId, name: name, draft: draft, savedAt: savedAt, song: song, takes: takes)))
        report(library.setOpen(openId))
    }

    /// Saves the open song, under a new name if one is given (a draft becomes a named song). A name another
    /// song already has is refused rather than replacing that song.
    @discardableResult
    public func save(_ raw: String?) -> NameResult {
        guard let raw else {
            if draft { return .failed("Kept as a draft. Say “save this as …” to name it.") }
            flush()
            return .ok(name: name)
        }
        guard let tidy = songName(raw) else { return .failed("Give the song a name") }
        if let taken = library.find(named: tidy), taken.id != openId { return .failed("There's already a song called “\(taken.name)”") }
        name = tidy
        draft = false
        dirty = true // a new name is a change
        flush()
        return .ok(name: tidy)
    }

    /// Opens a kept song by id, as it is stored now. The one that was open stays kept as it was.
    @discardableResult
    public func open(_ id: String) -> NameResult {
        if id == openId { return .ok(name: name) }
        flush()
        guard let stored = library.get(id) else { return .failed("That song isn't kept any more") }
        show(stored)
        return .ok(name: stored.name)
    }

    /// Starts an empty song. The one that was open stays kept, and the next launch opens the new one.
    public func startNew() {
        flush()
        openId = newSongId()
        name = draftName(at: now())
        draft = true
        session.load(.empty(), takes: [])
        report(library.setOpen(openId))
        events.onSwitch(self)
    }

    /// Deletes a kept song; not the open one, which would just be saved again.
    public func delete(_ id: String) -> SaveResult {
        if id == openId { return .failed("That song is open. Open another one first.") }
        return library.delete(id)
    }

    private func scheduleSave() {
        pending?.cancel()
        pending = scheduler.schedule(after: Self.autosaveDelay) { [weak self] in self?.flush() }
    }

    private func show(_ stored: StoredSong) {
        openId = stored.id
        name = stored.name
        draft = stored.draft
        session.load(stored.song, takes: stored.takes)
        report(library.setOpen(openId))
        events.onSwitch(self)
    }

    private func report(_ result: SaveResult) {
        guard case .failed(let error) = result, !warned else { return }
        warned = true
        events.onStorageProblem("\(error): songs won't be kept after Lumora quits.")
    }
}
