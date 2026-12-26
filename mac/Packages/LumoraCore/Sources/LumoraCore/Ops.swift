// Applies edit operations to the song (src/song/ops.ts). Ops arrive already shape-checked by decoding; what is
// left to guard is musical sense: values are clamped to usable ranges, and an instrument or pattern must belong
// to the role it is used with.

import Foundation

private struct RoleDefaults {
    var octave: Int
    var volume: Double
    var rate: Rate
    var fx: Fx
}

private func roleDefaults(_ role: Role) -> RoleDefaults {
    switch role {
    case .chords: RoleDefaults(octave: 4, volume: 0.55, rate: .eighth, fx: Fx(reverb: 0.25))
    case .keys: RoleDefaults(octave: 4, volume: 0.5, rate: .eighth, fx: Fx(reverb: 0.2))
    case .pad: RoleDefaults(octave: 4, volume: 0.4, rate: .eighth, fx: Fx(reverb: 0.5, chorus: 0.3))
    case .bass: RoleDefaults(octave: 2, volume: 0.8, rate: .eighth, fx: Fx())
    case .arp: RoleDefaults(octave: 5, volume: 0.35, rate: .sixteenth, fx: Fx(reverb: 0.4, delay: 0.35))
    case .lead: RoleDefaults(octave: 4, volume: 0.55, rate: .eighth, fx: Fx(reverb: 0.3, delay: 0.25))
    case .vocal: RoleDefaults(octave: 4, volume: 0.75, rate: .eighth, fx: Fx(reverb: 0.35, delay: 0.2))
    case .drums: RoleDefaults(octave: 3, volume: 0.85, rate: .sixteenth, fx: Fx())
    case .perc: RoleDefaults(octave: 4, volume: 0.4, rate: .eighth, fx: Fx(reverb: 0.15))
    }
}

extension Track {
    /// A new part with its role's defaults (makeTrack); change what you need on the result.
    public init(_ role: Role, id: String? = nil) {
        let d = roleDefaults(role)
        self.init(
            id: id ?? role.rawValue, role: role, instrument: role.instruments[0], pattern: role.patterns[0], steps: nil,
            octave: d.octave, transpose: 0, volume: d.volume, muted: false, rate: d.rate,
            humanize: role.isRhythmic ? 0.1 : 0.05, swing: 0, fx: d.fx, melodyId: nil, lyrics: nil
        )
    }

    /// The same track with changes made to a copy: `Track(.bass).with { $0.pattern = .live }`.
    public func with(_ change: (inout Track) -> Void) -> Track {
        var copy = self
        change(&copy)
        return copy
    }
}

/// Asks for a sung line: which part it goes on, and for how many bars.
public struct RecordRequest: Codable, Equatable, Sendable {
    public var trackId: String
    public var bars: Int

    public init(trackId: String, bars: Int) {
        self.trackId = trackId
        self.bars = bars
    }
}

/// Encodes `record` as an explicit null when there's nothing to record, as the web app's result does.
public struct ApplyResult: Encodable, Equatable, Sendable {
    public var song: Song
    public var record: RecordRequest?
    public var warnings: [String]
    /// The song should be heard from its first bar: it has just been given a form, or let go from one section.
    public var fromTheTop = false

    enum CodingKeys: String, CodingKey { case song, record, warnings }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(song, forKey: .song)
        try c.encode(record, forKey: .record)
        try c.encode(warnings, forKey: .warnings)
    }
}

