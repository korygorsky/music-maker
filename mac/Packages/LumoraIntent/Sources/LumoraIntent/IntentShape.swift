// The shape of Claude's answer: the web app's IntentSchema (src/song/schema.ts), field for field, with the same
// descriptions. One description of the shape gives both the schema Claude is held to and the step that turns its
// JSON into LumoraCore's Intent.
//
// A nullable field is required and `anyOf [X, null]`, as zod writes it: Claude always says every field, and
// writes null for the ones an op doesn't use. (Left optional instead, Claude can't write the null the prompt
// asks for, and it invents a value or pads its answer until it runs out of tokens.)

import Foundation
import FoundationModels
import LumoraCore

enum IntentShape {
    /// The schema the answer must follow, sent as `output_config.format`.
    static let schema: GenerationSchema = {
        do {
            return try GenerationSchema(root: intent.dynamicSchema, dependencies: [])
        } catch {
            // The shape is fixed at compile time; a failure here is a programming error caught by the tests.
            preconditionFailure("the intent schema doesn't build: \(error)")
        }
    }()

    /// Claude's JSON as LumoraCore's Intent, decoded and validated as LumoraCore reads any intent.
    /// A changed track comes back whole and this format has nowhere to write a part's dials, so each keeps the
    /// dials it has in `song`: an edit by Claude doesn't turn them back to zero.
    static func decode(_ json: String, keepingDialsOf song: SongView) throws -> Intent {
        var intent = try decode(json)
        for i in intent.ops.indices {
            guard let track = intent.ops[i].track, let now = song.tracks.first(where: { $0.id == slug(track.id) }) else { continue }
            intent.ops[i].track?.dial = now.dial
        }
        return intent
    }

    static func decode(_ json: String) throws -> Intent {
        var intent = try JSONDecoder().decode(Intent.self, from: Data(json.utf8))
        // The form's fields are never null in the answer: each means something only on its own action.
        for i in intent.ops.indices {
            let action = intent.ops[i].action
            if action != .setSections { intent.ops[i].sections = nil }
            if action != .arrangeSong || (intent.ops[i].seconds ?? 0) <= 0 { intent.ops[i].seconds = nil }
            if action != .loopSection || intent.ops[i].section?.isEmpty == true { intent.ops[i].section = nil }
        }
        return intent
    }

    // MARK: - the format that says only what changes

    static let compactSchema: GenerationSchema = {
        do {
            return try GenerationSchema(root: compact.dynamicSchema, dependencies: [])
        } catch {
            preconditionFailure("the compact intent schema doesn't build: \(error)")
        }
    }()

    static let compact = Shape.object("Intent", [
        .init("reply", .string, "a few words shown on screen, like a producer answering ('Disco chords, coming up'); '' when there is nothing to say"),
        .init("ops", .array(compactOp), "edits to apply in order; empty when the speaker is just reacting ('nice', 'that's sick')"),
        .init("command", .object("Command", [
            .init("do", .choice("CommandVerb", CompactAnswer.commands), "none unless they ask to save, open or start a song, or to undo, redo or go back"),
            .init("name", .string, "save: the name to save under ('' keeps the current name); load: a song's name from library.saved; back: a word or two naming the change; else ''"),
        ])),
    ])

    static let compactOp = Shape.object("Op", [
        .init("do", .choice("Verb", CompactAnswer.Verb.allCases.map(\.rawValue))),
        .init("on", .string, "what it applies to: 'song', a part's id, or (for loop) a section's name"),
        .init("set", .array(.object("Change", [
            .init("field", .choice("Field", CompactAnswer.fields)),
            .init("to", .string, "the new value, always as text: '0.6', 'walking', 'true', '1/16', 'D minor'"),
        ])), "set and add: only the fields that change; record: bars; arrange: seconds; else []"),
        .init("chords", .array(chordSlot), "chords: the whole loop, in order; else []"),
        .init("sections", .array(section), "sections: the whole form, in order ([] goes back to one loop); else []"),
    ])

    // MARK: - the shape

    static let intent = Shape.object("Intent", [
        .init("reply", .string, "a few words shown on screen, like a producer answering ('Disco chords, coming up')"),
        .init("ops", .array(op), "edits to apply in order; empty when the speaker is just reacting ('nice', 'that's sick')"),
        .init("song_command", songCommand, "save, open or start a song, or undo, redo or go back; null for anything else", nullable: true),
    ])

    /// The actions this format can ask for: all but the shared swing, which has no field to be written in.
    static let actions = Action.allCases.filter { $0 != .setSwing }.map(\.rawValue)

    static let op = Shape.object("Op", [
        .init("action", .choice("Action", actions)),
        .init("bpm", .number, "set_tempo", nullable: true),
        .init("key", .string, "set_key, e.g. 'D minor'", nullable: true),
        .init("style", .string, "set_style, e.g. 'disco', 'house', 'lofi'", nullable: true),
        .init("progression", .array(chordSlot), "set_progression: the whole loop, in order", nullable: true),
        .init("track", track, "add_track / update_track: the complete track after the change", nullable: true),
        .init("track_id", .string, "remove_track; record_melody: the lead or vocal track that gets the take", nullable: true),
        .init("bars", .integer, "record_melody: how many bars to record (default: loop length)", nullable: true),
        // Not nullable: each field that may be null makes Claude's grammar much bigger, and three more were
        // one too many for it to accept the request. These say "not used" with an empty value instead.
        .init("sections", .array(section), "set_sections: the whole form, in order; [] for one loop, and for every other action"),
        .init("seconds", .number, "arrange_song: how long the song should run; 0 for about three minutes, and for every other action"),
        .init("section", .string, "loop_section: the section to stay on, by name ('verse 2' for the second verse); '' plays the song through, and for every other action"),
    ])

