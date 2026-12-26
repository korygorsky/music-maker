// What was done to the open song, so any of it can be taken back: "undo", "redo", "go back to before the piano".

import Foundation

/// The changes made to a song, each with the state on its other side: for a change that can be taken back, the
/// state before it; for one that was taken back, the state after it.
struct History {
    /// What a change can change. Whether the song is playing isn't part of it, and nor are a take's notes and
    /// words: those belong to the take, which a state only names.
    struct State {
        var song: Song
        var takeIDs: [String]
        var lastTrackId: String?
    }

    private struct Change {
        /// The sentence that made it, or a few words for one made by hand.
        var name: String
        /// Words for what it changed, and for the parts it brought in: how "the piano" finds "add some keys".
        var touched: Set<String>
        var introduced: Set<String>
        var other: State
    }

    static let depth = 100

    private var past: [Change] = []
    private var undone: [Change] = []

    /// What can be taken back, oldest first.
    var names: [String] { past.map(\.name) }
    var canRedo: Bool { !undone.isEmpty }
    /// Every take a remembered state still names.
    var takeIDs: Set<String> { Set((past + undone).flatMap(\.other.takeIDs)) }

    /// Remembers a change, if it was one. Returns whether it was.
    @discardableResult
    mutating func record(_ name: String, from before: State, to after: State) -> Bool {
        var a = before.song
        a.playing = after.song.playing
        guard a != after.song || before.takeIDs != after.takeIDs else { return false }
        let words = Self.words(from: before, to: after)
        past.append(Change(name: name, touched: words.touched, introduced: words.introduced, other: before))
        if past.count > Self.depth { past.removeFirst() }
        undone = []
        return true
    }

    /// Takes back the last change: its name, and the state to go to.
    mutating func undo(from now: State) -> (name: String, state: State)? {
        guard var last = past.popLast() else { return nil }
        let state = last.other
        last.other = now
        undone.append(last)
        return (last.name, state)
    }

    mutating func redo(from now: State) -> (name: String, state: State)? {
        guard var next = undone.popLast() else { return nil }
        let state = next.other
        next.other = now
        past.append(next)
        return (next.name, state)
    }

    /// Goes back to before a named change: the latest one that brought in a part of that name ("the arp" is
    /// before there was an arp, not before it was last touched), else the latest whose sentence or effect has
    /// those words. Everything since can be put back, one redo at a time.
    mutating func back(before words: String, from now: State) -> (name: String, state: State)? {
        let wanted = Self.telling(words)
        guard !wanted.isEmpty else { return nil }
        let index = past.lastIndex { wanted.isSubset(of: $0.introduced) }
            ?? past.lastIndex { wanted.isSubset(of: $0.touched.union(Self.telling($0.name))) }
        guard let index else { return nil }
        let name = past[index].name
        var state = now
        while past.count > index, let step = undo(from: state) { state = step.state }
        return (name, state)
    }

    mutating func clear() {
        past = []
        undone = []
    }

    // MARK: Words

    private static func words(from before: State, to after: State) -> (touched: Set<String>, introduced: Set<String>) {
        func words(_ track: Track) -> Set<String> { telling("\(track.id) \(track.role.rawValue) \(track.instrument.rawValue)") }
        var touched: Set<String> = [], introduced: Set<String> = []
        let old = Dictionary(before.song.tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let new = Dictionary(after.song.tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (id, track) in new where old[id] != track {
            touched.formUnion(words(track))
            if old[id] == nil { introduced.formUnion(words(track)) }
        }
        for (id, track) in old where new[id] == nil { touched.formUnion(words(track)) }
        if before.song.bpm != after.song.bpm { touched.formUnion(["tempo", "speed", "bpm"]) }
        if before.song.key != after.song.key { touched.insert("key") }
        if before.song.style != after.song.style { touched.insert("style") }
        if before.takeIDs != after.takeIDs { touched.formUnion(["line", "take", "melody", "singing", "sang", "sung", "vocal"]) }
        return (touched, introduced)
    }

    private static let skipped: Set<String> = [
        "the", "a", "an", "some", "that", "this", "it", "i", "we", "you", "to", "of", "in", "on", "and", "was", "were",
        "when", "added", "add", "put", "made", "make", "did", "change", "changed", "part", "thing", "bit", "one",
    ]

    /// The words of a sentence that tell changes apart. A plural loses its s, unless it's a part's own name
    /// ("keys" is not "key").
    private static func telling(_ text: String) -> Set<String> {
        let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { !skipped.contains($0) }
        return Set(words.map { $0.count > 3 && $0.hasSuffix("s") && Role(rawValue: $0) == nil ? String($0.dropLast()) : $0 })
    }
}
