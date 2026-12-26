// The two shapes Claude can answer in. A format owns what differs between them: what Claude is told, the schema
// it is held to, and how its JSON becomes LumoraCore's Intent.

import Foundation
import FoundationModels
import LumoraCore

public enum AnswerFormat: String, Sendable, CaseIterable {
    /// One flat edit with a field per kind; a changed track is sent back whole. What the app uses.
    case full
    /// Only what changes: a part and the fields to change on it. Faster and shorter, but when measured it now
    /// and then answered a plain request with nothing at all (pull request 16 has the numbers), so it is not
    /// the default. `lumora-eval --format compact` measures it again.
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
