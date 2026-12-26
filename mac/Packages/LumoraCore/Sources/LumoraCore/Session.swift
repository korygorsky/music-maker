// The session's state: the song, the sung takes, and the conversation so far (src/app/session.ts). Every
// change goes through here, so whoever listens (audio, visuals, panels) hears about all of them.

import Foundation

/// An edit changes the open song; a load swaps in another one (not an edit to it).
public enum SessionChange: Sendable {
    case edit, load
}

/// A take as the session handed it out. Words arrive for it later (setLyrics); the handle tells the session
/// which take they're for even if another song with a take of the same id has been loaded meanwhile.
public struct TakeHandle: Equatable, Sendable {
    public let take: MelodyTake
    fileprivate let serial: Int
}

@MainActor
public final class Session {
    private static let memory = 12 // exchanges kept for "it", "more of that", etc.

    public private(set) var song: Song = .empty()
    /// The sung takes, oldest first.
    public var takes: [MelodyTake] { entries.map(\.take) }
    /// The conversation so far, oldest first.
    public private(set) var recent: [Exchange] = []
    /// The track the last sentence changed, so "make it darker" knows what "it" is.
    public private(set) var lastTrackId: String?
    /// Changes whenever another song is loaded, so work started on the old song (a sentence still being
    /// interpreted) can tell it no longer applies.
    public private(set) var generation = 0

    /// The takes with the serial each was last handed out or updated under (see TakeHandle).
    private var entries: [(take: MelodyTake, serial: Int)] = []
    private var nextSerial = 0
    /// The song before each change, oldest first, and the ones undone since, next to redo last.
    private var past: [Moment] = []
    private var undone: [Moment] = []
    private var listeners: [(id: Int, call: (SessionChange) -> Void)] = []
    private var nextListener = 0

    public init() {}

    /// Hear about every change. Returns a function that stops listening.
    @discardableResult
    public func subscribe(_ listener: @escaping (SessionChange) -> Void) -> () -> Void {
        let id = nextListener
        nextListener += 1
        listeners.append((id, listener))
        return { [weak self] in self?.listeners.removeAll { $0.id == id } }
    }

    private func changed(_ change: SessionChange = .edit) {
        for listener in listeners { listener.call(change) }
    }

    private func serial() -> Int {
        nextSerial += 1
        return nextSerial
    }

    /// Applies what a sentence meant and remembers the exchange. Returns the result and the song before it.
    @discardableResult
    public func apply(said: String, intent: Intent) -> (result: ApplyResult, before: Song) {
        let before = song
        let applied = applyOps(before, intent.ops, takes: takes)
        remember(said) { song = applied.song }

        recent.append(Exchange(said: said, reply: intent.reply))
        if recent.count > Self.memory { recent.removeFirst() }
        let touched = intent.ops.compactMap { $0.track?.id ?? $0.trackId }.filter { !$0.isEmpty }
        lastTrackId = touched.last ?? lastTrackId

        changed()
        return (applied, before)
    }

    /// Stores a sung melody as a new take and puts it on the track it was recorded for.
    @discardableResult
    public func addTake(_ melody: RecordedMelody, trackId: String) -> TakeHandle {
        let take = MelodyTake(id: nextTakeId(takes), bars: melody.bars, startBar: melody.startBar, notes: melody.notes, lyrics: "")
        let handle = TakeHandle(take: take, serial: serial())
        remember("sang a line for \(trackId)") {
            entries.append((take, handle.serial))
            song = attachTake(song, trackId: trackId, takeId: take.id)
        }
        changed()
        return handle
    }

    /// The words for a take arrive a little after the notes (speech recognition lags). Words that arrive after
    /// another song was loaded are dropped (the take was already saved without them), and so are words for a
    /// take that already got its words. Returns the take's handle from now on, for when more words come; nil when
    /// they were dropped.
    @discardableResult
    public func setLyrics(_ handle: TakeHandle, _ lyrics: String) -> TakeHandle? {
        guard let i = entries.firstIndex(where: { $0.serial == handle.serial }) else { return nil }
        entries[i].take.lyrics = lyrics
        entries[i].serial = serial()
        let updated = TakeHandle(take: entries[i].take, serial: entries[i].serial)
        changed()
        return updated
    }

    /// Sets the tempo directly (tap tempo), with the same limits and rounding as a spoken tempo change.
    public func setTempo(_ bpm: Double) {
        let next = applyOps(song, [Op(.setTempo, bpm: bpm)], takes: takes).song
        guard next.bpm != song.bpm else { return }
        remember("tapped a tempo") { song = next }
        changed()
    }

