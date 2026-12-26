import Foundation
import LumoraAudio
import LumoraCore
import LumoraInput
@testable import LumoraVisuals
import Testing
@testable import LumoraStudio

@MainActor
@Suite("Mapping between the packages")
struct MappingTests {
    @Test("a track's settings carry over, its words from the take it sings")
    func track() {
        var track = Track(.vocal, id: "voice")
        track.instrument = .maleVocal
        track.volume = 0.42
        track.muted = true
        track.fx = Fx(reverb: 0.1, delay: 0.2, phaser: 0.3, leslie: 0.4, chorus: 0.5, distortion: 0.6, filter: 0.7)
        track.melodyId = "take1"
        track.lyrics = nil
        let take = MelodyTake(id: "take1", bars: 4, startBar: 0, notes: [], lyrics: "shine on")
        let settings = TrackSettings(track, takes: [take])
        #expect(settings == TrackSettings(
            id: "voice", role: .vocal, instrument: .maleVocal, volume: 0.42, muted: true,
            fx: Fx(reverb: 0.1, delay: 0.2, phaser: 0.3, leslie: 0.4, chorus: 0.5, distortion: 0.6, filter: 0.7),
            lyrics: "shine on", trim: Mix.place(of: .vocal).trim, pan: Mix.place(of: .vocal).pan
        ))
    }

    @Test("the engine is given exactly the notes the song has, step for step")
    func events() throws {
        var lead = Track(.lead)
        lead.melodyId = "take1"
        let take = MelodyTake(id: "take1", bars: 1, startBar: 0, notes: [MelodyNote(step: 2, len: 3, midi: 69, velocity: 0.8), MelodyNote(step: 8, len: 4, midi: 71, velocity: 0.6)], lyrics: "")
        let song = Song(bpm: 122, key: "D minor", style: "disco", progression: [ChordSlot(chord: "Dm7", bars: 2), ChordSlot(chord: "G", bars: 1)],
                        tracks: [Track(.chords), Track(.bass), Track(.drums), lead], playing: true)
        let source = SongSound(song: song, takes: [take]).source
        let arrangement = Arrangement(song: song, takes: [take])
        var count = 0
        for step in 0..<(song.loopBars * 16 * 2) {
            for track in song.tracks {
                let events = source(track.id, step)
                #expect(events == arrangement.events(for: track, at: step))
                count += events.count
            }
        }
        #expect(count > 50)
        #expect(source("nobody", 0).isEmpty)
    }

    @Test("a song that repeats a track id plays the first, instead of stopping the app")
    func repeatedID() {
        let song = Song(bpm: 120, key: "C minor", style: "none", progression: [], tracks: [Track(.bass, id: "a"), Track(.drums, id: "a")], playing: true)
        #expect(SongSound(song: song, takes: []).tracks.map(\.role) == [.bass])
        let chips = TrackChips()
        chips.show(song)
        #expect(chips.chips.count == 1)
    }

    @Test("played notes reach the tunnel with their sound, loudness and the host time they're heard")
    func tunnelNotes() throws {
        let rig = try Rig()
        var played: [PlayedNote] = []
        let token = rig.engine.onSchedule { note, _ in played.append(note) }
        rig.studio.session.load(Song(bpm: 120, key: "C minor", style: "none", progression: [ChordSlot(chord: "Cm", bars: 1)],
                                     tracks: [Track(.chords), Track(.drums)], playing: true), takes: [])
        rig.studio.start()
        _ = try rig.engine.render(seconds: 1)
        #expect(!played.isEmpty && rig.studio.playback.notesDrawn == played.count)
        for note in played {
            let drawn = TunnelNote(note, heardAt: 42)
            #expect(drawn.time == 42 && drawn.duration == note.duration && drawn.velocity == Float(note.velocity))
            #expect(drawn.role.rawValue == note.role.rawValue)
            switch (note.event, drawn.sound) {
            case (.note(let n), .pitched(let midis)): #expect(n.midis == midis)
            case (.hit(let h), .hit(let hit)): #expect(h.hit.rawValue == hit.rawValue)
            default: Issue.record("a note became a hit")
            }
        }
        // They wait in the tunnel's inbox until the frame that shows them.
        let first = try #require(played.map { $0.time + rig.engine.masterLatency }.min())
        #expect(rig.studio.playback.tunnel.take(dueBy: first - 0.001).notes.isEmpty)
        #expect(!rig.studio.playback.tunnel.take(dueBy: first + 0.001).notes.isEmpty)
        token.cancel()
    }

    @Test("the engine is a clock the recorder can sing to")
    func barClock() throws {
        let engine = try AudioEngine(mode: .offline, library: nil)
        _ = try engine.render(seconds: 1.5)
        let clock: any BarClock = engine
        #expect(clock.singerLatency == engine.masterLatency + 0.01) // no device offline
        // With no device to tie the clocks together, a moment ago on one is a moment ago on the other.
        #expect(abs(clock.clockTime(hostSeconds: hostSeconds() - 0.5) - 1.0) < 0.01)
    }
}

