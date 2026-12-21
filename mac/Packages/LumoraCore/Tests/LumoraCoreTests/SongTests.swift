// Ported from src/song/song.test.ts.

import Foundation
import Testing
@testable import LumoraCore

private func op(_ action: Action, bpm: Double? = nil, key: String? = nil, progression: [ChordSlot]? = nil, track: Track? = nil, trackId: String? = nil) -> Op {
    Op(action, bpm: bpm, key: key, progression: progression, track: track, trackId: trackId)
}

@Suite("Theory")
struct TheoryTests {
    @Test func parsesTheChordsFromTheVideo() throws {
        let dm7 = try #require(parseChord("Dm7"))
        #expect(dm7.root == 2 && dm7.intervals == [0, 3, 7, 10])
        let fmaj7 = try #require(parseChord("Fmaj7"))
        #expect(fmaj7.root == 5 && fmaj7.intervals == [0, 4, 7, 11])
        let g = try #require(parseChord("G"))
        #expect(g.root == 7 && g.intervals == [0, 4, 7])
    }

    @Test func parsesSlashChordsFlatsAndSuspensions() throws {
        let slash = try #require(parseChord("C/E"))
        #expect(slash.root == 0 && slash.bass == 4)
        #expect(parseChord("Bbsus2").map { [$0.root] + $0.intervals } == [10, 0, 2, 7])
        #expect(parseChord("F#m7b5").map { [$0.root] + $0.intervals } == [6, 0, 3, 6, 10])
        #expect(parseChord("H7") == nil)
        #expect(parseChord("Cfoo") == nil)
    }

    @Test func readsKeys() {
        #expect(parseKey("D minor").tonic == 2 && parseKey("D minor").mode == "minor")
        #expect(parseKey("Eb major").tonic == 3 && parseKey("Eb major").mode == "major")
        #expect(parseKey("Am").tonic == 9 && parseKey("Am").mode == "minor")
    }

    @Test func convertsBetweenHzMidiAndNames() {
        #expect(abs(midiToHz(69) - 440) < 0.005)
        #expect(Int(hzToMidi(132.3).rounded()) == 48) // the C3 on the HUD in the video
        #expect(midiName(48) == "C3")
    }

    @Test func voiceLeadsChordsInsteadOfJumpingToRootPosition() {
        let dm7 = voiceChord(parseChord("Dm7")!, center: 64, previous: nil)
        let fmaj7 = voiceChord(parseChord("Fmaj7")!, center: 64, previous: dm7)
        let movement = zip(fmaj7, dm7).reduce(0) { $0 + abs($1.0 - $1.1) }
        #expect(movement <= 4) // Dm7 -> Fmaj7 is one note moving a step
        #expect(Set(fmaj7.map { $0 % 12 }) == [5, 9, 0, 4])
    }
}

@Suite("Moving chords to another key")
struct KeyChangeTests {
    @Test(arguments: [
        ("Dm7", "D minor", "E minor", "Em7"),
        ("Fmaj7", "D minor", "E minor", "Gmaj7"),
        ("C/E", "C major", "D major", "D/F#"),
        ("G", "D minor", "G minor", "C"),
        ("Bbmaj7", "D minor", "G minor", "Ebmaj7"), // flats in a flat key
        ("Dm7", "D minor", "D major", "Dmaj7"), // into another mode: the tonic seventh of D major
        ("Fmaj7", "D minor", "D major", "F#m7"),
        ("Bb", "D minor", "D major", "Bm"),
        ("Gsus4", "D minor", "D major", "Gsus4"), // colour chords keep their colour
        ("A7", "D minor", "E minor", "B7"), // a chord outside the key moves by the distance between them
        ("E7", "C major", "C minor", "E7"), // borrowed chords keep their quality into another mode
        ("G7", "C major", "C minor", "G7"), // the V stays major in a minor key
        ("G", "C major", "C minor", "G"),
        ("Dm7", "D minor", "F major", "Dm7"), // same notes: the relative key keeps its chords
        ("Bb", "D minor", "D dorian", "Bb"), // other modes just move by the distance between the tonics
        ("C#dim", "D minor", "G minor", "F#dim"), // the leading tone is sharp, even in a flat key
        ("C/E", "C major", "C minor", "Cm/Eb"),
        ("G/B", "C major", "C minor", "G/B"), // the major V keeps its leading tone in the bass too
        ("G7/B", "C major", "C minor", "G7/B"),
        ("Dm7", "C major", "F# major", "G#m7"), // a sharp key spells sharp
    ])
    func movesAChord(_ c: (chord: String, from: String, to: String, want: String)) {
        #expect(chordMover(from: parseKey(c.from), to: parseKey(c.to))(c.chord) == c.want)
    }

