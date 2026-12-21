// The song model and the edit operations the AI returns (src/song/schema.ts). The JSON is the web app's,
// field for field, so saved songs and Claude's structured output decode unchanged. Decoding checks what zod
// checks: a missing field, a wrong type, a name outside an enum or a fraction where a whole number belongs
// is an error, while a nullable field must be present (null is fine). Unknown fields are ignored, as zod
// strips them. Encoding writes every field, nulls included.

import Foundation

// MARK: - roles, instruments, patterns

public enum Role: String, Codable, CaseIterable, Sendable {
    case chords, keys, pad, bass, arp, lead, vocal, drums, perc

    /// Instruments this role may use. The first one is the role's default.
    public var instruments: [Instrument] {
        switch self {
        case .chords: [.synth, .organ, .housePiano, .electricPiano, .strings, .pad, .pluck, .brass]
        case .keys: [.housePiano, .electricPiano, .organ, .synth, .pluck, .strings, .brass]
        case .pad: [.pad, .strings, .synth, .organ]
        case .bass: [.synthBass, .liveBass, .subBass, .acidBass, .slapBass]
        case .arp: [.sparkle, .pluck, .bell, .synth]
        case .lead: [.sawLead, .squareLead, .flute, .whistle, .synth]
        case .vocal: [.femaleVocal, .maleVocal, .choir]
        case .drums: [.kit909, .kit808, .kitLive, .kitDisco]
        case .perc: [.tambourine, .shaker, .clap, .cowbell, .conga, .rimshot, .openHat]
        }
    }

    /// Patterns this role may use. The first one is the role's default.
    public var patterns: [Pattern] {
        switch self {
        case .chords: [.sustained, .stabs, .offbeat, .pulse, .syncopated, .houseStabs, .melody]
        case .keys: [.houseStabs, .stabs, .offbeat, .syncopated, .sustained, .pulse, .melody]
        case .pad: [.sustained, .pulse, .melody]
        case .bass: [.root, .discoOctaves, .live, .walking, .syncopated, .offbeat, .melody]
        case .arp: [.up, .down, .updown, .random, .melody]
        case .lead: [.melody]
        case .vocal: [.melody]
        case .drums: [.fourOnFloor, .disco, .house, .liveGroove, .breakbeat, .halftime]
        case .perc: [.eighths, .sixteenths, .offbeats, .backbeat, .quarters]
        }
    }

    /// What kind of part the role is. Code that treats several roles alike asks the family, never a list of roles.
    public var family: Family {
        switch self {
        case .chords, .keys, .pad: .harmony
        case .bass: .bass
        case .arp: .arp
        case .lead, .vocal: .melody
        case .drums: .drums
        case .perc: .perc
        }
    }

    /// Drums and percussion: tracks that play hits, not pitches.
    public var isRhythmic: Bool { family == .drums || family == .perc }

    /// The parts with a "melody" pattern, which plays a sung take: every pitched part, and lead and vocal always.
    public var canPlayTake: Bool { patterns.contains(.melody) }

    /// The part that gets a line sung for this role: the role itself, or a lead for drums and percussion.
    public var takeRole: Role { canPlayTake ? self : .lead }
}

public enum Family: String, Sendable {
    case harmony, bass, arp, melody, drums, perc
}

public enum Instrument: String, Codable, CaseIterable, Sendable {
    case synth, organ
    case housePiano = "house_piano"
    case electricPiano = "electric_piano"
    case strings, pad, pluck, brass
    case synthBass = "synth_bass"
    case liveBass = "live_bass"
    case subBass = "sub_bass"
    case acidBass = "acid_bass"
    case slapBass = "slap_bass"
    case sparkle, bell
    case sawLead = "saw_lead"
    case squareLead = "square_lead"
    case flute, whistle
    case femaleVocal = "female_vocal"
    case maleVocal = "male_vocal"
    case choir
    case kit909 = "kit_909"
    case kit808 = "kit_808"
    case kitLive = "kit_live"
    case kitDisco = "kit_disco"
    case tambourine, shaker, clap, cowbell, conga, rimshot
    case openHat = "open_hat"
}

public enum Pattern: String, Codable, CaseIterable, Sendable {
    case sustained, stabs, offbeat, pulse, syncopated
    case houseStabs = "house_stabs"
    case melody, root
    case discoOctaves = "disco_octaves"
    case live, walking, up, down, updown, random
    case fourOnFloor = "four_on_floor"
    case disco, house
    case liveGroove = "live_groove"
    case breakbeat, halftime, eighths, sixteenths, offbeats, backbeat, quarters
}

