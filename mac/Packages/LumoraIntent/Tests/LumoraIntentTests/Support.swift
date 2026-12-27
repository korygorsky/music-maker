import Foundation
import GoldenRecorder
import LumoraCore
import Testing
@testable import LumoraIntent

// MARK: - goldens

/// One case from Golden/requests.json: what the app is asked (`input`), and the request body that goes to Claude
/// for it (`sent`). `sent` began as what the web app's server sent, recorded before the web app was removed, and
/// is still written the way the web app wrote it: the system prompt as a text block, the schema with `$ref`s.
/// Sections came after the web app: the system prompt and the schema were brought up to date by hand for them.
/// `LUMORA_RECORD=1 swift test` now does that: it writes what Swift sends over the parts of `sent` that no
/// longer match.
struct GoldenRequest {
    /// requests.json in the source tree, where a record run writes.
    static let file = GoldenFile("requests.json", layout: .indented)

    /// Which case this is in the file.
    var index: Int
    var input: [String: Any]
    var sent: [String: Any]

    /// Expects part of `sent` to match what Swift made. A record run writes `actual` over it instead of failing.
    func expect(_ matches: Bool, sent path: GoldenStep..., is actual: @autoclosure () -> JSONValue, _ comment: @autoclosure () -> Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation) {
        Self.file.expect(matches, at: [.index(index), "sent"] + path, recording: actual(), comment(), sourceLocation: sourceLocation)
    }

    var transcript: String { input["transcript"] as! String }
    var systemText: String { ((sent["system"] as! [[String: Any]])[0])["text"] as! String }
    var userMessage: String { ((sent["messages"] as! [[String: Any]])[0])["content"] as! String }
    var outputSchema: Any { ((sent["output_config"] as! [String: Any])["format"] as! [String: Any])["schema"]! }

    /// The request as the web client built it.
    func request() throws -> IntentRequest {
        try decode(IntentRequest.self, input)
    }

    /// What the app would hold when the sentence was said.
    func context() throws -> SpeechContext {
        SpeechContext(
            song: try decode(Song.self, input["song"]!),
            takes: try decode([MelodyTake].self, input["fullTakes"]!),
            recent: try decode([Exchange].self, input["recent"]!),
            lastTrackId: nil,
            library: try decode(LibraryView.self, input["library"]!)
        )
    }

    static func all() throws -> [GoldenRequest] {
        guard let url = Bundle.module.url(forResource: "requests", withExtension: "json", subdirectory: "Golden") else {
            throw MissingGolden(description: "Golden/requests.json is not in the test bundle")
        }
        let list = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [[String: Any]]
        return list.enumerated().map { GoldenRequest(index: $0.offset, input: $0.element["input"] as! [String: Any], sent: $0.element["sent"] as! [String: Any]) }
    }
}

func decode<T: Decodable>(_ type: T.Type, _ object: Any) throws -> T {
    try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: object))
}

func jsonObject(_ text: String) throws -> Any {
    try JSONSerialization.jsonObject(with: Data(text.utf8))
}

struct MissingGolden: Error, CustomStringConvertible { var description: String }

// MARK: - JSON comparison

/// Paths where two JSON values differ (objects compared by key, arrays in order). Empty when they match.
func differences(_ a: Any, _ b: Any, at path: String = "") -> [String] {
    switch (a, b) {
    case (let x as [String: Any], let y as [String: Any]):
        return Set(x.keys).union(y.keys).sorted().flatMap { key -> [String] in
            switch (x[key], y[key]) {
            case (let u?, let v?): differences(u, v, at: "\(path)/\(key)")
            case (_?, nil): ["\(path)/\(key): only in the first"]
            default: ["\(path)/\(key): only in the second"]
            }
        }
    case (let x as [Any], let y as [Any]):
        guard x.count == y.count else { return ["\(path): \(x.count) items vs \(y.count)"] }
        return zip(x, y).enumerated().flatMap { differences($1.0, $1.1, at: "\(path)[\($0)]") }
    default:
        return (a as AnyObject).isEqual(b) ? [] : ["\(path): \(a) vs \(b)"]
    }
}

