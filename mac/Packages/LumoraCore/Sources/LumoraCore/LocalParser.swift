// Offline rules for when Claude isn't reachable (src/intent/localParser.ts): keyword rules that cover the
// common requests (chords, styles, adding and swapping instruments, effects, tempo, recording). Claude handles
// everything else, and handles these better, but the app should never go deaf because the network did.
// The regular expressions are the web app's, in JavaScript syntax (see JSRegex).

import Foundation

private let roleWords: [(JSRegex, Role)] = [
    (JSRegex("\\bbass(?: ?lines?)?\\b"), .bass),
    (JSRegex("\\b(piano|keys|rhodes)\\b"), .keys),
    (JSRegex("\\barp\\w*"), .arp),
    (JSRegex("\\b(pad|strings?)\\b"), .pad),
    (JSRegex("\\b(?:drum\\w*|beat|kit)\\b"), .drums), // drums, drumbeat, drumkit, drumline
    (JSRegex("\\b(tambourine|shaker|cowbell|conga|clap|rimshot|percussion|perc)\\b"), .perc),
    (JSRegex("\\b(lead|melody|top ?line)\\b"), .lead),
    (JSRegex("\\b(vocal|vocals|voice|singer)\\b"), .vocal),
    (JSRegex("\\b(chord|chords|harmony|synth|organ)\\b"), .chords),
]

/// Grooves asked for by name ("four on the floor", which speech recognition sometimes hears as "flour").
private let drumWords: [(JSRegex, Pattern)] = [
    (JSRegex("\\b(four|4) (on|to) the (floor|flour)\\b"), .fourOnFloor),
    (JSRegex("\\bbreak ?beat"), .breakbeat),
    (JSRegex("\\bhalf ?time\\b"), .halftime),
    (JSRegex("\\bhouse (beat|drums|groove)\\b"), .house),
    (JSRegex("\\bdisco (beat|drums|groove)\\b"), .disco),
    (JSRegex("\\blive groove\\b"), .liveGroove),
]

private let numberWords: [(String, String)] = [("one", "1"), ("two", "2"), ("three", "3"), ("four", "4"), ("five", "5"), ("six", "6"), ("eight", "8")]
private let numberWordPatterns = numberWords.map { (JSRegex("\\b\($0.0)\\b", "i"), $0.1) }
private let stylePatterns = styles.map { ($0, JSRegex("\\b\($0.name)")) }
private let percPatterns = Role.perc.instruments.map { ($0, JSRegex("\\b" + JS.replaceFirst($0.rawValue, "_", " "))) }

/// What the rules need to know besides the song.
public struct LocalContext: Sendable {
    public var takes: [MelodyTake]
    public var lastTrackId: String?
    public var library: LibraryView
    /// A few versions of something are being tried, so "the second one" and "none of them" mean those.
    public var isTrying: Bool

    public init(takes: [MelodyTake], lastTrackId: String?, library: LibraryView, isTrying: Bool = false) {
        self.takes = takes
        self.lastTrackId = lastTrackId
        self.library = library
        self.isTrying = isTrying
    }
}

/// The tracks being edited, in the order they were first added (a JavaScript Map's order).
private struct Scratch {
    var order: [String] = []
    var byId: [String: Track] = [:]

    var all: [Track] { order.compactMap { byId[$0] } }
    func byRole(_ role: Role) -> Track? { all.first { $0.role == role } }
    subscript(id: String) -> Track? { byId[id] }

    mutating func set(_ track: Track) {
        if byId[track.id] == nil { order.append(track.id) }
        byId[track.id] = track
    }

    mutating func delete(_ id: String) {
        byId[id] = nil
        order.removeAll { $0 == id }
    }
}

/// An insertion-ordered set of track ids, like a JavaScript Set.
private struct OrderedIds {
    private(set) var ids: [String] = []
    mutating func insert(_ id: String) { if !ids.contains(id) { ids.append(id) } }
    mutating func remove(_ id: String) { ids.removeAll { $0 == id } }
    func contains(_ id: String) -> Bool { ids.contains(id) }
}

private let tempoWords = JSRegex("(\\d{2,3})\\s*(bpm|beats per minute)")
private let fasterWords = JSRegex("\\b(faster|speed (it )?up)\\b")
private let slowerWords = JSRegex("\\b(slower|slow (it )?down)\\b")
private let lofiWord = JSRegex("lo-?fi")
private let hiphopWord = JSRegex("hip[ -]hop")
private let housePianoWords = JSRegex("\\bhouse?y? (kind of )?piano")
private let keyInWords = JSRegex("\\b(?:in|key(?: of| to| in)?) ([a-g])( sharp| flat|#|b)? ?(major|minor)\\b")
private let keyToWords = JSRegex("\\bto ([a-g])( sharp| flat|#|b)? ?(major|minor)\\b")
private let keyOfWords = JSRegex("\\bkey(?: of| to| in)? ([a-g])( sharp| flat|#|b)?\\b(?! ?(?:major|minor))")
private let majorWord = JSRegex("\\bmajor\\b")
private let chordsWord = JSRegex("\\bchords?\\b|\\bharmony\\b")
private let instrumentSwaps: [(JSRegex, Instrument)] = [
    (JSRegex("\\borgan\\b"), .organ),
    (JSRegex("\\bhouse piano|\\bpiano\\b"), .housePiano),
    (JSRegex("\\belectric piano|rhodes\\b"), .electricPiano),
    (JSRegex("\\bstrings\\b"), .strings),
    (JSRegex("\\bbrass|horns?\\b"), .brass),
    (JSRegex("\\bpluck"), .pluck),
    (JSRegex("\\bsynth\\b"), .synth),
]
private let bassWord = JSRegex("\\bbass")
private let liveBassWords = JSRegex("\\b(live|funky|groov\\w*|real|played)\\b")
private let acidWord = JSRegex("\\bacid\\b")
private let subWord = JSRegex("\\bsub\\b")
private let slapWord = JSRegex("\\bslap\\b")
private let pianoWords = JSRegex("\\bpiano|keys|rhodes\\b")
private let organWord = JSRegex("\\borgan\\b")
private let electricPianoWords = JSRegex("electric piano|rhodes")
private let arpWords = JSRegex("\\barp|arpeggi|sparkl")
private let bellWord = JSRegex("\\bbell")
private let padWords = JSRegex("\\b(pad|strings)\\b")
private let stringsWord = JSRegex("strings")
private let drumsWords = JSRegex("\\bdrums?\\b|\\bbeat\\b|\\bkick\\b")
private let liveDrumWords = JSRegex("\\blive\\b|\\breal\\b|\\bacoustic\\b")
private let word808 = JSRegex("808")
private let word909 = JSRegex("909")
private let femaleWords = JSRegex("\\b(female|woman|girl|soprano|diva)\\b")
private let maleWords = JSRegex("\\b(male|man|guy|baritone)\\b")
private let choirWord = JSRegex("\\bchoir\\b")
private let lessOrNoOrDry = JSRegex("\\b(less|no|dry)\\b")
private let lessOrNo = JSRegex("\\b(less|no)\\b")
private let removeWords = JSRegex("\\b(remove|drop|kill|lose|get rid of|cut|mute)\\b")
private let stopWords = JSRegex("^\\s*(stop|pause)\\b|\\bstop the (music|track|beat)\\b")
private let playWords = JSRegex("^\\s*(play|start)\\b|\\bplay it\\b")
private let apostrophes = JSRegex("[’']")

