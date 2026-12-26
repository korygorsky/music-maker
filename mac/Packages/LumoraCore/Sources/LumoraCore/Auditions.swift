// "Try a few": three versions of one thing, played in turn so they can be told apart by ear and one kept.
// What is tried is worked out here, from the song alone; the session holds a try that's under way.

import Foundation

/// What a few are tried of.
public enum AuditionSubject: Codable, Equatable, Hashable, Sendable {
    /// What a part plays: its pattern.
    case pattern(trackId: String)
    /// What a part sounds like: its instrument.
    case sound(trackId: String)
    /// The chord loop.
    case chords
    /// The drums' beat, with a bass line that goes with it.
    case groove
}

/// What was asked about trying a few.
public enum AuditionRequest: Codable, Equatable, Sendable {
    case start(AuditionSubject)
    /// Three more of the same.
    case more
    /// Keep one by its place: 0 is the first, -1 the last.
    case keep(Int)
    /// Keep the one that's playing.
    case keepPlaying
    /// Keep none: the song as it was.
    case keepNone
}

/// A few versions to choose between.
public struct Audition: Equatable, Sendable {
    public struct Option: Equatable, Sendable {
        /// What it is, in a word or two: "walking", "slap bass", "Dm → Bb → F → C".
        public var name: String
        public var ops: [Op]
    }

    public var subject: AuditionSubject
    /// What they are versions of, in the plural: "bass lines", "drum sounds", "chord loops", "grooves".
    public var title: String
    public var options: [Option]

    /// The bar line the next version comes in on, in steps, for one put in at `step`. It is a top of the loop,
    /// so every version is heard from its first bar, and about a pass away: the first, which comes in wherever
    /// the song happened to be, gets the rest of that pass as well when less than half of it is left.
    public static func nextTurn(after step: Int, loopBars: Int) -> Int {
        let loop = max(1, loopBars) * stepsPerBar, pass = passBars(loopBars: loopBars) * stepsPerBar
        let landing = (max(0, step) / stepsPerBar + 1) * stepsPerBar
        let top = (landing + pass) / loop * loop
        return top - landing < pass / 2 ? top + pass : top
    }

    /// How many bars each is played for: a pass of the loop, and more passes of a short one so there is time to hear it.
    public static func passBars(loopBars: Int) -> Int {
        let loop = max(1, loopBars)
        return loop * Int((4 / Double(loop)).rounded(.up))
    }
}

/// How many are tried at once.
public let auditionCount = 3

/// Three versions of `subject` that differ from each other and from the song as it is. `round` moves on to the
/// next three ("try some more"). Nil when there is nothing to try: no such part, or fewer than two other
/// versions of it.
public func audition(_ subject: AuditionSubject, in song: Song, round: Int = 0) -> Audition? {
    func some<T>(_ others: [T]) -> [T] {
        guard others.count > 1 else { return [] }
        let from = (round * auditionCount) % others.count
        return Array((others[from...] + others[..<from]).prefix(auditionCount))
    }
    func made(_ title: String, _ options: [Audition.Option]) -> Audition? {
        options.count > 1 ? Audition(subject: subject, title: title, options: options) : nil
    }
    switch subject {
    case .pattern(let id):
        guard let track = song.tracks.first(where: { $0.id == id }) else { return nil }
        // Its own steps count as a pattern of their own, so every listed pattern is another one then.
        let others = track.role.patterns.filter { $0 != .melody && ($0 != track.pattern || track.steps != nil) }
        return made(lines(track), some(others).map { pattern in
            Audition.Option(name: words(pattern.rawValue), ops: [Op(.updateTrack, track: track.with { $0.pattern = pattern; $0.steps = nil; $0.melodyId = nil })])
        })
    case .sound(let id):
        guard let track = song.tracks.first(where: { $0.id == id }) else { return nil }
        return made("\(track.id) sounds", some(track.role.instruments.filter { $0 != track.instrument }).map { instrument in
            Audition.Option(name: words(instrument.rawValue), ops: [Op(.updateTrack, track: track.with { $0.instrument = instrument })])
        })
    case .chords:
        let key = parseKey(song.key)
        let bars = max(1, song.loopBars / 4)
        let loops = (key.scale.contains(3) ? minorLoops : majorLoops).map { degrees in degrees.map { ChordSlot(chord: diatonicChord(key, degree: $0), bars: bars) } }
        return made("chord loops", some(loops.filter { $0.map(\.chord) != song.progression.map(\.chord) }).map { loop in
            Audition.Option(name: loop.map(\.chord).joined(separator: " → "), ops: [Op(.setProgression, progression: loop)])
        })
    case .groove:
        guard let drums = song.tracks.first(where: { $0.role == .drums }) else { return nil }
        let bass = song.tracks.first { $0.role == .bass && !$0.playsTake }
        return made("grooves", some(grooves.filter { $0.drums != drums.pattern }).map { groove in
            var ops = [Op(.updateTrack, track: drums.with { $0.pattern = groove.drums })]
            if let bass { ops.append(Op(.updateTrack, track: bass.with { $0.pattern = groove.bass; $0.steps = nil })) }
            return Audition.Option(name: words(groove.drums.rawValue), ops: ops)
        })
    }
}

/// "bass lines", "drum beats", "chords parts": what a part's patterns are called.
private func lines(_ track: Track) -> String {
    switch track.role.family {
    case .bass: "bass lines"
    case .drums: "drum beats"
    case .perc, .arp, .harmony, .melody: "\(track.id) parts"
    }
}

/// A pattern's or an instrument's name as words: "disco_octaves" is "disco octaves".
private func words(_ raw: String) -> String { raw.replacingOccurrences(of: "_", with: " ") }

// Loops everyone has heard, by the degree of the key each chord stands on (0 is the key's own chord).
private let majorLoops = [[0, 4, 5, 3], [0, 5, 3, 4], [5, 3, 0, 4], [0, 3, 4, 3], [1, 4, 0, 5], [0, 3, 5, 4]]
private let minorLoops = [[0, 5, 2, 6], [0, 6, 5, 6], [0, 3, 4, 0], [0, 5, 3, 4], [0, 2, 6, 3], [0, 3, 6, 2]]

/// Beats, each with a bass line that sits well under it.
private let grooves: [(drums: Pattern, bass: Pattern)] = [
    (.disco, .discoOctaves), (.breakbeat, .syncopated), (.halftime, .root), (.house, .offbeat), (.liveGroove, .live), (.fourOnFloor, .root),
]
