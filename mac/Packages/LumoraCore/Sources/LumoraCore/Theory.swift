// Notes, chords, keys and voicings (src/song/theory.ts). Pure functions, no audio.

import Foundation

private let sharpNames = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
private let flatNames = ["C", "Db", "D", "Eb", "E", "F", "Gb", "G", "Ab", "A", "Bb", "B"]
private let letterPitchClass: [String: Int] = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11]

/// n modulo m, always in 0..<m (for positive m), as the web app's mod().
public func mod(_ n: Int, _ m: Int) -> Int { ((n % m) + m) % m }

/// "C3" for 48.
public func midiName(_ midi: Int) -> String {
    "\(sharpNames[mod(midi, 12)])\(Int((Double(midi) / 12).rounded(.down)) - 1)"
}

public func pitchClassName(_ pc: Int) -> String { sharpNames[mod(pc, 12)] }

public func midiToHz(_ midi: Double) -> Double { 440 * pow(2, (midi - 69) / 12) }

public func hzToMidi(_ hz: Double) -> Double { 69 + 12 * log2(hz / 440) }

private let pitchClassPattern = JSRegex("^([A-Ga-g])([#b♯♭]?)$")

/// "C#", "Db", "Bb" -> pitch class. Nil if not a note name.
public func parsePitchClass(_ name: String) -> Int? {
    guard let m = pitchClassPattern.exec(JS.trim(name)), let letter = m[1] else { return nil }
    let base = letterPitchClass[letter.uppercased()]!
    let acc = switch m[2] ?? "" {
    case "#", "♯": 1
    case "b", "♭": -1
    default: 0
    }
    return mod(base + acc, 12)
}

// Longest suffixes first so "maj7" wins over "m".
private let chordQualities: [(suffix: String, intervals: [Int])] = [
    ("maj13", [0, 4, 7, 11, 14, 21]),
    ("maj11", [0, 4, 7, 11, 14, 17]),
    ("maj9", [0, 4, 7, 11, 14]),
    ("maj7", [0, 4, 7, 11]),
    ("madd9", [0, 3, 7, 14]),
    ("m7b5", [0, 3, 6, 10]),
    ("dim7", [0, 3, 6, 9]),
    ("sus2", [0, 2, 7]),
    ("sus4", [0, 5, 7]),
    ("add9", [0, 4, 7, 14]),
    ("7sus4", [0, 5, 7, 10]),
    ("m13", [0, 3, 7, 10, 14, 21]),
    ("m11", [0, 3, 7, 10, 14, 17]),
    ("m9", [0, 3, 7, 10, 14]),
    ("m7", [0, 3, 7, 10]),
    ("m6", [0, 3, 7, 9]),
    ("M7", [0, 4, 7, 11]),
    ("dim", [0, 3, 6]),
    ("aug", [0, 4, 8]),
    ("sus", [0, 5, 7]),
    ("min", [0, 3, 7]),
    ("maj", [0, 4, 7]),
    ("13", [0, 4, 7, 10, 14, 21]),
    ("11", [0, 4, 7, 10, 14, 17]),
    ("9", [0, 4, 7, 10, 14]),
    ("7", [0, 4, 7, 10]),
    ("6", [0, 4, 7, 9]),
    ("5", [0, 7]),
    ("m", [0, 3, 7]),
    ("-", [0, 3, 7]),
    ("+", [0, 4, 8]),
    ("°", [0, 3, 6]),
    ("", [0, 4, 7]),
]

public struct Chord: Codable, Equatable, Hashable, Sendable {
    public var symbol: String
    public var root: Int // pitch class
    public var rootName: String // the root as written: "Eb", "F#"
    public var quality: String // the suffix as written: "m7", "maj7", ""
    public var intervals: [Int]
    public var bass: Int // pitch class of the lowest note (differs from root for slash chords)
    public var slash: Bool // written with a bass note: "C/E"
}

private let chordPattern = JSRegex("^([A-G][#b♯♭]?)([^/]*)(?:\\/([A-G][#b♯♭]?))?$")
private let anySpace = JSRegex("\\s+")