/// Effects and mix changes, said about one track: what's said, the change, and the reply's word for it.
private let fxRules: [(JSRegex, @Sendable (inout Track, String) -> Void, String)] = [
    (JSRegex("\\bleslie|rotary\\b"), { t, _ in t.fx.leslie = 0.75 }, "Leslie"),
    (JSRegex("\\bphas"), { t, _ in t.fx.phaser = 0.6 }, "phaser"),
    (JSRegex("\\bchorus\\b"), { t, _ in t.fx.chorus = more(t.fx.chorus) }, "chorus"),
    (JSRegex("\\b(reverb|space|wet|roomy|hall)\\b"), { t, text in t.fx.reverb = lessOrNoOrDry.test(text) ? 0.05 : more(t.fx.reverb) }, "reverb"),
    (JSRegex("\\b(delay|echo)\\b"), { t, text in t.fx.delay = lessOrNo.test(text) ? 0 : more(t.fx.delay) }, "delay"),
    (JSRegex("\\b(distort|dirty|crunch|gritty|overdriv)\\w*"), { t, _ in t.fx.distortion = more(t.fx.distortion) }, "drive"),
    (JSRegex("\\b(dark|darker|muffled|filter)\\w*"), { t, _ in t.fx.filter = 0.35 }, "filter down"),
    (JSRegex("\\b(bright|brighter|open it up)\\b"), { t, _ in t.fx.filter = 1 }, "filter open"),
    (JSRegex("\\b(louder|turn (it )?up|more of)\\b"), { t, _ in t.volume = min(1, t.volume + 0.15) }, "louder"),
    (JSRegex("\\b(quieter|softer|turn (it )?down|less of)\\b"), { t, _ in t.volume = max(0.05, t.volume - 0.15) }, "quieter"),
]

/// The dials (Dials): how a part plays what it plays. Said with no part named they are the part changed last,
/// else the drums'. Words that are as often a complaint or a mood ("rushing", "a relaxed vibe", "something
/// lighter") are left for Claude.
private let dialRules: [(JSRegex, @Sendable (inout Track) -> Void, String)] = [
    // "Too busy" asks for the opposite.
    (JSRegex("\\b(busier|(?<!too )(?<!so )(?<!less )(?<!as )busy|more (going on|notes|complex\\w*|movement))\\b"), { $0.dials.complexity = turned($0.dials.complexity, up: true) }, "busier"),
    (JSRegex("\\b(simpler|simplify|simple|sparser|sparse|(too|so|less|as) busy|fewer notes|less (going on|notes))\\b"), { $0.dials.complexity = turned($0.dials.complexity, up: false) }, "simpler"),
    (JSRegex("\\b(harder|heavier|more (energy|aggressive|attack|power)|energetic)\\b"), { $0.dials.intensity = turned($0.dials.intensity, up: true) }, "harder"),
    (JSRegex("\\b(gentler|gentle|gently|delicate|more lightly|lighter touch|less (energy|aggressive))\\b"), { $0.dials.intensity = turned($0.dials.intensity, up: false) }, "gentler"),
    (JSRegex("\\b(laid[ -]?back|lazier|behind the beat)\\b"), { $0.dials.feel = turned($0.dials.feel, up: true) }, "laid back"),
    (JSRegex("\\b(pushing|push it|pushy|ahead of the beat)\\b"), { $0.dials.feel = turned($0.dials.feel, up: false) }, "pushing"),
    // "Too stiff" asks for the opposite.
    (JSRegex("(?<!too )(?<!less )(?<!so )\\b(stiff|stiffer|robotic|mechanical|quantized|on the grid)\\b"), { $0.humanize = 0 }, "stiff"),
    (JSRegex("\\b(looser|loose|loosen\\w*|more human|human feel|(too|less|so) (stiff|robotic|mechanical))\\b"), { $0.humanize = more($0.humanize) }, "looser"),
]

/// A dial a notch up or down: half its travel.
private func turned(_ v: Double, up: Bool) -> Double { up ? min(1, v + 0.5) : max(-1, v - 0.5) }

// Said of the whole song, with no part named: the key's mode, the chords' colour, the band's swing.
private let darkerWords = JSRegex("\\b(darker|sadder|moodier|gloomier|more (sad|dark|melanchol\\w*))\\b")
private let brighterWords = JSRegex("\\b(brighter|happier|sunnier|more (happy|uplifting|cheerful))\\b")
/// Words for the chords' colour. "Jazzy" alone is the style; "jazzier" and "less jazzy" are these.
private let colourWords = "chords|harmony|changes"
private let richerChords = JSRegex("\\b(jazzier|richer|lusher|fancier|more (colou?rful|sophisticated|interesting)) (\(colourWords))\\b")
private let plainerChords = JSRegex("\\b((plainer|simpler|plain|basic|simple)( the)? (\(colourWords))|simplify the (\(colourWords)))\\b")
/// The same said with nothing named, which is the chords' only when no other part is ("a richer bass" isn't).
private let richerWords = JSRegex("\\b(jazzier|richer|lusher)\\b(?! (sound|tone|bass|drums|beat|mix))")
private let plainerWords = JSRegex("\\b(plainer|less jazzy)\\b")
private let chordColourWords = JSRegex("\\b(jazzier|less jazzy)\\b")
private let straightWords = JSRegex("\\b(straighter|straighten\\w*|(play|make|keep)( \\w+)? straight|straight (feel|time|eighths|sixteenths|8ths|16ths)|no (swing|bounce|shuffle)|(without|lose the|drop the) (swing|bounce|shuffle))\\b")
private let lessSwingWords = JSRegex("\\bless (swing|bounce|shuffle|swung|bouncy)\\b")
private let swingWords = JSRegex("\\b(more bounce|some bounce|(give|needs?|add)( \\w+){0,3} bounce|bouncy|bouncier|shuffle|shuffled|swing\\w*|swung)\\b")
private let fillsWords = JSRegex("\\b(drum )?fills\\b|\\b(a|another|more|fewer|less|no|some|any) (drum )?fill\\b")
private let noFills = JSRegex("\\b(no|without|stop|lose the|drop the)\\b")
private let fewerFills = JSRegex("\\b(fewer|less)\\b")