    @Test func movesTheChordsOnAKeyChangeUnlessTheSameRequestSetsTheChords() {
        let moved = applyOps(discoSong(), [op(.setKey, key: "E minor")], takes: []).song
        #expect(moved.key == "E minor")
        #expect(moved.progression.map(\.chord) == ["Em7", "Gmaj7", "A"])
        let chosen = applyOps(discoSong(), [op(.setProgression, progression: [ChordSlot(chord: "Am", bars: 4)]), op(.setKey, key: "A minor")], takes: []).song
        #expect(chosen.progression.map(\.chord) == ["Am"])
        // Keys are named the way they're written: Eb major, not D# major.
        #expect(applyOps(discoSong(), [op(.setKey, key: "Eb major")], takes: []).song.key == "Eb major")
        #expect(applyOps(discoSong(), [op(.setKey, key: "F# major")], takes: []).song.key == "F# major")
        // Chords that couldn't be read set nothing, so the key change still moves the old ones.
        let rejected = applyOps(discoSong(), [op(.setProgression, progression: [ChordSlot(chord: "Xyz", bars: 4)]), op(.setKey, key: "E minor")], takes: [])
        #expect(rejected.song.progression.map(\.chord) == ["Em7", "Gmaj7", "A"])
        #expect(rejected.warnings.contains("couldn't read chord 'Xyz'"))
    }
}

@Suite("applyOps")
struct ApplyOpsTests {
    @Test func setsTheDiscoProgressionAndClampsTempo() {
        let song = applyOps(.empty(), [op(.setProgression, progression: discoSong().progression), op(.setTempo, bpm: 999)], takes: []).song
        #expect(song.progression.map(\.chord) == ["Dm7", "Fmaj7", "G"])
        #expect(song.loopBars == 4)
        #expect(song.bpm == 200)
    }

    @Test func dropsUnreadableChordsButKeepsTheRest() {
        let result = applyOps(.empty(), [op(.setProgression, progression: [ChordSlot(chord: "Dm7", bars: 2), ChordSlot(chord: "banana", bars: 1)])], takes: [])
        #expect(result.song.progression == [ChordSlot(chord: "Dm7", bars: 2)])
        #expect(result.warnings[0].contains("banana"))
    }

    @Test func swapsTheChordSynthForAnOrganWithALeslieAndPhaser() {
        let start = applyOps(discoSong(), [op(.addTrack, track: Track(.chords))], takes: []).song
        let organ = track(.chords) {
            $0.instrument = .organ
            $0.fx.leslie = 0.8
            $0.fx.phaser = 0.5
        }
        let song = applyOps(start, [op(.updateTrack, track: organ)], takes: []).song
        #expect(song.tracks.count == 1)
        #expect(song.tracks[0].instrument == .organ && song.tracks[0].fx.leslie == 0.8 && song.tracks[0].fx.phaser == 0.5)
    }

    @Test func fallsBackToTheRolesDefaultWhenTheInstrumentDoesntFitTheRole() {
        let wrong = track(.bass) {
            $0.instrument = .organ
            $0.pattern = .fourOnFloor
        }
        let song = applyOps(discoSong(), [op(.addTrack, track: wrong)], takes: []).song
        #expect(song.tracks[0].instrument == .synthBass && song.tracks[0].pattern == .root)
    }

    @Test func updatesByRoleWhenTheIdIsNew() { // "make the bassline more live"
        let withBass = applyOps(discoSong(), [op(.addTrack, track: Track(.bass))], takes: []).song
        let live = track(.bass, id: "bassline") {
            $0.instrument = .liveBass
            $0.pattern = .live
            $0.humanize = 0.6
        }
        let song = applyOps(withBass, [op(.updateTrack, track: live)], takes: []).song
        #expect(song.tracks.count == 1)
        #expect(song.tracks[0].id == "bass" && song.tracks[0].instrument == .liveBass && song.tracks[0].pattern == .live)
    }

    @Test func asksForARecordingAndCreatesTheLeadTrackItWillLandOn() {
        let result = applyOps(discoSong(), [op(.recordMelody, trackId: "lead")], takes: [])
        #expect(result.record == RecordRequest(trackId: "lead", bars: 4))
        #expect(result.song.tracks.first { $0.id == "lead" }?.role == .lead)
    }

    @Test func pointsANewVocalAtTheLatestTakeAndItsWords() {
        let sung = take("take1", lyrics: "a secret of getting on the moon")
        let song = applyOps(discoSong(), [op(.addTrack, track: track(.vocal) { $0.instrument = .femaleVocal })], takes: [sung]).song
        #expect(song.tracks[0].melodyId == "take1")
        #expect(song.tracks[0].sungLyrics(takes: [sung]) == "a secret of getting on the moon")
    }

