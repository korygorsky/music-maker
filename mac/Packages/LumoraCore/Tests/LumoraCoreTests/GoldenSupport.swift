// Reading the goldens and comparing Swift's output with them as JSON. They began as what the web app's TypeScript
// computed, recorded before it was removed; LUMORA_RECORD=1 now writes what Swift computes over any value that
// doesn't match (GoldenRecorder), so they are snapshots this package owns.

import Foundation
import GoldenRecorder
import Testing
@testable import LumoraCore

/// A value in a golden file, and where in the file it is, so a record run can write over it.
struct GoldenValue {
    let file: GoldenFile
    let path: [GoldenStep]
    let value: JSONValue

    /// The value under a key that must be there.
    func at(_ key: String) -> GoldenValue { GoldenValue(file: file, path: path + [.key(key)], value: value.at(key)) }

    var array: [GoldenValue] {
        value.array.enumerated().map { GoldenValue(file: file, path: path + [.index($0.offset)], value: $0.element) }
    }

    var members: [(key: String, value: GoldenValue)] { value.members.map { ($0.key, at($0.key)) } }

    var string: String { value.string }
    var optionalString: String? { value.optionalString }
    var number: Double { value.number }
    var int: Int { value.int }
    var bool: Bool { value.bool }

    func decode<T: Decodable>(_ type: T.Type = T.self) throws -> T { try value.decode(T.self) }
    func decoded<T: Decodable>(_ type: T.Type = T.self) -> T { value.decoded(T.self) }
}

/// The golden files in the source tree, where a record run writes. Apart from their values, so naming a file
/// (as each suite's `.saves` does when tests are listed) doesn't parse it.
enum GoldenFiles {
    static let theory = GoldenFile("theory.json")
    static let ops = GoldenFile("ops.json")
    static let patterns = GoldenFile("patterns.json")
    static let parser = GoldenFile("parser.json")
    static let validation = GoldenFile("validation.json")
    static let misc = GoldenFile("misc.json")
}

/// The golden files, parsed once.
enum Golden {
    static let theory = load("theory", GoldenFiles.theory)
    static let ops = load("ops", GoldenFiles.ops)
    static let patterns = load("patterns", GoldenFiles.patterns)
    static let parser = load("parser", GoldenFiles.parser)
    static let validation = load("validation", GoldenFiles.validation)
    static let misc = load("misc", GoldenFiles.misc)

    private static func load(_ name: String, _ file: GoldenFile) -> GoldenValue {
        guard let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Golden") else {
            fatalError("No golden \(name).json in Tests/LumoraCoreTests/Golden")
        }
        do {
            return GoldenValue(file: file, path: [], value: try JSONValue(parsing: Data(contentsOf: url)))
        } catch {
            fatalError("Can't read golden \(name).json: \(error)")
        }
    }
}

// MARK: - JSONValue helpers

extension JSONValue {
    var array: [JSONValue] {
        guard case .array(let xs) = self else { fatalError("not an array: \(self)") }
        return xs
    }

    var string: String {
        guard case .string(let s) = self else { fatalError("not a string: \(self)") }
        return s
    }

    var optionalString: String? {
        if case .null = self { return nil }
        return string
    }

    var number: Double {
        guard case .number(let n) = self else { fatalError("not a number: \(self)") }
        return n
    }

    var int: Int { Int(number) }

    var bool: Bool {
        guard case .bool(let b) = self else { fatalError("not a bool: \(self)") }
        return b
    }

    var isNull: Bool { self == .null }

    var members: [JSONMember] {
        guard case .object(let ms) = self else { fatalError("not an object: \(self)") }
        return ms
    }

    /// The value under a key that must be there.
    func at(_ key: String) -> JSONValue {
        guard let v = self[key] else { fatalError("no key \(key) in \(self)") }
        return v
    }

    /// Decodes into a Swift type, through JSONDecoder (so it goes through the same validation as app data).
    func decode<T: Decodable>(_ type: T.Type = T.self) throws -> T {
        try JSONDecoder().decode(T.self, from: self.data)
    }

    func decoded<T: Decodable>(_ type: T.Type = T.self) -> T {
        do { return try decode(T.self) } catch { fatalError("golden doesn't decode as \(T.self): \(error)") }
    }
}

/// A Swift value as JSON, its keys in the order it encodes them: the order a record run writes them in.
func json<T: Encodable>(_ value: T) -> JSONValue { orderedJSON(value) }

// MARK: - Comparing

/// The first place two values differ, as a path and both sides, or nil when they're the same. Numbers compare
/// exactly (0 and -0 are the same, as in JSON). With `ordered`, object keys must also come in the same order.
func jsonDifference(_ actual: JSONValue, _ expected: JSONValue, ordered: Bool = false, path: String = "$") -> String? {
    switch (actual, expected) {
    case (.null, .null): return nil
    case (.bool(let a), .bool(let b)): return a == b ? nil : "\(path): \(a) ≠ expected \(b)"
    case (.number(let a), .number(let b)): return a == b ? nil : "\(path): \(a) ≠ expected \(b)"
    case (.string(let a), .string(let b)): return a == b ? nil : "\(path): \(a.debugDescription) ≠ expected \(b.debugDescription)"
    case (.array(let a), .array(let b)):
        if a.count != b.count { return "\(path): \(a.count) items ≠ expected \(b.count)\n  got \(short(actual))\n  expected \(short(expected))" }
        for (i, (x, y)) in zip(a, b).enumerated() {
            if let d = jsonDifference(x, y, ordered: ordered, path: "\(path)[\(i)]") { return d }
        }
        return nil
    case (.object(let a), .object(let b)):
        let aKeys = a.map(\.key)
        let bKeys = b.map(\.key)
        if ordered ? aKeys != bKeys : Set(aKeys) != Set(bKeys) {
            return "\(path): keys \(aKeys) ≠ expected \(bKeys)"
        }
        for member in b {
            if let d = jsonDifference(actual[member.key]!, member.value, ordered: ordered, path: "\(path).\(member.key)") { return d }
        }
        return nil
    default:
        return "\(path): \(short(actual)) ≠ expected \(short(expected))"
    }
}

private func short(_ v: JSONValue) -> String {
    let s = v.text
    return s.count > 300 ? String(s.prefix(300)) + "…" : s
}

/// Expects Swift's JSON to be the golden value. A record run writes it over the golden value when it isn't.
func expectSame(_ actual: JSONValue, _ expected: GoldenValue, ordered: Bool = false, _ context: @autoclosure () -> String, sourceLocation: SourceLocation = #_sourceLocation) {
    let difference = jsonDifference(actual, expected.value, ordered: ordered)
    // Where key order isn't part of the comparison, a recorded value keeps the golden's, so only what changed moves.
    expected.file.expect(difference == nil, at: expected.path, recording: ordered ? actual : actual.ordered(like: expected.value), "\(context())\n\(difference ?? "")", sourceLocation: sourceLocation)
}

/// Expects a number to be near enough the golden one, by the test's own measure. A record run keeps a golden
/// number that is near enough, and writes Swift's over one that isn't (or isn't a number: a new case's null).
func expectClose(_ actual: Double, _ expected: GoldenValue, _ close: (_ actual: Double, _ expected: Double) -> Bool, _ context: @autoclosure () -> String, sourceLocation: SourceLocation = #_sourceLocation) {
    var golden: Double?
    if case .number(let n) = expected.value { golden = n }
    expected.file.expect(golden.map { close(actual, $0) } ?? false, at: expected.path, recording: .number(actual), "\(context()) = \(actual), expected \(expected.value.text)", sourceLocation: sourceLocation)
}