    static let section = Shape.object("Section", [
        .init("name", .string, "'intro', 'verse', 'chorus', 'bridge', 'breakdown', 'outro'..."),
        .init("bars", .integer, "bars it lasts: a multiple of the loop's length, 1-64"),
        .init("silent", .array(.string), "ids of the tracks that sit out of this section; [] plays the whole loop"),
    ])

    static let chordSlot = Shape.object("ChordSlot", [
        .init("chord", .string, "chord symbol, e.g. 'Dm7', 'Fmaj7', 'G', 'C/E', 'Bbsus2'"),
        .init("bars", .integer, "bars this chord lasts, 1-8"),
    ])

    static let track = Shape.object("Track", [
        .init("id", .string, "short unique id, e.g. 'chords', 'bass', 'arp2'"),
        .init("role", .choice("Role", Role.allCases.map(\.rawValue))),
        .init("instrument", .choice("Instrument", Instrument.allCases.map(\.rawValue))),
        .init("pattern", .choice("Pattern", Pattern.allCases.map(\.rawValue))),
        .init(
            "steps", .string,
            "optional rhythm override for chords, keys, bass and perc: 16 characters per bar, 'x' = accented hit, 'o' = normal hit, 'g' = ghost note, '.' = rest, '-' = keep holding the note before (\"x-------\" rings for half a bar; holds stop at a chord change). Null uses the pattern.",
            nullable: true
        ),
        .init("octave", .integer, octaveGuide),
        .init("transpose", .integer, "semitones added to a recorded melody (lead/vocal), else 0"),
        .init("volume", .number, "0-1"),
        .init("muted", .boolean),
        .init("rate", .choice("Rate", Rate.allCases.map(\.rawValue)), "note rate for arp tracks"),
        .init("humanize", .number, "0-1 timing and velocity looseness; 'live' feel is 0.4-0.7"),
        .init("swing", .number, "0-1 swing of the off 16ths"),
        // No dials (complexity, intensity, fills, feel) and no set_swing: this shape is at the size Claude
        // accepts. Four plain numbers here, even with lyrics made non-nullable to pay for them, were refused
        // ("the compiled grammar is too large", 2026-12-26). The compact format has them.
        .init("fx", fx),
        .init(
            "melody_id", .string,
            "id of a sung take this track plays: lead and vocal tracks, or any pitched track with pattern melody",
            nullable: true
        ),
        .init("lyrics", .string, "words the vocal sings, for vocal tracks; null sings the words of its take (melody_id)", nullable: true),
    ])

    static let fx = Shape.object("Fx", [
        .init("reverb", .number, "0-1 send to the room reverb"),
        .init("delay", .number, "0-1 send to the tempo-synced dotted-eighth delay"),
        .init("phaser", .number, "0-1 phaser mix"),
        .init("leslie", .number, "0-1 rotary speaker (Leslie) amount: tremolo + vibrato + pan"),
        .init("chorus", .number, "0-1 chorus mix"),
        .init("distortion", .number, "0-1 drive"),
        .init("filter", .number, "low-pass cutoff, 1 = fully open, 0 = very dark"),
    ])

    static let songCommand = Shape.object("SongCommand", [
        .init("action", .choice("SongCommandAction", SongCommand.Kind.allCases.map(\.rawValue))),
        .init(
            "name", .string,
            "save: the name to save under (null: keep the current name); load: a song's name from library.saved; back: a word or two naming the change",
            nullable: true
        ),
    ])
}

/// A JSON shape small enough to describe the answer: the types the intent uses and nothing more.
indirect enum Shape: Sendable {
    case string, number, integer, boolean
    case choice(String, [String]) // a string from a list; the name labels it in the schema
    case array(Shape)
    case object(String, [Field])

    struct Field: Sendable {
        var name: String
        var shape: Shape
        var description: String?
        /// May be null: sent as required, `anyOf [X, null]`.
        var nullable: Bool

        init(_ name: String, _ shape: Shape, _ description: String? = nil, nullable: Bool = false) {
            self.name = name
            self.shape = shape
            self.description = description
            self.nullable = nullable
        }
    }

    var dynamicSchema: DynamicGenerationSchema {
        switch self {
        case .string: DynamicGenerationSchema(type: String.self)
        case .number: DynamicGenerationSchema(type: Double.self)
        case .integer: DynamicGenerationSchema(type: Int.self)
        case .boolean: DynamicGenerationSchema(type: Bool.self)
        case .choice(let name, let values): DynamicGenerationSchema(name: name, anyOf: values)
        case .array(let item): DynamicGenerationSchema(arrayOf: item.dynamicSchema)
        case .object(let name, let fields):
            DynamicGenerationSchema(
                name: name,
                representNilExplicitlyInGeneratedContent: true,
                properties: fields.map { field in
                    let schema = field.nullable
                        ? DynamicGenerationSchema(name: "\(name).\(field.name)", anyOf: [field.shape.dynamicSchema, .null])
                        : field.shape.dynamicSchema
                    return .init(name: field.name, description: field.description, schema: schema)
                }
            )
        }
    }
}