    @Test func singsTheWordsOfTheTakeItPlaysNotTheNewestTakes() {
        let first = take("take1", lyrics: "first words")
        let second = take("take2", lyrics: "second words")
        let vocal = track(.vocal) {
            $0.instrument = .femaleVocal
            $0.melodyId = "take1"
        }
        let song = applyOps(discoSong(), [op(.addTrack, track: vocal)], takes: [first, second]).song
        #expect(song.tracks[0].melodyId == "take1")
        #expect(song.tracks[0].sungLyrics(takes: [first, second]) == "first words")
    }

    @Test func recordsOntoTheTrackTheOpNamesEvenWhenThatIdAlreadyExists() {
        let withLead = applyOps(discoSong(), [op(.addTrack, track: Track(.lead)), op(.addTrack, track: Track(.bass))], takes: []).song
        let record = applyOps(withLead, [op(.recordMelody, track: Track(.lead), trackId: "melody")], takes: []).record
        #expect(record?.trackId == "lead")
    }

    @Test func recordsOntoAnyPitchedPartAndASungTakeMakesItPlayThatLine() {
        let withBass = applyOps(discoSong(), [op(.addTrack, track: Track(.bass))], takes: []).song
        #expect(applyOps(withBass, [op(.recordMelody, trackId: "bass")], takes: []).record?.trackId == "bass")
        let pad = applyOps(discoSong(), [op(.recordMelody, trackId: "pad")], takes: [])
        #expect(pad.record?.trackId == "pad")
        #expect(pad.song.tracks[0].role == .pad)

        let sung = attachTake(withBass, trackId: "bass", takeId: "take1").tracks[0]
        #expect(sung.pattern == .melody && sung.melodyId == "take1")
        // A part that became drums while the take was recorded keeps its groove.
        var drums = discoSong()
        drums.tracks = [Track(.drums, id: "bass")]
        let kept = attachTake(drums, trackId: "bass", takeId: "take1").tracks[0]
        #expect(kept.pattern == .fourOnFloor && kept.melodyId == nil)
    }

    @Test func putsATakeMeantForTheDrumsOnALeadInstead() {
        let withDrums = applyOps(discoSong(), [op(.addTrack, track: Track(.drums))], takes: []).song
        let result = applyOps(withDrums, [op(.recordMelody, trackId: "drums")], takes: [])
        #expect(result.song.tracks.first { $0.id == result.record?.trackId }?.role == .lead)
        #expect(result.warnings[0].contains("can't sing a drums part"))
    }

    @Test func givesAPartItsOwnPatternBackAndKeepsItWhenNothingHasBeenSung() {
        let sungTake = take("take1")
        let singing = track(.bass) {
            $0.pattern = .melody
            $0.melodyId = "take1"
        }
        let back = applyOps(discoSong(), [op(.addTrack, track: singing.with { $0.pattern = .walking })], takes: [sungTake])
        #expect(back.song.tracks[0].pattern == .walking && back.song.tracks[0].melodyId == nil)
        let nothingSung = applyOps(discoSong(), [op(.addTrack, track: singing)], takes: [])
        #expect(nothingSung.song.tracks[0].pattern == .root && nothingSung.song.tracks[0].melodyId == nil)
    }

    /// Not in the web app's tests: lower-casing follows JavaScript's toLowerCase, final sigma included (what
    /// node gives for the same op).
    @Test func lowerCasesAStyleAsJavaScriptDoes() {
        #expect(applyOps(.empty(), [Op(.setStyle, style: "ΟΔΟΣ ΣΑΣ")], takes: []).song.style == "οδος σας")
    }

    @Test func rejectsMalformedRhythmOverrides() {
        let song = applyOps(discoSong(), [
            op(.addTrack, track: track(.perc, id: "a") { $0.steps = "x.x.x.x.x.x.x.x." }),
            op(.addTrack, track: track(.perc, id: "b") { $0.steps = "x.x" }),
        ], takes: []).song
        #expect(song.tracks.map(\.steps) == ["x.x.x.x.x.x.x.x.", nil])
    }
}

@Suite("Patterns")
struct PatternTests {
    private func notes(_ track: Track, _ song: Song, _ step: Int, _ takes: [MelodyTake] = []) -> [NoteEvent] {
        eventsAt(track, song: song, absStep: step, takes: takes).compactMap(\.note)
    }

    @Test func walksTheProgressionBarByBarAndLoops() {
        let song = discoSong()
        #expect([0, 16, 32, 48, 64].map { chordAt(song, absStep: $0)?.slot.chord } == ["Dm7", "Dm7", "Fmaj7", "G", "Dm7"])
    }