/// Parses "Dm7", "Fmaj7", "G", "C/E", "Bbsus2". Nil for anything it doesn't understand.
public func parseChord(_ symbol: String) -> Chord? {
    let s = anySpace.replace(JS.trim(symbol), with: "", all: true)
    guard let m = chordPattern.exec(s), let rootName = m[1], let root = parsePitchClass(rootName) else { return nil }
    guard let quality = chordQualities.first(where: { $0.suffix == (m[2] ?? "") }) else { return nil }
    let bass = m[3].map(parsePitchClass) ?? root
    guard let bass else { return nil }
    return Chord(symbol: s, root: root, rootName: rootName, quality: quality.suffix, intervals: quality.intervals, bass: bass, slash: m[3] != nil)
}

private let flatMajors: Set<Int> = [5, 10, 3, 8, 1, 6] // F Bb Eb Ab Db Gb

/// A key's mode. Its raw value is the word the web app writes ("minor"), so a `Key`'s JSON is unchanged.
public enum Mode: String, Codable, CaseIterable, Sendable {
    case major, minor, dorian, mixolydian, phrygian, lydian

    /// The scale, in semitones above the tonic.
    public var scale: [Int] {
        switch self {
        case .major: [0, 2, 4, 5, 7, 9, 11]
        case .minor: [0, 2, 3, 5, 7, 8, 10]
        case .dorian: [0, 2, 3, 5, 7, 9, 10]
        case .mixolydian: [0, 2, 4, 5, 7, 9, 10]
        case .phrygian: [0, 1, 3, 5, 7, 8, 10]
        case .lydian: [0, 2, 4, 6, 7, 9, 11]
        }
    }

    /// How far the tonic sits above the major key that shares its notes.
    var offsetFromRelativeMajor: Int {
        switch self {
        case .major: 0
        case .minor: 9
        case .dorian: 2
        case .phrygian: 4
        case .lydian: 5
        case .mixolydian: 7
        }
    }
}

/// The modes from darkest to brightest: each step raises one note of the scale.
public let modesByBrightness: [Mode] = [.phrygian, .minor, .dorian, .mixolydian, .major, .lydian]

/// The key on the same note, `steps` modes brighter (darker when negative); nil when there's none further.
public func keyName(_ key: Key, brighterBy steps: Int) -> String? {
    guard let now = modesByBrightness.firstIndex(of: key.mode), modesByBrightness.indices.contains(now + steps), steps != 0 else { return nil }
    return "\(spellPitchClass(key.tonic, in: key)) \(modesByBrightness[now + steps].rawValue)"
}

/// A key, as parseKey reads it. Its fields are constants so the scale always is the mode's.
public struct Key: Encodable, Equatable, Hashable, Sendable {
    public let tonic: Int
    public let mode: Mode
    /// The mode's scale, kept on the key because the web app's Key carries it (and so does its JSON).
    public let scale: [Int]
    /// Spell notes with flats or sharps: as the tonic was written ("Eb", "F#"), else by the key signature.
    public let flats: Bool

    public init(tonic: Int, mode: Mode, flats: Bool) {
        self.tonic = tonic
        self.mode = mode
        self.scale = mode.scale
        self.flats = flats
    }
}

private let keyPattern = JSRegex("^\\s*([A-Ga-g][#b♯♭]?)\\s*(m(?![a-z])|[a-z]+)?")

/// "D minor", "F# major", "Eb dorian", "Am". C minor when unreadable. The mode word is read in lower case
/// only, so "D Minor" is D major, as in the web app.
public func parseKey(_ text: String) -> Key {
    guard let m = keyPattern.exec(text), let tonicName = m[1], let tonic = parsePitchClass(tonicName) else {
        return Key(tonic: 0, mode: .minor, flats: true)
    }
    let word = JS.lowercase(m[2] ?? "major")
    let mode: Mode = word == "m" || word == "min" ? .minor : word == "maj" ? .major : Mode(rawValue: word) ?? .major
    let acc = JS.replaceFirst(JS.replaceFirst(JS.slice(tonicName, 1), "♯", "#"), "♭", "b")
    let flats = acc == "b" || (acc.isEmpty && flatMajors.contains(mod(tonic - mode.offsetFromRelativeMajor, 12)))
    return Key(tonic: tonic, mode: mode, flats: flats)
}

/// Chord pitch classes as MIDI notes in root position, starting at the given octave.
public func chordNotes(_ chord: Chord, octave: Int) -> [Int] {
    let base = 12 * (octave + 1) + chord.root
    return chord.intervals.map { base + $0 }
}

