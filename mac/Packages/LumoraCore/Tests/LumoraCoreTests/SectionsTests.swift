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
        #expect(!json.contains("form"))
        #expect(try JSONDecoder().decode(Song.self, from: Data(json.utf8)) == discoSong())
    }

    @Test func aSongKeepsItsSectionsWhenSaved() throws {
        var song = band()
        song.form = SongForm(sections: [Section(name: "intro", bars: 8, silent: ["bass"]), Section(name: "chorus", bars: 8)])
        song.form?.looping = 1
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
        song.form = SongForm(sections: [Section(name: "intro", bars: 4, silent: ["bass"]), Section(name: "chorus", bars: 4)])
        #expect(!plays(song, "bass", bar: 0) && !plays(song, "bass", bar: 3))
        #expect(plays(song, "bass", bar: 4) && plays(song, "bass", bar: 7))
        // The song comes round again.
        #expect(!plays(song, "bass", bar: 8) && plays(song, "bass", bar: 12))
        #expect(plays(song, "chords", bar: 0))
    }

    @Test func sectionsLastWholePassesOfTheLoop() {
        var song = band()
        song.form = SongForm(sections: [Section(name: "intro", bars: 2), Section(name: "chorus", bars: 5)])
        #expect(Timeline(song)?.spans.map(\.bars) == [4, 8])
        #expect(Timeline(song)?.totalBars == 12)
    }

    @Test func theChordsUnderAStepAreTheLoops() {
        var song = band()
        let loop = Arrangement(song: song)
        song.form = SongForm(sections: [Section(name: "intro", bars: 4, silent: ["bass"]), Section(name: "chorus", bars: 8)])
        let formed = Arrangement(song: song)
        let chords = song.tracks[2]
        for step in 0..<(12 * stepsPerBar) { #expect(formed.events(for: chords, at: step) == loop.events(for: chords, at: step)) }
    }

    @Test func theDrummerFillsIntoTheNextSection() {
        var song = band()
        song.form = SongForm(sections: [Section(name: "verse", bars: 4), Section(name: "chorus", bars: 4)])
        #expect(!hits(song, "drums", bar: 2).contains(.tomLow))
        #expect(hits(song, "drums", bar: 3).contains(.tomLow))
        #expect(hits(song, "drums", bar: 7).contains(.tomLow))
    }

    @Test func aDrummerSittingOutPicksUpIntoTheSectionTheyPlay() {
        var song = band()
        song.form = SongForm(sections: [Section(name: "breakdown", bars: 4, silent: ["drums"]), Section(name: "chorus", bars: 4)])
        #expect(hits(song, "drums", bar: 2).isEmpty)
        let pickup = hits(song, "drums", bar: 3)
        #expect(pickup.contains(.snare) && pickup.contains(.tomLow) && !pickup.contains(.kick))
        // Nobody else comes in early.
        song.form?.sections[0].silent = ["bass"]
        #expect(!plays(song, "bass", bar: 3))
    }

    @Test func loopingASectionStaysOnItWithoutFills() {
        var song = band()
        song.form = SongForm(sections: [Section(name: "intro", bars: 4, silent: ["bass"]), Section(name: "chorus", bars: 4)])
        song = apply(song, Op(.loopSection, section: "chorus")).song
        #expect(song.form?.looping == 1)
        #expect((0..<8).allSatisfy { plays(song, "bass", bar: $0) })
        #expect(!hits(song, "drums", bar: 3).contains(.tomLow))
        song = apply(song, Op(.loopSection, section: nil)).song
        #expect(song.form?.looping == nil && !plays(song, "bass", bar: 0))
    }

    @Test func loopingASectionThatIsntThereChangesNothing() {
        let result = apply(band(), Op(.loopSection, section: "bridge"))
        #expect(result.song.form == nil && result.warnings == ["no section 'bridge' to loop"])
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
        #expect(result.warnings == ["no track 'kazoo' to leave out of the pre_chorus"])
    }

    @Test func clearingTheSectionsGoesBackToTheLoop() {
        var song = apply(band(), Op(.arrangeSong), Op(.loopSection, section: "verse")).song
        #expect(song.form?.looping == 1)
        song = apply(song, Op(.setSections, sections: [])).song
        #expect(song.form == nil)
        #expect(Arrangement(song: song).timeline == nil)
    }

    @Test func aRemovedTrackLeavesTheSections() {
        var song = apply(band(), Op(.arrangeSong)).song
        song = apply(song, Op(.removeTrack, trackId: "arp")).song
        #expect(song.sections.allSatisfy { !$0.silent.contains("arp") })
    }

    @Test func aMutedTrackStaysMutedInEverySection() {
        var song = band()
        song.tracks[1].muted = true
        song.form = SongForm(sections: [Section(name: "chorus", bars: 4)])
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

@Suite("Sections, kept true")
struct SectionsKeptTrueTests {
    @Test func somethingStillPlaysWhenATrackIsRemoved() {
        var song = discoSong()
        song.tracks = [track(.chords), track(.bass), track(.drums)]
        song = apply(song, Op(.arrangeSong)).song
        #expect(song.sections.first { $0.name == "breakdown" }?.silent == ["bass", "drums"])
        let result = apply(song, Op(.removeTrack, trackId: "chords"))
        #expect(result.song.sections.allSatisfy { $0.silent.count < 2 })
        #expect(result.warnings.contains("nothing would play in the breakdown, so drums stays in"))
    }

    @Test func theOneThatComesBackCanBeHeard() {
        var song = band()
        song.tracks[song.tracks.count - 1].muted = true
        let heard = song.tracks.filter { !$0.muted }.map(\.id)
        let result = apply(song, Op(.setSections, sections: [Section(name: "hush", bars: 4, silent: song.tracks.map(\.id))]))
        #expect(result.song.sections[0].silent.count == song.tracks.count - 1)
        #expect(!result.song.sections[0].silent.contains(heard.last!))
    }

    @Test func aSectionCantSilenceEveryone() {
        let result = apply(band(), Op(.setSections, sections: [Section(name: "hush", bars: 4, silent: band().tracks.map(\.id))]))
        #expect(result.song.sections[0].silent.count == band().tracks.count - 1)
    }

    @Test func theSecondVerseIsLoopedByItsNumber() {
        var song = apply(band(), Op(.arrangeSong)).song
        #expect(song.sections.map(\.name).prefix(4) == ["intro", "verse", "chorus", "verse"])
        song = apply(song, Op(.loopSection, section: "verse 2")).song
        #expect(song.form?.looping == 3)
        #expect(apply(song, Op(.loopSection, section: "verse 3")).warnings == ["no section 'verse 3' to loop"])
        // It stays looped through an edit to another section, and lets go when it's no longer there.
        var sections = song.sections
        sections[0].bars = 16
        #expect(apply(song, Op(.setSections, sections: sections)).song.form?.looping == 3)
        #expect(apply(song, Op(.setSections, sections: Array(sections.prefix(2)))).song.form?.looping == nil)
    }

    @Test func aNewFormIsHeardFromTheTop() {
        let arranged = apply(band(), Op(.arrangeSong))
        #expect(arranged.fromTheTop)
        #expect(!apply(arranged.song, Op(.loopSection, section: "chorus")).fromTheTop)
        #expect(apply(arranged.song, Op(.loopSection, section: nil)).fromTheTop)
        #expect(!apply(arranged.song, Op(.setSections, sections: arranged.song.sections)).fromTheTop)
        #expect(!apply(band(), Op(.loopSection, section: nil)).fromTheTop)
        #expect(!apply(band(), Op(.setTempo, bpm: 100)).fromTheTop)
    }

    @Test func aShortSectionGetsOnlyThePickup() {
        var song = band()
        song.progression = [ChordSlot(chord: "Dm7", bars: 2)]
        song.form = SongForm(sections: [Section(name: "verse", bars: 2), Section(name: "chorus", bars: 2)])
        let last = hits(song, "drums", bar: 1)
        #expect(last.contains(.kick) && last.contains(.tomLow))
    }
}

@Suite("Sections, offline")
struct SectionsOfflineTests {
    private let context = LocalContext(takes: [], lastTrackId: nil, library: LibraryView(current: "", saved: []))
    private func say(_ text: String, _ song: Song) -> Intent { parseLocally(text, song: song, context: context) }
    private func arranged() -> Song { applyOps(band(), [Op(.arrangeSong)], takes: []).song }
    private func formOps(_ text: String, _ song: Song) -> [Op] {
        say(text, song).ops.filter { [.arrangeSong, .setSections, .loopSection].contains($0.action) }
    }

    @Test func aFullSongIsAskedForInPlainWords() {
        #expect(say("make it a full song", band()).ops == [Op(.arrangeSong)])
        #expect(say("turn this into a song, about two minutes", band()).ops == [Op(.arrangeSong, seconds: 120)])
        #expect(say("arrange it, two and a half minutes", band()).ops == [Op(.arrangeSong, seconds: 150)])
        #expect(say("make it a full song", band()).reply == "A full song, 2:37")
        // With nothing playing there is nothing to arrange.
        #expect(say("make it a full song", discoSong()).ops.isEmpty)
    }

    @Test func ordinarySentencesDontMakeASong() {
        for text in ["take it from the top", "make the whole thing louder", "delete the whole thing", "the whole track is too quiet", "make the whole song faster", "play the whole song"] {
            #expect(formOps(text, band()).isEmpty, "\(text)")
        }
        // Nor do they replace a form that's there.
        #expect(formOps("make the whole song faster", arranged()).isEmpty)
    }

    @Test func aSectionIsLoopedAndLetGo() {
        let song = arranged()
        #expect(say("loop the chorus", song).ops == [Op(.loopSection, section: "chorus")])
        #expect(say("loop chorus", song).ops == [Op(.loopSection, section: "chorus")])
        #expect(say("stay on the second verse", song).ops == [Op(.loopSection, section: "verse 2")])
        #expect(say("from the top", song).ops == [Op(.loopSection, section: nil)])
        #expect(say("back to just the loop", song).ops == [Op(.setSections, sections: [])])
        // No sections yet: nothing to loop.
        #expect(formOps("loop the verse", band()).isEmpty)
    }

    @Test func aSectionTheSongNamedItselfCanBeLooped() {
        let song = applyOps(band(), [Op(.setSections, sections: [Section(name: "bridge", bars: 8), Section(name: "pre chorus", bars: 8)])], takes: []).song
        #expect(say("loop the bridge", song).ops == [Op(.loopSection, section: "bridge")])
        #expect(say("work on the pre chorus", song).ops == [Op(.loopSection, section: "pre_chorus")])
    }

    @Test func theChorusEffectIsStillAnEffect() {
        let song = arranged()
        let effect = say("put the chorus on the chords", song).ops
        #expect(effect.count == 1 && effect[0].action == .updateTrack && (effect[0].track?.fx.chorus ?? 0) >= 0.5)
        #expect(formOps("only the chorus effect on the chords", song).isEmpty)
        #expect(say("loop the chorus", song).ops.allSatisfy { $0.action == .loopSection })
    }

    @Test func aPartDroppedInASectionStaysInTheSong() {
        let song = arranged()
        let ops = say("drop the bass in the verse", song).ops
        #expect(ops.count == 1 && ops[0].action == .setSections)
        #expect(say("drop the bass in the verse", song).reply == "Bass out of the verse")
        let after = applyOps(song, ops, takes: []).song
        #expect(after.tracks.contains { $0.id == "bass" })
        #expect(after.sections.filter { $0.name == "verse" }.allSatisfy { $0.silent.contains("bass") })
        #expect(after.sections.first { $0.name == "chorus" }?.silent == [])
        // Only the one counted.
        let second = applyOps(song, say("no drums... drop the drums in the second verse", song).ops, takes: []).song
        #expect(second.sections.filter { $0.name == "verse" }.map { $0.silent.contains("drums") } == [false, true])
        // A section that isn't there leaves the part alone: it isn't taken out of the song instead.
        let missing = say("drop the bass in the third verse", song)
        #expect(missing.ops.isEmpty && missing.reply == "There's no third verse")
        // "Before the chorus" isn't the chorus, and these are about the effect and the bass, not a section to loop.
        #expect(formOps("cut the drums before the chorus", song).isEmpty)
        #expect(formOps("only chorus, no reverb", song).isEmpty)
        // With no sections it means what it always did.
        #expect(say("drop the bass in the verse", band()).ops == [Op(.removeTrack, trackId: "bass")])
    }
}
