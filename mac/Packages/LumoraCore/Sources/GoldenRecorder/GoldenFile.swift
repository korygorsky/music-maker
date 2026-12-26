// Golden files as snapshots the Swift tests own. A golden test compares what the code computes with a value in a
// golden file; run with LUMORA_RECORD=1, a value that doesn't match is written over the golden one, in the source
// tree, instead of failing the test.
//
// Recording splices the new value into the file's text where the old one was. Everything else in the file stays
// byte for byte as it was, so a record run with no change in behaviour changes nothing, and a real change shows
// in git as only the values that moved. Test support for LumoraCore, LumoraInput and LumoraIntent: the app
// doesn't link it.

import Foundation
import LumoraCore
import Synchronization
import Testing

/// One step into a JSON value: an object's key or an array's index.
public enum GoldenStep: Hashable, Sendable, ExpressibleByStringLiteral, ExpressibleByIntegerLiteral {
    case key(String)
    case index(Int)

    public init(stringLiteral value: String) { self = .key(value) }
    public init(integerLiteral value: Int) { self = .index(value) }
}

/// A golden file in the source tree, and the values a record run has for it.
public final class GoldenFile: Sendable {
    /// How the file writes a value that holds others: on one line (`{"a":1,"b":[2]}`), or one member a line,
    /// indented by two spaces (`JSON.stringify(value, null, 2)`).
    public enum Layout: Sendable { case compact, indented }

    /// Whether this run records: LUMORA_RECORD=1.
    public static let recording = ProcessInfo.processInfo.environment["LUMORA_RECORD"] == "1"

    public let url: URL
    private let layout: Layout
    private let recorded = Mutex<[[GoldenStep]: JSONValue]>([:])
    /// Held while saving. Two suites can share a file; the one that saves last then has every value.
    private let saving = Mutex<Void>(())

    /// The file `Golden/<name>` beside the test file that names it.
    public init(_ name: String, layout: Layout = .compact, beside testFile: String = #filePath) {
        url = URL(fileURLWithPath: testFile).deletingLastPathComponent().appendingPathComponent("Golden").appendingPathComponent(name)
        self.layout = layout
    }

    /// Expects a golden value to match what the code computed. When recording, a mismatch is not a failure:
    /// `actual` replaces the value at `path` once the file is saved.
    public func expect(
        _ matches: Bool,
        at path: [GoldenStep],
        recording actual: @autoclosure () -> JSONValue,
        _ comment: @autoclosure () -> Comment? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        if !matches, Self.recording {
            record(actual(), at: path, sourceLocation: sourceLocation)
            return
        }
        #expect(matches, comment() ?? "\(url.lastPathComponent) at \(path)", sourceLocation: sourceLocation)
    }

    /// Notes a new value for the one at `path`. `save()` writes it.
    /// Two expectations can check one golden value (a take's notes, reached two ways). If they'd record
    /// different values the file can't satisfy both, which is a failure recording can't fix.
    func record(_ value: JSONValue, at path: [GoldenStep], sourceLocation: SourceLocation = #_sourceLocation) {
        let other = recorded.withLock { values -> JSONValue? in
            if let existing = values[path], existing != value { return existing }
            values[path] = value
            return nil
        }
        if let other {
            Issue.record("\(url.lastPathComponent) at \(path): two expectations disagree about what to record (\(JavaScriptJSON.compact(other).prefix(200)) and \(JavaScriptJSON.compact(value).prefix(200)))", sourceLocation: sourceLocation)
        }
    }

    /// Writes the recorded values over the file. Does nothing when none were recorded. Saving again, with more
    /// values or the same ones, is fine: each save finds its values in the file as it is then.
    public func save() throws {
        try saving.withLock { _ in
            let values = recorded.withLock { $0 }
            guard !values.isEmpty else { return }
            var bytes = [UInt8](try Data(contentsOf: url))
            var spans = Spans(bytes: bytes)
            var edits: [(range: Range<Int>, text: String)] = []
            for (path, value) in values {
                let range = try spans.range(of: path, in: url)
                let text: String
                switch layout {
                case .compact: text = JavaScriptJSON.compact(value)
                case .indented: text = JavaScriptJSON.indented(value, by: spans.indent(at: range.lowerBound))
                }
                edits.append((range, text))
            }
            // In file order, a value that holds others before them. Values in JSON nest or sit apart, so one
            // that starts before the last kept one ends is inside it, and already part of it.
            edits.sort { ($0.range.lowerBound, $1.range.upperBound) < ($1.range.lowerBound, $0.range.upperBound) }
            var outermost: [(range: Range<Int>, text: String)] = []
            for edit in edits where outermost.last.map({ edit.range.lowerBound >= $0.range.upperBound }) ?? true {
                outermost.append(edit)
            }
            // Last in the file first, so the earlier ranges still point at the right bytes.
            for edit in outermost.reversed() { bytes.replaceSubrange(edit.range, with: Array(edit.text.utf8)) }
            try Data(bytes).write(to: url, options: .atomic)
            print("[record] \(url.lastPathComponent): \(outermost.count) value\(outermost.count == 1 ? "" : "s") recorded")
        }
    }
}

