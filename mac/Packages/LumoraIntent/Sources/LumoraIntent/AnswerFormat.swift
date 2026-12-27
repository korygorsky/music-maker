// The two shapes Claude can answer in. A format owns what differs between them: what Claude is told, the schema
// it is held to, and how its JSON becomes LumoraCore's Intent.

import Foundation
import FoundationModels
import LumoraCore

public enum AnswerFormat: String, Sendable, CaseIterable {
    /// One flat edit with a field per kind; a changed track is sent back whole. What the web app used and the
    /// app used until 2026-12-27. It can't set a part's dials: its schema is at the size Claude accepts. Kept
    /// for the recorded requests and answers the tests hold, and to measure against (`lumora-eval --format full`).
    case full
    /// Only what changes: a part and the fields to change on it. What the app uses: faster, shorter, and it
    /// sets the dials. Now and then it answers a plain request with nothing at all (see `IntentInterpreter`).
    case compact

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