public enum Rate: String, Codable, CaseIterable, Sendable {
    case quarter = "1/4"
    case eighth = "1/8"
    case sixteenth = "1/16"
    case thirtySecond = "1/32"
}

/// Register guidance, shared by the output schema and the system prompt so the model hears one rule.
public let octaveGuide = "register: bass 1-2, chords/keys/pad 3-4, arp 5-6, lead 4-5"

// MARK: - the song

public struct Fx: Codable, Equatable, Hashable, Sendable {
    public var reverb: Double // 0-1 send to the room reverb
    public var delay: Double // 0-1 send to the tempo-synced dotted-eighth delay
    public var phaser: Double
    public var leslie: Double // rotary speaker: tremolo + vibrato + pan
    public var chorus: Double
    public var distortion: Double
    public var filter: Double // low-pass cutoff, 1 = fully open

    public init(reverb: Double = 0, delay: Double = 0, phaser: Double = 0, leslie: Double = 0, chorus: Double = 0, distortion: Double = 0, filter: Double = 1) {
        self.reverb = reverb
        self.delay = delay
        self.phaser = phaser
        self.leslie = leslie
        self.chorus = chorus
        self.distortion = distortion
        self.filter = filter
    }

    /// The fields in the order the web app writes them.
    public static var fields: [(name: String, path: WritableKeyPath<Fx, Double>)] {
        [
            ("reverb", \.reverb), ("delay", \.delay), ("phaser", \.phaser), ("leslie", \.leslie),
            ("chorus", \.chorus), ("distortion", \.distortion), ("filter", \.filter),
        ]
    }

}

public struct Track: Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var role: Role
    public var instrument: Instrument
    public var pattern: Pattern
    /// Rhythm override, 16 characters per bar: x accent, o hit, g ghost, . rest, - hold. Nil uses the pattern.
    public var steps: String?
    public var octave: Int
    /// Semitones added to a recorded melody.
    public var transpose: Int
    public var volume: Double
    public var muted: Bool
    public var rate: Rate
    public var humanize: Double
    public var swing: Double
    public var fx: Fx
    /// The sung take this track plays.
    public var melodyId: String?
    /// Words a vocal sings; nil sings the words of its take.
    public var lyrics: String?

    public init(id: String, role: Role, instrument: Instrument, pattern: Pattern, steps: String?, octave: Int, transpose: Int, volume: Double, muted: Bool, rate: Rate, humanize: Double, swing: Double, fx: Fx, melodyId: String?, lyrics: String?) {
        self.id = id
        self.role = role
        self.instrument = instrument
        self.pattern = pattern
        self.steps = steps
        self.octave = octave
        self.transpose = transpose
        self.volume = volume
        self.muted = muted
        self.rate = rate
        self.humanize = humanize
        self.swing = swing
        self.fx = fx
        self.melodyId = melodyId
        self.lyrics = lyrics
    }

    enum CodingKeys: String, CodingKey {
        case id, role, instrument, pattern, steps, octave, transpose, volume, muted, rate, humanize, swing, fx, lyrics
        case melodyId = "melody_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        role = try c.decode(Role.self, forKey: .role)
        instrument = try c.decode(Instrument.self, forKey: .instrument)
        pattern = try c.decode(Pattern.self, forKey: .pattern)
        steps = try c.decodeNullable(String.self, forKey: .steps)
        octave = try c.decodeWhole(forKey: .octave)
        transpose = try c.decodeWhole(forKey: .transpose)
        volume = try c.decode(Double.self, forKey: .volume)
        muted = try c.decode(Bool.self, forKey: .muted)
        rate = try c.decode(Rate.self, forKey: .rate)
        humanize = try c.decode(Double.self, forKey: .humanize)
        swing = try c.decode(Double.self, forKey: .swing)
        fx = try c.decode(Fx.self, forKey: .fx)
        melodyId = try c.decodeNullable(String.self, forKey: .melodyId)
        lyrics = try c.decodeNullable(String.self, forKey: .lyrics)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(role, forKey: .role)
        try c.encode(instrument, forKey: .instrument)
        try c.encode(pattern, forKey: .pattern)
        try c.encode(steps, forKey: .steps)
        try c.encode(octave, forKey: .octave)
        try c.encode(transpose, forKey: .transpose)
        try c.encode(volume, forKey: .volume)
        try c.encode(muted, forKey: .muted)
        try c.encode(rate, forKey: .rate)
        try c.encode(humanize, forKey: .humanize)
        try c.encode(swing, forKey: .swing)
        try c.encode(fx, forKey: .fx)
        try c.encode(melodyId, forKey: .melodyId)
        try c.encode(lyrics, forKey: .lyrics)
    }

    /// Whether the track plays a sung take rather than its own pattern.
    public var playsTake: Bool { pattern == .melody }
}