/// Applies ops in order. `takes` are the sung takes a part may be pointed at.
public func applyOps(_ song: Song, _ ops: [Op], takes: [MelodyTake]) -> ApplyResult {
    var next = song
    var record: RecordRequest?
    var warnings: [String] = []
    // Once new chords are set, a key change in the same request names their key rather than moving them.
    var chordsSet = false
    var fromTheTop = false

    for op in ops {
        switch op.action {
        case .setTempo:
            if let bpm = op.bpm { next.bpm = JS.round(clamp(bpm, 60, 200)) }
        case .setKey:
            if let key = op.key, !key.isEmpty {
                let from = parseKey(next.key)
                let to = parseKey(key)
                if !chordsSet {
                    let move = chordMover(from: from, to: to)
                    next.progression = next.progression.map { ChordSlot(chord: move($0.chord), bars: $0.bars) }
                }
                next.key = keyName(to)
            }
        case .setStyle:
            if let style = op.style, !style.isEmpty { next.style = JS.slice(JS.lowercase(JS.trim(style)), 0, 40) }
        case .setProgression:
            let slots = sanitizeProgression(op.progression ?? [], &warnings)
            if !slots.isEmpty {
                next.progression = slots
                chordsSet = true
            }
        case .addTrack, .updateTrack:
            guard let track = op.track else {
                warnings.append("\(op.action.rawValue) without a track")
                break
            }
            next = upsertTrack(next, track, replacing: op.action == .updateTrack, takes: takes).song
        case .removeTrack:
            if let index = trackIndex(in: next, op.trackId ?? op.track?.id ?? "") {
                next.tracks.remove(at: index)
            } else {
                warnings.append("no track '\(op.trackId ?? "null")' to remove")
            }
        case .recordMelody:
            let target = recordTarget(next, op, takes: takes)
            next = target.song
            if let warning = target.warning { warnings.append(warning) }
            let bars = op.bars ?? next.loopBars
            record = RecordRequest(trackId: target.trackId, bars: Int(JS.round(clamp(Double(bars), 1, 8))))
        case .play:
            next.playing = true
        case .stop:
            next.playing = false
        case .setSections:
            let sections = sanitizeSections(op.sections ?? [], in: next, &warnings)
            // The section being looped stays so if it's still in its place.
            let kept = next.form?.looping.flatMap { i in sections.indices.contains(i) && sections[i].name == next.sections[i].name ? i : nil }
            if next.form == nil, !sections.isEmpty { fromTheTop = true }
            next.form = sections.isEmpty ? nil : SongForm(sections: sections, looping: kept)
        case .arrangeSong:
            let sections = arrangeSong(next, seconds: op.seconds ?? defaultSongSeconds)
            if sections.isEmpty {
                warnings.append("nothing is playing to arrange into a song")
            } else {
                next.form = SongForm(sections: sections)
                fromTheTop = true
            }
        case .loopSection:
            guard let said = op.section, !slug(said).isEmpty else {
                if next.form != nil { fromTheTop = true }
                next.form?.looping = nil
                break
            }
            if let index = sectionIndex(said, in: next.sections) {
                next.form?.looping = index
            } else {
                warnings.append("no section '\(said)' to loop")
            }
        }
    }
    tidyForm(&next, &warnings)
    return ApplyResult(song: next, record: record, warnings: warnings, fromTheTop: fromTheTop)
}

private let voiceWords = JSRegex("voc|sing|voice", "i")

/// The part a sung line goes on. Any pitched part can take one: the lead, a vocal, or the bass, keys, strings...
/// playing it. A part that isn't there yet is added; drums and percussion hand it to a lead.
private func recordTarget(_ song: Song, _ op: Op, takes: [MelodyTake]) -> (song: Song, trackId: String, warning: String?) {
    let wanted = op.trackId ?? op.track?.id ?? "lead"
    let existing = findTrack(in: song, wanted)
    if let existing, existing.role.canPlayTake { return (song, existing.id, nil) }
    let named = Role.allCases.first { $0.rawValue == JS.trim(JS.lowercase(wanted)) }
    let role: Role = voiceWords.test(wanted) ? .vocal : named?.takeRole ?? .lead
    let raw = if let track = op.track, track.role.canPlayTake { track } else { Track(role, id: uniqueId(in: song, base: role.rawValue)) }
    let added = upsertTrack(song, raw, replacing: false, takes: takes)
    let warning = existing.map { "can't sing a \($0.role.rawValue) part, so it goes on a lead" }
    return (added.song, added.id, warning)
}

/// The track as the user would refer to it: by id, else by role ("the bass").
public func findTrack(in song: Song, _ idOrRole: String) -> Track? {
    trackIndex(in: song, idOrRole).map { song.tracks[$0] }
}

func trackIndex(in song: Song, _ idOrRole: String) -> Int? {
    let key = JS.lowercase(JS.trim(idOrRole))
    return song.tracks.firstIndex { $0.id == key } ?? song.tracks.firstIndex { $0.role.rawValue == key }
}

/// The part a sent track takes the place of: the one with its id, or for an update whose id is new, the one
/// with the same role ("make the bassline more live"). Nil when it would be a new part.
public func replacedTrack(by raw: Track, in tracks: [Track], updating: Bool) -> Int? {
    tracks.firstIndex { $0.id == slug(raw.id) } ?? (updating ? tracks.firstIndex { $0.role == raw.role } : nil)
}

/// Adds or replaces a track; returns the song and the id the track ended up with.
private func upsertTrack(_ song: Song, _ raw: Track, replacing: Bool, takes: [MelodyTake]) -> (song: Song, id: String) {
    var next = song
    if let index = replacedTrack(by: raw, in: song.tracks, updating: replacing) {
        let id = song.tracks[index].id
        next.tracks[index] = sanitizeTrack(raw.with { $0.id = id }, takes: takes)
        return (next, id)
    }
    var track = sanitizeTrack(raw, takes: takes)
    if song.tracks.contains(where: { $0.id == track.id }) { track.id = uniqueId(in: song, base: track.id) }
    // A band that all swings alike is swinging together ("swing it"), so a part that joins swings with it.
    if track.swing == 0, song.tracks.count > 1, let band = song.tracks.first?.swing, song.tracks.allSatisfy({ $0.swing == band }) { track.swing = band }
    next.tracks.append(track)
    return (next, track.id)
}

/// Points a track at a newly recorded take and unmutes it. A bass, keys, strings... part switches to playing
/// the take (pattern melody) instead of its own pattern.
public func attachTake(_ song: Song, trackId: String, takeId: String) -> Song {
    var next = song
    next.tracks = song.tracks.map { t in
        guard t.id == trackId, t.role.canPlayTake else { return t }
        return t.with {
            $0.melodyId = takeId
            $0.muted = false
            $0.pattern = .melody
        }
    }
    return next
}

