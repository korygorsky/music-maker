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

    @Test func `sentences are read one at a time, each against the song the last one left`() async {
        let transport = ReplayTransport([
            "add some chords": .slow(.milliseconds(80), .reply("", [chords])),
            "faster": .answer(.reply("", [Op(.setTempo, bpm: 130)])),
        ])
        let producer = producer(transport)
        // Both are said before either is answered; tasks made on the main actor start in the order they're made.
        let first = Task { await producer.say("add some chords") }
        let second = Task { await producer.say("faster") }
        _ = await (first.value, second.value)
        #expect(transport.requests.map(\.transcript) == ["add some chords", "faster"])
        #expect(transport.requests.last?.song.tracks.map(\.id) == ["chords"])
        #expect(session.song.bpm == 130)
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

    @Test func `a recording asked for is handed to the app`() async {
        let lead = Op(.addTrack, track: Track(.lead))
        let transport = ReplayTransport(["let me sing the lead": .answer(.reply("Sing on the next bar", [lead, Op(.recordMelody, trackId: "lead", bars: 4)]))])
        let turn = await producer(transport).say("let me sing the lead")
        #expect(turn.record == RecordRequest(trackId: "lead", bars: 4))
    }
}