    public func togglePlaying() {
        song = LumoraCore.togglePlaying(song)
        changed()
    }

    /// Mutes or unmutes one track. Returns whether it's now muted, or nil if there's no such track.
    @discardableResult
    public func toggleTrack(_ trackId: String) -> Bool? {
        guard song.tracks.contains(where: { $0.id == trackId }) else { return nil }
        remember("muted or unmuted \(trackId)") { song = toggleMuted(song, trackId: trackId) }
        changed()
        return song.tracks.first { $0.id == trackId }!.muted
    }

    /// Swaps in a whole song (a saved one, or a blank one to start over). Its takes come with it; the
    /// conversation starts fresh, since "it" and "that" meant the old song. It starts playing.
    public func load(_ song: Song, takes: [MelodyTake]) {
        generation += 1
        var loaded = song
        loaded.playing = true
        self.song = loaded
        entries = takes.map { ($0, serial()) }
        recent = []
        lastTrackId = nil
        past = []
        undone = []
        changed(.load)
    }

    // MARK: Undo

    /// The song and its takes as they were before a change, and what that change was: the sentence that made it.
    private struct Moment {
        var change: String
        var song: Song
        var entries: [(take: MelodyTake, serial: Int)]
    }

    private static let remembered = 100

    /// What can be taken back, oldest first: the sentence behind each change.
    public var changes: [String] { past.map(\.change) }
    public var canRedo: Bool { !undone.isEmpty }

    /// Makes a change and, if it changed the song or its takes, keeps what was there before so it can be taken
    /// back. Starting and stopping isn't a change to the song.
    private func remember(_ change: String, _ make: () -> Void) {
        let before = Moment(change: change, song: song, entries: entries)
        make()
        guard Self.differ(before.song, song) || before.entries.map(\.take) != takes else { return }
        past.append(before)
        if past.count > Self.remembered { past.removeFirst() }
        undone = []
    }

    private static func differ(_ a: Song, _ b: Song) -> Bool {
        var a = a
        a.playing = b.playing
        return a != b
    }

    /// Swaps the song for a remembered one and returns what was there. Whether it's playing stays as it is.
    private func swap(to moment: Moment) -> Moment {
        let here = Moment(change: moment.change, song: song, entries: entries)
        song = moment.song
        song.playing = here.song.playing
        entries = moment.entries
        return here
    }

    /// Takes back the last change. Returns the sentence that made it, nil when there's nothing to take back.
    @discardableResult
    public func undo() -> String? {
        guard let last = past.popLast() else { return nil }
        undone.append(swap(to: last))
        changed()
        return last.change
    }

    /// Puts back the last change taken back. Returns the sentence that made it.
    @discardableResult
    public func redo() -> String? {
        guard let next = undone.popLast() else { return nil }
        past.append(swap(to: next))
        changed()
        return next.change
    }

    /// Goes back to before the latest change whose sentence has these words ("the piano" finds "add a piano").
    /// Everything since can be put back, one redo at a time. Returns that sentence; nil when none matches.
    @discardableResult
    public func goBack(before words: String) -> String? {
        let wanted = Self.tellingWords(words)
        guard !wanted.isEmpty, let index = past.lastIndex(where: { wanted.isSubset(of: Self.tellingWords($0.change)) }) else { return nil }
        let found = past[index].change
        while past.count > index, let last = past.popLast() { undone.append(swap(to: last)) }
        changed()
        return found
    }

    /// The words of a sentence that tell changes apart, without endings that only mark a plural.
    private static func tellingWords(_ text: String) -> Set<String> {
        let skipped: Set<String> = ["the", "a", "an", "some", "that", "this", "it", "i", "we", "you", "to", "of", "in", "on", "and", "was", "were", "when", "added", "add", "put", "made", "make", "did", "change", "changed", "part", "thing", "bit", "one"]
        let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return Set(words.filter { !skipped.contains($0) }.map { $0.count > 3 && $0.hasSuffix("s") ? String($0.dropLast()) : $0 })
    }

    /// For development: put a song in place without going through a sentence.
    public func replaceSong(_ song: Song) {
        self.song = song
        changed()
    }
}

private let takeNumber = JSRegex("^take(\\d+)$")

/// take1, take2, ...: one past the highest number in use, so ids stay unique after a song is loaded.
private func nextTakeId(_ takes: [MelodyTake]) -> String {
    let used = takes.map { take in takeNumber.exec(take.id).flatMap { $0[1] }.flatMap { Double($0) } ?? 0 }
    return "take\(JS.numberString(max(0, used.max() ?? 0) + 1))"
}
