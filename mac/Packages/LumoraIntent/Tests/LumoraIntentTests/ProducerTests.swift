import Foundation
import LumoraCore
import Testing
@testable import LumoraIntent

/// src/main.ts's handle() and runSongCommand(): a sentence applied to the session, songs saved, opened and
/// started by voice.
@MainActor
@Suite struct ProducerTests {
    private final class NoTime: Scheduler {
        func schedule(after delay: Duration, _ work: @escaping @MainActor () -> Void) -> ScheduledWork { ScheduledWork {} }
    }

    private final class FullDisk: KeyValueStore {
        func value(forKey key: String) throws -> String? { nil }
        func setValue(_ value: String, forKey key: String) throws { throw StorageError.full }
        func setAside(_ key: String) throws -> String { throw StorageError.full }
    }

    private let library = SongLibrary(store: MemoryStore())
    private let session = Session()
    private let document: SongDocument

    init() {
        document = SongDocument(
            library: library,
            session: session,
            events: .init(onSwitch: { _ in }, onStorageProblem: { _ in }),
            scheduler: NoTime()
        )
    }

    private func producer(_ transport: ReplayTransport, timeout: Duration = .seconds(20)) -> Producer {
        Producer(interpreter: IntentInterpreter(transport: transport, timeout: timeout), session: session, document: document, library: library)
    }

    private let chords = Op(.addTrack, track: Track(.chords))

    @Test func `undo, redo and going back are carried out, and answered in the words that made the change`() async {
        let drums = Op(.addTrack, track: Track(.drums))
        let producer = producer(ReplayTransport([
            "add some chords": .answer(.reply("Chords, coming up", [chords])),
            "add drums": .answer(.reply("Drums in", [drums])),
            "undo": .answer(Intent(reply: "Taking that back", ops: [], songCommand: SongCommand(.undo))),
            "redo": .answer(Intent(reply: "Putting that back", ops: [], songCommand: SongCommand(.redo))),
            "before the chords": .answer(Intent(reply: "", ops: [], songCommand: SongCommand(.back, name: "chords"))),
            "before the piano": .answer(Intent(reply: "", ops: [], songCommand: SongCommand(.back, name: "piano"))),
        ]))
        #expect(await producer.say("undo").answer == "Nothing to take back")
        _ = await producer.say("add some chords")
        _ = await producer.say("add drums")
        let undone = await producer.say("undo")
        #expect(undone.answer == "Took back “add drums”" && undone.songEvent == nil)
        #expect(session.song.tracks.map(\.role) == [.chords])
        #expect(await producer.say("redo").answer == "Put back “add drums”")
        #expect(session.song.tracks.map(\.role) == [.chords, .drums])
        #expect(await producer.say("redo").answer == "Nothing to put back")
        #expect(await producer.say("before the piano").answer == "I can't find “piano” in what we've done")
        #expect(await producer.say("before the chords").answer == "Back to before “add some chords”")
        #expect(session.song.tracks.isEmpty)
    }

