import Foundation
import LumoraCore
import LumoraInput
import Testing
@testable import LumoraStudio
@testable import LumoraVisuals

@MainActor
@Suite("Singing a line")
struct TakeTests {
    private let ask = "I want to put in a lead line, I'll sing it to you"

    /// A studio counting in to a take, with the mic open.
    private func countingIn() async throws -> Rig {
        let rig = try Rig()
        await rig.say("add some drums")
        await rig.say(ask)
        await rig.settle { rig.studio.status.kind == .recording && rig.mic.deliver != nil }
        #expect(rig.studio.status.text.hasPrefix("SING IN"))
        #expect(rig.studio.hud.isVisible)
        return rig
    }

    private func singAnA(_ rig: Rig) async {
        let bar = rig.engine.barSeconds()
        let (start, _) = rig.engine.nextBar(minLead: bar / 4 * 2.5)
        // An A (220 Hz) held for the second to the fourth beat of the first bar, heard as late as a singer hears it.
        let rate = 48_000.0
        let lead = start - rig.engine.now + rig.engine.singerLatency
        let samples = (0..<Int((lead + bar * 1.5) * rate)).map { i -> Float in
            let t = Double(i) / rate
            return t > lead + bar / 4 && t < lead + bar ? Float(0.3 * sin(2 * .pi * 220 * t)) : 0
        }
        rig.mic.deliver?(MicSamples(samples: samples, sampleRate: rate, hostTime: hostSeconds()))
        await rig.settle { rig.studio.hud.display.letter == "A" }
        #expect(rig.studio.hud.display.octave == "3" && rig.studio.hud.display.midi == "#57")
    }

    /// Plays on until the notes are kept.
    private func playToTheEnd(_ rig: Rig) async throws {
        let before = rig.studio.session.takes.count
        for _ in 0..<400 where rig.studio.session.takes.count == before {
            try rig.play(0.1)
            await Task.yield()
        }
    }

    @Test("nothing lands while a take is sung; once its notes are kept, the take comes in on the next bar line")
    func heldWhileSinging() async throws {
        let rig = try await countingIn()
        // An edit made while the take is counted in waits.
        _ = rig.studio.session.apply(said: "", intent: Intent(reply: "", ops: [Op(.setProgression, progression: [ChordSlot(chord: "Am", bars: 2)])]))
        #expect(rig.engine.comingStep != nil)
        await singAnA(rig)
        try rig.play(1)
        #expect(rig.engine.comingStep != nil)
        try await playToTheEnd(rig)
        #expect(rig.studio.session.takes.count == 1)
        // The words may still be on their way, but the notes are kept: within two bars everything has landed.
        try rig.play(rig.engine.barSeconds() * 2)
        #expect(rig.engine.comingStep == nil)
    }