private func more(_ v: Double) -> Double { min(1, max(v + 0.35, 0.5)) }

/// Reads a sentence with the offline rules: the edits it asks for, a reply, and maybe a song command.
public func parseLocally(_ transcript: String, song: Song, context ctx: LocalContext) -> Intent {
    // Saving and loading come first and alone: "save this as disco jam" isn't a request for disco.
    if let command = parseSongCommand(transcript, library: ctx.library) {
        return Intent(reply: songReply(command), ops: [], songCommand: command)
    }
    // Trying a few is the whole request too: the app plays them, and says what they are.
    if let audition = parseAudition(transcript, song: song, context: ctx) {
        return Intent(reply: "", ops: [], audition: audition)
    }
    // A request to sing claims the part it names, so the rules below don't also read "hum a line for the
    // strings" as asking for strings. The rest of the request ("faster, and let me sing") still applies.
    let (sing, text) = claimSinging(apostrophes.replace(JS.lowercase(transcript), with: "'", all: true))
    var ops: [Op] = []
    var said: [String] = []
    // Work on a scratch copy so later rules see tracks added by earlier ones.
    var tracks = Scratch()
    for t in song.tracks { tracks.set(t) }
    var touched = OrderedIds()
    var added = OrderedIds()

    func add(_ role: Role, id: String? = nil, _ change: (inout Track) -> Void = { _ in }) -> Track {
        var scratchSong = song
        scratchSong.tracks = tracks.all
        var track = Track(role, id: id ?? uniqueId(in: scratchSong, base: role.rawValue))
        change(&track)
        tracks.set(track)
        added.insert(track.id)
        touched.insert(track.id)
        return track
    }
    func edit(_ id: String, _ change: (inout Track) -> Void) {
        guard var track = tracks[id] else { return }
        change(&track)
        tracks.set(track)
        touched.insert(id)
    }

    // --- tempo, key, style ---
    // A tempo of 0 counts as none said (the web app tests it as falsy).
    var newBpm: Double? = tempoWords.exec(text).flatMap { $0[1] }.flatMap { Double($0) }.flatMap { $0 == 0 ? nil : $0 }
    if newBpm == nil, fasterWords.test(text) { newBpm = song.bpm + 6 }
    if newBpm == nil, slowerWords.test(text) { newBpm = song.bpm - 6 }

    // "house piano" is an instrument, not a request to switch the style to house.
    let styleText = housePianoWords.replace(hiphopWord.replace(lofiWord.replace(text, with: "lofi", all: false), with: "hiphop", all: false), with: "piano", all: true)
    // "Jazzier" and "less jazzy" are the chords' colour, not the style.
    let style = stylePatterns.first { $0.1.test(chordColourWords.replace(styleText, with: "", all: true)) }?.0
    if let style {
        ops.append(Op(.setStyle, style: style.name))
        if newBpm == nil, song.style != style.name { newBpm = style.bpm }
        said.append("\(style.name) it is")
    }
    if let bpm = newBpm {
        ops.append(Op(.setTempo, bpm: bpm))
        said.append("\(JS.numberString(JS.round(bpm))) BPM")
    }

    // "in E minor", "change the key to E minor", "switch to A minor", "key of G" (keeping the mode it's in).
    // "C major to A minor to F" is chords, so a bare "to E minor" is a key only when no chords were named.
    let progression = extractProgression(transcript)
    let key = keyInWords.exec(text) ?? (progression == nil ? keyToWords.exec(text) : nil) ?? keyOfWords.exec(text)
    var newKey: Key?
    if let key, let letter = key[1] {
        let mode = key[3] ?? (majorWord.test(JS.lowercase(song.key)) ? "major" : "minor")
        let name = "\(letter.uppercased())\(accidental(key[2])) \(mode)"
        newKey = parseKey(name)
        ops.append(Op(.setKey, key: name))
        said.append("now in \(name)")
    }

    if let progression {
        ops.append(Op(.setProgression, progression: progression))
        // The key of the first chord, named the way it was said: "Eb major 7 into..." is in Eb, not D#.
        if key == nil, let first = parseChord(progression[0].chord) {
            ops.append(Op(.setKey, key: "\(first.rootName) \(first.intervals.contains(3) ? "minor" : "major")"))
        }
        said.append(progression.map(\.chord).joined(separator: " → "))
    }

    // --- tracks ---
    let mentioned = roleWords.first { $0.0.test(text) }?.1
    func fallbackTarget() -> Track? {
        (ctx.lastTrackId.flatMap { $0.isEmpty ? nil : tracks[$0] }) ?? tracks.byRole(.chords) ?? tracks.byRole(.keys) ?? tracks.all.last
    }

    if chordsWord.test(text) || progression != nil {
        if tracks.byRole(.chords) == nil { _ = add(.chords) { $0.pattern = style?.name == "disco" ? .pulse : .sustained } }
    }

    let swap = instrumentSwaps.first { $0.0.test(text) }?.1

    if bassWord.test(text) {
        let live = liveBassWords.test(text)
        let kind: Instrument? = acidWord.test(text) ? .acidBass : subWord.test(text) ? .subBass : slapWord.test(text) ? .slapBass : nil
        let bass = tracks.byRole(.bass) ?? add(.bass) { $0.pattern = (style?.name ?? song.style) == "disco" ? .discoOctaves : .root }
        edit(bass.id) { t in
            if live {
                t.instrument = .liveBass
                t.pattern = .live
                t.humanize = 0.55
            }
            if let kind { t.instrument = kind }
        }
        said.append(live ? "bass loosened up" : added.contains(bass.id) ? "bass in" : "bass updated")
    }

    if pianoWords.test(text), !organWord.test(text) {
        let instrument: Instrument = electricPianoWords.test(text) ? .electricPiano : .housePiano
        if let keys = tracks.byRole(.keys) {
            edit(keys.id) { $0.instrument = instrument }
        } else {
            _ = add(.keys) {
                $0.instrument = instrument
                $0.pattern = .houseStabs
            }
        }
        said.append(instrument == .housePiano ? "house piano" : "electric piano")
    } else if let swap, !bassWord.test(text) {
        let target = if let mentioned, mentioned != .chords { tracks.byRole(mentioned) } else { tracks.byRole(.chords) ?? fallbackTarget() }
        if let target, !target.role.isRhythmic, target.role != .bass {
            edit(target.id) { $0.instrument = swap }
            said.append("\(target.id) → \(JS.replaceFirst(swap.rawValue, "_", " "))")
        } else if target == nil {
            _ = add(.chords) { $0.instrument = swap }
        }
    }

    if arpWords.test(text) {
        let arp = tracks.byRole(.arp) ?? add(.arp) {
            $0.instrument = .sparkle
            $0.octave = 5
            $0.rate = .sixteenth
        }
        if bellWord.test(text) { edit(arp.id) { $0.instrument = .bell } }
        said.append("arp on top")
    }

    if padWords.test(text), tracks.byRole(.pad) == nil, swap == nil {
        _ = add(.pad) { $0.instrument = stringsWord.test(text) ? .strings : .pad }
    }

    let groove = drumWords.first { $0.0.test(text) }?.1
    if drumsWords.test(text) || groove != nil {
        let live = liveDrumWords.test(text)
        let kit: Instrument? = live ? .kitLive : word808.test(text) ? .kit808 : word909.test(text) ? .kit909 : nil
        let s = style?.name ?? song.style
        let pattern = groove ?? LumoraCore.style(named: s)?.drums ?? .fourOnFloor
        let existing = tracks.byRole(.drums)
        let drums = existing ?? add(.drums) {
            $0.instrument = kit ?? (s == "disco" ? .kitDisco : .kit909)
            $0.pattern = pattern
        }
        edit(drums.id) { t in
            if let kit { t.instrument = kit }
            if live, groove == nil {
                t.pattern = .liveGroove
                t.humanize = 0.45
            }
            if let groove { t.pattern = groove }
        }
        let grooveName = groove.map { $0.rawValue.replacingOccurrences(of: "_", with: " ") }
        said.append(grooveName.map { "drums on \($0)" } ?? (live ? "live drums" : existing == nil ? "drums in" : "drums updated"))
    }

    for (perc, pattern) in percPatterns {
        guard pattern.test(text) else { continue }
        if !tracks.all.contains(where: { $0.role == .perc && $0.instrument == perc }) {
            _ = add(.perc, id: perc.rawValue) {
                $0.instrument = perc
                $0.pattern = perc == .tambourine ? .sixteenths : perc == .clap ? .backbeat : .eighths
            }
        }
        said.append("\(perc.rawValue) in")
    }

    // --- singing ---
    var record: Op?
    var sungPart: Track?
    if vocalWords.test(text) {
        let register: Instrument = femaleWords.test(text) ? .femaleVocal : maleWords.test(text) ? .maleVocal : choirWord.test(text) ? .choir : .femaleVocal
        let take = ctx.takes.last
        let lift = if let take, register != .maleVocal, averageMidi(take) < 60 { 12 } else { 0 }
        let vocal: Track
        if let existing = tracks.byRole(.vocal) {
            vocal = existing
            edit(existing.id) {
                $0.instrument = register
                $0.transpose = lift
            }
        } else {
            vocal = add(.vocal) {
                $0.instrument = register
                $0.melodyId = take?.id
                $0.lyrics = nil // nil: sing the take's words
                $0.transpose = lift
            }
        }
        if let lead = tracks.byRole(.lead), let take, lead.melodyId == take.id { edit(lead.id) { $0.muted = true } }
        if take == nil { record = Op(.recordMelody, trackId: vocal.id, bars: song.loopBars) }
        said.append(take != nil ? "\(JS.replaceFirst(register.rawValue, "_", " ")) on your line" : "sing it to me")
    } else if let sing {
        // The part that can play what's sung: the one named, or a lead for drums (the rule applyOps uses too).
        let role = sing.role.takeRole
        let part = tracks.byRole(role) ?? add(role)
        sungPart = part
        record = Op(.recordMelody, trackId: part.id, bars: song.loopBars)
        if role != sing.role {
            said.append("\(sing.word ?? sing.role.rawValue) can't play a sung line, so sing it on the \(part.id)")
        } else {
            said.append(sing.word.map { "sing the \($0) on the next bar" } ?? "recording on the next bar, sing it")
        }
    }

    // --- effects and mix on one track ---
    // "Let me sing the bass and make it louder": the bass.
    let fxTarget = mentioned.flatMap { tracks.byRole($0) }
        ?? sungPart.flatMap { tracks[$0.id] }
        ?? touched.ids.compactMap { tracks[$0] }.first { $0.role != .perc }
        ?? fallbackTarget()
    // --- said of the whole song: darker and brighter, richer and plainer chords, the band's swing ---
    var partText = text
    func claim(_ words: JSRegex) -> Bool {
        guard words.test(partText) else { return false }
        partText = words.replace(partText, with: "", all: true)
        return true
    }
    let songKey = parseKey(song.key)
    if progression == nil {
        // Chords are named ("simpler chords"), or nothing is and it's a word for them ("jazzier").
        let unnamed = mentioned == nil || mentioned == .chords
        let richer = claim(plainerChords) ? false : claim(richerChords) ? true
            : unnamed && claim(plainerWords) ? false : unnamed && claim(richerWords) ? true : nil
        if let richer {
            // In the key the same sentence asks for, if it asks for one ("plainer chords in D major").
            let move = newKey.map { chordMover(from: songKey, to: $0) } ?? { $0 }
            let chords = song.progression.map { ChordSlot(chord: chordSymbol(move($0.chord), richer: richer, in: newKey ?? songKey), bars: $0.bars) }
            let moved = song.progression.map { ChordSlot(chord: move($0.chord), bars: $0.bars) }
            if chords != moved { ops.append(Op(.setProgression, progression: chords)) }
            said.append(chords == moved ? "the chords are as \(richer ? "rich" : "plain") as they go" : "\(richer ? "richer" : "plainer") chords: \(chords.map(\.chord).joined(separator: " → "))")
        }
    }
    // With a part named these are its sound: "a darker pad" closes its filter.
    if mentioned == nil, key == nil, let steps = darkerWords.test(partText) ? -1 : brighterWords.test(partText) ? 1 : nil {
        _ = claim(steps < 0 ? darkerWords : brighterWords)
        if let name = keyName(songKey, brighterBy: steps) {
            ops.append(Op(.setKey, key: name))
            said.append("\(steps < 0 ? "darker" : "brighter"): \(name)")
        } else {
            said.append("\(song.key) is as \(steps < 0 ? "dark" : "bright") as it gets")
        }
    }
    // Swing is the part's when one is named and the whole band's when none is: every part gets the same.
    // A notch more starts at a light swing for the band and a plain one for a single part.
    let swing: (word: String, to: (_ now: Double, _ least: Double) -> Double)? = claim(straightWords) ? ("straight, no swing", { _, _ in 0 })
        : claim(lessSwingWords) ? ("less swing", { now, _ in max(0, now - 0.25) })
        : claim(swingWords) ? ("swing", { now, least in min(1, max(least, now + 0.25)) }) : nil
    if let swing {
        if mentioned != nil {
            if let fxTarget {
                edit(fxTarget.id) { $0.swing = swing.to($0.swing, 0.5) }
                said.append(swing.word)
            }
        } else {
            let to = swing.to(tracks.all.map(\.swing).max() ?? 0, 0.3)
            for part in tracks.all { edit(part.id) { $0.swing = to } }
            said.append("\(swing.word)\(to > 0 ? ", on everything" : "")")
        }
    }
    if claim(fillsWords), let drums = tracks.byRole(.drums) {
        let fills = noFills.test(text) ? 0 : fewerFills.test(text) ? max(0, drums.dials.fills - 0.25) : min(1, max(0.5, drums.dials.fills + 0.25))
        edit(drums.id) { $0.dials.fills = fills }
        said.append(fills == 0 ? "no fills" : fills < drums.dials.fills ? "fewer fills" : "more fills")
    }

    // "Loop the chorus", "in the chorus": a section of the song, not the effect.
    let fxText = sectionTalk(song)?.replace(partText, with: "", all: true) ?? partText
    if let fxTarget {
        for (pattern, apply, label) in fxRules where pattern.test(fxText) {
            edit(fxTarget.id) { apply(&$0, text) }
            said.append(label)
        }
    }
    let saidOf = mentioned.flatMap { tracks.byRole($0) } ?? sungPart.flatMap { tracks[$0.id] } ?? touched.ids.compactMap { tracks[$0] }.first { $0.role != .perc }
    if let dialTarget = saidOf ?? ctx.lastTrackId.flatMap({ tracks[$0] }) ?? tracks.byRole(.drums) ?? fxTarget {
        for (pattern, apply, label) in dialRules where pattern.test(fxText) {
            edit(dialTarget.id) { apply(&$0) }
            said.append(label)
        }
    }

    // "Drop the bass in the verse" leaves it out of the verse; the bass stays in the song.
    let removing = removeWords.test(text)
    let named = mentioned.map { role in tracks.all.filter { $0.role == role }.map(\.id) } ?? []
    let form = formRequest(text, song: song, leavingOut: removing ? named : [])
    let removeRole = removing && form?.leavesOut != true ? mentioned : nil
    // Left out of a section, the part itself hasn't changed.
    if form?.leavesOut == true {
        for id in named { touched.remove(id) }
        said.removeAll { $0.hasSuffix(" updated") }
    }
    if let removeRole, let removed = tracks.byRole(removeRole) {
        tracks.delete(removed.id)
        touched.remove(removed.id)
        ops.append(Op(.removeTrack, trackId: removed.id))
        said.append("\(removed.id) out")
    }

    if stopWords.test(text) { ops.append(Op(.stop)) }
    if playWords.test(text) { ops.append(Op(.play)) }
    if let form {
        if let op = form.op { ops.append(op) }
        said.append(form.reply)
    }

    for id in touched.ids {
        guard let track = tracks[id] else { continue }
        ops.append(Op(added.contains(id) ? .addTrack : .updateTrack, track: track))
    }
    if let record { ops.append(record) }

    return Intent(reply: said.isEmpty ? "" : JS.capitalize(said.joined(separator: ", ")), ops: ops, songCommand: nil)
}

