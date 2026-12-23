// A song's form: sections made from the loop by leaving parts out.

import Foundation
import Testing
@testable import LumoraCore

/// The disco loop (four bars) with a full band.
private func band() -> Song {
    var song = discoSong()
    song.tracks = [
        track(.drums), track(.bass), track(.chords), track(.arp), track(.perc, id: "tambourine"), track(.lead),
    ]
    return song
}

private func apply(_ song: Song, _ ops: Op...) -> ApplyResult { applyOps(song, ops, takes: []) }

private func hits(_ song: Song, _ id: String, bar: Int) -> [DrumHit] {
    let arrangement = Arrangement(song: song)
    let track = song.tracks.first { $0.id == id }!
    return (0..<stepsPerBar).flatMap { arrangement.events(for: track, at: bar * stepsPerBar + $0) }.compactMap {
        if case .hit(let h) = $0 { h.hit } else { nil }
    }
}

private func plays(_ song: Song, _ id: String, bar: Int) -> Bool {
    let arrangement = Arrangement(song: song)
    let track = song.tracks.first { $0.id == id }!
    return (0..<stepsPerBar).contains { !arrangement.events(for: track, at: bar * stepsPerBar + $0).isEmpty }
}

@Suite("Sections")
struct SectionsTests {
    @Test func aSongWithNoSectionsIsWrittenAsItAlwaysWas() throws {
        let json = String(decoding: try JSONEncoder().encode(discoSong()), as: UTF8.self)
        #expect(!json.contains("sections") && !json.contains("looping"))
        #expect(try JSONDecoder().decode(Song.self, from: Data(json.utf8)) == discoSong())
    }

    @Test func aSongKeepsItsSectionsWhenSaved() throws {
        var song = band()
        song.sections = [Section(name: "intro", bars: 8, silent: ["bass"]), Section(name: "chorus", bars: 8)]
        song.looping = "chorus"
        #expect(try JSONDecoder().decode(Song.self, from: JSONEncoder().encode(song)) == song)
    }

    @Test func anEditWrittenBeforeSectionsStillReads() throws {
        let old = #"{"action":"set_tempo","bpm":120,"key":null,"style":null,"progression":null,"track":null,"track_id":null,"bars":null}"#
        let op = try JSONDecoder().decode(Op.self, from: Data(old.utf8))
        #expect(op == Op(.setTempo, bpm: 120))
        #expect(!String(decoding: try JSONEncoder().encode(op), as: UTF8.self).contains("section"))
    }

    @Test func arrangingMakesASongOfAboutTheLengthAsked() {
        let song = apply(band(), Op(.arrangeSong, seconds: 180)).song
        #expect(song.sections.map(\.name) == ["intro", "verse", "chorus", "verse", "chorus", "breakdown", "chorus", "outro"])
        #expect(abs(songSeconds(song) - 180) < 30)
        // Whole passes of the four-bar loop, in eight-bar phrases.
        #expect(song.sections.allSatisfy { $0.bars % 8 == 0 })
        let short = apply(band(), Op(.arrangeSong, seconds: 60)).song
        #expect(short.sections.map(\.name) == ["intro", "verse", "chorus", "outro"])
        #expect(songSeconds(apply(band(), Op(.arrangeSong, seconds: 300)).song) > songSeconds(song))
    }

    @Test func theChorusIsTheWholeLoopAndTheRestLeavePartsOut() {
        let sections = arrangeSong(band())
        func silent(_ name: String) -> [String] { sections.first { $0.name == name }!.silent }
        #expect(silent("chorus") == [])
        #expect(silent("intro") == ["bass", "arp", "lead"])
        #expect(silent("verse") == ["arp", "tambourine"])
        #expect(silent("breakdown") == ["drums", "bass", "tambourine"])
        #expect(silent("outro") == silent("intro"))
    }

