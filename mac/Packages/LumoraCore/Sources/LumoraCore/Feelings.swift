// Start from a feeling: "something for a rainy Sunday" said to an empty song gives a whole loop, playing, with no
// music words needed. Each feeling is a tempo, a key, four chords and at least four parts.

import Foundation

public struct Feeling: Sendable {
    public let name: String
    /// A sentence someone might start with: shown as a hint when there's nothing yet.
    public let example: String
    let words: JSRegex
    let bpm: Double
    let key: String
    let chords: [String]
    let parts: [Track]
    /// What was made, in plain words.
    let reply: String

    /// The loop, playing.
    public var ops: [Op] {
        [Op(.setTempo, bpm: bpm), Op(.setKey, key: key), Op(.setProgression, progression: chords.map { ChordSlot(chord: $0, bars: 1) })]
            + parts.map { Op(.addTrack, track: $0) } + [Op(.play)]
    }
}

private func part(_ role: Role, _ instrument: Instrument? = nil, _ pattern: Pattern? = nil, _ change: (inout Track) -> Void = { _ in }) -> Track {
    // A percussion part is called by its instrument, as everywhere else: "the shaker".
    Track(role, id: role == .perc ? instrument?.rawValue : nil).with {
        if let instrument { $0.instrument = instrument }
        if let pattern { $0.pattern = pattern }
        change(&$0)
    }
}