    @Test func `try a few plays them and says what they are; the second one keeps the second`() async throws {
        let bass = Op(.addTrack, track: Track(.bass)), drums = Op(.addTrack, track: Track(.drums))
        // Claude is never asked about trying or choosing: only the sentences listed here would get an answer.
        let transport = ReplayTransport([
            "add bass and drums": .answer(.reply("In", [bass, drums])),
            "louder drums": .answer(.reply("Louder", [Op(.updateTrack, track: Track(.drums).with { $0.volume = 1 })])),
        ])
        let producer = producer(transport)
        #expect(await producer.say("try a few grooves").answer == "") // an empty song: not a try, and Claude has no answer either
        _ = await producer.say("add bass and drums")
        let before = session.song
        #expect(await producer.say("the second one").answer == "") // nothing is being tried: not a choice

        let trying = await producer.say("try a few bass lines")
        #expect(trying.answer == "Trying 3 bass lines: disco octaves, live, walking. Say “the second one”, or “none of them”")
        #expect(trying.interpretation.via.contains("rules") && session.trying?.playing == 0 && session.heard.tracks[0].pattern == .discoOctaves)
        #expect(session.song == before)
        session.hearNext()
        #expect(await producer.say("the third one").answer == "Kept: walking")
        #expect(session.trying == nil && session.song.tracks[0].pattern == .walking && session.changes.last == "try a few bass lines: walking")
        #expect(session.recent.suffix(2).map(\.reply) == [trying.answer, "Kept: walking"])

        // None of them; and asking for one that isn't there keeps the try going.
        _ = await producer.say("try a few grooves")
        #expect(await producer.say("number seven").answer == "" && session.trying != nil) // not a place: read as itself
        #expect(await producer.say("none of them").answer == "Back to how it was")
        #expect(session.song.tracks[1].pattern == Track(.drums).pattern && session.song.tracks[0].pattern == .walking)
        #expect(await producer.say("none of them").answer == "")

        // Something else said while they play is said of the song, and ends the try with none kept.
        _ = await producer.say("try a few drum beats")
        #expect(await producer.say("some more").answer.hasPrefix("Trying 3 drum beats: "))
        let kept = session.song
        _ = await producer.say("louder drums")
        #expect(session.trying == nil && session.song.tracks[1].volume == 1 && session.song.tracks[1].pattern == kept.tracks[1].pattern)
        #expect(session.changes.suffix(2) == ["try a few bass lines: walking", "louder drums"])
        // Undo while they play keeps none.
        let now = session.song
        _ = await producer.say("try a few sounds for the bass")
        #expect(session.heard != now && session.song == now)
        #expect(await producer.say("undo").answer == "Took back “try a few bass sounds”" && session.heard == now)
        #expect(await producer.say("try a few sounds for the tuba").answer.hasPrefix("Trying 3 drums sounds")) // no tuba named as a part: the part changed last
    }

    @Test func `what a sentence did is named in plain words with the real term, whoever read it`() async {
        let drums = Track(.drums)
        let producer = producer(ReplayTransport([
            "give me drums": .answer(.reply("Drums in", [Op(.addTrack, track: drums)])),
            "make it bounce": .answer(.reply("Bouncing", [Op(.updateTrack, track: drums.with { $0.swing = 0.3 }), Op(.setTempo, bpm: 100)])),
            "nice": .answer(.reply("Thanks", [])),
        ]))
        #expect(await producer.say("give me drums").changes.map(\.plain) == ["Drums come in"])
        let bounce = await producer.say("make it bounce")
        #expect(bounce.answer == "Bouncing" && bounce.changes.map(\.line) == ["Slower: tempo 120 → 100 BPM", "Bouncier (drums): swing 0% → 30%"])
        #expect(await producer.say("nice").changes.isEmpty)
        // Taking it back names what went; keeping one of a few names what it was.
        #expect(await producer.say("undo").changes.map(\.line) == ["Faster: tempo 100 → 120 BPM", "Straighter (drums): swing 30% → 0%"])
        _ = await producer.say("try a few drum beats")
        let kept = await producer.say("the second one")
        #expect(kept.changes.count == 1 && kept.changes[0].line.hasPrefix("Plays a different part (drums): pattern "))
        // Another song is not a change to this one.
        #expect(await producer.say("new song").changes.isEmpty)
    }

    @Test func `what can I say, and what's missing, are answered by the app`() async {
        let producer = producer(ReplayTransport(["add drums": .answer(.reply("In", [Op(.addTrack, track: Track(.drums))]))]))
        let empty = await producer.say("what can I say?")
        #expect(empty.answer == "You could say “something for a rainy Sunday”, “a night drive through the city” or “give me a disco beat”" && empty.interpretation.via.contains("rules"))
        #expect(await producer.say("what's missing?").answer == "There's nothing playing yet. Say how it should feel. Try saying “something for a rainy Sunday”")
        _ = await producer.say("add drums")
        #expect(await producer.say("What’s missing").answer == "The bottom is empty: there's no bass. Try saying “add a bass line”")
        #expect(await producer.say("help").answer == "You could say “add a bass line”, “try a few drum beats” or “make it happier”")
        _ = await producer.say("try a few drum beats")
        #expect(await producer.say("what can I say").answer == "You could say “the second one”, “none of them” or “some more”")
        #expect(session.trying != nil && session.recent.last?.reply.hasPrefix("You could say") == true)
    }