public struct ChordSlot: Codable, Equatable, Hashable, Sendable {
    /// A chord symbol, e.g. "Dm7", "Fmaj7", "G", "C/E", "Bbsus2".
    public var chord: String
    /// Bars the chord lasts, 1-8.
    public var bars: Int

    public init(chord: String, bars: Int) {
        self.chord = chord
        self.bars = bars
    }

    enum CodingKeys: String, CodingKey { case chord, bars }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        chord = try c.decode(String.self, forKey: .chord)
        bars = try c.decodeWhole(forKey: .bars)
    }
}

public struct Song: Codable, Equatable, Hashable, Sendable {
    public var bpm: Double
    public var key: String
    public var style: String
    public var progression: [ChordSlot]
    public var tracks: [Track]
    public var playing: Bool

    public init(bpm: Double, key: String, style: String, progression: [ChordSlot], tracks: [Track], playing: Bool) {
        self.bpm = bpm
        self.key = key
        self.style = style
        self.progression = progression
        self.tracks = tracks
        self.playing = playing
    }
}

/// The song as the AI is shown it: everything but whether it's playing.
public struct SongView: Codable, Equatable, Sendable {
    public var bpm: Double
    public var key: String
    public var style: String
    public var progression: [ChordSlot]
    public var tracks: [Track]

    public init(_ song: Song) {
        bpm = song.bpm
        key = song.key
        style = song.style
        progression = song.progression
        tracks = song.tracks
    }
}

// MARK: - edits

public enum Action: String, Codable, CaseIterable, Sendable {
    case setTempo = "set_tempo"
    case setKey = "set_key"
    case setStyle = "set_style"
    case setProgression = "set_progression"
    case addTrack = "add_track"
    case updateTrack = "update_track"
    case removeTrack = "remove_track"
    case recordMelody = "record_melody"
    case play, stop
}

/// One edit, as one flat object with nullable fields (structured outputs handle a single shape most reliably).
/// Which fields an action uses is up to the action; a nil field is "not given".
public struct Op: Codable, Equatable, Sendable {
    public var action: Action
    public var bpm: Double? // set_tempo
    public var key: String? // set_key, e.g. "D minor"
    public var style: String? // set_style
    public var progression: [ChordSlot]? // set_progression: the whole loop
    public var track: Track? // add_track / update_track: the complete track after the change
    public var trackId: String? // remove_track; record_melody: the part that gets the take
    public var bars: Int? // record_melody: bars to record (default: the loop)

    /// makeOp: every field not given is nil.
    public init(_ action: Action, bpm: Double? = nil, key: String? = nil, style: String? = nil, progression: [ChordSlot]? = nil, track: Track? = nil, trackId: String? = nil, bars: Int? = nil) {
        self.action = action
        self.bpm = bpm
        self.key = key
        self.style = style
        self.progression = progression
        self.track = track
        self.trackId = trackId
        self.bars = bars
    }

    enum CodingKeys: String, CodingKey {
        case action, bpm, key, style, progression, track, bars
        case trackId = "track_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        action = try c.decode(Action.self, forKey: .action)
        bpm = try c.decodeNullable(Double.self, forKey: .bpm)
        key = try c.decodeNullable(String.self, forKey: .key)
        style = try c.decodeNullable(String.self, forKey: .style)
        progression = try c.decodeNullable([ChordSlot].self, forKey: .progression)
        track = try c.decodeNullable(Track.self, forKey: .track)
        trackId = try c.decodeNullable(String.self, forKey: .trackId)
        bars = try c.decodeNil(forKey: .bars) ? nil : try c.decodeWhole(forKey: .bars)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(action, forKey: .action)
        try c.encode(bpm, forKey: .bpm)
        try c.encode(key, forKey: .key)
        try c.encode(style, forKey: .style)
        try c.encode(progression, forKey: .progression)
        try c.encode(track, forKey: .track)
        try c.encode(trackId, forKey: .trackId)
        try c.encode(bars, forKey: .bars)
    }
}

/// Saving, opening and starting songs: not edits to the song, so not ops.
public struct SongCommand: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case save, load, new }
    public var action: Kind
    /// save: the name to save under (nil keeps the current name); load: a kept song's name.
    public var name: String?

    public init(_ action: Kind, name: String? = nil) {
        self.action = action
        self.name = name
    }

    enum CodingKeys: String, CodingKey { case action, name }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        action = try c.decode(Kind.self, forKey: .action)
        name = try c.decodeNullable(String.self, forKey: .name)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(action, forKey: .action)
        try c.encode(name, forKey: .name)
    }
}