public func togglePlaying(_ song: Song) -> Song {
    var next = song
    next.playing.toggle()
    return next
}

/// Mutes a track, or brings it back (clicking its chip).
public func toggleMuted(_ song: Song, trackId: String) -> Song {
    var next = song
    next.tracks = song.tracks.map { t in t.id == trackId ? t.with { $0.muted.toggle() } : t }
    return next
}

/// A track made safe to play: values clamped, instrument and pattern belonging to the role, a take that exists.
public func sanitizeTrack(_ raw: Track, takes: [MelodyTake]) -> Track {
    let role = raw.role
    let d = Track(role)
    var pattern = role.patterns.contains(raw.pattern) ? raw.pattern : d.pattern
    // A bass or keys part asked to play a sung line when nothing has been sung keeps its own pattern.
    if pattern == .melody, takes.isEmpty { pattern = d.pattern }
    let wantsTake = pattern == .melody
    let knownTake = raw.melodyId != nil && takes.contains { $0.id == raw.melodyId }
    let melodyId = !wantsTake ? nil : knownTake ? raw.melodyId : takes.last?.id
    let fx = raw.fx
    let id = slug(raw.id)
    var lyrics: String?
    if role == .vocal, let words = raw.lyrics.map({ JS.slice($0, 0, 300) }), !words.isEmpty { lyrics = words }
    return Track(
        id: id.isEmpty ? role.rawValue : id,
        role: role,
        instrument: role.instruments.contains(raw.instrument) ? raw.instrument : d.instrument,
        pattern: pattern,
        steps: sanitizeSteps(raw.steps),
        octave: Int(JS.round(clamp(Double(raw.octave), 0, 7))),
        transpose: Int(JS.round(clamp(Double(raw.transpose), -24, 24))),
        volume: clamp(raw.volume, 0, 1),
        muted: raw.muted,
        rate: raw.rate,
        humanize: clamp(raw.humanize, 0, 1),
        swing: clamp(raw.swing, 0, 1),
        fx: Fx(
            reverb: clamp(fx.reverb, 0, 1), delay: clamp(fx.delay, 0, 1), phaser: clamp(fx.phaser, 0, 1),
            leslie: clamp(fx.leslie, 0, 1), chorus: clamp(fx.chorus, 0, 1), distortion: clamp(fx.distortion, 0, 1),
            filter: clamp(fx.filter, 0, 1)
        ),
        melodyId: melodyId,
        // Nil means "sing the take's own words", so a vocal follows whichever take it plays.
        lyrics: lyrics,
        dials: sanitizeDials(raw.dials, role: role)
    )
}

/// Each dial within its range, and fills only on drums.
private func sanitizeDials(_ raw: Dials, role: Role) -> Dials {
    var dials = Dials()
    for field in Dials.fields {
        let value = raw[keyPath: field.path]
        dials[keyPath: field.path] = value.isFinite ? clamp(value, field.range.lowerBound, field.range.upperBound) : 0
    }
    if role != .drums { dials.fills = 0 }
    return dials
}

private func sanitizeProgression(_ slots: [ChordSlot], _ warnings: inout [String]) -> [ChordSlot] {
    var out: [ChordSlot] = []
    for slot in slots.prefix(16) {
        guard let chord = parseChord(slot.chord) else {
            warnings.append("couldn't read chord '\(slot.chord)'")
            continue
        }
        out.append(ChordSlot(chord: chord.symbol, bars: Int(JS.round(clamp(Double(slot.bars), 1, 8)))))
    }
    return out
}

private let stepSeparators = JSRegex("\\s|\\|")
private let stepCharacters = JSRegex("^[xog.-]+$")

private func sanitizeSteps(_ steps: String?) -> String? {
    guard let steps, !steps.isEmpty else { return nil }
    let s = JS.lowercase(stepSeparators.replace(steps, with: "", all: true))
    let n = JS.length(s)
    guard stepCharacters.test(s), !s.hasPrefix("-"), n >= 16, n <= 128, n % 16 == 0 else { return nil }
    return s
}

/// An id no track in the song has yet: the base, else the base with 2, 3...
public func uniqueId(in song: Song, base: String) -> String {
    let slugged = slug(base)
    let b = slugged.isEmpty ? "track" : slugged
    if !song.tracks.contains(where: { $0.id == b }) { return b }
    var i = 2
    while song.tracks.contains(where: { $0.id == "\(b)\(i)" }) { i += 1 }
    return "\(b)\(i)"
}

private let notSlug = JSRegex("[^a-z0-9_]+")
private let slugEdges = JSRegex("^_+|_+$")

public func slug(_ s: String) -> String {
    JS.slice(slugEdges.replace(notSlug.replace(JS.lowercase(s), with: "_", all: true), with: "", all: true), 0, 24)
}

/// Clamps to [lo, hi]; NaN lands on lo.
public func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
    v.isNaN ? lo : min(hi, max(lo, v))
}
