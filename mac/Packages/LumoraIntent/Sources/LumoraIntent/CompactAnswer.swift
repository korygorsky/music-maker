// The answer format that says only what changes. Claude names a part and the fields to change on it; the app
// keeps the rest. Read here into the edits LumoraCore already applies, so the song's own rules stay in one place.
//
// Nothing in it may be null: an op has the same five fields whatever it does, and leaves the ones it doesn't
// use empty. So the schema has no unions to count against Claude's limits, and a new feature is a new verb or
// a new field name, never a new shape.

import Foundation
import LumoraCore

struct CompactAnswer: Decodable {
    enum Verb: String, Decodable, CaseIterable {
        case set, add, remove, chords, record, play, stop, arrange, sections, loop
    }

    /// The song's own values, as a `set` on "song" names them.
    enum SongField: String, CaseIterable {
        case bpm, key, style, swing
    }

    /// A part's values, as a `set` names them. The effects come after these, as "fx.reverb" and so on.
    enum TrackField: String, CaseIterable {
        case role, instrument, pattern, steps, octave, transpose, volume, muted, rate, humanize, swing, melody, lyrics
    }

    /// Values that go with one verb: how long to record, how long the song should run.
    enum VerbField: String, CaseIterable {
        case bars, seconds
    }

    struct Change: Decodable {
        var field: String
        var to: String
    }

    struct Edit: Decodable {
        var `do`: Verb
        var on: String
        var set: [Change]
        var chords: [ChordSlot]
        var sections: [Section]

        /// What it's aimed at, when that is something more particular than the song.
        var target: String? { on.isEmpty || on == "song" ? nil : on }
    }

    struct Command: Decodable {
        var `do`: String
        var name: String
    }

    var reply: String
    var ops: [Edit]
    var command: Command

    static let trackFields = TrackField.allCases.map(\.rawValue) + Dials.fields.map(\.name) + Fx.fields.map { "fx.\($0.name)" }
    static let fields = SongField.allCases.map(\.rawValue) + trackFields + VerbField.allCases.map(\.rawValue)
    static let commands = ["none"] + SongCommand.Kind.allCases.map(\.rawValue)

    /// The answer as edits to `song`. A change that can't be read (a part that isn't there, a value that isn't
    /// one) is left out and named in `notes`; the rest still applies.
    func intent(for song: SongView) -> (intent: Intent, notes: [String]) {
        var reader = Reader(tracks: song.tracks, style: song.style)
        for edit in ops { reader.read(edit) }
        let kind = SongCommand.Kind(rawValue: command.do)
        let songCommand = kind.map { SongCommand($0, name: command.name.isEmpty ? nil : command.name) }
        return (Intent(reply: reply, ops: reader.ops, songCommand: songCommand), reader.notes)
    }

    /// Reads edits one after another, keeping the song's parts and style as they stand after the edits so far,
    /// so a second change builds on the first.
    private struct Reader {
        var tracks: [Track]
        var style: String
        var ops: [Op] = []
        var notes: [String] = []

        /// The part a name means, as LumoraCore finds one: by id, else the first of that role.
        func index(of name: String) -> Int? {
            let key = name.trimmingCharacters(in: .whitespaces).lowercased()
            return tracks.firstIndex { $0.id == key } ?? tracks.firstIndex { $0.id == slug(name) } ?? tracks.firstIndex { $0.role.rawValue == key }
        }

        mutating func read(_ edit: Edit) {
            switch edit.do {
            case .set: edit.target == nil ? setOnSong(edit) : setOnPart(edit)
            case .add: add(edit)
            case .remove:
                guard let index = index(of: edit.on) else { return notes.append("no part called \(edit.on)") }
                ops.append(Op(.removeTrack, trackId: tracks.remove(at: index).id))
            case .chords: ops.append(Op(.setProgression, progression: edit.chords))
            case .record: ops.append(Op(.recordMelody, trackId: edit.target, bars: number(.bars, in: edit).map { Int(clamp($0, 1, 64)) }))
            case .play: ops.append(Op(.play))
            case .stop: ops.append(Op(.stop))
            case .arrange: ops.append(Op(.arrangeSong, seconds: number(.seconds, in: edit).flatMap { $0 > 0 ? $0 : nil }))
            case .sections: ops.append(Op(.setSections, sections: edit.sections))
            case .loop: ops.append(Op(.loopSection, section: edit.target))
            }
        }

        /// A verb's own number. One that's given and can't be read is noted, and the verb's default stands.
        private mutating func number(_ field: VerbField, in edit: Edit) -> Double? {
            guard let text = edit.set.last(where: { $0.field == field.rawValue })?.to else { return nil }
            guard let value = Double(text), value.isFinite else {
                notes.append("\(edit.do.rawValue): \(field.rawValue) \(text)")
                return nil
            }
            return value
        }