/// Close voicing near `center` that moves as little as possible from `previous`. Tries every inversion in the
/// two octaves around center and keeps the one with the least total movement (or, with no previous chord, the
/// one whose middle sits closest to center).
public func voiceChord(_ chord: Chord, center: Int, previous: [Int]?) -> [Int] {
    var pcs: [Int] = []
    for i in chord.intervals {
        let pc = mod(chord.root + i, 12)
        if !pcs.contains(pc) { pcs.append(pc) }
    }
    // Keep four voices at most: drop the fifth first, then upper extensions.
    let fifth = mod(chord.root + 7, 12)
    while pcs.count > 4 {
        let drop = pcs.contains(fifth) && pcs.firstIndex(of: fifth) != 0 ? fifth : pcs[pcs.count - 1]
        pcs.remove(at: pcs.firstIndex(of: drop)!)
    }
    var candidates: [[Int]] = []
    for start in (center - 12)...(center + 6) where pcs.contains(mod(start, 12)) {
        var voicing = [start]
        var n = start + 1
        while voicing.count < pcs.count {
            if pcs.contains(mod(n, 12)), !voicing.contains(where: { mod($0, 12) == mod(n, 12) }) { voicing.append(n) }
            n += 1
        }
        candidates.append(voicing)
    }
    func score(_ v: [Int]) -> Double {
        if let previous, !previous.isEmpty {
            let a = v.sorted()
            let b = previous.sorted()
            var total = 0.0
            for i in a.indices { total += Double(abs(a[i] - b[min(i, b.count - 1)])) }
            return total + abs(average(v) - Double(center)) * 0.25
        }
        return abs(average(v) - Double(center))
    }
    let best = stableSorted(candidates, by: score).first
    return best ?? chordNotes(chord, octave: Int((Double(center) / 12).rounded(.down)) - 1)
}

private func average(_ xs: [Int]) -> Double { Double(xs.reduce(0, +)) / Double(xs.count) }

/// Sorted by a key, keeping the original order of equal keys (JavaScript's sort is stable).
func stableSorted<T>(_ xs: [T], by key: (T) -> Double) -> [T] {
    xs.enumerated().map { (key: key($0.element), index: $0.offset, value: $0.element) }
        .sorted { $0.key != $1.key ? $0.key < $1.key : $0.index < $1.index }
        .map(\.value)
}

// MARK: - moving chords to another key

/// A pitch class named the way the key writes it: Bb in F major or G minor, A# in B major, F# in G minor.
public func spellPitchClass(_ pc: Int, in key: Key) -> String {
    let n = mod(pc, 12)
    // The leading tone is a raised note: F# in G minor, not Gb.
    if n == mod(key.tonic - 1, 12) { return sharpNames[n] }
    return (key.flats ? flatNames : sharpNames)[n]
}

/// A key's name, spelled as it was written: "F# major" stays F#, "eb minor" becomes "Eb minor".
public func keyName(_ key: Key) -> String { "\(spellPitchClass(key.tonic, in: key)) \(key.mode.rawValue)" }

private func notes(of key: Key) -> Set<Int> { Set(key.scale.map { mod(key.tonic + $0, 12) }) }

private enum KeyChange { case sameNotes, modeChange, transpose }

/// How a key change treats chords, which depends only on the two keys: keys sharing their notes keep the
/// chords; major to minor or back gives the key's own chords the new key's quality; anything else transposes.
private func keyChange(from: Key, to: Key) -> KeyChange {
    if notes(of: from) == notes(of: to) { return .sameNotes }
    let majorMinor = [from.mode, to.mode].allSatisfy { $0 == .major || $0 == .minor }
    return from.mode != to.mode && majorMinor ? .modeChange : .transpose
}

// The chord a key builds on each degree, as a chord-symbol suffix.
private let triads: [String: String] = ["4,7": "", "3,7": "m", "3,6": "dim", "4,8": "aug"]
private let sevenths: [String: String] = ["4,7,11": "maj7", "4,7,10": "7", "3,7,10": "m7", "3,6,10": "m7b5", "3,6,9": "dim7"]
// Other spellings of the same plain chords, so "Dmin" counts as the key's Dm.
private let sameAs: [String: String] = ["min": "m", "-": "m", "maj": "", "°": "dim", "M7": "maj7", "+": "aug"]

private func diatonicSuffix(_ key: Key, degree: Int, seventh: Bool) -> String? {
    func step(_ n: Int) -> Int { mod(key.scale[(degree + n) % 7] - key.scale[degree], 12) }
    let triad = "\(step(2)),\(step(4))"
    return seventh ? sevenths["\(triad),\(step(6))"] : triads[triad]
}

