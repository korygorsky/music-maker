// The song as the notes it plays: one value the sound engine and the picture both ask, so what is drawn is
// what is heard. Every note of any step, past or to come, follows from the step number alone, so nothing is
// buffered ahead and shared: whoever wants the next eight bars asks for them.

/// When a score takes over from the one playing: what a picture of the song needs to draw the right notes at
/// every step, said by whatever plays it.
public enum Arrival: Sendable, Equatable {
    /// It plays from here on, at every step: there was no bar line to wait for, or the song started or jumped.
    case now
    /// It waits for a bar line: this one, as things stand. Nil while nobody knows which (a take is being sung).
    case waiting(step: Int?)
    /// It plays from this bar line on. Said when the clock has it, a moment before that bar line is heard.
    case landed(step: Int)
}

/// A song and its takes, worked out for playing.
public struct Score: Sendable {
    /// One note or drum hit, and where it falls.
    public struct Note: Equatable, Sendable {
        public var trackID: String
        public var role: Role
        /// Steps since the song started.
        public var step: Int
        public var event: StepEvent

        public init(trackID: String, role: Role, step: Int, event: StepEvent) {
            self.trackID = trackID
            self.role = role
            self.step = step
            self.event = event
        }
    }

    public let song: Song
    /// The parts that sound, in the song's order. A song edited by hand could repeat an id; the first wins.
    public let tracks: [Track]
    private let takes: [MelodyTake]
    private let arrangement: Arrangement
    private let byID: [String: Track]

    public init(song: Song, takes: [MelodyTake] = []) {
        self.song = song
        self.takes = takes
        arrangement = Arrangement(song: song, takes: takes)
        var byID: [String: Track] = [:]
        var tracks: [Track] = []
        for track in song.tracks where byID[track.id] == nil {
            byID[track.id] = track
            tracks.append(track)
        }
        self.byID = byID
        self.tracks = tracks
    }

    /// What a part plays at a step: nothing when it's muted or sits this section out.
    public func events(for trackID: String, at step: Int) -> [StepEvent] {
        byID[trackID].map { arrangement.events(for: $0, at: step) } ?? []
    }

    /// Every note heard in a stretch of steps: step by step, the parts in the song's order.
    public func notes(in steps: Range<Int>) -> [Note] {
        steps.flatMap { step in
            tracks.flatMap { track in
                arrangement.events(for: track, at: step).map { Note(trackID: track.id, role: track.role, step: step, event: $0) }
            }
        }
    }

    public func chord(at step: Int) -> ChordAtStep? { arrangement.chord(at: step) }

    /// How many bars the chords take to come round.
    public var loopBars: Int { arrangement.loopBars }

    /// The section a step is in, when the song has sections.
    public func place(at step: Int) -> Timeline.Place? { arrangement.timeline?.place(at: step) }

    /// Whether another score plays the same notes at every step. Levels, effects, mutes, the tempo and whether
    /// it's playing don't count: they change how the notes sound or when, not which notes there are, so a
    /// change to them alone can be heard at once and needn't wait for a bar line.
    public func playsTheSameNotes(as other: Score) -> Bool {
        takes == other.takes && Self.notesOnly(song) == Self.notesOnly(other.song)
    }

    private static func notesOnly(_ song: Song) -> Song {
        var song = song
        song.bpm = 0
        song.playing = false
        song.tracks = song.tracks.map { $0.with { $0.volume = 0; $0.muted = false; $0.fx = Fx() } }
        return song
    }
}
