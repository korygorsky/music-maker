// Reading the goldens (written by scripts/core-golden.ts) and comparing Swift's output with them as JSON.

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
            fatalError("No golden \(name).json: run `node scripts/core-golden.ts` from the repository root")
        }
        do {
            return try JSONReader.parse(Data(contentsOf: url))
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
        try JSONDecoder().decode(T.self, from: JSONWriter.data(self))
    }

    func decoded<T: Decodable>(_ type: T.Type = T.self) -> T {
        do { return try decode(T.self) } catch { fatalError("golden doesn't decode as \(T.self): \(error)") }
    }
}

/// A Swift value as JSON, the way JSONEncoder writes it.
func json<T: Encodable>(_ value: T) -> JSONValue {
    do {
        return try JSONReader.parse(JSONEncoder().encode(value))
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
    let s = String(decoding: JSONWriter.data(v), as: UTF8.self)
    return s.count > 300 ? String(s.prefix(300)) + "…" : s
}

/// Expects a Swift value to encode as the golden JSON.
func expectJSON<T: Encodable>(_ value: T, _ expected: JSONValue, _ context: @autoclosure () -> String = "", sourceLocation: SourceLocation = #_sourceLocation) {
    let difference = jsonDifference(json(value), expected)
    #expect(difference == nil, "\(context())\n\(difference ?? "")", sourceLocation: sourceLocation)
}

// MARK: - Reading and writing JSON (objects keep their key order)

enum JSONReader {
    struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    static func parse(_ data: Data) throws -> JSONValue {
        var reader = Reader(bytes: [UInt8](data))
        reader.skipSpace()
        let value = try reader.value()
        reader.skipSpace()
        guard reader.i == reader.bytes.count else { throw Failure(description: "trailing text at \(reader.i)") }
        return value
    }

    private struct Reader {
        let bytes: [UInt8]
        var i = 0

        mutating func skipSpace() {
            while i < bytes.count, [0x20, 0x0A, 0x0D, 0x09].contains(bytes[i]) { i += 1 }
        }

        func fail(_ what: String) -> Failure { Failure(description: "\(what) at byte \(i)") }

        mutating func value() throws -> JSONValue {
            guard i < bytes.count else { throw fail("unexpected end") }
            switch bytes[i] {
            case UInt8(ascii: "{"):
                i += 1
                var members: [JSONMember] = []
                skipSpace()
                if bytes[i] == UInt8(ascii: "}") { i += 1; return .object(members) }
                while true {
                    skipSpace()
                    let key = try string()
                    skipSpace()
                    guard bytes[i] == UInt8(ascii: ":") else { throw fail("expected :") }
                    i += 1
                    skipSpace()
                    members.append(JSONMember(key, try value()))
                    skipSpace()
                    if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
                    guard bytes[i] == UInt8(ascii: "}") else { throw fail("expected }") }
                    i += 1
                    return .object(members)
                }
            case UInt8(ascii: "["):
                i += 1
                var items: [JSONValue] = []
                skipSpace()
                if bytes[i] == UInt8(ascii: "]") { i += 1; return .array(items) }
                while true {
                    skipSpace()
                    items.append(try value())
                    skipSpace()
                    if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
                    guard bytes[i] == UInt8(ascii: "]") else { throw fail("expected ]") }
                    i += 1
                    return .array(items)
                }
            case UInt8(ascii: "\""):
                return .string(try string())
            case UInt8(ascii: "t"):
                i += 4
                return .bool(true)
            case UInt8(ascii: "f"):
                i += 5
                return .bool(false)
            case UInt8(ascii: "n"):
                i += 4
                return .null
            default:
                let start = i
                while i < bytes.count, "+-0123456789.eE".utf8.contains(bytes[i]) { i += 1 }
                guard let n = Double(String(decoding: bytes[start..<i], as: UTF8.self)) else { throw fail("bad number") }
                return .number(n)
            }
        }

        mutating func string() throws -> String {
            guard bytes[i] == UInt8(ascii: "\"") else { throw fail("expected a string") }
            i += 1
            var units: [UInt16] = []
            var run = i // start of a stretch of plain UTF-8
            func flush(_ end: Int) { units.append(contentsOf: String(decoding: bytes[run..<end], as: UTF8.self).utf16) }
            while true {
                guard i < bytes.count else { throw fail("unterminated string") }
                let b = bytes[i]
                if b == UInt8(ascii: "\"") {
                    flush(i)
                    i += 1
                    return String(decoding: units, as: UTF16.self)
                }
                if b == UInt8(ascii: "\\") {
                    flush(i)
                    let e = bytes[i + 1]
                    i += 2
                    switch e {
                    case UInt8(ascii: "n"): units.append(0x0A)
                    case UInt8(ascii: "t"): units.append(0x09)
                    case UInt8(ascii: "r"): units.append(0x0D)
                    case UInt8(ascii: "b"): units.append(0x08)
                    case UInt8(ascii: "f"): units.append(0x0C)
                    case UInt8(ascii: "u"):
                        guard let u = UInt16(String(decoding: bytes[i..<i + 4], as: UTF8.self), radix: 16) else { throw fail("bad \\u") }
                        units.append(u)
                        i += 4
                    default: units.append(UInt16(e))
                    }
                    run = i
                    continue
                }
                i += 1
            }
        }
    }
}

enum JSONWriter {
    static func data(_ value: JSONValue) -> Data {
        var out = ""
        write(value, into: &out)
        return Data(out.utf8)
    }

    private static func write(_ value: JSONValue, into out: inout String) {
        switch value {
        case .null: out += "null"
        case .bool(let b): out += b ? "true" : "false"
        case .number(let n):
            if n == n.rounded(), abs(n) < 1e15 { out += String(Int64(n)) } else { out += "\(n)" }
        case .string(let s): writeString(s, into: &out)
        case .array(let xs):
            out += "["
            for (i, x) in xs.enumerated() {
                if i > 0 { out += "," }
                write(x, into: &out)
            }
            out += "]"
        case .object(let ms):
            out += "{"
            for (i, m) in ms.enumerated() {
                if i > 0 { out += "," }
                writeString(m.key, into: &out)
                out += ":"
                write(m.value, into: &out)
            }
            out += "}"
        }
    }

    private static func writeString(_ s: String, into out: inout String) {
        out += "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if u.value < 0x20 { out += String(format: "\\u%04x", u.value) } else { out.unicodeScalars.append(u) }
            }
        }
        out += "\""
    }
}