/// The first feeling whose words a sentence has is the one it means, so where two could match the one that
/// should win comes first. The first two are also what's offered when there's nothing yet.
public let feelings: [Feeling] = [
    Feeling(
        name: "a rainy day", example: "something for a rainy Sunday",
        words: JSRegex("\\b(?:rain\\w*|drizzl\\w*|gr[ae]y (?:day|sky|skies|afternoon|morning)|co[sz]y|lazy sunday|coffee shop)\\b"),
        bpm: 76, key: "A minor", chords: ["Am7", "Fmaj7", "Cmaj7", "G"],
        parts: [
            part(.keys, .electricPiano, .sustained) { $0.fx.reverb = 0.45; $0.fx.chorus = 0.3 },
            part(.bass, .liveBass, .root) { $0.volume = 0.7 },
            part(.drums, .kitLive, .halftime) { $0.volume = 0.55; $0.swing = 0.3 },
            part(.pad, .pad, .sustained) { $0.volume = 0.35; $0.fx.filter = 0.5 },
        ],
        reply: "A rainy day: slow and soft, an electric piano over a warm bass"),
    Feeling(
        name: "a night drive", example: "a night drive through the city",
        words: JSRegex("\\b(?:night ?drive|driving at night|drive at night|neon|city at night|city lights|synthwave)\\b"),
        bpm: 100, key: "E minor", chords: ["Em", "C", "G", "D"],
        parts: [
            part(.drums, .kit808, .fourOnFloor) { $0.volume = 0.75 },
            part(.bass, .synthBass, .discoOctaves),
            part(.chords, .synth, .pulse) { $0.fx.chorus = 0.4; $0.fx.filter = 0.6 },
            part(.arp, .pluck, .up) { $0.fx.delay = 0.4; $0.volume = 0.5 },
            part(.pad, .pad, .sustained) { $0.volume = 0.3 },
        ],
        reply: "A night drive: steady drums, a pulsing synth and lights going by on top"),
    Feeling(
        name: "a party", example: "a party on the beach",
        words: JSRegex("\\b(?:part(?:y|ies)|danc\\w*|club\\w*|celebrat\\w*|disco ?ball|festival)\\b"),
        bpm: 122, key: "A minor", chords: ["Am", "F", "C", "G"],
        parts: [
            part(.drums, .kitDisco, .disco),
            part(.bass, .synthBass, .discoOctaves),
            part(.keys, .housePiano, .houseStabs),
            part(.perc, .clap, .backbeat) { $0.volume = 0.5 },
            part(.arp, .sparkle, .updown) { $0.volume = 0.4 },
        ],
        reply: "A party: a dance beat, a bouncing bass and piano stabs"),
    Feeling(
        name: "a sunny day", example: "a sunny morning",
        words: JSRegex("\\b(?:sunn?y|sunshine|beach\\w*|summer\\w*|happy|joy\\w*|cheerful|good mood|feel(?:ing)? good|holiday|vacation|picnic)\\b"),
        bpm: 110, key: "C major", chords: ["C", "G", "Am", "F"],
        parts: [
            part(.drums, .kitLive, .liveGroove),
            part(.bass, .liveBass, .live),
            part(.keys, .electricPiano, .offbeat),
            part(.perc, .shaker, .sixteenths) { $0.volume = 0.4 },
            part(.arp, .pluck, .up) { $0.volume = 0.4 },
        ],
        reply: "A sunny day: bright chords, a bass that bounces and a shaker"),
    Feeling(
        name: "something sad", example: "something sad and slow",
        words: JSRegex("\\b(?:sad\\w*|heartbr\\w*|broken heart|lonel\\w*|goodbye|grief|melanchol\\w*)\\b"),
        bpm: 66, key: "D minor", chords: ["Dm", "Bb", "F", "C"],
        parts: [
            part(.keys, .housePiano, .sustained) { $0.fx.reverb = 0.55 },
            part(.pad, .strings, .sustained) { $0.volume = 0.45 },
            part(.bass, .subBass, .root) { $0.volume = 0.6 },
            part(.arp, .bell, .down) { $0.volume = 0.3; $0.fx.reverb = 0.6; $0.fx.delay = 0.3 },
        ],
        reply: "Something sad: a slow piano, strings underneath, and no drums"),
    Feeling(
        name: "a lullaby", example: "a lullaby",
        words: JSRegex("\\b(?:lullab\\w*|sleep\\w*|bedtime|bed time|dreamy|drift(?:ing)? off|starry)\\b"),
        bpm: 62, key: "F major", chords: ["F", "Dm", "Bb", "C"],
        parts: [
            part(.keys, .electricPiano, .sustained) { $0.fx.reverb = 0.5; $0.volume = 0.6 },
            part(.arp, .bell, .updown) { $0.volume = 0.35; $0.fx.reverb = 0.6 },
            part(.pad, .pad, .sustained) { $0.volume = 0.4; $0.fx.filter = 0.45 },
            part(.bass, .subBass, .root) { $0.volume = 0.5 },
        ],
        reply: "A lullaby: very slow, soft bells over a warm pad"),
    Feeling(
        name: "something calm", example: "something calm to relax to",
        words: JSRegex("\\b(?:calm\\w*|relax\\w*|peace\\w*|chill\\w*|mellow|meditat\\w*|spa|yoga|gentle|sooth\\w*|unwind)\\b"),
        bpm: 72, key: "C major", chords: ["Cmaj7", "Am7", "Fmaj7", "G"],
        parts: [
            part(.pad, .pad, .sustained) { $0.fx.reverb = 0.5 },
            part(.keys, .electricPiano, .sustained) { $0.volume = 0.55; $0.fx.chorus = 0.3 },
            part(.bass, .liveBass, .root) { $0.volume = 0.6 },
            part(.arp, .pluck, .updown) { $0.volume = 0.3; $0.fx.delay = 0.35 },
            part(.drums, .kitLive, .halftime) { $0.volume = 0.4 },
        ],
        reply: "Something calm: long soft chords, a few plucked notes and a slow beat"),
    Feeling(
        name: "something epic", example: "something epic, like a movie",
        words: JSRegex("\\b(?:epic|cinematic|hero\\w*|adventur\\w*|triumph\\w*|victor\\w*|soaring)\\b"),
        bpm: 96, key: "D minor", chords: ["Dm", "Bb", "F", "C"],
        parts: [
            part(.pad, .strings, .pulse),
            part(.chords, .brass, .sustained) { $0.volume = 0.5 },
            part(.bass, .subBass, .root),
            part(.drums, .kitLive, .halftime) { $0.fx.reverb = 0.4 },
            part(.arp, .pluck, .up) { $0.volume = 0.4 },
        ],
        reply: "Something epic: driving strings, brass and big slow drums"),
    Feeling(
        name: "a workout", example: "something for a workout",
        words: JSRegex("\\b(?:work ?out|gym|jog\\w*|angry|anger|aggressive|intense|furious|rage|adrenaline)\\b"),
        bpm: 138, key: "E minor", chords: ["Em", "G", "D", "C"],
        parts: [
            part(.drums, .kit909, .fourOnFloor),
            part(.bass, .acidBass, .syncopated) { $0.fx.distortion = 0.35 },
            part(.chords, .synth, .stabs) { $0.fx.distortion = 0.25 },
            part(.arp, .synth, .up) { $0.volume = 0.45 },
            part(.perc, .openHat, .offbeats) { $0.volume = 0.45 },
        ],
        reply: "A workout: fast, a hard kick and a bass with some bite"),
    Feeling(
        name: "something romantic", example: "something romantic for dinner",
        words: JSRegex("\\b(?:romantic|romance|love song|date night|candle\\w*|wedding|slow dance|valentine\\w*|tender)\\b"),
        bpm: 84, key: "G major", chords: ["Gmaj7", "Em7", "Cmaj7", "D"],
        parts: [
            part(.keys, .electricPiano, .sustained) { $0.fx.chorus = 0.35; $0.fx.reverb = 0.35 },
            part(.bass, .liveBass, .walking) { $0.volume = 0.65 },
            part(.drums, .kitLive, .liveGroove) { $0.volume = 0.5; $0.swing = 0.25 },
            part(.pad, .strings, .sustained) { $0.volume = 0.4 },
        ],
        reply: "Something romantic: warm keys, a walking bass and soft strings"),
    Feeling(
        name: "something spooky", example: "something spooky",
        words: JSRegex("\\b(?:spook\\w*|scar(?:y|ier)|creep\\w*|haunt\\w*|halloween|ghost\\w*|myster\\w*|eerie|horror|suspens\\w*)\\b"),
        bpm: 88, key: "C minor", chords: ["Cm", "Ab", "Fm", "G"],
        parts: [
            part(.pad, .organ, .sustained) { $0.fx.reverb = 0.6; $0.fx.filter = 0.5 },
            part(.arp, .bell, .random) { $0.volume = 0.4; $0.fx.delay = 0.45 },
            part(.bass, .subBass, .root),
            part(.drums, .kit808, .halftime) { $0.volume = 0.55 },
        ],
        reply: "Something spooky: a low organ, bells that wander and a slow heavy beat"),
    Feeling(
        name: "old memories", example: "something that feels like old memories",
        words: JSRegex("\\b(?:nostalg\\w*|memor(?:y|ies)|old days|childhood|bittersweet|looking back|home ?sick|wistful)\\b"),
        bpm: 86, key: "G major", chords: ["G", "D", "Em", "C"],
        parts: [
            part(.keys, .housePiano, .syncopated) { $0.fx.reverb = 0.4 },
            part(.bass, .liveBass, .root) { $0.volume = 0.65 },
            part(.drums, .kitLive, .liveGroove) { $0.volume = 0.55 },
            part(.pad, .strings, .sustained) { $0.volume = 0.4 },
            part(.arp, .pluck, .down) { $0.volume = 0.3; $0.fx.delay = 0.3 },
        ],
        reply: "Old memories: a piano that leans forward, strings behind it"),
]