    @Test func somethingAlwaysPlays() {
        var song = discoSong()
        song.tracks = [track(.bass), track(.lead)]
        for section in arrangeSong(song) { #expect(section.silent.count < 2, "\(section.name) is silent") }
        song.tracks = [track(.drums)]
        #expect(arrangeSong(song).allSatisfy { $0.silent.isEmpty })
    }

    @Test func aVerseWithNothingToLoseGivesUpASecondHarmonyPart() {
        var song = discoSong()
        song.tracks = [track(.drums), track(.bass), track(.chords), track(.pad)]
        #expect(arrangeSong(song).first { $0.name == "verse" }?.silent == ["pad"])
    }

    @Test func arrangingNothingChangesNothing() {
        let result = apply(discoSong(), Op(.arrangeSong))
        #expect(result.song.sections.isEmpty)
        #expect(result.warnings == ["nothing is playing to arrange into a song"])
    }

    @Test func aPartSitsOutOfTheSectionsThatSilenceIt() {
        var song = band()
        song.sections = [Section(name: "intro", bars: 4, silent: ["bass"]), Section(name: "chorus", bars: 4)]
        #expect(!plays(song, "bass", bar: 0) && !plays(song, "bass", bar: 3))
        #expect(plays(song, "bass", bar: 4) && plays(song, "bass", bar: 7))
        // The song comes round again.
        #expect(!plays(song, "bass", bar: 8) && plays(song, "bass", bar: 12))
        #expect(plays(song, "chords", bar: 0))
    }

    @Test func sectionsLastWholePassesOfTheLoop() {
        var song = band()
        song.sections = [Section(name: "intro", bars: 2), Section(name: "chorus", bars: 5)]
        #expect(Form(song)?.spans.map(\.bars) == [4, 8])
        #expect(Form(song)?.totalBars == 12)
    }

    @Test func theChordsUnderAStepAreTheLoops() {
        var song = band()
        let loop = Arrangement(song: song)
        song.sections = [Section(name: "intro", bars: 4, silent: ["bass"]), Section(name: "chorus", bars: 8)]
        let formed = Arrangement(song: song)
        let chords = song.tracks[2]
        for step in 0..<(12 * stepsPerBar) { #expect(formed.events(for: chords, at: step) == loop.events(for: chords, at: step)) }
    }

    @Test func theDrummerFillsIntoTheNextSection() {
        var song = band()
        song.sections = [Section(name: "verse", bars: 4), Section(name: "chorus", bars: 4)]
        #expect(!hits(song, "drums", bar: 2).contains(.tomLow))
        #expect(hits(song, "drums", bar: 3).contains(.tomLow))
        #expect(hits(song, "drums", bar: 7).contains(.tomLow))
    }

    @Test func aDrummerSittingOutPicksUpIntoTheSectionTheyPlay() {
        var song = band()
        song.sections = [Section(name: "breakdown", bars: 4, silent: ["drums"]), Section(name: "chorus", bars: 4)]
        #expect(hits(song, "drums", bar: 2).isEmpty)
        let pickup = hits(song, "drums", bar: 3)
        #expect(pickup.contains(.snare) && pickup.contains(.tomLow) && !pickup.contains(.kick))
        // Nobody else comes in early.
        song.sections[0].silent = ["bass"]
        #expect(!plays(song, "bass", bar: 3))
    }

    @Test func loopingASectionStaysOnItWithoutFills() {
        var song = band()
        song.sections = [Section(name: "intro", bars: 4, silent: ["bass"]), Section(name: "chorus", bars: 4)]
        song = apply(song, Op(.loopSection, section: "chorus")).song
        #expect(song.looping == "chorus")
        #expect((0..<8).allSatisfy { plays(song, "bass", bar: $0) })
        #expect(!hits(song, "drums", bar: 3).contains(.tomLow))
        song = apply(song, Op(.loopSection, section: nil)).song
        #expect(song.looping == nil && !plays(song, "bass", bar: 0))
    }

    @Test func loopingASectionThatIsntThereChangesNothing() {
        let result = apply(band(), Op(.loopSection, section: "bridge"))
        #expect(result.song.looping == nil && result.warnings == ["no section 'bridge' to loop"])
    }

    @Test func settingSectionsTidiesThem() {
        let result = apply(band(), Op(.setSections, sections: [
            Section(name: " Pre Chorus ", bars: 200, silent: ["Bass", "perc", "bass", "kazoo"]),
            Section(name: "", bars: 0),
        ]))
        #expect(result.song.sections == [
            Section(name: "pre_chorus", bars: 64, silent: ["bass", "tambourine"]),
            Section(name: "section", bars: 1),
        ])
        #expect(result.warnings == ["no track 'kazoo' to leave out of the  Pre Chorus "])
    }

