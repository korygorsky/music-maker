// JSON that keeps the order of an object's keys, as JavaScript's JSON does: describeOp's output for the JSON
// panel, and anything else that's printed as it comes. JSONEncoder and JSONSerialization don't keep key order.

import Foundation

/// A JSON value whose objects keep their keys in order.
public indirect enum JSONValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([JSONMember])

    /// The value under a key of an object, if there is one.
    public subscript(key: String) -> JSONValue? {
        guard case .object(let members) = self else { return nil }
        return members.first { $0.key == key }?.value
    }
}

public struct JSONMember: Equatable, Sendable {
    public var key: String
    public var value: JSONValue

    public init(_ key: String, _ value: JSONValue) {
        self.key = key
        self.value = value
    }
}

extension JSONValue {
    public struct ParseError: Error, CustomStringConvertible {
        public var description: String
    }

    /// Parses JSON text. Numbers become Doubles, objects keep their key order, and malformed text throws.
    public init(parsing data: Data) throws {
        var reader = Reader(bytes: [UInt8](data))
        reader.skipSpace()
        let value = try reader.value()
        reader.skipSpace()
        guard reader.atEnd else { throw reader.fail("text after the value") }
        self = value
    }

    /// Parses a JSON array, giving each item with the text it was written as, down to the digits of its numbers.
    /// Throws if it's malformed or not an array.
    static func items(parsing data: Data) throws -> [(value: JSONValue, text: String)] {
        var reader = Reader(bytes: [UInt8](data))
        reader.skipSpace()
        let items = try reader.array().map { (value: $0.value, text: String(decoding: reader.bytes[$0.range], as: UTF8.self)) }
        reader.skipSpace()
        guard reader.atEnd else { throw reader.fail("text after the value") }
        return items
    }

    /// The value as compact JSON text, keys in order.
    public var text: String {
        var out = ""
        write(into: &out)
        return out
    }

    /// The value as compact JSON, UTF-8 encoded.
    public var data: Data { Data(text.utf8) }
}

// MARK: - Writing

extension JSONValue {
    private func write(into out: inout String) {
        switch self {
        case .null: out += "null"
        case .bool(let b): out += b ? "true" : "false"
        case .number(let n):
            // Whole numbers without ".0", as JavaScript writes them. JSON has no NaN or infinity: null, as JS.
            if !n.isFinite { out += "null" } else if n == n.rounded(), abs(n) < 1e15 { out += String(Int64(n)) } else { out += "\(n)" }
        case .string(let s): Self.writeString(s, into: &out)
        case .array(let xs):
            out += "["
            for (i, x) in xs.enumerated() {
                if i > 0 { out += "," }
                x.write(into: &out)
            }
            out += "]"
        case .object(let ms):
            out += "{"
            for (i, m) in ms.enumerated() {
                if i > 0 { out += "," }
                Self.writeString(m.key, into: &out)
                out += ":"
                m.value.write(into: &out)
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

// MARK: - Reading

private struct Reader {
    let bytes: [UInt8]
    var i = 0

    var atEnd: Bool { i >= bytes.count }

    func fail(_ what: String) -> JSONValue.ParseError { JSONValue.ParseError(description: "\(what) at byte \(i)") }

    func peek() throws -> UInt8 {
        guard i < bytes.count else { throw fail("unexpected end") }
        return bytes[i]
    }

    mutating func skipSpace() {
        while i < bytes.count, [0x20, 0x0A, 0x0D, 0x09].contains(bytes[i]) { i += 1 }
    }

    mutating func expect(_ byte: UInt8) throws {
        guard try peek() == byte else { throw fail("expected \(Character(UnicodeScalar(byte)))") }
        i += 1
    }

    mutating func literal(_ word: String, _ value: JSONValue) throws -> JSONValue {
        let w = Array(word.utf8)
        guard i + w.count <= bytes.count, Array(bytes[i..<i + w.count]) == w else { throw fail("expected \(word)") }
        i += w.count
        return value
    }

    mutating func value() throws -> JSONValue {
        switch try peek() {
        case UInt8(ascii: "{"):
            i += 1
            var members: [JSONMember] = []
            skipSpace()
            if try peek() == UInt8(ascii: "}") {
                i += 1
                return .object(members)
            }
            while true {
                skipSpace()
                let key = try string()
                skipSpace()
                try expect(UInt8(ascii: ":"))
                skipSpace()
                members.append(JSONMember(key, try value()))
                skipSpace()
                if try peek() == UInt8(ascii: ",") {
                    i += 1
                    continue
                }
                try expect(UInt8(ascii: "}"))
                return .object(members)
            }
        case UInt8(ascii: "["):
            return .array(try array().map(\.value))
        case UInt8(ascii: "\""): return .string(try string())
        case UInt8(ascii: "t"): return try literal("true", .bool(true))
        case UInt8(ascii: "f"): return try literal("false", .bool(false))
        case UInt8(ascii: "n"): return try literal("null", .null)
        default:
            let start = i
            while i < bytes.count, "+-0123456789.eE".utf8.contains(bytes[i]) { i += 1 }
            guard i > start, let n = Double(String(decoding: bytes[start..<i], as: UTF8.self)) else { throw fail("expected a value") }
            return .number(n)
        }
    }

    /// An array's items, and where each one's text is.
    mutating func array() throws -> [(value: JSONValue, range: Range<Int>)] {
        try expect(UInt8(ascii: "["))
        var items: [(value: JSONValue, range: Range<Int>)] = []
        skipSpace()
        if try peek() == UInt8(ascii: "]") {
            i += 1
            return items
        }
        while true {
            skipSpace()
            let start = i
            let item = try value()
            items.append((item, start..<i))
            skipSpace()
            if try peek() == UInt8(ascii: ",") {
                i += 1
                continue
            }
            try expect(UInt8(ascii: "]"))
            return items
        }
    }

    /// A string, decoded to UTF-16 units first so escaped surrogate pairs ("\ud83c\udfb9") join up.
    mutating func string() throws -> String {
        try expect(UInt8(ascii: "\""))
        var units: [UInt16] = []
        var run = i // start of a stretch of plain UTF-8
        while true {
            let b = try peek()
            if b == UInt8(ascii: "\"") {
                units.append(contentsOf: String(decoding: bytes[run..<i], as: UTF8.self).utf16)
                i += 1
                return String(decoding: units, as: UTF16.self)
            }
            guard b == UInt8(ascii: "\\") else {
                i += 1
                continue
            }
            units.append(contentsOf: String(decoding: bytes[run..<i], as: UTF8.self).utf16)
            i += 1
            let e = try peek()
            i += 1
            switch e {
            case UInt8(ascii: "n"): units.append(0x0A)
            case UInt8(ascii: "t"): units.append(0x09)
            case UInt8(ascii: "r"): units.append(0x0D)
            case UInt8(ascii: "b"): units.append(0x08)
            case UInt8(ascii: "f"): units.append(0x0C)
            case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): units.append(UInt16(e))
            case UInt8(ascii: "u"):
                guard i + 4 <= bytes.count, let u = UInt16(String(decoding: bytes[i..<i + 4], as: UTF8.self), radix: 16) else { throw fail("bad \\u escape") }
                units.append(u)
                i += 4
            default: throw fail("bad escape")
            }
            run = i
        }
    }
}