// --- the song's form ---
private let wholeSong = "(?:whole|full|entire|complete) (?:song|track|tune|thing)"
/// Only a sentence that asks for a song to be made gets one: "make the whole thing louder" doesn't.
private let arrangeWords = JSRegex("\\b(?:make|turn|build) (?:(?:it|this|that|the loop) )?(?:(?:into|in to) )?(?:a |an )(?:whole |full |entire |complete |proper )?(?:song|track|tune)\\b|\\barrange (?:it|this|the song)\\b|\\bsong structure\\b")
private let playThroughWords = JSRegex("\\b(?:play|hear) (?:me )?(?:the |it as a )?\(wholeSong)\\b|\\bfrom the top\\b")
private let oneLoopWords = JSRegex("\\b(?:just|only|back to) the loop\\b|\\b(?:no|remove the|drop the|lose the) (?:sections|arrangement|structure)\\b")
private let minutesWords = JSRegex("\\b(\\d+(?:\\.\\d+)?|a|one|two|three|four|five|six) ?(?:-| )?(?:and a (half) )?min(?:ute)?s?\\b")
private let secondsWords = JSRegex("\\b(\\d{2,3}) ?(?:seconds|secs)\\b")
private let minuteCounts: [String: Double] = ["a": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6]

// Not "just" or "only": "only chorus, no reverb" is about the effect, and "just drop the bass" about the bass.
private let stayOn = "(?:loop|stay on|keep (?:it )?on|work on)"
// Not "before" or "after": those mean the sections around it.
private let inSection = "(?:in|into|from|out of|for|during)"
private let whichOne: [String: Int] = ["first": 1, "second": 2, "third": 3, "fourth": 4]