/// What a sentence meant: a few words for the screen, the edits, and maybe a song command.
public struct Intent: Codable, Equatable, Sendable {
    public var reply: String
    public var ops: [Op]
    public var songCommand: SongCommand?

    public init(reply: String, ops: [Op], songCommand: SongCommand? = nil) {
        self.reply = reply
        self.ops = ops
        self.songCommand = songCommand
    }

    enum CodingKeys: String, CodingKey {
        case reply, ops
        case songCommand = "song_command"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        reply = try c.decode(String.self, forKey: .reply)
        ops = try c.decode([Op].self, forKey: .ops)
        songCommand = try c.decodeNullable(SongCommand.self, forKey: .songCommand)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(reply, forKey: .reply)
        try c.encode(ops, forKey: .ops)
        try c.encode(songCommand, forKey: .songCommand)
    }
}

// MARK: - sung takes

/// One note of a sung melody, quantized to the song grid. The web app's schema takes any number for step, len
/// and midi; the recorder only ever writes whole ones, so here they're whole numbers.
public struct MelodyNote: Codable, Equatable, Hashable, Sendable {
    public var step: Int // 16th-note step from the start of the take
    public var len: Int // in 16th steps
    public var midi: Int
    public var velocity: Double // 0-1

    public init(step: Int, len: Int, midi: Int, velocity: Double) {
        self.step = step
        self.len = len
        self.midi = midi
        self.velocity = velocity
    }

    enum CodingKeys: String, CodingKey { case step, len, midi, velocity }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        step = try c.decodeWhole(forKey: .step)
        len = try c.decodeWhole(forKey: .len)
        midi = try c.decodeWhole(forKey: .midi)
        velocity = try c.decode(Double.self, forKey: .velocity)
    }
}

/// A sung melody and the words heard while it was sung.
public struct MelodyTake: Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var bars: Int
    /// The transport bar it was recorded on, so playback lines up with the chords it was sung over.
    public var startBar: Int
    public var notes: [MelodyNote]
    public var lyrics: String

    public init(id: String, bars: Int, startBar: Int, notes: [MelodyNote], lyrics: String) {
        self.id = id
        self.bars = bars
        self.startBar = startBar
        self.notes = notes
        self.lyrics = lyrics
    }

    enum CodingKeys: String, CodingKey { case id, bars, startBar, notes, lyrics }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        bars = try c.decodeWhole(forKey: .bars)
        startBar = try c.decodeWhole(forKey: .startBar)
        notes = try c.decode([MelodyNote].self, forKey: .notes)
        lyrics = try c.decode(String.self, forKey: .lyrics)
    }
}

/// A take as the recorder hands it over, before it has an id or words.
public struct RecordedMelody: Equatable, Sendable {
    public var bars: Int
    public var startBar: Int
    public var notes: [MelodyNote]

    public init(bars: Int, startBar: Int, notes: [MelodyNote]) {
        self.bars = bars
        self.startBar = startBar
        self.notes = notes
    }
}

/// What the AI sees of a take: enough to choose a range and words, not every note.
public struct TakeSummary: Codable, Equatable, Sendable {
    public var id: String
    public var bars: Int
    public var notes: Int
    public var range: String
    public var lyrics: String

    public init(id: String, bars: Int, notes: Int, range: String, lyrics: String) {
        self.id = id
        self.bars = bars
        self.notes = notes
        self.range = range
        self.lyrics = lyrics
    }

    public init(_ take: MelodyTake) {
        let midis = take.notes.map(\.midi)
        let range = if let lo = midis.min(), let hi = midis.max() { "\(midiName(lo))-\(midiName(hi))" } else { "empty" }
        self.init(id: take.id, bars: take.bars, notes: take.notes.count, range: range, lyrics: take.lyrics)
    }

    enum CodingKeys: String, CodingKey { case id, bars, notes, range, lyrics }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        bars = try c.decodeWhole(forKey: .bars)
        notes = try c.decodeWhole(forKey: .notes)
        range = try c.decode(String.self, forKey: .range)
        lyrics = try c.decode(String.self, forKey: .lyrics)
    }
}

// MARK: - song names

/// Longest song name kept; longer ones are cut.
public let songNameMax = 60

