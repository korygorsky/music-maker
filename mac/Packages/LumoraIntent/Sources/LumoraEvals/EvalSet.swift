// The test set: sentences someone might say, each with the song it's said to and what should come of it.
// Resources/cases.json holds them; Resources/README.md says how to write one.

import Foundation
import LumoraCore
import LumoraIntent

public struct EvalCase: Sendable, Identifiable {
    public var id: String
    public var group: String
    /// The name of the song it's said to, from the set's `songs`.
    public var from: String
    public var say: String
    public var checks: [Check]
    /// What was said just before, for "it" and "that".
    public var recent: [Exchange]
    /// The part the last sentence changed.
    public var last: String?
    /// The part that's pointed at when it's said.
    public var pointed: String? = nil
    /// Names of songs already kept.
    public var saved: [String]
    /// Held out: while the prompt is being tuned, only how many of these passed is shown.
    public var held: Bool
}

public struct EvalSet: Sendable {
    public var songs: [String: Song]
    public var cases: [EvalCase]

    public var groups: [String] {
        var seen: [String] = []
        for c in cases where !seen.contains(c.group) { seen.append(c.group) }
        return seen
    }

    private struct File: Decodable {
        struct Case: Decodable {
            var id: String
            var group: String
            var from: String
            var say: String
            var expect: [String]
            var recent: [Exchange]?
            var last: String?
            var pointed: String?
            var saved: [String]?
            var held: Bool?
        }

        var songs: [String: Song]
        var cases: [Case]
    }

    /// The set that ships with the package.
    public static func bundled() throws -> EvalSet {
        guard let url = Bundle.module.url(forResource: "cases", withExtension: "json", subdirectory: "Resources") else { throw CheckError(description: "cases.json is not in the bundle") }
        return try EvalSet(json: Data(contentsOf: url))
    }

    /// Reads a set and checks it: every check is spelt right, every case's song exists, no id is used twice.
    public init(json: Data) throws {
        let file = try JSONDecoder().decode(File.self, from: json)
        songs = file.songs
        var ids: Set<String> = []
        cases = []
        for c in file.cases {
            guard ids.insert(c.id).inserted else { throw CheckError(description: "two cases are called \(c.id)") }
            guard let song = file.songs[c.from] else { throw CheckError(description: "\(c.id): there is no song called \(c.from)") }
            guard !c.expect.isEmpty else { throw CheckError(description: "\(c.id) expects nothing") }
            var checks: [Check] = []
            for line in c.expect {
                do { checks.append(try Check(line, for: song)) } catch { throw CheckError(description: "\(c.id): \(error)") }
            }
            // Unless a case asks for one, no song is saved or opened and nothing is recorded.
            if !checks.contains(where: \.expectsCommand) { checks += try SongCommand.Kind.allCases.map { try Check("not command(\($0.rawValue))", for: song) } }
            if !checks.contains(where: \.allowsRecord) { checks.append(try Check("not record(any)", for: song)) }
            cases.append(EvalCase(id: c.id, group: c.group, from: c.from, say: c.say, checks: checks, recent: c.recent ?? [], last: c.last, pointed: c.pointed, saved: c.saved ?? [], held: c.held ?? false))
        }
    }

    /// What the app would hold when the case's sentence is said.
    public func context(for c: EvalCase) -> SpeechContext {
        SpeechContext(song: songs[c.from]!, takes: [], recent: c.recent, lastTrackId: c.last, library: LibraryView(current: "Untitled", saved: c.saved), pointed: c.pointed.map(Pointed.part))
    }

    /// The sentences in kory.txt, as cases that pass whenever they're answered: "song | sentence", or a
    /// sentence alone for the four-part loop. Lines starting with # are notes.
    public func korysSentences() throws -> [EvalCase] {
        guard let url = Bundle.module.url(forResource: "kory", withExtension: "txt", subdirectory: "Resources") else { throw CheckError(description: "kory.txt is not in the bundle") }
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        return try lines.filter { !$0.isEmpty && !$0.hasPrefix("#") }.enumerated().map { i, line in
            let parts = line.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            let from = parts.count == 2 ? parts[0] : "loop"
            guard let song = songs[from] else { throw CheckError(description: "kory.txt: there is no song called \(from)") }
            return EvalCase(id: "kory-\(i + 1)", group: "kory", from: from, say: parts.last!, checks: [try Check("mayRecord", for: song)], recent: [], last: nil, saved: [], held: false)
        }
    }
}
