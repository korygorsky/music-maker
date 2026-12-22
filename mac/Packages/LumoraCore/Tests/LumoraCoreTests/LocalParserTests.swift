// Ported from src/intent/localParser.test.ts.

import Foundation
import Testing
@testable import LumoraCore

private let noLibrary = LibraryView(current: "Draft", saved: [])

private struct Replay {
    var song = Song.empty()
    var replies: [String] = []
    var record: RecordRequest?

    func track(_ role: Role) -> Track? { song.tracks.first { $0.role == role } }
}

/// Replays utterances through the parser and applyOps, like the app does.
private func session(_ lines: [String], takes: [MelodyTake] = []) -> Replay {
    var out = Replay()
    var lastTrackId: String?
    for line in lines {
        let intent = parseLocally(line, song: out.song, context: LocalContext(takes: takes, lastTrackId: lastTrackId, library: noLibrary))
        let result = applyOps(out.song, intent.ops, takes: takes)
        out.song = result.song
        out.record = result.record ?? out.record
        lastTrackId = intent.ops.compactMap { $0.track?.id }.filter { !$0.isEmpty }.last ?? lastTrackId
        out.replies.append(intent.reply)
    }
    return out
}

private let video = [
    "We're producing a music track using only our voice. We want some chords.",
    "We want them to be kind of disco-y.",
    "D minor 7, 2 bars, into F major 7, into G. Synth.",
    "Can you change it to more like an organ sound, but like with a Leslie and a kind of phaser on it",
    "Yeah, that's sick. Let's bring in a bass line.",
    "Make the bassline more live.",
    "All right, how about like a housey piano, classic kind of house piano sound",
    "Nice. That's sick.",
    "Arpeggiator type thing, like a kind of sparkling on top of everything",
    "Perfect. Bring in a tambourine.",
    "I want to put in a lead line. I'll sing it to you.",
]

@Suite("extractProgression")
struct ExtractProgressionTests {
    @Test(arguments: [
        ("D minor 7, 2 bars, into F major 7, into G", ["Dm7:2", "Fmaj7:1", "G:1"]),
        ("Dm7 two bars into Fmaj7 into G", ["Dm7:2", "Fmaj7:1", "G:1"]),
        ("play A minor then F then C then G", ["Am:1", "F:1", "C:1", "G:1"]),
        ("B flat major seven into E flat", ["Bbmaj7:1", "Eb:1"]),
        ("C sharp minor for 4 bars then A", ["C#m:4", "A:1"]),
    ])
    func reads(_ c: (line: String, expected: [String])) {
        #expect(extractProgression(c.line)?.map { "\($0.chord):\($0.bars)" } == c.expected)
    }

    @Test func ignoresSentencesThatArentAboutChords() {
        #expect(extractProgression("A bass line please") == nil)
        #expect(extractProgression("Bring in a tambourine") == nil)
    }
}

@Suite("The session from the video, offline")
struct VideoSessionTests {
    @Test func buildsTheSameArrangementTheyBuilt() throws {
        let s = session(video)
        #expect(s.song.style == "disco")
        #expect(s.song.bpm == 122)
        #expect(s.song.key == "D minor")
        #expect(s.song.progression == [ChordSlot(chord: "Dm7", bars: 2), ChordSlot(chord: "Fmaj7", bars: 1), ChordSlot(chord: "G", bars: 1)])
        let chords = try #require(s.track(.chords))
        #expect(chords.instrument == .organ)
        #expect(chords.fx.leslie > 0.5)
        #expect(chords.fx.phaser > 0.3)
        #expect(s.track(.bass)?.instrument == .liveBass && s.track(.bass)?.pattern == .live)
        #expect(s.track(.keys)?.instrument == .housePiano)
        #expect(s.track(.arp)?.instrument == .sparkle)
        #expect(s.track(.perc)?.instrument == .tambourine)
        #expect(s.record == RecordRequest(trackId: "lead", bars: 4))
    }

    @Test func makesNoChangesForReactions() {
        let before = session(Array(video.prefix(7)))
        let after = session(Array(video.prefix(7)) + ["Nice. That's sick."])
        #expect(after.song == before.song)
    }

