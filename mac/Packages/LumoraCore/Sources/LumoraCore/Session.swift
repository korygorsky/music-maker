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
    public var takes: [MelodyTake] { live.compactMap { id in entries.first { $0.take.id == id }?.take } }
    /// The conversation so far, oldest first.
    public private(set) var recent: [Exchange] = []
    /// The track the last sentence changed, so "make it darker" knows what "it" is.
    public private(set) var lastTrackId: String?
    /// Changes whenever another song is loaded, so work started on the old song (a sentence still being
    /// interpreted) can tell it no longer applies.
    public private(set) var generation = 0

    /// The takes with the serial each was last handed out or updated under (see TakeHandle).
    /// A take that was taken back stays here while it can still be put back, so words that arrive for it late
    /// aren't lost; `live` names the ones in the song now.
    private var entries: [(take: MelodyTake, serial: Int)] = []
    private var live: [String] = []
    private var nextSerial = 0
    private var history = History()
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
        if !intent.ops.isEmpty { settle() }
        let before = song
        let applied = applyOps(before, intent.ops, takes: takes)
        let touched = intent.ops.compactMap { $0.track?.id ?? $0.trackId }.filter { !$0.isEmpty }
        remember(said) {
            song = applied.song
            lastTrackId = touched.last ?? lastTrackId
        }
        recent.append(Exchange(said: said, reply: intent.reply))
        if recent.count > Self.memory { recent.removeFirst() }

        changed()
        return (applied, before)
    }

    /// Stores a sung melody as a new take and puts it on the track it was recorded for.
    @discardableResult
    public func addTake(_ melody: RecordedMelody, trackId: String) -> TakeHandle {
        settle()
        let take = MelodyTake(id: nextTakeId(entries.map(\.take)), bars: melody.bars, startBar: melody.startBar, notes: melody.notes, lyrics: "")
        let handle = TakeHandle(take: take, serial: serial())
        remember("the line you sang") {
            entries.append((take, handle.serial))
            live.append(take.id)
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
        settle()
        let next = applyOps(song, [Op(.setTempo, bpm: bpm)], takes: takes).song
        guard next.bpm != song.bpm else { return }
        remember("the tapped tempo") { song = next }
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
        settle()
        let muting = song.tracks.first { $0.id == trackId }?.muted == false
        remember("\(muting ? "muting" : "unmuting") the \(trackId)") { song = toggleMuted(song, trackId: trackId) }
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
        live = takes.map(\.id)
        recent = []
        lastTrackId = nil
        history.clear()
        trying = nil
        changed(.load)
    }

    // MARK: Undo

    /// What can be taken back, oldest first: the sentence behind each change.
    public var changes: [String] { history.names }
    public var canRedo: Bool { history.canRedo }

    private var state: History.State { History.State(song: song, takeIDs: live, lastTrackId: lastTrackId) }

    /// Makes a change and remembers what was there before, so it can be taken back.
    private func remember(_ change: String, _ make: () -> Void) {
        let before = state
        make()
        guard history.record(change, from: before, to: state) else { return }
        // Nothing can be put back any more, so takes only a put-back would have needed can go.
        let kept = history.takeIDs.union(live)
        entries.removeAll { !kept.contains($0.take.id) }
    }

    /// Goes to a remembered state and tells whoever listens. Whether the song is playing stays as it is.
    private func go(to step: (name: String, state: History.State)?) -> String? {
        guard let step else { return nil }
        let playing = song.playing
        song = step.state.song
        song.playing = playing
        live = step.state.takeIDs
        lastTrackId = step.state.lastTrackId
        changed()
        return step.name
    }

    /// Takes back the last change. Returns the sentence that made it, nil when there's nothing to take back.
    @discardableResult
    public func undo() -> String? {
        // Taking back a try that's under way is keeping none of them.
        if let trying, keepNone() { return "try a few \(trying.audition.title)" }
        return go(to: history.undo(from: state))
    }

    /// Puts back the last change taken back. Returns the sentence that made it.
    @discardableResult
    public func redo() -> String? {
        keepNone()
        return go(to: history.redo(from: state))
    }

    /// Goes back to before a change that's named by what it did or what was said ("the piano" finds "add some
    /// keys"). Returns that change's sentence; nil when none matches.
    @discardableResult
    public func goBack(before words: String) -> String? {
        keepNone()
        return go(to: history.back(before: words, from: state))
    }

    // MARK: Trying a few

    /// Any other change to the song is made to the version that's playing, so that one is kept first.
    private func settle() {
        if trying != nil { keep() }
    }

    /// A try that's under way: the versions, which one is in the song now, and the song as it was.
    public struct Trying {
        public var audition: Audition
        public var playing: Int
        /// How many times three more were asked for.
        var round: Int
        var before: History.State
    }

    public private(set) var trying: Trying?

    /// Starts trying a few of something: the first goes into the song, which plays. Nothing is remembered
    /// until one is kept. Nil when there's nothing to try. Asked for while a try is under way, the new try
    /// starts from the song as it was before that one.
    @discardableResult
    public func tryAFew(_ subject: AuditionSubject) -> Audition? { startTrying(subject, round: 0) }

    /// Three more of what's being tried.
    @discardableResult
    public func tryMore() -> Audition? {
        guard let trying else { return nil }
        return startTrying(trying.audition.subject, round: trying.round + 1)
    }

    private func startTrying(_ subject: AuditionSubject, round: Int) -> Audition? {
        let before = trying?.before ?? state
        guard let audition = audition(subject, in: before.song, round: round) else { return nil }
        trying = Trying(audition: audition, playing: 0, round: round, before: before)
        hear(0)
        return audition
    }

    /// Puts another of the versions into the song. Past the last comes the first again.
    public func hear(_ option: Int) {
        guard var trying, !trying.audition.options.isEmpty else { return }
        trying.playing = mod(option, trying.audition.options.count)
        self.trying = trying
        song = applyOps(trying.before.song, trying.audition.options[trying.playing].ops, takes: takes).song
        song.playing = true
        changed()
    }

    public func hearNext() {
        if let trying { hear(trying.playing + 1) }
    }

    /// Keeps one of the versions (nil: the one in the song now; -1: the last), as one change that can be taken
    /// back. Returns its name; nil when nothing is being tried or there's no such one.
    @discardableResult
    public func keep(_ option: Int? = nil) -> String? {
        guard let trying else { return nil }
        let options = trying.audition.options
        let index = option.map { $0 < 0 ? options.count + $0 : $0 } ?? trying.playing
        guard options.indices.contains(index) else { return nil }
        let playing = song.playing
        self.trying = nil
        restore(trying.before)
        remember("try a few \(trying.audition.title): \(options[index].name)") {
            song = applyOps(song, options[index].ops, takes: takes).song
            lastTrackId = options[index].ops.compactMap { $0.track?.id }.last ?? lastTrackId
        }
        song.playing = playing
        changed()
        return options[index].name
    }

    /// Ends a try with none kept: the song as it was. False when nothing was being tried.
    @discardableResult
    public func keepNone() -> Bool {
        guard let trying else { return false }
        let playing = song.playing
        self.trying = nil
        restore(trying.before)
        song.playing = playing
        changed()
        return true
    }

    private func restore(_ state: History.State) {
        song = state.song
        live = state.takeIDs
        lastTrackId = state.lastTrackId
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