/// On a suite of golden tests: saves what its tests recorded once they've all run.
public struct SavesGoldens: SuiteTrait, TestScoping {
    let files: [GoldenFile]

    public func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        try await function()
        for file in files { try file.save() }
    }
}

extension Trait where Self == SavesGoldens {
    public static func saves(_ files: GoldenFile...) -> Self { SavesGoldens(files: files) }
}

extension JSONValue {
    /// The same value with its objects' keys in the order `old` has them, and any keys `old` lacks after those.
    /// For a value compared without regard to key order: recorded this way, only what changed shows in the diff.
    public func ordered(like old: JSONValue) -> JSONValue {
        switch (self, old) {
        case (.object(let members), .object(let oldMembers)):
            let place = Dictionary(oldMembers.enumerated().map { ($0.element.key, $0.offset) }, uniquingKeysWith: { first, _ in first })
            let known = members.filter { place[$0.key] != nil }.sorted { place[$0.key]! < place[$1.key]! }
            let new = members.filter { place[$0.key] == nil }
            return .object((known + new).map { member in
                JSONMember(member.key, place[member.key].map { member.value.ordered(like: oldMembers[$0].value) } ?? member.value)
            })
        case (.array(let items), .array(let oldItems)):
            return .array(items.enumerated().map { $0.offset < oldItems.count ? $0.element.ordered(like: oldItems[$0.offset]) : $0.element })
        default:
            return self
        }
    }
}

// MARK: - Where a value is in the file

struct GoldenPathError: Error, CustomStringConvertible { var description: String }

/// Finds the bytes a value takes up in JSON text, without building the values.
struct Spans {
    let bytes: [UInt8]
    /// The values directly inside an object or array, by where it starts.
    private var children: [Int: [(key: String?, range: Range<Int>)]] = [:]

    /// The whole value, found once: it is the whole file.
    private var root: Range<Int> = 0..<0

    init(bytes: [UInt8]) {
        self.bytes = bytes
        let start = skipSpace(0)
        root = start..<end(ofValueAt: start)
    }

    mutating func range(of path: [GoldenStep], in url: URL) throws -> Range<Int> {
        var range = root
        for (depth, step) in path.enumerated() {
            let inside = try members(at: range.lowerBound)
            let found: Range<Int>? = switch step {
            case .key(let key): inside.first { $0.key == key }?.range
            case .index(let index): inside.indices.contains(index) && inside[index].key == nil ? inside[index].range : nil
            }
            guard let found else {
                throw GoldenPathError(description: "\(url.lastPathComponent) has no value at \(path.prefix(depth + 1)): is the test bundle's copy older than the file?")
            }
            range = found
        }
        return range
    }

    /// How far the line a value starts on is indented.
    func indent(at offset: Int) -> Int {
        var lineStart = offset
        while lineStart > 0, bytes[lineStart - 1] != UInt8(ascii: "\n") { lineStart -= 1 }
        var i = lineStart
        while i < bytes.count, bytes[i] == UInt8(ascii: " ") { i += 1 }
        return i - lineStart
    }

    private mutating func members(at start: Int) throws -> [(key: String?, range: Range<Int>)] {
        if let known = children[start] { return known }
        var found: [(key: String?, range: Range<Int>)] = []
        let isObject = bytes[start] == UInt8(ascii: "{")
        guard isObject || bytes[start] == UInt8(ascii: "[") else { return [] }
        var i = skipSpace(start + 1)
        while bytes[i] != UInt8(ascii: "}"), bytes[i] != UInt8(ascii: "]") {
            var key: String?
            if isObject {
                let keyEnd = end(ofValueAt: i)
                key = try JSONDecoder().decode(String.self, from: Data(bytes[i..<keyEnd]))
                i = skipSpace(skipSpace(keyEnd) + 1) // past the colon
            }
            let valueEnd = end(ofValueAt: i)
            found.append((key, i..<valueEnd))
            i = skipSpace(valueEnd)
            if bytes[i] == UInt8(ascii: ",") { i = skipSpace(i + 1) }
        }
        children[start] = found
        return found
    }

