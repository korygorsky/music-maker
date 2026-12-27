// The session's state: the song, the sung takes, and the conversation so far (src/app/session.ts). Every
// change goes through here, so whoever listens (audio, visuals, panels) hears about all of them.

import Foundation

/// An edit changes the open song; a load swaps in another one (not an edit to it).
public enum SessionChange: Sendable {
    /// `point`: what is pointed at changed, and the song didn't.
    case edit, load, point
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

    public private(set) var song: Song = .empty() {
        // Pointing ends when what it points at goes: the part, or the song's shape, since a section is pointed at
        // by its place.
        didSet {
            guard let pointed else { return }
            if !pointed.isThere(in: song) || (pointed.section != nil && song.sections.map(\.name) != oldValue.sections.map(\.name)) { self.pointed = nil }
        }
    }
    /// The sung takes, oldest first.
    public var takes: [MelodyTake] { live.compactMap { id in entries.first { $0.take.id == id }?.take } }
    /// The conversation so far, oldest first.
    public private(set) var recent: [Exchange] = []
    /// The track the last sentence changed, so "make it darker" knows what "it" is.
    public private(set) var lastTrackId: String?
    /// What was clicked, while it's still in the song: what "it", "this" and "here" mean until it's let go.
    public private(set) var pointed: Pointed?
    /// What "it" is: the part pointed at, else the part the last sentence changed.
    public var itTrackId: String? {
        pointed?.part ?? lastTrackId
    }

    /// Points at a part or a section; at nothing, or at something that isn't in the song, lets go. Returns what
    /// is pointed at now.
    @discardableResult
    public func point(at target: Pointed?) -> Pointed? {
        let next = target?.isThere(in: song) == true ? target : nil
        guard next != pointed else { return pointed }
        pointed = next
        changed(.point)
        return pointed
    }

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
        trying = nil
        pointed = nil
        entries = takes.map { ($0, serial()) }
        live = takes.map(\.id)
        recent = []
        lastTrackId = nil
        history.clear()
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
        // The versions were versions of the song as it was: a change to it ends a try, with none kept unless
        // this is the keeping.
        trying = nil
        // Nothing can be put back any more, so takes only a put-back would have needed can go.
        let kept = history.takeIDs.union(live)
        entries.removeAll { !kept.contains($0.take.id) }
    }

    /// Goes to a remembered state and tells whoever listens. Whether the song is playing stays as it is.
    private func go(to step: (name: String, state: History.State)?) -> String? {
        trying = nil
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
        return go(to: history.redo(from: state))
    }

    /// Goes back to before a change that's named by what it did or what was said ("the piano" finds "add some
    /// keys"). Returns that change's sentence; nil when none matches.
    @discardableResult
    public func goBack(before words: String) -> String? {
        return go(to: history.back(before: words, from: state))
    }

    // MARK: Trying a few

    /// A try that's under way: the versions and which one is playing. The song itself isn't touched until one
    /// is kept, so what's saved, remembered and sent to Claude is never a version nobody chose.
    public struct Trying {
        public var audition: Audition
        public var playing: Int
        /// Goes up each time a version comes in, so its pass can be timed once.
        public var turn: Int
        /// How many times three more were asked for.
        var round: Int
    }

    public private(set) var trying: Trying?

    /// What plays and shows: the song, with the version being tried laid over it.
    public var heard: Song {
        guard let trying else { return song }
        return applyOps(song, trying.audition.options[trying.playing].ops, takes: takes).song
    }

    /// Starts trying a few of something, and the song plays. Nil when there's nothing to try.
    @discardableResult
    public func tryAFew(_ subject: AuditionSubject) -> Audition? { startTrying(subject, round: 0) }

    /// Three more of what's being tried.
    @discardableResult
    public func tryMore() -> Audition? {
        guard let trying else { return nil }
        return startTrying(trying.audition.subject, round: trying.round + 1)
    }

    private func startTrying(_ subject: AuditionSubject, round: Int) -> Audition? {
        guard let audition = audition(subject, in: song, round: round), !audition.options.isEmpty else { return nil }
        trying = Trying(audition: audition, playing: 0, turn: serial(), round: round)
        song.playing = true
        changed()
        return audition
    }

    /// The next version comes in. Past the last comes the first again.
    public func hearNext() {
        guard var trying else { return }
        trying.playing = mod(trying.playing + 1, trying.audition.options.count)
        trying.turn = serial()
        self.trying = trying
        changed()
    }

    /// Keeps one of the versions (nil: the one playing; -1: the last), as one change that can be taken back.
    /// Returns its name; nil when nothing is being tried or there's no such one.
    @discardableResult
    public func keep(_ option: Int? = nil) -> String? {
        guard let trying else { return nil }
        let options = trying.audition.options
        let index = option.map { $0 < 0 ? options.count + $0 : $0 } ?? trying.playing
        guard options.indices.contains(index) else { return nil }
        remember("try a few \(trying.audition.title): \(options[index].name)") {
            song = applyOps(song, options[index].ops, takes: takes).song
            lastTrackId = options[index].ops.compactMap { $0.track?.id }.last ?? lastTrackId
        }
        self.trying = nil
        changed()
        return options[index].name
    }

    /// Ends a try with none kept. False when nothing was being tried.
    @discardableResult
    public func keepNone() -> Bool {
        guard trying != nil else { return false }
        trying = nil
        changed()
        return true
    }

    /// For development: put a song in place without going through a sentence.
    public func replaceSong(_ song: Song) {
        trying = nil
        pointed = nil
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