// Words that say nothing about what to make: with a feeling's own words, they're all a start may hold.
private let filler: Set<String> = [
    "something", "anything", "for", "a", "an", "the", "to", "music", "song", "tune", "loop", "track", "make", "me", "give", "i", "m", "im", "we",
    "want", "need", "would", "like", "it", "its", "should", "feel", "feels", "feeling", "that", "this", "some", "please", "my", "our", "on",
    "in", "of", "through", "and", "is", "be", "s", "let", "us", "lets", "how", "about", "today", "tonight", "morning", "afternoon", "evening", "night",
    "day", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "weekend", "city", "dinner", "movie", "film", "trailer",
    "baby", "kids", "really", "very", "kind", "bit", "little", "slow", "soft", "quiet", "big", "old", "times", "mood",
]

/// The loop a sentence asks for by feeling, when there's nothing yet: "something for a rainy Sunday". Nil once
/// the song has parts (then a feeling is a change to it), and nil when the sentence holds anything more than
/// the feeling: "not sad", "a sad piano", "a film score with timpani" and "I love this" are Claude's to read.
public func parseFeeling(_ transcript: String, song: Song) -> Intent? {
    guard song.tracks.isEmpty else { return nil }
    let text = normalized(transcript)
    guard let feeling = feelings.first(where: { $0.words.test(text) }) else { return nil }
    let rest = feelings.reduce(text) { $1.words.replace($0, with: " ", all: true) }
    guard rest.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).allSatisfy({ filler.contains(String($0)) }) else { return nil }
    return Intent(reply: "\(feeling.reply). Say what to change", ops: feeling.ops)
}