/// A JSON schema with every local `$ref` replaced by what it points to, so two ways of writing the same schema
/// compare equal.
func resolvingRefs(_ schema: Any) -> Any {
    let defs = (schema as? [String: Any])?["$defs"] as? [String: Any] ?? [:]
    func resolve(_ node: Any) -> Any {
        if let object = node as? [String: Any] {
            if let ref = object["$ref"] as? String, let target = defs[String(ref.split(separator: "/").last!)] {
                var merged = resolve(target) as! [String: Any]
                for (key, value) in object where key != "$ref" { merged[key] = resolve(value) }
                return merged
            }
            return object.filter { $0.key != "$defs" }.mapValues(resolve)
        }
        if let array = node as? [Any] { return array.map(resolve) }
        return node
    }
    return resolve(schema)
}

/// The web app's schema the way Foundation Models says it: enums name their type, and the TypeScript SDK's note
/// about JavaScript's safe-integer range ("{minimum: …, maximum: …}") is dropped from descriptions. Resolve
/// `$ref`s first.
func asFoundationModelsSaysIt(_ node: Any) -> Any {
    if let array = node as? [Any] { return array.map(asFoundationModelsSaysIt) }
    guard var object = node as? [String: Any] else { return node }
    if object["enum"] != nil, object["type"] == nil { object["type"] = "string" }
    if let description = object["description"] as? String, let note = description.range(of: "{minimum:") {
        let kept = description[..<note.lowerBound].trimmingCharacters(in: .newlines)
        object["description"] = kept.isEmpty ? nil : kept
    }
    for (key, value) in object { object[key] = asFoundationModelsSaysIt(value) }
    return object
}

// MARK: - fakes

/// Replays recorded answers, so the interpreter runs with no network and no attestation. Records every request.
final class ReplayTransport: IntentTransport, @unchecked Sendable {
    enum Reply {
        case answer(Intent, model: String = "claude-opus-5-5")
        case failure(IntentFailure)
        /// Waits this long before answering (cancelled with the request).
        case slow(Duration, Intent)
        /// One after another, an ask each; once they've run out, the fallback.
        case answers([Intent])
    }

    private let lock = NSLock()
    private var replies: [String: Reply]
    private var fallback: Reply?
    private var _requests: [IntentRequest] = []

    init(_ replies: [String: Reply] = [:], otherwise fallback: Reply? = nil) {
        self.replies = replies
        self.fallback = fallback
    }

    var requests: [IntentRequest] { lock.withLock { _requests } }

    func interpret(_ request: IntentRequest) async throws(IntentFailure) -> IntentAnswer {
        let reply: Reply? = lock.withLock {
            _requests.append(request)
            guard case .answers(let left)? = replies[request.transcript] else { return replies[request.transcript] ?? fallback }
            replies[request.transcript] = left.count > 1 ? .answers(Array(left.dropFirst())) : nil
            return left.first.map { .answer($0) } ?? fallback
        }
        switch reply {
        case .answer(let intent, let model)?:
            return IntentAnswer(intent: intent, model: model)
        case .failure(let failure)?:
            throw failure
        case .slow(let wait, let intent)?:
            do { try await Task.sleep(for: wait) } catch { throw .unreachable("cancelled") }
            return IntentAnswer(intent: intent, model: "claude-opus-5-5")
        case .answers?, nil:
            throw .unreachable("no recorded answer for “\(request.transcript)”")
        }
    }
}

/// Recorded answers from the live API (Golden/answers.json, written by the live tests with LUMORA_RECORD=1).
/// Claude's answers to the live tests' ten commands, as they arrived (`LUMORA_RECORD=1` rewrites them).
struct RecordedAnswer: Decodable {
    var transcript: String
    var answer: String

    static func all() throws -> [RecordedAnswer] {
        guard let url = Bundle.module.url(forResource: "answers", withExtension: "json", subdirectory: "Golden") else { return [] }
        return try JSONDecoder().decode([RecordedAnswer].self, from: Data(contentsOf: url))
    }
}

extension Intent {
    static func reply(_ reply: String, _ ops: [Op] = [], command: SongCommand? = nil) -> Intent {
        Intent(reply: reply, ops: ops, songCommand: command)
    }
}

extension Interpretation {
    var answeredByClaude: Bool {
        if case .claude = source { true } else { false }
    }

    var model: String? {
        if case .claude(let model, _) = source { model } else { nil }
    }
}
