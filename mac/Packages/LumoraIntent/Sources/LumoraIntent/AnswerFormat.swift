// The two shapes Claude can answer in. A format owns what differs between them: what Claude is told, the schema
// it is held to, and how its JSON becomes LumoraCore's Intent.

import Foundation
import FoundationModels
import LumoraCore

public enum AnswerFormat: String, Sendable, CaseIterable {
    /// One flat edit with a field per kind; a changed track is sent back whole. What the web app used, and what
    /// the recorded requests and answers in the tests are in. It can't set a part's dials: its schema is at the
    /// size Claude accepts.
    case full
    /// Only what changes: a part and the fields to change on it. What the app uses: faster, shorter, and it
    /// sets the dials. Now and then it answers a plain request with nothing at all; the interpreter asks again.
    case compact

    /// The format the app ships with.
    public static let shipping = AnswerFormat.compact

    /// The exchange every request begins with when the cache is shared. It says nothing about the song: its job
    /// is to be the same every time. Changing a character of `ask`, of the instructions or of the answer's shape
    /// starts a new cache; `answer` comes after what is kept, and is free to change.
    ///
    /// The compact one answers with a word, not with nothing: after an opening answered with nothing, Claude
    /// answered 14 of the test set's 83 sentences with nothing too (2 without it).
    var opening: (ask: String, answer: String?) {
        switch self {
        case .full: (
            "The session is about to start. Answer with an empty reply and no edits; the next message is the first thing said.",
            #"{"reply":"","ops":[]}"#
        )
        case .compact: ("The session is starting. What follows is the next thing said.", nil)
        }
    }

    var instructions: String {
        switch self {
        case .full: IntentPrompt.system
        case .compact: IntentPrompt.compactSystem
        }
    }

    var schema: GenerationSchema {
        switch self {
        case .full: IntentShape.schema
        case .compact: IntentShape.compactSchema
        }
    }

    /// Claude's JSON as LumoraCore's Intent. `notes` names what in the answer couldn't be used.
    func decode(_ json: String, song: SongView) throws -> (intent: Intent, notes: [String]) {
        switch self {
        case .full: (try IntentShape.decode(json, keepingDialsOf: song), [])
        case .compact: try JSONDecoder().decode(CompactAnswer.self, from: Data(json.utf8)).intent(for: song)
        }
    }
}