/// The key's own chord on a degree of its scale (0 is the tonic's): "Dm", "Bb", "Edim".
public func diatonicChord(_ key: Key, degree: Int) -> String {
    let at = mod(degree, 7)
    return "\(spellPitchClass(key.tonic + key.scale[at], in: key))\(diatonicSuffix(key, degree: at, seventh: false) ?? "")"
}

private let plainer: [String: String] = [
    "maj13": "maj7", "maj11": "maj7", "maj9": "maj7", "maj7": "", "M7": "", "m13": "m7", "m11": "m7", "m9": "m7", "m7": "m",
    "13": "7", "11": "7", "9": "7", "7": "", "m7b5": "dim", "dim7": "dim", "madd9": "m", "add9": "", "6": "", "m6": "m",
]
private let richerSevenths: [String: String] = ["maj7": "maj9", "M7": "maj9", "m7": "m9", "7": "9"]

/// A chord one step richer (a plain chord gains its seventh, the key's own when it belongs to the key; a
/// seventh gains its ninth, when the key has that note) or one step plainer. One that has no such step stays as written.
public func chordSymbol(_ symbol: String, richer: Bool, in key: Key) -> String {
    guard let chord = parseChord(symbol) else { return symbol }
    let quality: String
    if !richer {
        guard let less = plainer[chord.quality] else { return chord.symbol }
        quality = less
    } else if let more = richerSevenths[chord.quality] {
        // The ninth only when the key has it: Em7 in C major stays, where Em9 would bring an F sharp.
        guard key.scale.contains(mod(chord.root + 2 - key.tonic, 12)) else { return chord.symbol }
        quality = more
    } else {
        let plain = sameAs[chord.quality] ?? chord.quality
        let degree = key.scale.firstIndex(of: mod(chord.root - key.tonic, 12))
        let own = degree.flatMap { diatonicSuffix(key, degree: $0, seventh: false) == plain ? diatonicSuffix(key, degree: $0, seventh: true) : nil }
        // A major chord from outside the key takes whichever seventh the key has; with neither, the major one.
        let inKey = { (above: Int) in key.scale.contains(mod(chord.root + above - key.tonic, 12)) }
        let borrowed = ["": inKey(10) && !inKey(11) ? "7" : "maj7", "m": "m7", "dim": "m7b5"][plain]
        guard let seventh = own ?? borrowed else { return chord.symbol }
        quality = seventh
    }
    // The bass of a slash chord stays as it was written.
    let bass = chord.slash ? chord.symbol.split(separator: "/").last.map { "/\($0)" } ?? "" : ""
    return "\(chord.rootName)\(quality)\(bass)"
}

/// Moves chord symbols from one key to another. In a mode change, a chord that belongs to the old key becomes
/// the new key's chord on the same degree (Dm7 in D minor is Dmaj7 in D major); borrowed chords, and the
/// major V going into a minor key, keep their quality and move by the tonics.
public func chordMover(from: Key, to: Key) -> (String) -> String {
    let change = keyChange(from: from, to: to)
    let shift = to.tonic - from.tonic
    return { symbol in
        guard let chord = parseChord(symbol) else { return symbol }
        if change == .sameNotes { return chord.symbol }
        let plain = sameAs[chord.quality] ?? chord.quality
        let seventh = chord.intervals.count > 3
        let degree = change == .modeChange ? (from.scale.firstIndex(of: mod(chord.root - from.tonic, 12)) ?? -1) : -1
        let majorFive = to.mode == .minor && degree == 4 && (plain == "" || plain == "7")
        let belongs = degree >= 0 && !majorFive && diatonicSuffix(from, degree: degree, seventh: seventh) == plain
        // A chord that doesn't move stays exactly as written (G/B, C major to C minor).
        if !belongs, mod(shift, 12) == 0 { return chord.symbol }

        // A chord of the key moves its notes by scale degree; any other moves them all by the same distance.
        func move(_ pc: Int) -> Int {
            let d = belongs ? (from.scale.firstIndex(of: mod(pc - from.tonic, 12)) ?? -1) : -1
            return d < 0 ? pc + shift : to.tonic + to.scale[d]
        }
        let quality = belongs ? (diatonicSuffix(to, degree: degree, seventh: seventh) ?? chord.quality) : chord.quality
        let bass = chord.slash ? "/\(spellPitchClass(move(chord.bass), in: to))" : ""
        return "\(spellPitchClass(move(chord.root), in: to))\(quality)\(bass)"
    }
}
