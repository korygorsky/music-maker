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
    @Test("every role, instrument and drum has the same case in the packages that play and draw it")
    func enums() {
        #expect(LumoraCore.Role.allCases.map(\.rawValue).sorted() == LumoraAudio.Role.allCases.map(\.rawValue).sorted())
        #expect(LumoraCore.Instrument.allCases.map(\.rawValue).sorted() == LumoraAudio.Instrument.allCases.map(\.rawValue).sorted())
        #expect(LumoraCore.DrumHit.allCases.map(\.rawValue).sorted() == LumoraAudio.DrumHit.allCases.map(\.rawValue).sorted())
        #expect(LumoraAudio.Role.allCases.map(\.rawValue).sorted() == TunnelRole.allCases.map(\.rawValue).sorted())
        #expect(LumoraAudio.DrumHit.allCases.map(\.rawValue).sorted() == TunnelHit.allCases.map(\.rawValue).sorted())
        #expect(LumoraCore.stepsPerBar == LumoraAudio.stepsPerBar)
    }

    @Test("a track's settings carry over, its words from the take it sings")
    func track() {
        var track = LumoraCore.Track(.vocal, id: "voice")
        track.instrument = .maleVocal
        track.volume = 0.42
        track.muted = true
        track.fx = LumoraCore.Fx(reverb: 0.1, delay: 0.2, phaser: 0.3, leslie: 0.4, chorus: 0.5, distortion: 0.6, filter: 0.7)
        track.melodyId = "take1"
        track.lyrics = nil
        let take = MelodyTake(id: "take1", bars: 4, startBar: 0, notes: [], lyrics: "shine on")
        let settings = TrackSettings(track, takes: [take])
        #expect(settings == TrackSettings(
            id: "voice", role: .vocal, instrument: .male_vocal, volume: 0.42, muted: true,
            fx: LumoraAudio.Fx(reverb: 0.1, delay: 0.2, phaser: 0.3, leslie: 0.4, chorus: 0.5, distortion: 0.6, filter: 0.7),
            lyrics: "shine on"
        ))
    }

    @Test("the engine is given exactly the notes the song has, step for step")
    func events() throws {
        var lead = LumoraCore.Track(.lead)
        lead.melodyId = "take1"
        let take = MelodyTake(id: "take1", bars: 1, startBar: 0, notes: [MelodyNote(step: 2, len: 3, midi: 69, velocity: 0.8), MelodyNote(step: 8, len: 4, midi: 71, velocity: 0.6)], lyrics: "")
        let song = Song(bpm: 122, key: "D minor", style: "disco", progression: [ChordSlot(chord: "Dm7", bars: 2), ChordSlot(chord: "G", bars: 1)],
                        tracks: [LumoraCore.Track(.chords), LumoraCore.Track(.bass), LumoraCore.Track(.drums), lead], playing: true)
        let source = SongSound(song: song, takes: [take]).source
        let arrangement = Arrangement(song: song, takes: [take])
        var count = 0
        for step in 0..<(song.loopBars * 16 * 2) {
            for track in song.tracks {
                let core = arrangement.events(for: track, at: step), audio = source(track.id, step)
                try #require(core.count == audio.count)
                for (c, a) in zip(core, audio) {
                    count += 1
                    #expect(c.velocity == a.velocity && c.offset == a.offset)
                    switch (c, a) {
                    case (.note(let c), .note(let a)): #expect(c.midis == a.midis && c.len == a.len && c.index == a.index)
                    case (.hit(let c), .hit(let a)): #expect(c.hit.rawValue == a.hit.rawValue)
                    default: Issue.record("a note became a hit")
                    }
                }
            }
        }
        #expect(count > 50)
        #expect(source("nobody", 0).isEmpty)
    }

    @Test("a song that repeats a track id plays the first, instead of stopping the app")
    func repeatedID() {
        let song = Song(bpm: 120, key: "C minor", style: "none", progression: [], tracks: [LumoraCore.Track(.bass, id: "a"), LumoraCore.Track(.drums, id: "a")], playing: true)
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
                                     tracks: [LumoraCore.Track(.chords), LumoraCore.Track(.drums)], playing: true), takes: [])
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