    @Test func `a part that's pointed at is what it means, to the rules and to Claude`() async {
        let transport = ReplayTransport([
            "add parts": .answer(.reply("In", [Op(.addTrack, track: Track(.bass)), Op(.addTrack, track: Track(.keys))])),
            "make it brighter": .answer(.reply("Brighter", [])),
            "make the bass brighter": .answer(.reply("Brighter", [])),
        ])
        let producer = producer(transport)
        _ = await producer.say("add parts")
        session.point(at: .part("bass"))
        // Claude is told in the sentence; what's remembered is what was said.
        _ = await producer.say("make it brighter")
        #expect(transport.requests.last?.transcript == "make it brighter (said while pointing at the bass part)")
        #expect(session.recent.last?.said == "make it brighter")
        // A part that's named is the one meant, so the pointing isn't mentioned.
        _ = await producer.say("make the bass brighter")
        #expect(transport.requests.last?.transcript == "make the bass brighter")
        // The rules: Claude has no answer for this one, and the part changed last was the keys.
        #expect(session.lastTrackId == "keys")
        let louder = await producer.say("make it louder")
        #expect(louder.changes.map(\.plain) == ["Louder (bass)"] && session.pointed == .part("bass"))
        #expect(await producer.say("try a few").answer.hasPrefix("Trying 3 bass lines"))
        #expect(await producer.say("what can I say?").answer.contains("“the second one”"))
        // Let go, a sentence is sent as it was said.
        _ = await producer.say("none of them")
        // Keeping the song is about the song: its name is sent as it was said.
        _ = await producer.say("save this as sunset")
        #expect(transport.requests.filter { $0.transcript.hasPrefix("save") }.allSatisfy { $0.transcript == "save this as sunset" })
        #expect(session.pointed == .part("bass"))
        session.point(at: nil)
        _ = await producer.say("make it brighter")
        #expect(session.pointed == nil && transport.requests.last?.transcript == "make it brighter")
    }

    @Test func `with a section pointed at, a part is dropped from there and loop this stays there`() async throws {
        let producer = producer(ReplayTransport([
            "start": .answer(.reply("In", [Op(.addTrack, track: Track(.drums)), Op(.addTrack, track: Track(.bass)), Op(.addTrack, track: Track(.keys)), Op(.arrangeSong)])),
            "drop the bass": .answer(.reply("Gone", [Op(.removeTrack, trackId: "bass")])),
        ]))
        _ = await producer.say("start")
        let full = try #require(session.song.sections.firstIndex { $0.silent.isEmpty })
        let name = session.song.sections[full].name
        session.point(at: .section(full))
        // Claude would take the bass out of the song; pointed at a section, the rules are asked first.
        let dropped = await producer.say("drop the bass")
        #expect(dropped.answer == "bass out of the \(name)" && dropped.interpretation.via.contains("rules"))
        #expect(session.song.tracks.count == 3 && session.song.sections[full].silent == ["bass"])
        #expect(dropped.changes.map(\.plain) == ["A new shape for the song"])
        #expect(await producer.say("help").answer.hasPrefix("You could say “loop this”, “bring the bass back”"))
        #expect(await producer.say("loop this").answer == "Looping the \(name)" && session.song.form?.looping == full)
        #expect(await producer.say("bring the bass back").answer == "bass back in the \(name)")
        // Let go, the same words mean the song again.
        session.point(at: nil)
        _ = await producer.say("drop the bass")
        #expect(session.song.tracks.map(\.id) == ["drums", "keys"])
    }

    @Test func `a feeling said to an empty song is a playing loop of four parts or more, at once and without Claude`() async {
        let clock = ContinuousClock()
        for feeling in feelings {
            // Claude would take its time and make something else: it isn't asked.
            let transport = ReplayTransport(otherwise: .answer(.reply("Claude's", [Op(.addTrack, track: Track(.drums))])))
            let producer = producer(transport)
            session.replaceSong(.empty())
            let started = clock.now
            let turn = await producer.say(feeling.example)
            #expect(clock.now - started < .seconds(10), "\(feeling.example)")
            #expect(transport.requests.isEmpty && turn.interpretation.via.contains("rules"), "\(feeling.example)")
            #expect(session.song.playing && session.song.tracks.filter { !$0.muted }.count >= 4, "\(feeling.example)")
            #expect(turn.answer.hasSuffix("Say what to change") && !turn.changes.isEmpty, "\(feeling.example)")
            // Said again, there's a song now: it's a change, and Claude's to make.
            _ = await producer.say(feeling.example)
            #expect(transport.requests.count == 1 && session.song.tracks.count >= 4, "\(feeling.example)")
        }
    }