    @Test func goesLiveDrumsThenHandsTheSungLineToAFemaleVocal() throws {
        let sung = take("take1", notes: [MelodyNote(step: 0, len: 4, midi: 55, velocity: 0.8)], lyrics: "that's inside there's a secret of getting on the moon")
        let s = session(video + ["Go live drums", "Change it to like a female vocal"], takes: [sung])
        #expect(s.track(.drums)?.instrument == .kitLive && s.track(.drums)?.pattern == .liveGroove)
        let vocal = try #require(s.track(.vocal))
        #expect(vocal.instrument == .femaleVocal && vocal.melodyId == "take1" && vocal.transpose == 12)
        #expect(vocal.sungLyrics(takes: [sung])?.contains("secret") == true)
    }
}

@Suite("Other requests")
struct OtherRequestTests {
    @Test func changesTempoAndRemovesTracks() {
        let song = session(["Bring in some drums", "Make it 128 bpm", "Kill the drums"]).song
        #expect(song.bpm == 128)
        #expect(song.tracks.isEmpty)
    }

    @Test func addsEffectsToTheTrackYouName() {
        let s = session(["Bring in a bass line", "Some chords please", "put a lot of distortion on the bass"])
        #expect(s.track(.bass)!.fx.distortion > 0.3)
        #expect(s.track(.chords)!.fx.distortion == 0)
    }
}

@Suite("Song commands, offline")
struct SongCommandTests {
    let library = LibraryView(current: "Draft", saved: ["Disco jam", "Night Drive", "Lofi sketch", "Bass song", "Drum jam", "Chorus idea", "Piano thing"])
    func parse(_ line: String) -> Intent { parseLocally(line, song: .empty(), context: LocalContext(takes: [], lastTrackId: nil, library: library)) }
    func command(_ line: String) -> SongCommand? { parse(line).songCommand }

    @Test func savesUnderTheNameGivenWithoutReadingTheNameAsARequest() {
        let saved = parse("Save this as disco jam")
        #expect(saved.ops.isEmpty)
        #expect(saved.songCommand == SongCommand(.save, name: "disco jam"))
        #expect(command("save it") == SongCommand(.save, name: nil))
    }

    @Test func opensTheKeptSongThatMatches() {
        #expect(command("load disco jam") == SongCommand(.load, name: "Disco jam"))
        #expect(command("open the lofi one") == SongCommand(.load, name: "Lofi sketch"))
        #expect(command("go back to night drive") == SongCommand(.load, name: "Night Drive"))
        #expect(command("open the drum jam song") == SongCommand(.load, name: "Drum jam"))
    }

    @Test func startsANewSong() {
        #expect(command("let's start from scratch") == SongCommand(.new, name: nil))
        #expect(command("New song.") == SongCommand(.new, name: nil))
    }

    @Test(arguments: [
        "open up the filter on the bass",
        "open it up",
        "open up the bass",
        "open up the piano",
        "OK open the bass",
        "go back to the chorus",
        "start over with the drums",
        "don't save it",
        "bring in a disco bassline",
    ])
    func neverMistakesAMusicRequestForASongCommand(_ line: String) {
        #expect(command(line) == nil)
    }
}

private func baseSong() -> Song { session(["we want some disco chords", "add a bassline"]).song }

private func parse(_ line: String, _ song: Song = baseSong()) -> Intent {
    parseLocally(line, song: song, context: LocalContext(takes: [], lastTrackId: nil, library: noLibrary))
}

private func recordsOn(_ line: String) -> String? {
    parse(line).ops.first { $0.action == .recordMelody }?.trackId
}

private func roles(_ line: String) -> [String] {
    parse(line).ops.flatMap { o -> [String] in
        if let t = o.track { return ["\(o.action.rawValue):\(t.role.rawValue)"] }
        return o.action == .removeTrack ? ["remove:\(o.trackId ?? "null")"] : []
    }
}

@Suite("Singing a part")
struct SingingTests {
    @Test(arguments: [
        ("let me sing the bassline", Role.bass),
        ("I'll hum a line for the strings", .pad),
        ("let me sing the piano part", .keys),
        ("I'll sing it to you", .lead),
        ("let me hum the drums", .lead), // drums can't play a sung line
    ])
    func recordsOntoThePart(_ c: (line: String, role: Role)) {
        let s = session(["we want some disco chords", c.line])
        #expect(s.song.tracks.first { $0.id == s.record?.trackId }?.role == c.role)
        // Only the part sung for is added: naming the strings doesn't also add a strings chords track.
        #expect(s.song.tracks.map(\.role.rawValue).sorted() == Set(["chords", c.role.rawValue]).sorted())
    }