    @Test func playsFourOnTheFloor() {
        let drums = Track(.drums)
        let kicks = (0..<16).map { step in
            eventsAt(drums, song: discoSong(), absStep: step).contains { if case .hit(let h) = $0 { h.hit == .kick } else { false } }
        }
        #expect(kicks.map { $0 ? "x" : "." }.joined() == "x...x...x...x...")
    }

    @Test func playsDiscoOctavesOnTheChordRoot() {
        let bass = track(.bass) {
            $0.pattern = .discoOctaves
            $0.humanize = 0
        }
        #expect([0, 2, 4, 6].map { notes(bass, discoSong(), $0)[0].midis[0] } == [38, 50, 38, 50]) // D2 / D3
    }

    @Test func repeatsTheSameNotesEveryLoopWithHumanizedTimingThatVariesPassToPass() {
        let bass = track(.bass) {
            $0.pattern = .live
            $0.humanize = 0.6
        }
        for step in [0, 3, 6, 8, 10, 12, 14, 15] {
            #expect(notes(bass, discoSong(), step).map(\.midis) == notes(bass, discoSong(), step + 64).map(\.midis))
        }
        #expect(eventsAt(bass, song: discoSong(), absStep: 6) == eventsAt(bass, song: discoSong(), absStep: 6))
    }

    @Test func playsARecordedTakeInTimeWithTheBarItWasSungOver() {
        let sung = take("take1", bars: 2, startBar: 1, notes: [MelodyNote(step: 0, len: 2, midi: 62, velocity: 0.8)])
        let lead = track(.lead) {
            $0.melodyId = "take1"
            $0.transpose = 12
            $0.humanize = 0
        }
        #expect(eventsAt(lead, song: discoSong(), absStep: 16, takes: [sung]).count == 1)
        #expect(notes(lead, discoSong(), 48, [sung])[0].midis == [74])
        #expect(eventsAt(lead, song: discoSong(), absStep: 0, takes: [sung]).isEmpty)
    }

    @Test func playsASungLineOnTheBassTwoOctavesDownAndOnTheLeadWhereItWasSung() {
        let sung = take("take1", bars: 1, notes: [
            MelodyNote(step: 0, len: 2, midi: 57, velocity: 0.8), // A3, sung
            MelodyNote(step: 4, len: 2, midi: 60, velocity: 0.8),
        ])
        func at(_ t: Track) -> [Int] { notes(t, discoSong(), 0, [sung])[0].midis }
        func singing(_ role: Role, _ pattern: Pattern) -> Track {
            track(role) {
                $0.pattern = pattern
                $0.melodyId = "take1"
                $0.humanize = 0
            }
        }
        #expect(at(singing(.bass, .melody)) == [33]) // A1
        #expect(at(singing(.lead, .melody)) == [57])
        #expect(at(singing(.arp, .melody)) == [69]) // an octave up, to the arp
        // Off its melody pattern, the bass plays its own line again.
        #expect(at(singing(.bass, .root)) != [33])
    }

    @Test func holdsANoteForTheStepsMarkedDashUpToTheChordChange() {
        let organ = track(.chords) {
            $0.instrument = .organ
            $0.pattern = .stabs
            $0.steps = "x-------x-------"
            $0.humanize = 0
        }
        #expect(notes(organ, discoSong(), 0)[0].len == 8)
        #expect(eventsAt(organ, song: discoSong(), absStep: 1).isEmpty) // a hold doesn't strike again

        // Without holds, a stab stays short.
        let stab = track(.chords) {
            $0.pattern = .stabs
            $0.humanize = 0
        }
        #expect(notes(stab, discoSong(), 0)[0].len == 3)
    }

    @Test func stopsAHeldNoteAtAChordChangeAndStrikesTheNewChord() {
        // Dm7 for two bars, Fmaj7 and G one bar each, under one note held for all four bars.
        let held = track(.chords) {
            $0.steps = "x" + String(repeating: "-", count: 63)
            $0.humanize = 0
        }
        #expect([0, 16, 32, 48].map { notes(held, discoSong(), $0).map(\.len) } == [[32], [], [16], [16]])
        // The bass follows the same rule.
        let bass = track(.bass) {
            $0.steps = "x" + String(repeating: "-", count: 63)
            $0.humanize = 0
        }
        #expect(notes(bass, discoSong(), 32).map(\.len) == [16])
    }

    @Test func staysSilentWithNoProgression() {
        #expect(eventsAt(Track(.chords), song: .empty(), absStep: 0).isEmpty)
    }
}