@MainActor
@Suite("A song with sections, played")
struct SectionPlaybackTests {
    private func loop() -> Song {
        Song(bpm: 120, key: "C minor", style: "none", progression: [ChordSlot(chord: "Cm", bars: 1)],
             tracks: [Track(.chords), Track(.bass), Track(.drums)], playing: true)
    }

    @Test("a part sits out of its sections, and the stream says where the song is")
    func sittingOut() throws {
        let rig = try Rig()
        var played: [PlayedNote] = []
        let token = rig.engine.onSchedule { note, _ in played.append(note) }
        var song = loop()
        song.form = SongForm(sections: [Section(name: "intro", bars: 2, silent: ["bass"]), Section(name: "chorus", bars: 2)])
        rig.studio.session.load(song, takes: [])
        rig.studio.start()
        _ = try rig.engine.render(seconds: 1)
        #expect(rig.studio.strip.sectionText == "intro 1/2")
        // The bass sits the intro out, and is back for the chorus.
        _ = try rig.engine.render(seconds: 2.5)
        #expect(!played.contains { $0.trackID == "bass" } && played.contains { $0.trackID == "chords" })
        _ = try rig.engine.render(seconds: 2.5)
        #expect(played.contains { $0.trackID == "bass" && $0.absStep >= 32 })
        #expect(rig.studio.strip.sectionText?.hasPrefix("chorus") == true)
        _ = token
    }

    @Test("an edit to a song that's playing through doesn't send it back to the top")
    func editsCarryOn() throws {
        let rig = try Rig()
        var song = loop()
        song.form = SongForm(sections: [Section(name: "intro", bars: 2), Section(name: "chorus", bars: 2)])
        rig.studio.session.load(song, takes: [])
        rig.studio.start()
        _ = try rig.engine.render(seconds: 5)
        song.bpm = 121
        rig.studio.session.load(song, takes: [])
        _ = try rig.engine.render(seconds: 0.5)
        #expect(rig.engine.currentStep > 32)
    }

    @Test("said out loud: a full song, one section looped, and the song again")
    func said() async throws {
        let rig = try Rig() // no Claude: the offline rules read these
        rig.studio.session.load(loop(), takes: [])
        rig.studio.start()
        _ = try rig.engine.render(seconds: 5) // two and a half bars into the loop
        #expect(rig.engine.currentStep > 32 && rig.studio.strip.sectionText == nil)
        await rig.say("make it a full song, about a minute")
        let song = rig.studio.session.song
        #expect(song.sections.map(\.name) == ["intro", "verse", "chorus", "outro"])
        #expect(rig.studio.status.answer?.text == "A full song, 1:04")
        #expect(rig.studio.stream.entries.contains { $0.text.contains(#""action": "arrange.build_song""#) && $0.text.contains(#""length": "1:04""#) })
        _ = try rig.engine.render(seconds: 0.5)
        // It starts from the top, and the stream says where it is.
        #expect(rig.engine.currentStep < 16 && rig.studio.strip.sectionText == "intro 1/8")
        rig.scheduler.advance(by: 1)
        #expect(rig.studio.stream.header.map(\.text).joined().contains(#""section": "intro 1/8""#))

        await rig.say("loop the chorus")
        #expect(rig.studio.session.song.form?.looping == 2)
        _ = try rig.engine.render(seconds: 0.5)
        #expect(rig.studio.strip.sectionText?.hasPrefix("chorus") == true)

        await rig.say("play the whole song")
        #expect(rig.studio.session.song.form?.looping == nil)
        _ = try rig.engine.render(seconds: 0.5)
        #expect(rig.studio.strip.sectionText == "intro 1/8")

        // Asked for again while it's already playing through, it still goes back to the top.
        _ = try rig.engine.render(seconds: 20)
        #expect(rig.studio.strip.sectionText?.hasPrefix("verse") == true)
        await rig.say("from the top")
        _ = try rig.engine.render(seconds: 0.5)
        #expect(rig.studio.strip.sectionText == "intro 1/8")
    }
}

