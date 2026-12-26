// The answer format that says only what changes. Claude names a part and the fields to change on it; the app
// keeps the rest. Read here into the edits LumoraCore already applies, so the song's own rules stay in one place.
//
// Nothing in it may be null: an op has the same five fields whatever it does, and leaves the ones it doesn't
// use empty. So the schema has no unions to count against Claude's limits, and a new feature is a new verb or
// a new field name, never a new shape.

import Foundation
import LumoraCore

/// Which shape Claude answers in.
public enum AnswerFormat: String, Sendable, CaseIterable {
    /// One flat edit with a field per kind; a changed track is sent back whole. What the app uses.
    case full
    /// Only what changes. Measured on 2026-12-26 against `full` (Opus 5.5, the test set, three rounds): a third
    /// faster (1.8 s median against 2.6 s) and half the output, but 56 of 60 cases against 60, twice. Every miss
    /// was the same: now and then it answers a plain request with nothing at all, no reply and no edits. So it
    /// is not the default; `lumora-eval --format compact` measures it again.
    case compact
}

struct CompactAnswer: Decodable {
    struct Change: Decodable {
        var field: String
        var to: String
    }

    struct Edit: Decodable {
        var `do`: String
        var on: String
        var set: [Change]
        var chords: [ChordSlot]
        var sections: [Section]
    }

    struct Command: Decodable {
        var `do`: String
        var name: String
    }

    var reply: String
    var ops: [Edit]
    var command: Command

    static let verbs = ["set", "add", "remove", "chords", "record", "play", "stop", "arrange", "sections", "loop"]
    static let songFields = ["bpm", "key", "style"]
    /// Fields of a part, as a `set` names them.
    static let trackFields = ["role", "instrument", "pattern", "steps", "octave", "transpose", "volume", "muted", "rate", "humanize", "swing"]
        + Fx.fields.map { "fx.\($0.name)" } + ["melody", "lyrics"]
    /// Fields that go with one verb: how long to record, how long the song should run.
    static let verbFields = ["bars", "seconds"]
    static let commands = ["none", "save", "load", "new"]

    /// The answer as edits to `song`. A change that can't be read (a part that isn't there, a value that isn't
    /// one) is left out and named in `skipped`; the rest still applies.
    func intent(for song: SongView) -> (intent: Intent, skipped: [String]) {
        var skipped: [String] = []
        var edits: [Op] = []
        // The parts as they stand after the edits so far, so a second change to a part builds on the first.
        var parts = Dictionary(song.tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        for edit in ops {
            func value(_ field: String) -> String? { edit.set.last { $0.field == field }?.to }
            switch edit.do {
            case "set" where edit.on == "song" || edit.on.isEmpty:
                for change in edit.set {
                    switch change.field {
                    case "bpm":
                        if let bpm = Double(change.to) { edits.append(Op(.setTempo, bpm: bpm)) } else { skipped.append("bpm \(change.to)") }
                    case "key": edits.append(Op(.setKey, key: change.to))
                    case "style": edits.append(Op(.setStyle, style: change.to))
                    default: skipped.append("the song has no \(change.field)")
                    }
                }
            case "set":
                guard var track = parts[edit.on] else { skipped.append("no part called \(edit.on)"); continue }
                for change in edit.set where !Self.apply(change, to: &track) { skipped.append("\(edit.on): \(change.field) \(change.to)") }
                parts[edit.on] = track
                edits.append(Op(.updateTrack, track: track))
            case "add":
                // The role is named, or is the id itself ("bass"); a percussion instrument's name is a perc part.
                let named = value("role").flatMap(Role.init(rawValue:)) ?? Role(rawValue: edit.on)
                let role = named ?? (Instrument(rawValue: value("instrument") ?? edit.on).flatMap { i in Role.allCases.first { $0.instruments.contains(i) } })
                guard let role, !edit.on.isEmpty else { skipped.append("a new part needs a role: \(edit.on)"); continue }
                var track = Track(role, id: edit.on)
                if role == .drums, let groove = styles.first(where: { $0.name == song.style })?.drums { track.pattern = groove }
                for change in edit.set where change.field != "role" && !Self.apply(change, to: &track) { skipped.append("\(edit.on): \(change.field) \(change.to)") }
                parts[edit.on] = track
                edits.append(Op(.addTrack, track: track))
            case "remove":
                parts[edit.on] = nil
                edits.append(Op(.removeTrack, trackId: edit.on))
            case "chords": edits.append(Op(.setProgression, progression: edit.chords))
            case "record": edits.append(Op(.recordMelody, trackId: edit.on.isEmpty || edit.on == "song" ? nil : edit.on, bars: value("bars").flatMap(Int.init)))
            case "play": edits.append(Op(.play))
            case "stop": edits.append(Op(.stop))
            case "arrange": edits.append(Op(.arrangeSong, seconds: value("seconds").flatMap(Double.init).flatMap { $0 > 0 ? $0 : nil }))
            case "sections": edits.append(Op(.setSections, sections: edit.sections))
            case "loop": edits.append(Op(.loopSection, section: edit.on.isEmpty || edit.on == "song" ? nil : edit.on))
            default: skipped.append("no such edit: \(edit.do)")
            }
        }

        var songCommand: SongCommand?
        if let kind = SongCommand.Kind(rawValue: command.do) { songCommand = SongCommand(kind, name: command.name.isEmpty ? nil : command.name) }
        return (Intent(reply: reply, ops: edits, songCommand: songCommand), skipped)
    }

    /// Makes one change to a part. False when the field doesn't exist or the value isn't one it can take.
    static func apply(_ change: Change, to track: inout Track) -> Bool {
        let to = change.to.trimmingCharacters(in: .whitespaces)
        func number(_ set: (Double) -> Void) -> Bool {
            guard let n = Double(to), n.isFinite else { return false }
            set(n)
            return true
        }
        func choice<T: RawRepresentable<String>>(_ set: (T) -> Void) -> Bool {
            guard let value = T(rawValue: to) else { return false }
            set(value)
            return true
        }
        /// Text that may be cleared: "" and "none" mean there is none.
        func text() -> String? { to.isEmpty || to == "none" ? nil : to }

        switch change.field {
        case "role": return choice { track.role = $0 }
        case "instrument": return choice { track.instrument = $0 }
        case "pattern": return choice { track.pattern = $0 }
        case "rate": return choice { track.rate = $0 }
        case "steps": track.steps = text(); return true
        case "melody": track.melodyId = text(); return true
        case "lyrics": track.lyrics = text(); return true
        case "octave": return number { track.octave = Int($0.rounded()) }
        case "transpose": return number { track.transpose = Int($0.rounded()) }
        case "volume": return number { track.volume = $0 }
        case "humanize": return number { track.humanize = $0 }
        case "swing": return number { track.swing = $0 }
        case "muted":
            guard to == "true" || to == "false" else { return false }
            track.muted = to == "true"
            return true
        default:
            guard let fx = Fx.fields.first(where: { "fx.\($0.name)" == change.field }) else { return false }
            return number { track.fx[keyPath: fx.path] = $0 }
        }
    }
}
