// How an op shows up in the JSON_STREAM panel (src/ui/describe.ts): the action names the video's overlay used
// (compose.generate_harmony, compose.set_progression, ...) plus only the fields that changed. Keys keep their
// order, since the panel prints them as they come.

import Foundation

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
    case .setSwing:
        return obj(action("feel.set_swing"), ("swing", .number(JS.round2(after.swing ?? 0))))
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
    case .setSections:
        if after.sections.isEmpty { return obj(action("arrange.clear")) }
        return obj(action("arrange.set_sections"), ("sections", sectionList(after)))
    case .arrangeSong:
        if after.sections.isEmpty { return obj(action("arrange.build_song"), ("skipped", .string("nothing is playing"))) }
        return obj(action("arrange.build_song"), ("sections", sectionList(after)), ("length", .string(clockText(songSeconds(after)))))
    case .loopSection:
        let looped = after.form?.looping.map { after.sections[$0].name }
        return obj(action("arrange.loop"), ("section", looped.map(JSONValue.string) ?? .null))
    }
}

private func describeUpdate(_ t: Track, before: Song) -> JSONValue {
    let prev = before.tracks.first { $0.id == t.id } ?? before.tracks.first { $0.role == t.role }
    var out = [
        JSONMember("action", .string(t.role.family == .melody ? "vocal.update" : "sound.update")),
        JSONMember("track", .string(prev?.id ?? t.id)),
    ]
    if prev?.instrument != t.instrument { out.append(JSONMember("inst", .string(t.instrument.rawValue))) }
    if prev?.pattern != t.pattern { out.append(JSONMember("pattern", .string(t.pattern.rawValue))) }
    var fx: [JSONMember] = []
    for field in Fx.fields {
        let v = t.fx[keyPath: field.path]
        if prev.map({ abs($0.fx[keyPath: field.path] - v) > 0.01 }) ?? true { fx.append(JSONMember(field.name, .number(JS.round2(v)))) }
    }
    if !fx.isEmpty { out.append(JSONMember("fx", .object(fx))) }
    if let prev {
        if abs(prev.volume - t.volume) > 0.01 { out.append(JSONMember("volume", .number(JS.round2(t.volume)))) }
        if abs(prev.humanize - t.humanize) > 0.01 { out.append(JSONMember("humanize", .number(JS.round2(t.humanize)))) }
        for field in Dials.fields where abs(prev.dial[keyPath: field.path] - t.dial[keyPath: field.path]) > 0.01 {
            out.append(JSONMember(field.name, .number(JS.round2(t.dial[keyPath: field.path]))))
        }
        if prev.transpose != t.transpose { out.append(JSONMember("transpose", .number(Double(t.transpose)))) }
        if prev.muted != t.muted { out.append(JSONMember("muted", .bool(t.muted))) }
    }
    return .object(out)
}

/// A song's form on one line each: "verse 16".
private func sectionList(_ song: Song) -> JSONValue {
    .array((Timeline(song)?.spans ?? []).map { .string("\($0.name) \($0.bars)") })
}

/// Seconds as a song's length is said: "3:12".
public func clockText(_ seconds: Double) -> String {
    let whole = Int(seconds.rounded())
    return "\(whole / 60):" + (whole % 60 < 10 ? "0" : "") + "\(whole % 60)"
}