    @Test func `a feeling with a part named in it is still Claude's`() async {
        let transport = ReplayTransport(otherwise: .answer(.reply("A sad piano", [Op(.addTrack, track: Track(.keys))])))
        let turn = await producer(transport).say("a sad piano")
        #expect(transport.requests.count == 1 && turn.answer == "A sad piano" && session.song.tracks.map(\.id) == ["keys"])
    }

    @Test func `edits sent along with an undo are dropped, and the conversation remembers what was taken back`() async {
        let drums = Op(.addTrack, track: Track(.drums))
        let producer = producer(ReplayTransport([
            "add some chords": .answer(.reply("Chords, coming up", [chords])),
            "add drums": .answer(.reply("Drums in", [drums])),
            "undo and add drums": .answer(Intent(reply: "Taking that back", ops: [drums], songCommand: SongCommand(.undo))),
            "before the drums": .answer(Intent(reply: "", ops: [drums], songCommand: SongCommand(.back, name: "drums"))),
        ]))
        _ = await producer.say("add some chords")
        _ = await producer.say("add drums")
        let turn = await producer.say("undo and add drums")
        #expect(turn.answer == "Took back “add drums”" && turn.record == nil)
        #expect(session.song.tracks.map(\.role) == [.chords])
        #expect(session.canRedo && session.changes == ["add some chords"])
        #expect(session.recent.last == Exchange(said: "undo and add drums", reply: "Took back “add drums”"))
        _ = await producer.say("add drums")
        // The sentence asking to go back has the word too; it isn't the change that's found.
        #expect(await producer.say("before the drums").answer == "Back to before “add drums”")
        #expect(session.song.tracks.map(\.role) == [.chords])
    }

    @Test func `a sentence's edits go into the session`() async {
        let turn = await producer(ReplayTransport(["add some chords": .answer(.reply("Chords, coming up", [chords]))])).say("add some chords")
        #expect(session.song.tracks.map(\.id) == ["chords"])
        #expect(session.recent.last == Exchange(said: "add some chords", reply: "Chords, coming up"))
        #expect(turn.answer == "Chords, coming up")
        #expect(turn.notice == nil)
        guard case .applied(let result, let before) = turn.outcome else { Issue.record("not applied"); return }
        #expect(before.tracks.isEmpty)
        #expect(result.song == session.song)
    }

    @Test func `the offline notice shows once`() async {
        let producer = producer(ReplayTransport(otherwise: .failure(.rateLimited)))
        let first = await producer.say("make it disco")
        let second = await producer.say("faster")
        #expect(first.notice == "Claude unavailable (rate limited, using offline rules for now). Using offline rules.")
        #expect(second.notice == nil)
        #expect(second.interpretation.answeredByClaude == false)
        #expect(session.song.style == "disco")
    }

    @Test func `edits meant for a song that was replaced meanwhile are dropped`() async {
        let producer = producer(ReplayTransport(["add some chords": .slow(.milliseconds(100), .reply("", [chords]))]))
        async let turn = producer.say("add some chords")
        try? await Task.sleep(for: .milliseconds(20))
        document.startNew()
        guard case .skipped = await turn.outcome else { Issue.record("applied to the new song"); return }
        #expect(session.song.tracks.isEmpty)
    }

    @Test func `save names the song`() async {
        _ = await producer(ReplayTransport(["add some chords": .answer(.reply("", [chords]))])).say("add some chords")
        let turn = await producer(ReplayTransport(["save this as Sunset Disco": .answer(.reply("Saved", command: SongCommand(.save, name: "Sunset Disco")))]))
            .say("save this as Sunset Disco")
        #expect(turn.answer == "Saved")
        #expect(turn.songEvent == .saved(name: "Sunset Disco"))
        #expect(document.name == "Sunset Disco")
        #expect(library.find(named: "Sunset Disco") != nil)
    }