    @Test("a sung line becomes a take on its track, with its words")
    func sing() async throws {
        let rig = try await countingIn()
        await singAnA(rig)

        rig.recognizer.hear("shine on") // while a take is sung, words are lyrics
        try await playToTheEnd(rig)
        let take = try #require(rig.studio.session.takes.first)
        // Its step isn't checked: the music's clock stands still here while the notes are worked out. The recorder's
        // own tests check timing.
        #expect(take.notes.map(\.midi) == [57])
        await rig.settle { rig.studio.status.answer?.text == "Got 1 notes" }
        #expect(rig.studio.status.answer?.text == "Got 1 notes")
        #expect(rig.studio.stream.entries.contains { $0.event == "vocal.transcribe_notes" && $0.text.contains(#""note": "A3""#) })

        #expect(rig.studio.session.takes.first?.lyrics == "shine on")
        #expect(rig.studio.stream.entries.contains { $0.event == "vocal.lyrics" })

        // Words can still come for a moment, then the display goes and speech is for commands again.
        for _ in 0..<60 where rig.studio.status.kind != .listening {
            rig.scheduler.advance(by: 0.1)
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(!rig.studio.session.song.tracks.contains { $0.role == .bass })
        rig.scheduler.advance(by: 1.6)
        #expect(!rig.studio.hud.isVisible)
        rig.recognizer.hear("bring in a bass line")
        await rig.settle { rig.studio.session.song.tracks.contains { $0.role == .bass } }
        #expect(rig.studio.session.song.tracks.contains { $0.role == .bass })
    }

    @Test("the pitch being sung reaches the tunnel for its trail, and stops when the take is dropped")
    func trail() async throws {
        let rig = try await countingIn()
        #expect(rig.studio.playback.tunnel.take(dueBy: 0).voice == nil)
        // An A (220 Hz) from the first bar on, still being sung when the samples end.
        let rate = 48_000.0
        let lead = rig.engine.nextBar(minLead: rig.engine.barSeconds() / 4 * 2.5).0 - rig.engine.now + rig.engine.singerLatency
        let samples = (0..<Int((lead + 1) * rate)).map { i in Float(0.3 * sin(2 * .pi * 220 * Double(i) / rate)) }
        rig.mic.deliver?(MicSamples(samples: samples, sampleRate: rate, hostTime: hostSeconds()))
        var sung: Double?
        await rig.settle {
            sung = rig.studio.playback.tunnel.take(dueBy: 0).voice
            return sung != nil
        }
        #expect(abs(try #require(sung) - 57) < 0.5)
        #expect(rig.studio.cancelTake())
        await rig.settle { rig.studio.playback.tunnel.take(dueBy: 0).voice == nil }
        #expect(rig.studio.playback.tunnel.take(dueBy: 0).voice == nil)
    }

    @Test("H hides the panels and puts the tunnel in its stage look, and back")
    func looks() async throws {
        let rig = try await countingIn()
        #expect(rig.studio.playback.tunnel.take(dueBy: 0).look == .studio)
        rig.studio.toggleOverlays()
        #expect(rig.studio.hidesOverlays && rig.studio.playback.tunnel.take(dueBy: 0).look == .stage)
        rig.studio.toggleOverlays()
        #expect(!rig.studio.hidesOverlays && rig.studio.playback.tunnel.take(dueBy: 0).look == .studio)
    }

    @Test("Escape drops the take, and puts everything back")
    func cancel() async throws {
        let rig = try await countingIn()
        #expect(rig.studio.cancelTake())
        #expect(!rig.studio.cancelTake())
        await rig.settle { rig.studio.status.kind == .listening }
        #expect(rig.studio.status.text == "LISTENING")
        #expect(rig.studio.session.takes.isEmpty)
        rig.scheduler.advance(by: 0.01)
        #expect(!rig.studio.hud.isVisible)
    }

    @Test("a muted mic can't sing, and says so")
    func muted() async throws {
        let rig = try Rig()
        await rig.say("add some drums")
        rig.studio.toggleMicMute()
        await rig.say(ask)
        await rig.settle { rig.studio.status.answer?.text == "The mic is muted. Unmute it to sing." }
        #expect(rig.studio.status.answer?.text == "The mic is muted. Unmute it to sing.")
        #expect(rig.studio.status.text == "MIC MUTED · SHIFT+M")
    }

    @Test("singing again while the last words are still coming keeps each take's words, and the second take's display")
    func again() async throws {
        let rig = try await countingIn()
        await singAnA(rig)
        rig.recognizer.hear("shine on")
        try await playToTheEnd(rig)
        #expect(rig.studio.session.takes.count == 1)
        let takesAsked = { rig.studio.stream.entries.filter { $0.event == "vocal.record_topline" }.count }
        rig.studio.sing()
        await rig.settle { takesAsked() == 2 && rig.studio.status.kind == .recording }
        #expect(rig.studio.session.takes.first?.lyrics == "shine on")

        // The first take's wait for words runs out while the second is sung.
        rig.scheduler.advance(by: 2.6)
        try await Task.sleep(for: .milliseconds(30))
        rig.scheduler.advance(by: 0.01)
        #expect(rig.studio.hud.isVisible)
        #expect(rig.studio.status.kind == .recording)
        rig.recognizer.hear("bring in a bass line") // sung, so not a command
        try await Task.sleep(for: .milliseconds(30))
        #expect(!rig.studio.session.song.tracks.contains { $0.role == .bass })
        try await playToTheEnd(rig)
        #expect(rig.studio.session.takes.count == 2)
        rig.scheduler.advance(by: 2.6)
        await rig.settle { rig.studio.session.takes.last?.lyrics.isEmpty == false }
        #expect(rig.studio.session.takes.map(\.lyrics) == ["shine on", "bring in a bass line"])
    }

    @Test("a phrase still being finished when the next take starts goes to the take it was sung for")
    func lateWords() async throws {
        let rig = try await countingIn()
        await singAnA(rig)
        rig.recognizer.hear("shine", isFinal: false)
        try await playToTheEnd(rig)
        rig.studio.sing()
        await rig.settle { rig.studio.hud.isVisible && rig.studio.status.kind == .recording && rig.studio.status.text.hasPrefix("SING IN") }
        rig.recognizer.hear("shine on")
        #expect(rig.studio.session.takes.map(\.lyrics) == ["shine on"])
        rig.recognizer.hear("all night long")
        try await playToTheEnd(rig)
        #expect(rig.studio.session.takes.map(\.lyrics) == ["shine on", "all night long"])
        // More words for the second, after its notes: they add to the ones it has, in the same stream entry.
        rig.recognizer.hear("with you")
        #expect(rig.studio.session.takes.map(\.lyrics) == ["shine on", "all night long with you"])
        #expect(rig.studio.stream.entries.filter { $0.event == "vocal.lyrics" }.count == 2)
    }

    enum Ending: CaseIterable { case escape, newSong, mute }

    @Test("words sung into a dropped take aren't a command, however it was dropped", arguments: Ending.allCases)
    func droppedMidPhrase(_ ending: Ending) async throws {
        let rig = try await countingIn()
        rig.recognizer.holdsEnd = true // as the real recognizer: it finishes the phrase before it stops
        rig.recognizer.hear("bring in a", isFinal: false)
        switch ending {
        case .escape: rig.studio.cancelTake()
        case .newSong: rig.studio.startNewSong()
        case .mute:
            rig.studio.toggleMicMute()
            rig.scheduler.advance(by: 0.05)
        }
        await rig.settle { !rig.studio.hud.isVisible || rig.studio.status.kind != .recording }
        let said = rig.studio.stream.entries.filter { $0.event == "voice.prompt" }.count
        rig.recognizer.hear("bring in a bass line")
        try await Task.sleep(for: .milliseconds(30))
        #expect(rig.studio.stream.entries.filter { $0.event == "voice.prompt" }.count == said)
        #expect(!rig.studio.session.song.tracks.contains { $0.role == .bass })
        #expect(rig.studio.session.takes.isEmpty)
    }

    @Test("losing the sound just after a take keeps the words already heard")
    func soundLostAfter() async throws {
        struct Gone: Error {}
        let rig = try await countingIn()
        await singAnA(rig)
        rig.recognizer.hear("shine on")
        rig.recognizer.hear("all night", isFinal: false)
        try await playToTheEnd(rig)
        rig.engine.onDeviceChange?(Gone())
        #expect(rig.studio.session.takes.map(\.lyrics) == ["shine on"])
        rig.recognizer.hear("all night long") // and the phrase it cut into
        #expect(rig.studio.session.takes.map(\.lyrics) == ["shine on all night long"])
    }

    @Test("another output device drops the take being sung, says so, and the music plays on")
    func outputChanged() async throws {
        let rig = try await countingIn()
        rig.engine.onDeviceChange?(nil)
        #expect(rig.studio.status.answer?.text == "The sound output changed, so the take was dropped")
        #expect(rig.studio.stream.entries.last?.event == "system.notice")
        #expect(rig.studio.status.kind == .listening && rig.studio.session.takes.isEmpty)
        #expect(rig.studio.playback.isRunning && rig.engine.isPlaying)

        // With no take being sung there's nothing to say.
        let entries = rig.studio.stream.entries.count
        rig.engine.onDeviceChange?(nil)
        #expect(rig.studio.stream.entries.count == entries)
    }

    @Test("a take can be dropped while the mic is still opening, by Escape or by another song", arguments: [true, false])
    func cancelWhileOpening(byEscape: Bool) async throws {
        let rig = try Rig()
        rig.mic.isOpening = true
        await rig.say("add some drums")
        await rig.say(ask)
        await rig.settle { rig.studio.hud.isVisible }
        #expect(rig.studio.hud.isVisible && rig.mic.deliver == nil)
        if byEscape { #expect(rig.studio.cancelTake()) } else { rig.studio.startNewSong() }
        #expect(!rig.studio.cancelTake())
        rig.scheduler.advance(by: 0.01)
        #expect(!rig.studio.hud.isVisible)

        rig.mic.isOpening = false
        await rig.settle { rig.mic.deliver != nil }
        try await Task.sleep(for: .milliseconds(30))
        #expect(rig.studio.status.kind == .listening && !rig.studio.hud.isVisible)
        #expect(rig.studio.session.takes.isEmpty)
        rig.recognizer.hear("bring in a bass line") // speech is for commands again
        await rig.settle { rig.studio.session.song.tracks.contains { $0.role == .bass } }
        #expect(rig.studio.session.song.tracks.contains { $0.role == .bass })
    }
}