/// One of the song's own sections after `lead` ("loop the second verse", "in the chorus"): group 1 is which
/// one, group 2 its name. "The chorus effect" and "chorus on the keys" are the effect. Nil with no sections.
private func sectionAfter(_ lead: String, _ song: Song) -> JSRegex? {
    var names: [String] = []
    for section in song.sections where !names.contains(section.name) { names.append(section.name) }
    guard !names.isEmpty else { return nil }
    let said = names.map { $0.replacingOccurrences(of: "_", with: "[ _]") }.joined(separator: "|")
    return JSRegex("\\b\(lead) (?:the )?(?:(first|second|third|fourth|last) )?(\(said))\\b(?! effect| on\\b)")
}

/// Anything said about a section, so the rules for effects don't read "the chorus" as one.
private func sectionTalk(_ song: Song) -> JSRegex? { sectionAfter("(?:\(stayOn)|\(inSection))", song) }

/// The sections a match of `sectionAfter` means: the one counted ("second verse"), else every one of that name.
private func sectionsMeant(_ match: JSRegex.Match, _ song: Song) -> [Int] {
    guard let name = match[2].map({ $0.replacingOccurrences(of: " ", with: "_") }) else { return [] }
    let called = song.sections.indices.filter { song.sections[$0].name == name }
    guard let which = match[1] else { return called }
    let n = which == "last" ? called.count : whichOne[which] ?? 0
    return n >= 1 && n <= called.count ? [called[n - 1]] : []
}