    @Test func clearingTheSectionsGoesBackToTheLoop() {
        var song = apply(band(), Op(.arrangeSong), Op(.loopSection, section: "verse")).song
        #expect(song.looping == "verse")
        song = apply(song, Op(.setSections, sections: [])).song
        #expect(song.sections.isEmpty && song.looping == nil)
        #expect(Arrangement(song: song).form == nil)
    }

    @Test func aRemovedTrackLeavesTheSections() {
        var song = apply(band(), Op(.arrangeSong)).song
        song = apply(song, Op(.removeTrack, trackId: "arp")).song
        #expect(song.sections.allSatisfy { !$0.silent.contains("arp") })
    }

    @Test func aMutedTrackStaysMutedInEverySection() {
        var song = band()
        song.tracks[1].muted = true
        song.sections = [Section(name: "chorus", bars: 4)]
        #expect(!plays(song, "bass", bar: 0))
        #expect(arrangeSong(song).allSatisfy { !$0.silent.contains("bass") })
    }

    @Test func editsAreDescribedForTheStream() {
        let before = band()
        let after = apply(before, Op(.arrangeSong, seconds: 60)).song
        #expect(describeOp(Op(.arrangeSong, seconds: 60), before: before, after: after).text
            == #"{"action":"arrange.build_song","sections":["intro 8","verse 8","chorus 8","outro 8"],"length":"1:03"}"#)
        let looped = apply(after, Op(.loopSection, section: "chorus")).song
        #expect(describeOp(Op(.loopSection, section: "chorus"), before: after, after: looped).text == #"{"action":"arrange.loop","section":"chorus"}"#)
    }
}

@Suite("Sections, offline")
struct SectionsOfflineTests {
    private let context = LocalContext(takes: [], lastTrackId: nil, library: LibraryView(current: "", saved: []))
    private func say(_ text: String, _ song: Song) -> Intent { parseLocally(text, song: song, context: context) }

    @Test func aFullSongIsAskedForInPlainWords() {
        #expect(say("make it a full song", band()).ops == [Op(.arrangeSong)])
        #expect(say("turn this into a song, about two minutes", band()).ops == [Op(.arrangeSong, seconds: 120)])
        #expect(say("arrange it, two and a half minutes", band()).ops == [Op(.arrangeSong, seconds: 150)])
        #expect(say("make it a full song", band()).reply == "A full song, 2:37")
        // With nothing playing there is nothing to arrange.
        #expect(say("make it a full song", discoSong()).ops.isEmpty)
    }

    @Test func aSectionIsLoopedAndLetGo() {
        let song = applyOps(band(), [Op(.arrangeSong)], takes: []).song
        #expect(say("loop the chorus", song).ops == [Op(.loopSection, section: "chorus")])
        #expect(say("from the top", song).ops == [Op(.loopSection, section: nil)])
        #expect(say("back to just the loop", song).ops == [Op(.setSections, sections: [])])
        // No sections yet: nothing to loop.
        #expect(!say("loop the verse", band()).ops.contains { $0.action == .loopSection })
    }
}