    @Test func keepsTheRestOfARequestThatAlsoAsksToSing() {
        let faster = session(["we want some disco chords", "make it faster and let me sing"])
        #expect(faster.song.bpm > Song.empty().bpm)
        #expect(faster.record != nil)
        let chords = session(["play D minor 7 into F major 7 into G and I'll hum a melody"])
        #expect(chords.song.progression.map(\.chord) == ["Dm7", "Fmaj7", "G"])
        #expect(chords.song.key == "D minor")
        #expect(chords.record != nil)
    }

    // The base song has chords and a bass; a part that isn't there is added under its role's name.
    @Test(arguments: [
        ("make the melody louder", nil),
        ("more reverb on the melody", nil),
        ("add a record scratch", nil),
        ("record", "lead"),
        ("let me record", "lead"),
        ("hit record", "lead"),
        ("can i record now", "lead"),
        ("record this", "lead"),
        ("record another take", "lead"),
        ("let me try singing", "lead"),
        ("record a melody", "lead"),
        ("sing a harmony", "lead"),
        ("I'm singing the bassline", "bass"),
        ("record bass", "bass"),
        ("sing it on the bass", "bass"),
        ("record me on the bass", "bass"),
        ("sing a line on the bass", "bass"),
        ("sing a melody for the bass", "bass"),
        ("sing something for the bass", "bass"),
        ("sing a bit of bass", "bass"),
        ("let me sing a melody for the strings", "pad"),
        ("hum the string part", "pad"),
        ("hum a riff on the keys", "keys"),
        // Sung over, along with or to a part: that part is the backing, not what's sung for.
        ("let me sing a melody over the bass", "lead"),
        ("record over the chords", "lead"),
        ("let me sing along to the bass", "lead"),
        ("sing to the bass", "lead"),
        ("i want to hum along with the strings", "lead"),
        ("let me sing the lead and add a bass line", "lead"),
        ("let me hum the drums", "lead"), // drums can't play a sung line
        ("sing a tambourine part", "lead"),
        ("sing the bass louder", "bass"),
        ("hum the bass with lots of delay", "bass"),
        ("can i sing a bass line over the drums", "bass"),
        ("let me sing over the drum beat", "lead"),
        ("hum the drum beat", "lead"),
        ("sing a counter melody to the bass", "lead"),
        ("sing a little melody on the piano", "keys"),
        ("sing the melody really loud on the bass", "bass"),
        ("sing a melody on the chords", "lead"),
        ("let me sing on the chords", "lead"),
        ("sing a melody on top of the bass", "lead"),
        ("record my own voice", "lead"),
        ("start recording", "lead"),
        ("record another take on the bass", "bass"),
        ("it's stuck like a broken record", nil),
        ("add vinyl crackle like an old record", nil),
        ("turn off record", nil),
        ("add a beat and record scratch", nil),
        ("i wanna record", "lead"),
        ("we're gonna record now", "lead"),
        ("can you record me", "lead"),
        ("i wanna record the bass", "bass"),
        ("hum a line on the synth", "chords"),
        ("sing it on the organ", "chords"),
        ("sing without the bass", "lead"),
        ("sing it instead of the bass", "lead"),
        ("sing louder than the bass", "lead"),
    ] as [(String, String?)])
    func recordsOnThePart(_ c: (line: String, part: String?)) {
        #expect(recordsOn(c.line) == c.part)
    }

    @Test func keepsTheOtherPartsASingRequestNamesAndAddsNoneItOnlyMentions() {
        #expect(roles("I'll hum a melody and add drums").contains("add_track:drums"))
        #expect(roles("let me sing a melody, and bring in some drums").contains("add_track:drums"))
        #expect(roles("let me sing the drums part and cut the bass") == ["remove:bass", "add_track:lead"])
        #expect(roles("let me sing a melody for the strings") == ["add_track:pad"])
        #expect(roles("i want to hum along with the strings") == ["add_track:lead"])
        #expect(roles("hum a riff on the keys") == ["add_track:keys"])
        #expect(roles("can i sing a bass line over the drums") == [])
        #expect(roles("let me sing over the drum beat") == ["add_track:lead"])
        #expect(roles("hum the drum beat") == ["add_track:lead"])
        #expect(roles("sing a counter melody to the bass") == ["add_track:lead"])
        #expect(roles("sing a little melody on the piano") == ["add_track:keys"])
        // "Really" isn't "real": the bass keeps its sound.
        #expect(roles("sing the melody really loud on the bass") == [])
    }