@MainActor
@Suite("The song strip")
struct SongStripTests {
    private func loop() -> Song {
        Song(bpm: 120, key: "C minor", style: "none", progression: [ChordSlot(chord: "Cm", bars: 2), ChordSlot(chord: "Fm7", bars: 2)],
             tracks: [Track(.chords), Track(.drums)], playing: true)
    }

    private func song() -> Song {
        var song = loop()
        song.form = SongForm(sections: [Section(name: "intro", bars: 4), Section(name: "pre_chorus", bars: 8), Section(name: "chorus", bars: 4)])
        return song
    }

    @Test("a loop is laid out as its chords, a song as its sections")
    func laidOut() {
        let chords = SongMap(loop())
        #expect(chords.parts.map(\.label) == ["Cm", "Fm7"] && chords.parts.map(\.startBar) == [0, 2])
        #expect(!chords.isSong && chords.totalBars == 4)
        #expect(chords.bar(atStep: 72) == 0.5) // the loop goes round
        #expect(chords.placeText(atBar: 2.5) == "Fm7, bar 3 of 4" && chords.clockText(atBar: 2.5) == "3 / 4")
        #expect(SongMap(.empty()).parts.map(\.bars) == [4])

        let sections = SongMap(song())
        #expect(sections.parts.map(\.label) == ["intro", "pre chorus", "chorus"] && sections.totalBars == 16)
        #expect(sections.placeText(atBar: 5.2) == "pre chorus, bar 2 of 8")
        #expect(sections.clockText(atBar: 5) == "0:10 / 0:32")
        #expect(sections.step(forBar: 12) == 192)
    }

    @Test("while a section loops, the playhead and a jump keep to it")
    func looping() {
        var looped = song()
        looped.form?.looping = 1
        let map = SongMap(looped)
        #expect(map.played == 4..<12)
        #expect(map.bar(atStep: 0) == 4 && map.bar(atStep: 8 * 16 + 8) == 4.5)
        #expect(map.step(forBar: 6) == 32)
        #expect(map.step(forBar: 0) == 0 && map.step(forBar: 15) == 7 * 16)
    }

    @Test("a jump along the strip carries on from that bar, and the strip follows")
    func jumping() throws {
        let rig = try Rig()
        var played: [PlayedNote] = []
        let token = rig.engine.onSchedule { note, _ in played.append(note) }
        rig.studio.session.load(song(), takes: [])
        #expect(rig.studio.strip.bar() == nil) // nothing plays before Start
        rig.studio.start()
        _ = try rig.engine.render(seconds: 1)
        #expect(rig.studio.strip.map.isSong)
        let before = try #require(rig.studio.strip.bar())
        #expect(before > 0.3 && before < 0.6)

        rig.studio.scrub(toBar: 12)
        // Straight away, before the first step there has sounded: not the bar before.
        #expect(rig.studio.strip.bar() == 12)
        _ = try rig.engine.render(seconds: 1)
        let after = try #require(rig.studio.strip.bar())
        #expect(after > 12.3 && after < 12.6)
        #expect(rig.studio.strip.sectionText == "chorus 1/4")
        #expect(played.contains { $0.absStep == 192 } && !played.contains { (16..<192).contains($0.absStep) })

        // Paused, there is no playhead and nowhere to jump.
        rig.studio.togglePlaying()
        rig.studio.scrub(toBar: 3)
        #expect(rig.studio.strip.bar() == nil)
        _ = token
    }
}
