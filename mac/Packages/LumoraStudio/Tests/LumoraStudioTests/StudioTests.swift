import Foundation
import LumoraAudio
import LumoraCore
import LumoraInput
import LumoraIntent
@testable import LumoraVisuals
import Testing
@testable import LumoraStudio

@MainActor
@Suite("Studio")
struct StudioTests {
    @Test("before Start nothing plays; a typed sentence starts it, and changes what's heard and seen")
    func typedSentence() async throws {
        let rig = try Rig()
        #expect(rig.studio.status.text == "PRESS START")
        #expect(!rig.studio.isStarted && !rig.engine.isPlaying)

        await rig.say("give me some disco drums and a bass line")
        #expect(rig.studio.isStarted && rig.engine.isPlaying)
        #expect(!rig.studio.session.song.tracks.isEmpty)
        #expect(rig.studio.chips.chips.map(\.id) == rig.studio.session.song.tracks.map(\.id))
        #expect(rig.engine.bpm == rig.studio.session.song.bpm)
        let out = try rig.engine.render(seconds: 1)
        let samples = UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength))
        #expect(samples.contains { abs($0) > 0.05 })
        #expect(rig.studio.playback.tunnel.take(dueBy: 0).shown.last?.score.tracks.map(\.id) == rig.studio.session.song.tracks.map(\.id))
        #expect(rig.studio.status.answer?.text.isEmpty == false)
    }

    @Test("without Claude the offline rules answer, and the stream says why, once")
    func offlineNotice() async throws {
        let rig = try Rig()
        await rig.say("add some drums")
        await rig.say("add a bass line")
        let notices = rig.studio.stream.entries.filter { $0.event == "system.notice" }
        #expect(notices.count == 1)
        #expect(notices[0].text.contains("Claude unavailable (the network is down). Using offline rules."))
        let prompts = rig.studio.stream.entries.filter { $0.event == "voice.prompt" }
        #expect(prompts.count == 2 && prompts.allSatisfy { $0.text.contains(#""via": "offline rules""#) })
    }

    @Test("with no client ID the notice says so")
    func noClientID() async {
        await #expect(throws: IntentFailure.notAuthorized("this copy of Lumora has no Claude client ID yet")) {
            _ = try await claudeTransport(clientID: "").interpret(SpeechContext.empty.request(for: "nice"))
        }
    }

    @Test("Claude's answer is shown with its model and edits")
    func claudeAnswer() async throws {
        let rig = try Rig(claude: FakeClaude(["faster please": Intent(reply: "130 it is", ops: [Op(.setTempo, bpm: 130), Op(.setKey, key: "D minor")])]))
        await rig.say("faster please")
        #expect(rig.studio.session.song.bpm == 130 && rig.engine.settledBpm == 130)
        #expect(rig.studio.tapButton.tempo == "130")
        #expect(rig.studio.status.answer?.text == "130 it is")
        let entry = try #require(rig.studio.stream.entries.first { $0.event == "voice.prompt" }).text
        #expect(entry.contains(#"{ "action": "compose.set_tempo", "bpm": 130 },"#))
        #expect(entry.contains(#""via": "claude-test · "#))
        #expect(!rig.studio.stream.entries.contains { $0.event == "system.notice" })
    }

    @Test("a sentence Claude was still reading when another song was opened is skipped")
    func skipped() async throws {
        let claude = FakeClaude(["add chords": Intent(reply: "ok", ops: [Op(.addTrack, track: Track(.chords))])], waits: true)
        let rig = try Rig(claude: claude)
        rig.studio.submit("add chords")
        await rig.settle { rig.studio.status.kind == .thinking }
        try await Task.sleep(for: .milliseconds(30)) // Claude has been asked
        rig.studio.startNewSong()
        claude.release()
        await rig.settle { rig.studio.stream.entries.contains { $0.isAnswer(to: "add chords") } }
        #expect(rig.studio.session.song.tracks.isEmpty)
        #expect(rig.studio.stream.entries.contains { $0.text.contains(#""skipped": "another song was opened meanwhile""#) })
        #expect(rig.studio.status.kind != .thinking)
    }

    @Test("sentences are read one at a time, in order, each against the song the last one left")
    func inOrder() async throws {
        let claude = FakeClaude([
            "add chords": Intent(reply: "", ops: [Op(.addTrack, track: Track(.chords))]),
            "lose the chords": Intent(reply: "", ops: [Op(.removeTrack, trackId: "chords")]),
        ], waits: true)
        let rig = try Rig(claude: claude)
        rig.studio.submit("add chords")
        rig.studio.submit("lose the chords")
        await rig.settle { rig.studio.status.kind == .thinking }
        try await Task.sleep(for: .milliseconds(30))
        // The second hasn't been looked at yet.
        #expect(rig.studio.stream.entries.filter { $0.event == "voice.prompt" }.count == 1)
        claude.release()
        await rig.settle { rig.studio.stream.entries.contains { $0.isAnswer(to: "lose the chords") } }
        #expect(rig.studio.session.song.tracks.isEmpty) // the other way round, they'd still be there
    }

    @Test("spoken commands go the same way as typed ones; words not finished yet are the caption")
    func speech() async throws {
        let rig = try Rig()
        rig.studio.start()
        #expect(rig.studio.status.text == "LISTENING")
        rig.recognizer.hear("bring in a vaseline", isFinal: false)
        #expect(rig.studio.status.caption == "bring in a bassline")
        rig.recognizer.hear("bring in a vaseline")
        await rig.settle { rig.studio.session.song.tracks.contains { $0.role == .bass } }
        #expect(rig.studio.session.song.tracks.map(\.role).contains(.bass))
        #expect(rig.studio.status.caption == "")
    }

    @Test("push-to-talk listens only while Space is held")
    func pushToTalk() throws {
        let rig = try Rig()
        rig.studio.toggleListenMode()
        #expect(rig.studio.status.answer?.text == "Push-to-talk: hold Space")
        rig.studio.start()
        #expect(rig.studio.status.text == "HOLD SPACE TO TALK")
        rig.studio.holdToTalk(true)
        #expect(rig.studio.status.text == "LISTENING")
        rig.studio.holdToTalk(false)
        #expect(rig.studio.status.text == "HOLD SPACE TO TALK")
    }

    @Test("mute silences the mic and the commands together")
    func mute() async throws {
        let rig = try Rig()
        rig.studio.start()
        await rig.settle { rig.studio.micMeter.state == .quiet }
        rig.studio.toggleMicMute()
        #expect(rig.studio.isMicMuted && rig.studio.micMeter.state == .muted)
        #expect(rig.studio.status.text == "MIC MUTED · SHIFT+M")
        rig.studio.toggleMicMute()
        #expect(!rig.studio.isMicMuted && rig.studio.status.text != "MIC MUTED · SHIFT+M")
    }

    @Test("the meter tells a voice from silence, and says when there's no mic")
    func meter() async throws {
        let rig = try Rig()
        rig.studio.start()
        await rig.settle { rig.mic.deliver != nil && rig.studio.micMeter.state == .quiet }
        #expect(rig.studio.micMeter.inputs.map(\.label) == ["System default: Test mic", "USB mic"])
        let voice = (0..<2048).map { Float(0.1 * sin(Double($0) * 0.03)) }
        rig.mic.deliver?(MicSamples(samples: voice, sampleRate: 48_000, hostTime: hostSeconds()))
        await rig.settle { rig.studio.micMeter.state == .hearing }
        #expect(rig.studio.micMeter.state == .hearing)
        #expect(rig.studio.micMeter.trace.latest == voice)

        let deaf = try Rig()
        deaf.mic.error = .noInput
        deaf.studio.start()
        await deaf.settle { deaf.studio.micMeter.state == .blocked }
        #expect(deaf.studio.micMeter.help == "The microphone isn't available: No microphone")
    }

    @Test("try a few: each version plays for a pass of the loop, starting at its top, until one is kept")
    func tryAFew() async throws {
        let rig = try Rig()
        await rig.say("add some drums")
        await rig.say("add a bass line")
        let before = rig.studio.session.song
        #expect(!rig.studio.trying.isShown)
        await rig.say("try a few bass lines")
        let panel = rig.studio.trying
        #expect(panel.title == "bass lines" && panel.choices.map(\.isPlaying) == [true, false, false])
        #expect(rig.studio.status.answer?.text.hasPrefix("Trying 3 bass lines: ") == true)
        // What plays is the first version; the song, and so what gets saved, is as it was.
        #expect(rig.studio.session.song == before && rig.studio.session.heard.tracks != before.tracks)

        // Played through: when each next one was asked for, and the step the engine was on.
        var turns: [(playing: Int, step: Int)] = []
        let loop = before.loopBars * stepsPerBar, pass = Audition.passBars(loopBars: before.loopBars) * stepsPerBar
        var playing = 0, chatted = false
        for _ in 0..<Int(4 * Double(pass) * 15 / before.bpm / 0.1) where turns.count < 4 {
            try rig.play(0.1)
            // Something said late in a pass doesn't start the pass again.
            if turns.count == 1, !chatted, rig.engine.currentStep % pass > pass * 3 / 5 {
                chatted = true
                await rig.say("lovely")
            }
            let now = panel.choices.firstIndex { $0.isPlaying } ?? -1
            if now != playing { turns.append((now, rig.engine.currentStep)); playing = now }
        }
        #expect(turns.map(\.playing) == [1, 2, 0, 1] && chatted)
        // Asked for in the last bar of a pass, so it comes in on the top of the loop; and a pass apart.
        for turn in turns { #expect((loop - stepsPerBar..<loop).contains(turn.step % loop), "step \(turn.step)") }
        for (a, b) in zip(turns, turns.dropFirst()) { #expect(abs(b.step - a.step - pass) <= 2) }
        #expect(rig.studio.status.answer?.text == "2 of 3: \(panel.choices[1].name)")
        #expect(rig.studio.session.changes.count == 2) // nothing remembered while they go round

        // A click keeps one, and the going round stops.
        rig.studio.keepTried(2)
        #expect(!panel.isShown && rig.studio.status.answer?.text == "Kept: \(rig.studio.session.changes.last!.split(separator: ": ").last!)")
        let kept = rig.studio.session.song
        try rig.play(Double(pass) * 15 / before.bpm * 2.5)
        #expect(rig.studio.session.song == kept && rig.studio.session.changes.count == 3)

        // "None" is the song as it was before; paused, nothing moves on.
        await rig.say("try a few grooves")
        rig.studio.togglePlaying()
        try rig.play(Double(pass) * 15 / before.bpm * 2)
        #expect(panel.choices.map(\.isPlaying) == [true, false, false])
        rig.studio.keepNoneTried()
        #expect(!panel.isShown && rig.studio.session.song.tracks == kept.tracks && rig.studio.status.answer?.text == "Back to how it was")
        rig.studio.keepNoneTried()
        rig.studio.keepTried(0)
        #expect(rig.studio.stream.entries.compactMap(\.event).suffix(2) == ["voice.prompt", "try.none"])
    }

    @Test("the answer names what changed, and you-could-say follows the song")
    func talksBack() async throws {
        let rig = try Rig()
        #expect(rig.studio.hints.isEmpty) // nothing is offered before Start
        await rig.say("add some drums")
        #expect(rig.studio.status.answer?.changes.count == 1 && rig.studio.status.answer?.changes.first?.hasPrefix("Drums come in: drums track: ") == true)
        #expect(rig.studio.hints == ["add a bass line", "try a few drum beats", "make it happier"])
        // A click on one says it.
        await rig.say(rig.studio.hints[0])
        #expect(rig.studio.session.song.tracks.map(\.role) == [.drums, .bass] && rig.studio.hints.first == "add some chords")
        await rig.say("what's missing?")
        #expect(rig.studio.status.answer?.text == "The middle is empty: nothing is playing the chords. Try saying “add some chords”")
        #expect(rig.studio.status.answer?.changes == [])
        await rig.say("try a few bass lines")
        #expect(rig.studio.hints == ["the second one", "none of them", "some more"])
        // An answer names three changes at most, and counts the rest.
        await rig.say("add piano, strings, an arp, a lead and a pad")
        let named = try #require(rig.studio.status.answer?.changes)
        #expect(named.count <= StatusLine.changesShown + 1 && (named.count <= StatusLine.changesShown || named.last?.hasPrefix("and ") == true))
    }

    @Test("from a feeling to a full song, following what the app says you could say")
    func firstRun() async throws {
        let rig = try Rig()
        let first = feelings[0].example
        await rig.say(first)
        #expect(rig.studio.isPlaying && rig.studio.session.song.tracks.count >= 4 && rig.studio.chips.chips.count >= 4)
        #expect(rig.studio.status.answer?.text.hasPrefix("A rainy day") == true)
        // Then the first suggestion each time, until it's a song with a beginning and an end.
        var said = [first]
        while rig.studio.session.song.form == nil, said.count < 6 {
            let next = try #require(rig.studio.hints.first)
            #expect(!said.contains(next), "offered “\(next)” twice")
            said.append(next)
            await rig.say(next)
        }
        #expect(rig.studio.session.song.form != nil && rig.studio.strip.map.isSong, "\(said)")
        #expect(rig.studio.session.changes.count == said.count)
    }

    @Test("a click on a lane points at that part, and one on a section at that section")
    func pointing() async throws {
        let rig = try Rig()
        rig.studio.point(atPart: "drums") // nothing to point at before Start
        #expect(rig.studio.pointedName == nil)
        await rig.say("add some drums")
        await rig.say("add a bass line")
        rig.studio.point(atPart: "drums")
        #expect(rig.studio.pointedName == "drums" && rig.studio.chips.chips.map(\.isPointed) == [true, false])
        #expect(rig.studio.status.answer?.text == "Pointing at the drums: what you say next is about it")
        #expect(rig.studio.hints == ["try a few drum beats", "make it louder", "make it busier"])
        #expect(rig.studio.stream.entries.last?.event == "point.at")
        // The part changed last was the bass; what's said now is about the drums.
        await rig.say("make it busier")
        #expect(rig.studio.session.song.tracks[0].dials.complexity > 0 && rig.studio.session.song.tracks[1].dials.complexity == 0)
        #expect(rig.studio.hints.contains("make it simpler"))
        // Another part takes the pointing over; the same one again lets go.
        rig.studio.point(atPart: "bass")
        #expect(rig.studio.chips.chips.map(\.isPointed) == [false, true])
        rig.studio.point(atPart: "bass")
        #expect(rig.studio.pointedName == nil && rig.studio.chips.chips.map(\.isPointed) == [false, false])
        #expect(rig.studio.status.answer?.text == "No longer pointing at the bass" && rig.studio.stream.entries.last?.event == "point.clear")
        rig.studio.point(atPart: "tuba")
        #expect(rig.studio.pointedName == nil)

        // A loop's chords can't be pointed at; a song's sections can.
        rig.studio.point(atBar: 0)
        #expect(rig.studio.strip.pointed == nil)
        await rig.say("make it a song")
        let map = rig.studio.strip.map
        let second = try #require(map.parts.dropFirst().first)
        rig.studio.point(atBar: second.startBar + 1)
        #expect(rig.studio.strip.pointed == second.id && rig.studio.pointedName == second.label)
        #expect(rig.studio.hints.first == "loop this")
        // A click there again is only a jump; letting go is its own button.
        let said = rig.studio.stream.entries.count
        rig.studio.point(atBar: second.startBar)
        #expect(rig.studio.strip.pointed == second.id && rig.studio.stream.entries.count == said)
        rig.studio.letGo()
        #expect(rig.studio.strip.pointed == nil && rig.studio.status.answer?.text == "No longer pointing at the \(second.label)")
        rig.studio.letGo()
        rig.studio.point(atBar: second.startBar)
        await rig.say("loop this")
        #expect(rig.studio.session.song.form?.looping == second.id && rig.studio.hints.first == "play the whole song")
        // The song gone back to a loop, there's no section left to point at.
        await rig.say("back to just the loop")
        #expect(rig.studio.strip.pointed == nil && rig.studio.pointedName == nil)
    }

    @Test("a chip click mutes its track, and it comes back")
    func chipMute() async throws {
        let rig = try Rig()
        await rig.say("add some drums")
        rig.studio.toggleTrack("drums")
        #expect(rig.studio.chips.chips.first?.isMuted == true)
        #expect(rig.studio.status.answer?.text == "drums muted")
        #expect(rig.studio.stream.entries.last?.event == "track.mute")
        rig.studio.toggleTrack("drums")
        #expect(rig.studio.chips.chips.first?.isMuted == false)
        rig.studio.toggleTrack("nobody")
        #expect(rig.studio.stream.entries.last?.event == "track.unmute")
    }

    @Test("pause stops the loop and play starts it")
    func pause() async throws {
        let rig = try Rig()
        rig.studio.togglePlaying() // nothing to pause before Start
        #expect(rig.studio.session.song.playing)
        await rig.say("add some drums")
        rig.studio.togglePlaying()
        #expect(!rig.engine.isPlaying && !rig.studio.isPlaying)
        rig.studio.togglePlaying()
        #expect(rig.engine.isPlaying && rig.studio.isPlaying)
    }

    @Test("when the sound has stopped, P brings it back and the song plays on")
    func soundLost() async throws {
        struct Gone: Error {}
        let rig = try Rig()
        await rig.say("add some drums")
        rig.engine.shutdown()
        #expect(!rig.studio.playback.isRunning)
        rig.engine.onDeviceChange?(Gone())
        #expect(rig.studio.status.answer?.text == "No sound: couldn't open the output")
        #expect(rig.studio.stream.entries.last?.text.contains("Press P to try again") == true)
        await rig.say("I want to put in a lead line, I'll sing it to you")
        #expect(rig.studio.status.answer?.text == "No sound, so there's no beat to sing to")

        rig.studio.togglePlaying()
        #expect(rig.studio.playback.isRunning && rig.studio.isPlaying && rig.engine.isPlaying)
        rig.studio.togglePlaying() // and now it pauses, as ever
        #expect(!rig.studio.isPlaying)
        rig.engine.shutdown()
        rig.studio.togglePlaying() // paused with the sound gone: P means play
        #expect(rig.studio.playback.isRunning && rig.studio.isPlaying)
    }

    @Test("tapping sets the song's tempo and logs the run")
    func tap() throws {
        let rig = try Rig()
        rig.studio.tapTempo(at: 1) // not before Start
        #expect(rig.studio.tapButton.beats == 0)
        rig.studio.start()
        for beat in 0..<4 { rig.studio.tapTempo(at: 5 + Double(beat) * 0.6) }
        #expect(rig.studio.session.song.bpm == 100 && rig.engine.settledBpm == 100)
        rig.scheduler.advance(by: 2.1)
        #expect(rig.studio.status.answer?.text == "100 BPM")
        #expect(rig.studio.stream.entries.last?.text.contains(#""taps": 4"#) == true)
    }

    @Test("the energy the tunnel gets follows the music")
    func energy() async throws {
        let rig = try Rig()
        await rig.say("give me some disco drums and a bass line")
        _ = try rig.engine.render(seconds: 1)
        #expect(rig.engine.energy > 0.1)
        #expect(rig.studio.playback.tunnel.take(dueBy: 0).energy == Float(rig.engine.energy))
    }
}

@MainActor
@Suite("Songs are kept")
struct KeepingSongsTests {
    @Test("the last song comes back at the next launch, and plays from Start")
    func resume() async throws {
        let store = MemoryStore()
        let first = try Rig(store: store)
        #expect(first.studio.resumeText == nil)
        await first.say("give me some disco drums and a bass line")
        let song = first.studio.session.song
        first.studio.saveNow() // quitting: no waiting for the autosave

        let second = try Rig(store: store)
        #expect(second.studio.session.song == song)
        let text = try #require(second.studio.resumeText)
        #expect(text.hasPrefix("Picks up where you left off: Draft · ") && text.contains("BPM · 2 tracks · saved just now"))
        #expect(!second.engine.isPlaying && second.studio.chips.chips.isEmpty)
        second.studio.start()
        #expect(second.engine.isPlaying)
        #expect(second.studio.chips.chips.map(\.id) == song.tracks.map(\.id))
    }

    @Test("songs that can't be read are kept as they were, and the start screen says where")
    func damaged() async throws {
        let store = MemoryStore(["music-maker.songs": "[{\"id\":\"a\",\"na"])
        let rig = try Rig(store: store)
        let problem = try #require(rig.studio.songsProblem)
        #expect(problem.contains("can't be read") && rig.studio.stream.entries.last?.text.contains("can't be read") == true)
        await rig.say("add some drums")
        rig.studio.saveNow()
        #expect(SongLibrary(store: store).list().count == 1)
        #expect(store.data.values.contains("[{\"id\":\"a\",\"na"))
        #expect(try Rig(store: store).studio.songsProblem == nil)
    }

    @Test("edits are saved by themselves shortly after")
    func autosave() async throws {
        let store = MemoryStore()
        let rig = try Rig(store: store)
        await rig.say("add some drums")
        #expect(SongLibrary(store: store).list().isEmpty)
        rig.scheduler.advance(by: 0.5)
        #expect(SongLibrary(store: store).list().map(\.song) == [rig.studio.session.song])
    }

    @Test("starting fresh keeps the old song")
    func startFresh() async throws {
        let store = MemoryStore()
        let first = try Rig(store: store)
        await first.say("add some drums")
        first.studio.saveNow()
        let second = try Rig(store: store)
        second.studio.startNewSong()
        #expect(second.studio.resumeText == nil && second.studio.session.song.tracks.isEmpty)
        #expect(SongLibrary(store: store).list().count == 1)
        #expect(second.studio.stream.entries.isEmpty) // nothing is logged before Start
    }

    @Test("a song that can't be saved stays open, the panel says why, and quitting saves it once there's room")
    func fullDisk() async throws {
        let disk = Disk()
        let rig = try Rig(store: disk)
        await rig.say("add some drums")
        let song = rig.studio.session.song
        disk.isFull = true
        rig.studio.songs.open()
        rig.studio.songs.startNew()
        #expect(rig.studio.songs.isOpen && rig.studio.songs.note.contains("stays open until it's saved"))
        #expect(rig.studio.session.song == song)
        #expect(rig.studio.stream.entries.contains { $0.text.contains("Lumora keeps trying") })
        #expect(rig.studio.saveNow()?.hasPrefix("The disk is full: “Draft · ") == true) // what quitting asks about
        disk.isFull = false
        #expect(rig.studio.saveNow() == nil)
        #expect(try Rig(store: disk).studio.session.song == song)
    }

    @Test("the songs panel names, opens and deletes songs")
    func panel() async throws {
        let rig = try Rig()
        let songs = rig.studio.songs
        await rig.say("add some drums")
        songs.open()
        #expect(songs.isOpen && songs.name == "") // a draft has no name to edit
        songs.save()
        #expect(songs.note == "Give the song a name")
        songs.name = "Sunset"
        songs.save()
        #expect(songs.note == "Saved “Sunset”")
        #expect(songs.rows.map(\.name) == ["Sunset"] && songs.rows[0].isOpen && !songs.rows[0].isDraft)
        #expect(rig.studio.stream.entries.last?.event == "session.save")

        songs.startNew()
        #expect(!songs.isOpen && rig.studio.session.song.tracks.isEmpty)
        await rig.say("add a bass line")
        songs.open()
        #expect(songs.rows.map(\.isOpen).filter { $0 }.count <= 1)
        let sunset = try #require(songs.rows.first { $0.name == "Sunset" })
        songs.open(sunset)
        #expect(!songs.isOpen && rig.studio.session.song.tracks.map(\.role) == [.drums])
        #expect(rig.studio.status.answer?.text == "“Sunset”")

        songs.open()
        let draft = try #require(songs.rows.first { $0.isDraft })
        songs.delete(draft)
        #expect(songs.rows.map(\.name) == ["Sunset"] && songs.note.hasPrefix("Deleted “Draft"))
        songs.delete(songs.rows[0]) // the open one stays
        #expect(songs.rows.count == 1)
    }

    @Test("songs saved, opened and started out loud are logged")
    func spokenCommands() async throws {
        let rig = try Rig(claude: FakeClaude([
            "drums": Intent(reply: "", ops: [Op(.addTrack, track: Track(.drums))]),
            "save this as Night Drive": Intent(reply: "Saved", ops: [], songCommand: SongCommand(.save, name: "Night Drive")),
            "new song": Intent(reply: "", ops: [], songCommand: SongCommand(.new)),
            "load night drive": Intent(reply: "", ops: [], songCommand: SongCommand(.load, name: "night drive")),
            "load nothing": Intent(reply: "", ops: [], songCommand: SongCommand(.load, name: "nothing")),
        ]))
        for sentence in ["drums", "save this as Night Drive", "new song", "load night drive", "load nothing"] { await rig.say(sentence) }
        let events = rig.studio.stream.entries.compactMap(\.event)
        #expect(events == ["session.start", "voice.prompt", "voice.prompt", "session.save", "voice.prompt", "session.new", "voice.prompt", "session.open", "voice.prompt"])
        #expect(rig.studio.status.answer?.text == "No song called “nothing”")
    }
}