    private func skipSpace(_ from: Int) -> Int {
        var i = from
        while i < bytes.count, [0x20, 0x0A, 0x0D, 0x09].contains(bytes[i]) { i += 1 }
        return i
    }

    /// Where the value starting at `start` ends. The file parsed as JSON to make the test's values, so this
    /// only has to find the end, not check the text.
    private func end(ofValueAt start: Int) -> Int {
        var i = start
        var depth = 0
        while i < bytes.count {
            switch bytes[i] {
            case UInt8(ascii: "\""):
                i += 1
                while bytes[i] != UInt8(ascii: "\"") { i += bytes[i] == UInt8(ascii: "\\") ? 2 : 1 }
                if depth == 0 { return i + 1 }
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                depth += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                // The close of whatever holds a number, true, false or null ends it too.
                if depth == 0 { return i }
                depth -= 1
                if depth == 0 { return i + 1 }
            case UInt8(ascii: ","), 0x20, 0x0A, 0x0D, 0x09:
                if depth == 0 { return i }
            default:
                break
            }
            i += 1
        }
        return i
    }
}

// MARK: - Writing a value as JavaScript's JSON.stringify does

/// The goldens were first written by JavaScript, so new values are written its way: the same numbers
/// (`1e-7`, not `1e-07`) and the same escapes. A recorded value then reads like its neighbours.
enum JavaScriptJSON {
    static func compact(_ value: JSONValue) -> String {
        switch value {
        case .null: "null"
        case .bool(let b): b ? "true" : "false"
        case .number(let n): number(n)
        case .string(let s): string(s)
        case .array(let items): "[" + items.map(compact).joined(separator: ",") + "]"
        case .object(let members): "{" + members.map { string($0.key) + ":" + compact($0.value) }.joined(separator: ",") + "}"
        }
    }

    /// One member a line, two spaces a level, starting from a line indented by `indent`.
    static func indented(_ value: JSONValue, by indent: Int) -> String {
        let inner = String(repeating: " ", count: indent + 2)
        let close = "\n" + String(repeating: " ", count: indent)
        switch value {
        case .array(let items) where !items.isEmpty:
            return "[\n" + items.map { inner + indented($0, by: indent + 2) }.joined(separator: ",\n") + close + "]"
        case .object(let members) where !members.isEmpty:
            return "{\n" + members.map { inner + string($0.key) + ": " + indented($0.value, by: indent + 2) }.joined(separator: ",\n") + close + "}"
        default:
            return compact(value)
        }
    }

    /// Number.prototype.toString: the shortest digits that read back as the same number, in exponent form only
    /// below 1e-6 and from 1e21. JSON has no NaN or infinity (null), and -0 is 0.
    static func number(_ x: Double) -> String {
        guard x.isFinite else { return "null" }
        if x == 0 { return "0" }
        // Swift's description has the same shortest digits; only where it puts the point differs.
        let parts = "\(abs(x))".split(separator: "e")
        let mantissa = parts[0].split(separator: ".", omittingEmptySubsequences: false)
        var digits = Array(mantissa[0] + (mantissa.count > 1 ? mantissa[1] : ""))
        // The number is 0.digits × 10^point.
        var point = mantissa[0].count + (parts.count > 1 ? Int(parts[1])! : 0)
        while digits.first == "0" {
            digits.removeFirst()
            point -= 1
        }
        while digits.last == "0" { digits.removeLast() }
        let count = digits.count
        let sign = x < 0 ? "-" : ""
        if count <= point, point <= 21 { return sign + String(digits) + String(repeating: "0", count: point - count) }
        if 0 < point, point <= 21 { return sign + String(digits[..<point]) + "." + String(digits[point...]) }
        if -6 < point, point <= 0 { return sign + "0." + String(repeating: "0", count: -point) + String(digits) }
        let exponent = point - 1
        let fraction = count > 1 ? "." + String(digits[1...]) : ""
        return sign + String(digits[0]) + fraction + "e" + (exponent < 0 ? "-" : "+") + String(abs(exponent))
    }

    static func string(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if u.value < 0x20 { out += String(format: "\\u%04x", u.value) } else { out.unicodeScalars.append(u) }
            }
        }
        return out + "\""
    }
}
