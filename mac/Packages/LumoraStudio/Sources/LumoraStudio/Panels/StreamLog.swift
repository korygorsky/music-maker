// The JSON_STREAM panel (StreamPanel in src/ui/overlays.ts): what was said and what it did, printed as JSON.
import Foundation
import LumoraCore
import Observation

/// A value in the stream: JSON, or text printed as it is (`3.00s`, the way the video's stream prints times).
public indirect enum StreamValue: Equatable, Sendable, ExpressibleByStringLiteral {
    case json(JSONValue)
    case raw(String)
    case list([StreamValue])
    case object([StreamField])

    public init(stringLiteral value: String) { self = .json(.string(value)) }
    static func string(_ s: String) -> StreamValue { .json(.string(s)) }
    static func number(_ n: Double) -> StreamValue { .json(.number(n)) }
    static func number(_ n: Int) -> StreamValue { .json(.number(Double(n))) }
}

public struct StreamField: Equatable, Sendable {
    public var key: String
    public var value: StreamValue

    init(_ key: String, _ value: StreamValue) {
        self.key = key
        self.value = value
    }
}

/// A run of printed text and what it is, for colouring.
public struct StreamToken: Equatable, Sendable {
    public enum Kind: Sendable { case punctuation, key, string, number }
    public var text: String
    public var kind: Kind
}

@MainActor
@Observable
public final class StreamLog {
    public struct Entry: Identifiable, Equatable, Sendable {
        public let id: Int
        public internal(set) var fields: [StreamField]
        /// Just added or filled in: highlighted for a moment.
        public internal(set) var isFresh = true

        public var tokens: [StreamToken] { StreamPrinter.block(fields) }
    }

    public static let maxEntries = 18
    static let freshFor: Duration = .milliseconds(1200)

    public private(set) var header: [StreamToken] = []
    public private(set) var entries: [Entry] = []
    @ObservationIgnored private var nextID = 0
    @ObservationIgnored private let scheduler: Scheduler
    @ObservationIgnored private var fading: [Int: ScheduledWork] = [:]
    @ObservationIgnored private let stopwatch: Stopwatch

    /// `clock` is seconds, on any clock that only goes forward.
    init(scheduler: Scheduler, clock: @escaping () -> Double) {
        self.scheduler = scheduler
        stopwatch = Stopwatch(now: clock)
    }

    /// The times in the stream count from now.
    func restartClock() { stopwatch.restart() }

    /// The line on top: the song, and the last eight seconds.
    func showSession(_ song: Song, section: String? = nil) {
        let elapsed = stopwatch.elapsed
        header = StreamPrinter.inline(.object([
            StreamField("session", .string(song.key)),
            StreamField("bpm", .number(song.bpm)),
            StreamField("style", .string(song.style)),
        ] + (section.map { [StreamField("section", .string($0))] } ?? []) + [
            StreamField("window", .string("\(Self.clock(max(0, elapsed - 8)))-\(Self.clock(elapsed))")),
            StreamField("stream", "live"),
        ]))
    }

    /// Adds an entry. Returns its id, to fill it in once more is known.
    @discardableResult
    func push(_ fields: StreamField...) -> Int { add(fields) }

    /// Adds an entry for something that happened just now.
    @discardableResult
    func log(_ event: String, _ fields: StreamField...) -> Int {
        add([StreamField("t", stopwatch.stamp), StreamField("event", .string(event))] + fields)
    }

    private func add(_ fields: [StreamField]) -> Int {
        nextID += 1
        entries.append(Entry(id: nextID, fields: fields))
        if entries.count > Self.maxEntries { entries.removeFirst(entries.count - Self.maxEntries) }
        fadeLater(nextID)
        return nextID
    }

    /// Something the person should know, that isn't an answer to what they said.
    func notice(_ message: String) {
        push(StreamField("event", "system.notice"), StreamField("message", .string(message)))
    }

    /// Adds fields to an entry; one it already has changes in place.
    func fill(_ id: Int, _ more: StreamField...) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        for field in more {
            if let at = entries[i].fields.firstIndex(where: { $0.key == field.key }) { entries[i].fields[at] = field }
            else { entries[i].fields.append(field) }
        }
        entries[i].isFresh = true
        fadeLater(id)
    }

    private func fadeLater(_ id: Int) {
        fading[id]?.cancel()
        fading[id] = scheduler.schedule(after: Self.freshFor) { [weak self] in
            guard let self else { return }
            fading[id] = nil
            if let i = entries.firstIndex(where: { $0.id == id }) { entries[i].isFresh = false }
        }
    }

    private static func clock(_ seconds: Double) -> String {
        let whole = Int(seconds)
        return String(format: "00:%02d:%02d", whole / 60, whole % 60)
    }
}

/// renderBlock and renderInline: one field a line, and a list of objects one object a line.
enum StreamPrinter {
    static func block(_ fields: [StreamField]) -> [StreamToken] {
        var out = Tokens()
        out.punctuation("{\n")
        for (i, field) in fields.enumerated() {
            out.punctuation("  ")
            out.key(field.key)
            if case .list(let items) = field.value.unwrapped, case .object? = items.first?.unwrapped {
                out.punctuation(": [\n")
                for (j, item) in items.enumerated() {
                    out.punctuation("    ")
                    out.value(item)
                    out.punctuation(j < items.count - 1 ? ",\n" : "\n")
                }
                out.punctuation("  ]")
            } else {
                out.punctuation(": ")
                out.value(field.value)
            }
            out.punctuation(i < fields.count - 1 ? ",\n" : "\n")
        }
        out.punctuation("}")
        return out.tokens
    }

    static func inline(_ value: StreamValue) -> [StreamToken] {
        var out = Tokens()
        out.value(value)
        return out.tokens
    }

    private struct Tokens {
        var tokens: [StreamToken] = []

        mutating func punctuation(_ text: String) {
            if let last = tokens.indices.last, tokens[last].kind == .punctuation { tokens[last].text += text }
            else { tokens.append(StreamToken(text: text, kind: .punctuation)) }
        }

        mutating func key(_ key: String) { tokens.append(StreamToken(text: "\"\(key)\"", kind: .key)) }

        mutating func value(_ value: StreamValue) {
            switch value.unwrapped {
            case .raw(let text): tokens.append(StreamToken(text: text, kind: .number))
            // Strings are shown as they are, not escaped: this is for reading, not parsing.
            case .json(.string(let s)): tokens.append(StreamToken(text: "\"\(s)\"", kind: .string))
            case .json(let other): tokens.append(StreamToken(text: other.text, kind: .number))
            case .list(let items):
                punctuation("[")
                for (i, item) in items.enumerated() {
                    if i > 0 { punctuation(", ") }
                    self.value(item)
                }
                punctuation("]")
            case .object(let fields):
                punctuation("{ ")
                for (i, field) in fields.enumerated() {
                    if i > 0 { punctuation(", ") }
                    key(field.key)
                    punctuation(": ")
                    self.value(field.value)
                }
                punctuation(" }")
            }
        }
    }
}

private extension StreamValue {
    /// JSON lists and objects as the stream's own, so there's one way to print each.
    var unwrapped: StreamValue {
        switch self {
        case .json(.array(let items)): .list(items.map(StreamValue.json))
        case .json(.object(let members)): .object(members.map { StreamField($0.key, .json($0.value)) })
        default: self
        }
    }
}