/// "Make it a full song, about three minutes", "loop the chorus", "play the whole song", "back to just the
/// loop", "drop the bass in the verse". `leavingOut`: the tracks a removal names. `leavesOut` says they were
/// left out of a section, so they aren't also taken out of the song.
private func formRequest(_ text: String, song: Song, leavingOut tracks: [String]) -> (op: Op?, reply: String, leavesOut: Bool)? {
    if oneLoopWords.test(text) { return song.form == nil ? nil : (Op(.setSections, sections: []), "back to the loop", false) }
    if !tracks.isEmpty, let match = sectionAfter(inSection, song)?.exec(text) {
        let meant = sectionsMeant(match, song)
        // "The third verse" of two: say so, and leave the part in the song.
        guard let first = meant.first else { return (nil, "there's no \(match[1] ?? "such") \(match[2] ?? "section")", true) }
        var sections = song.sections
        for i in meant { sections[i].silent += tracks.filter { !sections[i].silent.contains($0) } }
        return (Op(.setSections, sections: sections), "\(tracks.joined(separator: ", ")) out of the \(sections[first].name)", true)
    }
    if let match = sectionAfter(stayOn, song)?.exec(text), let index = sectionsMeant(match, song).first {
        let name = song.sections[index].name
        // "verse 2": how an edit names the second section called verse.
        let nth = song.sections[...index].filter { $0.name == name }.count
        return (Op(.loopSection, section: nth > 1 ? "\(name) \(nth)" : name), "looping the \(name)", false)
    }
    if song.form != nil, playThroughWords.test(text) { return (Op(.loopSection, section: nil), "the whole song", false) }
    guard arrangeWords.test(text), song.tracks.contains(where: { !$0.muted }) else { return nil }
    var seconds: Double?
    if let m = minutesWords.exec(text), let said = m[1], let count = minuteCounts[said] ?? Double(said) {
        seconds = (count + (m[2] == nil ? 0 : 0.5)) * 60
    } else if let s = secondsWords.exec(text).flatMap({ $0[1] }).flatMap({ Double($0) }) {
        seconds = s
    }
    var arranged = song
    arranged.form = SongForm(sections: arrangeSong(song, seconds: seconds ?? defaultSongSeconds))
    return (Op(.arrangeSong, seconds: seconds), "a full song, \(clockText(songSeconds(arranged)))", false)
}

// Asking for a singer ("add a female vocal"): a vocal part, not a request to sing a line yourself.
private let vocalWords = JSRegex("\\b(vocal|vocals|singer)\\b|(?<!own )\\bvoice\\b")
// "Record" only where it's a command ("record", "hit record", "let me record the bass"), so "like a broken
// record" or "an old vinyl record" never starts a take.
private let singWords = JSRegex(
    "\\b(?:sing(?:ing)?|hum(?:ming)?)\\b|(?:^|[,.]\\s*|\\b(?:and|then|let me|let's|lets|i'll|i will|can i|could i|can you|you can|wanna|gonna|hit|press|start|to|i'm|i am|please|now|ok|okay)\\s+)record(?:ing)?\\b(?! (?:scratch|player|label|store|button))"
)
private let stopOrDont = JSRegex("\\b(stop|don't)\\b")
private let clauseEnd = JSRegex("\\b(?:and|then|but)\\b|,")
// A part named after these isn't the one sung for: the backing or the opposite.
private let notSungFor = JSRegex("\\b(?:over|along|with|to|under|against|top|without|instead|than|except|after|before)\\b")
// Words that name the line itself rather than a part to play it: "a melody", "a harmony", "my own voice".
private let namesTheLine = JSRegex("^(?:melod(?:y|ies)|harmon(?:y|ies)|chords?|top ?line|lead|voice|vocals?|singer)$")

private struct SingRequest {
    var role: Role // the part named, as named; drums' lines go to a lead (takeRole)
    var word: String? // how it was named ("strings"), for the reply
}

/// "Let me sing the bassline", "I'll hum a line for the strings", "hit record". The singing clause runs from the
/// verb to the next "and", "then", "but" or comma. Every part named in it is taken out of the text, so the other
/// rules don't read "for the strings" as asking for strings; the part sung for is the first one named that
/// isn't the line itself and isn't behind a backing or opposite word. None: the lead.
private func claimSinging(_ text: String) -> (SingRequest?, String) {
    guard let verb = singWords.exec(text), !stopOrDont.test(text), !vocalWords.test(text) else { return (nil, text) }
    let start = verb.end
    let rest = JS.slice(text, start)
    let clause = JS.slice(rest, 0, clauseEnd.exec(rest)?.index ?? JS.length(rest))
    let named = roleWordsIn(clause)

    var target: (role: Role, at: Int, word: String)?
    for (i, m) in named.enumerated() {
        let since = i > 0 ? named[i - 1].at + JS.length(named[i - 1].word) : 0
        if !namesTheLine.test(m.word), !notSungFor.test(JS.slice(clause, since, m.at)) {
            target = m
            break
        }
    }
    var stripped = rest
    for m in named.reversed() { stripped = JS.slice(stripped, 0, m.at) + JS.slice(stripped, m.at + JS.length(m.word)) }
    let sing = target.map { SingRequest(role: $0.role, word: $0.word) } ?? SingRequest(role: .lead, word: nil)
    return (sing, JS.slice(text, 0, start) + stripped)
}

/// The role words in a stretch of text, in the order they're said.
private func roleWordsIn(_ text: String) -> [(role: Role, at: Int, word: String)] {
    var found: [(role: Role, at: Int, word: String)] = []
    for (re, role) in roleWords {
        for m in re.matchAll(text) {
            let word = m.text
            if !found.contains(where: { m.index < $0.at + JS.length($0.word) && $0.at < m.index + JS.length(word) }) {
                found.append((role, m.index, word))
            }
        }
    }
    return stableSorted(found) { Double($0.at) }
}

