// Reading the goldens (what the web app's TypeScript computed, recorded before it was removed) and comparing
// Swift's output with them as JSON.

import Foundation
import Testing
@testable import LumoraCore

/// The golden files, parsed once.
enum Golden {
    static let theory = load("theory")
    static let ops = load("ops")
    static let patterns = load("patterns")
    static let parser = load("parser")
    static let validation = load("validation")
    static let misc = load("misc")

    private static func load(_ name: String) -> JSONValue {
        guard let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Golden") else {
            fatalError("No golden \(name).json in Tests/LumoraCoreTests/Golden")
        }
        do {
            return try JSONValue(parsing: Data(contentsOf: url))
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

/// A Swift value as JSON, the way JSONEncoder writes it.
func json<T: Encodable>(_ value: T) -> JSONValue {
    do {
        return try JSONValue(parsing: JSONEncoder().encode(value))
    } catch {
        fatalError("can't encode \(value): \(error)")
    }
}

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

/// Expects a Swift value to encode as the golden JSON.
func expectJSON<T: Encodable>(_ value: T, _ expected: JSONValue, _ context: @autoclosure () -> String = "", sourceLocation: SourceLocation = #_sourceLocation) {
    let difference = jsonDifference(json(value), expected)
    #expect(difference == nil, "\(context())\n\(difference ?? "")", sourceLocation: sourceLocation)
}