/// A song name as typed or said, tidied: trimmed and cut to songNameMax (UTF-16 units, as the web app counts).
/// Nil when nothing is left.
public func songName(_ raw: String) -> String? {
    let name = JS.trim(JS.slice(JS.trim(raw), 0, songNameMax))
    return name.isEmpty ? nil : name
}

// MARK: - the intent request, as the AI is asked

public struct Exchange: Codable, Equatable, Sendable {
    public var said: String
    public var reply: String

    public init(said: String, reply: String) {
        self.said = said
        self.reply = reply
    }

    enum CodingKeys: String, CodingKey { case said, reply }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        said = try c.decodeString(forKey: .said, maxLength: 2000)
        reply = try c.decodeString(forKey: .reply, maxLength: 500)
    }
}

/// How many song names the AI is shown at most.
public let libraryViewMax = 100

/// The kept songs as the AI sees them: enough to save under a name or find one to open.
public struct LibraryView: Codable, Equatable, Sendable {
    public var current: String // the open song's name
    public var saved: [String] // kept songs' names: named ones, then drafts

    public init(current: String, saved: [String]) {
        self.current = current
        self.saved = saved
    }

    enum CodingKeys: String, CodingKey { case current, saved }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        current = try c.decodeString(forKey: .current, maxLength: songNameMax)
        var list = try c.nestedUnkeyedContainer(forKey: .saved)
        var names: [String] = []
        while !list.isAtEnd {
            let name = try list.decode(String.self)
            guard zodLength(name) <= songNameMax else { throw invalid(c, .saved, "a name over \(songNameMax) characters") }
            names.append(name)
        }
        guard names.count <= libraryViewMax else { throw invalid(c, .saved, "over \(libraryViewMax) names") }
        saved = names
    }
}

public struct IntentRequest: Codable, Equatable, Sendable {
    public var transcript: String
    public var song: SongView
    public var takes: [TakeSummary]
    public var recent: [Exchange]
    public var library: LibraryView

    public init(transcript: String, song: SongView, takes: [TakeSummary], recent: [Exchange], library: LibraryView) {
        self.transcript = transcript
        self.song = song
        self.takes = takes
        self.recent = recent
        self.library = library
    }

    enum CodingKeys: String, CodingKey { case transcript, song, takes, recent, library }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        transcript = try c.decodeString(forKey: .transcript, maxLength: 2000)
        guard !transcript.isEmpty else { throw invalid(c, .transcript, "an empty transcript") }
        song = try c.decode(SongView.self, forKey: .song)
        takes = try c.decode([TakeSummary].self, forKey: .takes)
        guard takes.count <= 50 else { throw invalid(c, .takes, "over 50 takes") }
        recent = try c.decode([Exchange].self, forKey: .recent)
        guard recent.count <= 12 else { throw invalid(c, .recent, "over 12 exchanges") }
        library = try c.decode(LibraryView.self, forKey: .library)
    }
}

public struct IntentResponse: Codable, Equatable, Sendable {
    public var intent: Intent
    public var model: String
    public var ms: Double

    public init(intent: Intent, model: String, ms: Double) {
        self.intent = intent
        self.model = model
        self.ms = ms
    }
}

// MARK: - decoding helpers

extension KeyedDecodingContainer {
    /// A nullable field: must be there, may be null (zod's .nullable()).
    func decodeNullable<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T? {
        guard contains(key) else {
            throw DecodingError.keyNotFound(key, .init(codingPath: codingPath, debugDescription: "missing (null is fine)"))
        }
        return try decodeNil(forKey: key) ? nil : decode(T.self, forKey: key)
    }

    /// A whole number (zod's .int()): any JSON number with no fraction, within JavaScript's safe integers.
    func decodeWhole(forKey key: Key) throws -> Int {
        let value = try decode(Double.self, forKey: key)
        guard value == value.rounded(), abs(value) <= 9_007_199_254_740_991 else {
            throw invalid(self, key, "\(value), not a whole number")
        }
        return Int(value)
    }

    /// A string no longer than maxLength, counted as zod counts (see zodLength).
    func decodeString(forKey key: Key, maxLength: Int) throws -> String {
        let value = try decode(String.self, forKey: key)
        guard zodLength(value) <= maxLength else { throw invalid(self, key, "over \(maxLength) characters") }
        return value
    }
}

/// A string's length as zod's max() checks it: in code points, so "🎹" is one (JavaScript's length says two).
/// Song names are still cut in UTF-16 units (songName), as the web app cuts them.
func zodLength(_ s: String) -> Int { s.unicodeScalars.count }

func invalid<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K, _ what: String) -> DecodingError {
    DecodingError.dataCorruptedError(forKey: key, in: c, debugDescription: what)
}