private let chordTalk = JSRegex("\\b(chord|progression|into|then|minor|major|maj|min|seventh|bars?)\\b|[A-G][#b]?m?(aj)?[79]\\b", "i")
private let chordName = JSRegex(
    "(^|[\\s,.;:])([A-G])(\\s*(?:sharp|flat|#|b(?![a-z])))?\\s*(major|minor|maj|min|m(?![a-z]))?\\s*(seventh|seven|7|ninth|nine|9|sixth|6|sus\\s*[24]|diminished|dim|augmented|aug|add\\s*9)?(?![a-z])"
)
private let articleBefore = JSRegex("(into|then|to|,)\\s*$")
private let articleAfter = JSRegex("^\\s*(,|into|then|for|\\d+ bars?)", "i")
private let barsAfter = JSRegex("^\\s*,?\\s*(?:for\\s+)?(\\d)\\s*bars?", "i")
private let chordWord = JSRegex("\\bchord\\b", "i")
private let seventhWords = JSRegex("^(seventh|seven|7)$")
private let ninthWords = JSRegex("^(ninth|nine|9)$")
private let sixthWords = JSRegex("^(sixth|6)$")
private let susWord = JSRegex("^sus")
private let dimWord = JSRegex("^dim")
private let augWord = JSRegex("^aug")
private let addWord = JSRegex("^add")
private let spaces = JSRegex("\\s+")

/// "D minor 7, 2 bars, into F major 7, into G" -> Dm7 x2, Fmaj7, G. Nil when the sentence isn't about chords.
public func extractProgression(_ transcript: String) -> [ChordSlot]? {
    var text = " \(transcript) "
    for (pattern, digit) in numberWordPatterns { text = pattern.replace(text, with: digit, all: true) }
    guard chordTalk.test(text) else { return nil }

    var slots: [ChordSlot] = []
    for m in chordName.matchAll(text) {
        let letter = m[2]!
        let acc = m[3]
        let quality = m[4]
        let ext = m[5]
        let after = JS.slice(text, m.end, m.end + 18)
        let before = JS.lowercase(JS.slice(text, max(0, m.index - 8), m.index + JS.length(m[1] ?? "")))
        // "A" is usually the article: only a chord with a quality, or right after "into"/"then"/a comma.
        if letter == "A", quality == nil, ext == nil, acc == nil, !articleBefore.test(before), !articleAfter.test(after) { continue }
        let q = JS.lowercase(quality ?? "")
        let e = spaces.replace(JS.lowercase(ext ?? ""), with: "", all: true)
        let minor = q == "minor" || q == "min" || q == "m"
        let major = q == "major" || q == "maj"
        var suffix = minor ? "m" : ""
        if seventhWords.test(e) { suffix = minor ? "m7" : major ? "maj7" : "7" }
        else if ninthWords.test(e) { suffix = minor ? "m9" : major ? "maj9" : "9" }
        else if sixthWords.test(e) { suffix = minor ? "m6" : "6" }
        else if susWord.test(e) { suffix = e }
        else if dimWord.test(e) { suffix = "dim" }
        else if augWord.test(e) { suffix = "aug" }
        else if addWord.test(e) { suffix = minor ? "madd9" : "add9" }
        let bars = barsAfter.exec(after).flatMap { $0[1] }.flatMap { Int($0) }
        slots.append(ChordSlot(chord: "\(letter)\(accidental(acc))\(suffix)", bars: bars ?? 1))
    }
    return slots.count >= 2 || (slots.count == 1 && chordWord.test(text)) ? slots : nil
}

private let sharpWords = JSRegex("sharp|#")

private func accidental(_ acc: String?) -> String {
    guard let acc, !acc.isEmpty else { return "" }
    return sharpWords.test(acc) ? "#" : "b"
}

private func averageMidi(_ take: MelodyTake) -> Double {
    take.notes.isEmpty ? 60 : Double(take.notes.reduce(0) { $0 + $1.midi }) / Double(take.notes.count)
}

// MARK: - trying a few

// "Try a few bass lines", "show me some other chords", "give me three different grooves", "try a few". A choice
// has to be asked for, of something that comes in versions: "give me some reverb" is not this.
private let tryAFew = JSRegex(
    "\\b(try|hear|show me|give me|play me|audition)\\b.*\\b(a few|some|three|3|a couple( of)?|other|different)\\b"
        + "( \\w+)?( (bass ?lines?|beats?|grooves?|feels?|rhythms?|chords?|loops?|progressions?|sounds?|instruments?|patterns?|parts?|options?|ideas?|versions?|variations?|alternatives?|ones))?"
        + "( (for|on|of|from) (the |my )?\\w+)?[.!?]?$"
)
private let tryNoun = JSRegex("\\b(bass ?lines?|beats?|grooves?|feels?|rhythms?|chords?|loops?|progressions?|sounds?|instruments?|patterns?|parts?|options?|ideas?|versions?|variations?|alternatives?|ones)\\b|\\b(a few|a couple|three)[.!?]?$")
private let soundNoun = JSRegex("\\b(sounds?|instruments?|tones?)\\b")
private let chordLoopNoun = JSRegex("\\b(chords?|progressions?|chord loops?)\\b")
private let grooveNoun = JSRegex("\\b(grooves?|feels?|rhythms?)\\b")
// What can be said once a few are playing. Whole sentences only, so a longer request is still read as itself.
private let polite = "(?:ok(?:ay)?,? |yes,? |yeah,? )?(?:i(?:'d| would)? like |i(?:'ll| will) take |i (?:want|prefer) |let'?s (?:go with|keep|use|have) |go with |keep |use |take )?"
private let keepByPlace = JSRegex("^\(polite)(?:the |number |option |version )?(first|second|third|last|1st|2nd|3rd|one|two|three|1|2|3)(?: one| option| version)?(?: please)?[.!]?$")
private let keepPlaying = JSRegex("^\(polite)(?:that|this|it|that's it|that's the one)(?: one)?(?: please)?[.!]?$|^(?:yes|yeah|perfect|stop there)[.!]?$")
private let keepNoneWords = JSRegex("^(?:no,? )?(?:none(?: of (?:them|those|these))?|neither|no|nope|never ?mind|forget it|cancel|(?:the )?original|(?:the )?way it was|as it was|how it was)[.!]?$")
private let moreWords = JSRegex("^(?:try |show me |give me |play me |hear )?(?:some |a few |three )?(?:more|others|other ones|different ones|another three)[.!]?$")
private let places = ["first": 0, "1st": 0, "one": 0, "1": 0, "second": 1, "2nd": 1, "two": 1, "2": 1, "third": 2, "3rd": 2, "three": 2, "3": 2, "last": -1]