    @Test func `save without a name keeps a draft and says how to name it`() async {
        let turn = await producer(ReplayTransport(["save it": .answer(.reply("Saved", command: SongCommand(.save)))])).say("save it")
        #expect(turn.answer == "Kept as a draft. Say “save this as …” to name it.")
        #expect(turn.songEvent == nil)
    }

    @Test func `load opens a kept song by name`() async {
        let transport = ReplayTransport([
            "add some chords": .answer(.reply("", [chords])),
            "save this as Night Drive": .answer(.reply("", command: SongCommand(.save, name: "Night Drive"))),
            "new song": .answer(.reply("", command: SongCommand(.new))),
            "go back to night drive": .answer(.reply("Night Drive", [Op(.recordMelody, trackId: "lead", bars: 4)], command: SongCommand(.load, name: "Night Drive"))),
        ])
        let producer = producer(transport)
        _ = await producer.say("add some chords")
        _ = await producer.say("save this as Night Drive")
        let new = await producer.say("new song")
        #expect(new.answer == "New song")
        #expect(new.songEvent == .started(name: document.name))
        #expect(session.song.tracks.isEmpty)
        let back = await producer.say("go back to night drive")
        #expect(back.answer == "“Night Drive”")
        #expect(back.songEvent == .opened(name: "Night Drive"))
        #expect(document.name == "Night Drive")
        #expect(session.song.tracks.map(\.id) == ["chords"])
        // A recording asked for in the same breath as opening a song has no track left to go on.
        #expect(back.record == nil)
    }

    @Test func `load of a song that isn't kept says so`() async {
        let transport = ReplayTransport([
            "load disco jam": .answer(.reply("", command: SongCommand(.load, name: "Disco Jam"))),
            "open the other one": .answer(.reply("", command: SongCommand(.load))),
        ])
        let producer = producer(transport)
        let missing = await producer.say("load disco jam")
        #expect(missing.answer == "No song called “Disco Jam”")
        #expect(missing.songEvent == nil)
        #expect(await producer.say("open the other one").answer == "Which song?")
    }

    @Test func `a recording meant for a song that couldn't be opened isn't made on this one`() async {
        let lead = Op(.addTrack, track: Track(.lead))
        let sing = Op(.recordMelody, trackId: "lead", bars: 4)
        let transport = ReplayTransport(["load nothing and I'll sing": .answer(.reply("ok", [lead, sing], command: SongCommand(.load, name: "Nothing")))])
        let turn = await producer(transport).say("load nothing and I'll sing")
        #expect(turn.answer == "No song called “Nothing”")
        #expect(turn.record == nil)
    }

    @Test func `a recording meant for a new song isn't made on this one when it can't be left`() async {
        let disk = FullDisk()
        let document = SongDocument(library: SongLibrary(store: disk), session: session, events: .init(onSwitch: { _ in }, onStorageProblem: { _ in }), scheduler: NoTime())
        let lead = Op(.addTrack, track: Track(.lead))
        let sing = Op(.recordMelody, trackId: "lead", bars: 4)
        let transport = ReplayTransport(["new song, I'll sing": .answer(.reply("ok", [lead, sing], command: SongCommand(.new)))])
        let producer = Producer(interpreter: IntentInterpreter(transport: transport), session: session, document: document, library: SongLibrary(store: disk))
        let turn = await producer.say("new song, I'll sing")
        #expect(turn.answer.hasPrefix("The disk is full, so “Draft · "))
        #expect(turn.record == nil)
    }

    @Test func `a recording asked for is handed to the app`() async {
        let lead = Op(.addTrack, track: Track(.lead))
        let transport = ReplayTransport(["let me sing the lead": .answer(.reply("Sing on the next bar", [lead, Op(.recordMelody, trackId: "lead", bars: 4)]))])
        let turn = await producer(transport).say("let me sing the lead")
        #expect(turn.record == RecordRequest(trackId: "lead", bars: 4))
    }
}