        private mutating func setOnSong(_ edit: Edit) {
            for change in edit.set {
                switch SongField(rawValue: change.field) {
                case .bpm:
                    if let bpm = Double(change.to), bpm.isFinite { ops.append(Op(.setTempo, bpm: bpm)) } else { notes.append("bpm \(change.to)") }
                case .key: ops.append(Op(.setKey, key: change.to))
                case .swing:
                    if let swing = Double(change.to), swing.isFinite { ops.append(Op(.setSwing, amount: swing)) } else { notes.append("swing \(change.to)") }
                case .style:
                    style = change.to.trimmingCharacters(in: .whitespaces).lowercased()
                    ops.append(Op(.setStyle, style: change.to))
                case nil: notes.append("the song has no \(change.field)")
                }
            }
        }

        private mutating func setOnPart(_ edit: Edit) {
            guard let index = index(of: edit.on) else { return notes.append("no part called \(edit.on)") }
            tracks[index] = changed(tracks[index], by: edit.set)
            ops.append(Op(.updateTrack, track: tracks[index]))
        }

        /// A new part starts from its role's defaults. Adding one that's already there changes it instead:
        /// LumoraCore would otherwise replace it with a bare one.
        private mutating func add(_ edit: Edit) {
            if let index = tracks.firstIndex(where: { $0.id == slug(edit.on) }) {
                tracks[index] = changed(tracks[index], by: edit.set.filter { $0.field != TrackField.role.rawValue })
                return ops.append(Op(.updateTrack, track: tracks[index]))
            }
            let wanted = edit.set.last { $0.field == TrackField.role.rawValue }?.to ?? edit.on
            // The role is named, or is the id itself ("bass"); a percussion instrument's name is a perc part.
            let instrument = Instrument(rawValue: edit.set.last { $0.field == TrackField.instrument.rawValue }?.to ?? edit.on)
            guard let role = Role(rawValue: wanted) ?? instrument.flatMap({ i in Role.allCases.first { $0.instruments.contains(i) } }), edit.target != nil else {
                return notes.append("a new part needs a role: \(edit.on)")
            }
            var track = Track(role, id: slug(edit.on))
            if let instrument, role.instruments.contains(instrument) { track.instrument = instrument }
            // Drums come in playing the style's groove, as the song stands after the edits before this one.
            if role == .drums, let groove = styles.first(where: { $0.name == style })?.drums { track.pattern = groove }
            track = changed(track, by: edit.set.filter { $0.field != TrackField.role.rawValue })
            tracks.append(track)
            ops.append(Op(.addTrack, track: track))
        }

        private mutating func changed(_ track: Track, by changes: [Change]) -> Track {
            var track = track
            for change in changes where !CompactAnswer.apply(change, to: &track) { notes.append("\(track.id): \(change.field) \(change.to)") }
            return track
        }
    }

    /// Makes one change to a part. False when the field doesn't exist or the value isn't one it can take.
    static func apply(_ change: Change, to track: inout Track) -> Bool {
        let to = change.to.trimmingCharacters(in: .whitespaces)
        /// A number, held to a range wide enough for any field and narrow enough to be a whole number safely.
        var number: Double? { Double(to).flatMap { $0.isFinite ? clamp($0, -1000, 1000) : nil } }
        /// Text that may be cleared: "" and "none" mean there is none.
        var text: String? { to.isEmpty || to == "none" ? nil : to }
        func set<T>(_ path: WritableKeyPath<Track, T>, _ value: T?) -> Bool {
            guard let value else { return false }
            track[keyPath: path] = value
            return true
        }

        if let dial = Dials.fields.first(where: { $0.name == change.field }) {
            guard let number else { return false }
            track.dial[keyPath: dial.path] = number
            return true
        }
        guard let field = TrackField(rawValue: change.field) else {
            guard let fx = Fx.fields.first(where: { "fx.\($0.name)" == change.field }) else { return false }
            guard let number else { return false }
            track.fx[keyPath: fx.path] = number
            return true
        }
        switch field {
        case .role: return set(\.role, Role(rawValue: to))
        case .instrument: return set(\.instrument, Instrument(rawValue: to))
        case .pattern: return set(\.pattern, Pattern(rawValue: to))
        case .rate: return set(\.rate, Rate(rawValue: to))
        case .steps: track.steps = text
        case .melody: track.melodyId = text
        case .lyrics: track.lyrics = text
        case .octave: return set(\.octave, number.map { Int($0.rounded()) })
        case .transpose: return set(\.transpose, number.map { Int($0.rounded()) })
        case .volume: return set(\.volume, number)
        case .humanize: return set(\.humanize, number)
        case .swing: return set(\.swing, number)
        case .muted: return set(\.muted, ["true": true, "false": false][to])
        }
        return true
    }
}