/// "Try a few …", and while a few are playing, "the second one", "that one", "none of them", "some more".
public func parseAudition(_ transcript: String, song: Song, context ctx: LocalContext) -> AuditionRequest? {
    let text = apostrophes.replace(JS.lowercase(JS.trim(transcript)), with: "'", all: true)
    if ctx.isTrying {
        if let place = keepByPlace.exec(text)?[1].flatMap({ places[$0] }) { return .keep(place) }
        if keepPlaying.test(text) { return .keepPlaying }
        if keepNoneWords.test(text) { return .keepNone }
        if moreWords.test(text) { return .more }
    }
    guard tryAFew.test(text), tryNoun.test(text) else { return nil }
    let part = roleWords.first { $0.0.test(text) }.flatMap { word in song.tracks.first { $0.role == word.1 } }
    let last = ctx.lastTrackId.flatMap { id in song.tracks.first { $0.id == id } }
    if soundNoun.test(text), let of = part ?? last { return .start(.sound(trackId: of.id)) }
    // "A few chords" is the loop; "a few sounds for the chords" was the chords part's sound, above.
    if chordLoopNoun.test(text) { return .start(.chords) }
    if grooveNoun.test(text) { return .start(.groove) }
    if let of = part ?? last, !of.playsTake { return .start(.pattern(trackId: of.id)) }
    return .start(song.tracks.contains { $0.role == .drums } ? .groove : .chords)
}

private func songReply(_ command: SongCommand) -> String {
    switch command.action {
    case .new: "New song"
    case .load: "Opening “\(command.name ?? "null")”"
    case .save: command.name.map { "Saved as “\($0)”" } ?? "Saved"
    case .undo: "Taking that back"
    case .redo: "Putting that back"
    case .back: "Going back to before \(command.name ?? "that")"
    }
}

// Only whole requests count, said from the start: "open up the filter" or "start over with the drums" must
// never switch songs mid-performance.
private let newSong = JSRegex("^(?:(?:ok(?:ay)?|let's|can we|please),? )*(?:(?:start )?a new song|new song|start (?:over|fresh|from scratch)|clear everything|blank slate)(?: please)?$", "i")
private let save = JSRegex("^(?:(?:ok(?:ay)?|please),? )*save(?: (?:this|it|the song|this song))?(?: (?:as|called|under) (.+))?$", "i")
// No "open up": that's the filter idiom ("open up the bass").
private let load = JSRegex("^(?:(?:ok(?:ay)?|please|let's),? )*(?:load|open(?! up\\b)|go back to)(?: the)?(?: song)? (.+?)( song| one)?$", "i")
// Words that don't tell names apart. "song" and "one" aren't here: "Bass song" is not just "the bass".
private let filler: Set<String> = ["the", "a", "an", "my", "that", "this", "it", "on", "of", "to", "and"]
private let trailingPunctuation = JSRegex("[.!?]+$")
private let quotes = JSRegex("^[\"“']|[\"”']$")
private let calledOrNamed = JSRegex("^(called|named) ", "i")
private let nameSeparators = JSRegex("[^a-z0-9]+")

// "Never mind" isn't here (it cancels a thought, not an edit), and nor are "bring that back" and "put that
// back", which mean undo after taking a part out and redo after an undo: the rules can't tell which.
// Whole requests only, as above: "take the bass back in" or "undo" inside a longer sentence isn't one of these.
private let opener = "^(?:(?:ok(?:ay)?|no|oops|wait|actually|please|sorry),? )*"
private let goBackBefore = JSRegex(opener + "(?:(?:let's |can we |can you )?(?:go|take (?:it|me|us)|get|put it) back to|back to|(?:it was|i liked it) better) (?:before|how it was before|the way it was before) (?:i |we |you )?(?:added |put in |changed |made |did )?(.+?)(?: please)?$", "i")
private let undoNamed = JSRegex(opener + "undo (?!that$|it$|this$)(?:the |that |my )?(.+?)(?: please)?$", "i")
private let undoLast = JSRegex(opener + "(?:undo(?: that| it| this)?|take (?:that|it) back|go back(?: one| a step)?|put it back(?: (?:the way|how) it was)?|scrap that|(?:it was|i liked it) better before)(?: please)?$", "i")
private let redoLast = JSRegex(opener + "(?:redo(?: that| it)?|undo the undo)(?: please)?$", "i")


/// "save this as Sunset Disco", "save it", "load disco jam", "open the lofi one", "new song", "start over",
/// and the history commands above.
public func parseSongCommand(_ transcript: String, library: LibraryView) -> SongCommand? {
    let text = trailingPunctuation.replace(apostrophes.replace(JS.trim(transcript), with: "'", all: true), with: "", all: false)
    if undoLast.test(text) { return SongCommand(.undo) }
    if redoLast.test(text) { return SongCommand(.redo) }
    if newSong.test(text) { return SongCommand(.new) }
    if let m = save.exec(text) {
        let name = cleanName(m[1] ?? "")
        return SongCommand(.save, name: name.isEmpty ? nil : name)
    }
    // "the lofi one" / "the disco song" say it's a song, so part of its name is enough; otherwise the whole name.
    // A kept song comes before a change of the same words: "go back to Before Sunrise" opens it.
    if let m = load.exec(text), let said = m[1], let name = matchingName(cleanName(said), library.saved, partial: m[2] != nil) {
        return SongCommand(.load, name: name)
    }
    // "go back to before the piano", "undo the piano".
    return (goBackBefore.exec(text)?[1] ?? undoNamed.exec(text)?[1]).map { SongCommand(.back, name: $0) }
}

private func cleanName(_ raw: String) -> String {
    songName(calledOrNamed.replace(quotes.replace(raw, with: "", all: true), with: "", all: false)) ?? ""
}

/// The kept name that was meant, newest first: one with the same meaningful words as what was said, or, when
/// `partial` ("the lofi one"), one containing them all ("Lofi sketch"). "Open the bass" finds "Bass" only.
private func matchingName(_ said: String, _ names: [String], partial: Bool) -> String? {
    func words(_ s: String) -> [String] {
        var out: [String] = []
        for w in nameSeparators.replace(JS.lowercase(s), with: " ", all: true).split(separator: " ").map(String.init)
        where !w.isEmpty && !filler.contains(w) && !out.contains(w) { out.append(w) }
        return out
    }
    let want = words(said)
    guard !want.isEmpty else { return nil }
    return names.first { name in
        let have = words(name)
        return want.allSatisfy(have.contains) && (partial || have.count == want.count)
    }
}