    @Test(arguments: [
        ("let me sing the bass and make it louder", Role.bass),
        ("let me sing a lead and make it louder", .lead),
        ("let me sing the keys and add reverb", .keys),
        ("hum the arp with lots of delay", .arp),
        ("let me sing the drums and make them louder", .lead),
        ("sing the bass louder", .bass),
        ("hum the bass with lots of delay", .bass),
        ("sing a harmony and make it louder", .lead),
    ])
    func putsTheEffectOnThePart(_ c: (line: String, role: Role)) {
        #expect(parse(c.line).ops.compactMap { $0.track?.role } == [c.role])
    }

    @Test func putsTheEffectOnThePartSungForEvenWhenTheSongHasALead() {
        var withLead = baseSong()
        withLead.tracks.append(Track(.lead))
        #expect(parse("sing a melody for the strings and make it louder", withLead).ops.compactMap { $0.track?.role } == [.pad])
    }

    @Test func saysWhenAPartCantPlayASungLine() {
        #expect(parse("let me hum the drums").reply.lowercased().contains("drums can't play a sung line, so sing it on the lead"))
        #expect(parse("I'll hum a line for the strings").reply.lowercased().contains("sing the strings on the next bar"))
    }
}

@Suite("Asking for a groove or a key")
struct GrooveAndKeyTests {
    @Test(arguments: [
        ("four on the floor", Pattern.fourOnFloor),
        ("give me a four on the floor kick", .fourOnFloor),
        ("four on the flour", .fourOnFloor), // as speech recognition sometimes hears it
        ("switch to a breakbeat", .breakbeat),
        ("half time drums", .halftime),
    ])
    func putsTheDrumsOn(_ c: (line: String, pattern: Pattern)) {
        #expect(session(["we want some disco chords", "add some live drums", c.line]).track(.drums)?.pattern == c.pattern)
    }

    @Test func readsChordsJoinedByToAsChordsNotAKeyChange() {
        #expect(session(["play D minor 7 two bars to F major 7 to G"]).song.key == "D minor")
        #expect(session(["C major to A minor to F to G"]).song.key == "C major")
    }

    @Test(arguments: [
        ("change the key to E minor", "E minor"),
        ("put it in E minor", "E minor"),
        ("key of G", "G minor"), // keeps the mode
        ("change it to E minor", "E minor"),
        ("switch to A minor", "A minor"),
        ("take it to F sharp major", "F# major"),
    ])
    func movesTheSongAndItsChords(_ c: (line: String, key: String)) {
        let song = session(["play D minor 7 two bars into F major 7 into G", c.line]).song
        #expect(song.key == c.key)
        #expect(song.progression[0].chord != "Dm7")
    }

    @Test(arguments: [
        ("play Eb major 7 into Ab major 7 into Bb", "Eb major"),
        ("play Bb minor into Gb major into Ab", "Bb minor"),
        ("play Db into Ab", "Db major"),
    ])
    func theKeyAProgressionImplies(_ c: (line: String, key: String)) {
        #expect(session([c.line]).song.key == c.key)
    }
}

@Suite("Naming the drums and arp in other words")
struct OtherWordsTests {
    @Test(arguments: [("mute the drumbeat", Action.removeTrack), ("kill the drumline", .removeTrack)])
    func worksOnTheDrums(_ c: (line: String, action: Action)) {
        let song = session(["we want some disco chords", "add some drums"]).song
        #expect(parse(c.line, song).ops.first { $0.action == c.action }?.trackId == song.tracks.first { $0.role == .drums }?.id)
    }

    @Test func turnsUpTheDrumkitNotTheChords() {
        let song = session(["we want some disco chords", "add some drums"]).song
        #expect(parse("make the drumkit louder", song).ops.compactMap { $0.track?.role } == [.drums])
    }
}
