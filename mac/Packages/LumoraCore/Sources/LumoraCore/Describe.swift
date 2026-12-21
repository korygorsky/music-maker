// How an op shows up in the JSON_STREAM panel (src/ui/describe.ts): the action names the video's overlay used
// (compose.generate_harmony, compose.set_progression, ...) plus only the fields that changed. Keys keep their
// order, since the panel prints them as they come.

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

private func verb(adding role: Role) -> String {
    switch role {
    case .chords: "compose.generate_harmony"
    case .keys: "compose.generate_keys"
    case .pad: "compose.generate_pad"
    case .bass: "compose.generate_bassline"
    case .arp: "compose.generate_arpeggio"
    case .drums: "compose.generate_drums"
    case .perc: "compose.add_percussion"
    case .lead: "compose.add_lead"
    case .vocal: "vocal.render_voice"
    }
}

/// `before` is the song the op was applied to, `after` the result (both may differ by other ops).
public func describeOp(_ op: Op, before: Song, after: Song) -> JSONValue {
    func obj(_ members: (String, JSONValue)...) -> JSONValue { .object(members.map { JSONMember($0.0, $0.1) }) }
    func action(_ name: String) -> (String, JSONValue) { ("action", .string(name)) }
    switch op.action {
    case .setTempo:
        return obj(action("compose.set_tempo"), ("bpm", .number(after.bpm)))
    case .setKey:
        return obj(action("compose.set_key"), ("key", .string(after.key)))
    case .setStyle:
        return obj(action("compose.set_style"), ("style", .string(after.style)))
    case .setProgression:
        return obj(
            action("compose.set_progression"),
            ("chords", .array(after.progression.map { .string($0.chord) })),
            ("bars", .array(after.progression.map { .number(Double($0.bars)) }))
        )
    case .addTrack:
        guard let track = op.track else { return obj(action("compose.add_track"), ("skipped", .string("no track given"))) }
        return obj(action(verb(adding: track.role)), ("inst", .string(track.instrument.rawValue)), ("pattern", .string(track.pattern.rawValue)))
    case .updateTrack:
        guard let track = op.track else { return obj(action("sound.update"), ("skipped", .string("no track given"))) }
        return describeUpdate(track, before: before)
    case .removeTrack:
        return obj(action("mix.remove"), ("track", (op.trackId ?? op.track?.id).map(JSONValue.string) ?? .null))
    case .recordMelody:
        return obj(action("vocal.record_topline"), ("track", .string(op.trackId ?? op.track?.id ?? "lead")))
    case .play:
        return obj(action("transport.play"))
    case .stop:
        return obj(action("transport.stop"))
    }
}

private func describeUpdate(_ t: Track, before: Song) -> JSONValue {
    let prev = before.tracks.first { $0.id == t.id } ?? before.tracks.first { $0.role == t.role }
    var out = [
        JSONMember("action", .string(t.role.family == .melody ? "vocal.update" : "sound.update")),
        JSONMember("track", .string(prev?.id ?? t.id)),
    ]
    if prev == nil || prev!.instrument != t.instrument { out.append(JSONMember("inst", .string(t.instrument.rawValue))) }
    if prev == nil || prev!.pattern != t.pattern { out.append(JSONMember("pattern", .string(t.pattern.rawValue))) }
    var fx: [JSONMember] = []
    for field in Fx.fields {
        let v = t.fx[keyPath: field.path]
        if prev == nil || abs(prev!.fx[keyPath: field.path] - v) > 0.01 { fx.append(JSONMember(field.name, .number(JS.round2(v)))) }
    }
    if !fx.isEmpty { out.append(JSONMember("fx", .object(fx))) }
    if let prev {
        if abs(prev.volume - t.volume) > 0.01 { out.append(JSONMember("volume", .number(JS.round2(t.volume)))) }
        if abs(prev.humanize - t.humanize) > 0.01 { out.append(JSONMember("humanize", .number(JS.round2(t.humanize)))) }
        if prev.transpose != t.transpose { out.append(JSONMember("transpose", .number(Double(t.transpose)))) }
        if prev.muted != t.muted { out.append(JSONMember("muted", .bool(t.muted))) }
    }
    return .object(out)
}
