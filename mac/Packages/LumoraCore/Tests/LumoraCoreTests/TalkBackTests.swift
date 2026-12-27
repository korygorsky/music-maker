import Foundation
import Testing
@testable import LumoraCore

/// Every change named in plain words with its real term; and what the app says when words run out.
struct TalkBackTests {
    static let song = DialsTests.song()

    static func named(_ change: (inout Song) -> Void) -> [String] {
        var after = song
        change(&after)
        return nameChanges(from: song, to: after).map(\.line)
    }

    static func bass(_ change: (inout Track) -> Void) -> [String] { named { change(&$0.tracks[1]) } }

    @Test func `nothing changed, nothing said`() {
        #expect(nameChanges(from: Self.song, to: Self.song).isEmpty)
    }

    @Test func `the song's own settings`() {
        #expect(Self.named { $0.bpm += 12 } == ["Faster: tempo 120 → 132 BPM"])
        #expect(Self.named { $0.bpm = 96.5 } == ["Slower: tempo 120 → 96.5 BPM"])
        #expect(Self.named { $0.key = "D major" } == ["Happier: key D minor → D major"])
        #expect(Self.named { $0.key = "D dorian" } == ["Brighter: key D minor → D dorian"])
        #expect(Self.named { $0.key = "D phrygian" } == ["Darker: key D minor → D phrygian"])
        #expect(Self.named { $0.key = "E minor" } == ["The whole song moves to new notes: key D minor → E minor"])
        #expect(nameChanges(from: DialsTests.song { $0.key = "C major" }, to: DialsTests.song { $0.key = "C minor" }).map(\.plain) == ["Sadder"])
        #expect(Self.named { $0.style = "bossa_nova" } == ["A different feel all round: style bossa nova"])
        // Same notes, another home: nothing got sadder. The same key spelled another way is no change; nor is play or stop.
        #expect(nameChanges(from: DialsTests.song { $0.key = "C major" }, to: DialsTests.song { $0.key = "A minor" }).map(\.plain) == ["The whole song moves to new notes"])
        #expect(nameChanges(from: DialsTests.song { $0.key = "Dm" }, to: Self.song).isEmpty)
        #expect(Self.named { $0.playing.toggle() }.isEmpty)
    }

    @Test func `chords: jazzier, plainer, longer, new`() {
        #expect(Self.named { $0.progression[2].chord = "G7" } == ["Jazzier: added 7ths to the chords (Dm7 → Fmaj7 → G7)"])
        #expect(Self.named { $0.progression[0].chord = "Dm"; $0.progression[1].chord = "F" } == ["Plainer: chords back to triads (Dm → F → G)"])
        #expect(Self.named { $0.progression[0].bars = 4 } == ["The chords last longer: chord lengths 4, 1, 1 bars"])
        #expect(Self.named { $0.progression[0].bars = 1 } == ["The chords change sooner: chord lengths 1, 1, 1 bars"])
        #expect(Self.named { $0.progression[0].bars = 1; $0.progression[2].bars = 2 } == ["The chords are timed differently: chord lengths 1, 1, 2 bars"])
        #expect(Self.named { $0.progression = ["Dm", "Bb", "F", "C"].map { ChordSlot(chord: $0, bars: 1) } } == ["New chords: chord progression Dm → Bb → F → C"])
        // A flat root is a different root from the natural one.
        #expect(Self.named { $0.progression[2].chord = "Gb7" }.first?.hasPrefix("New chords") == true)
    }

    @Test func `parts coming, going and changing`() {
        #expect(Self.named { $0.tracks.append(Track(.arp)) } == ["Running notes on top: arp track: sparkle, \(Track(.arp).pattern.rawValue.replacingOccurrences(of: "_", with: " ")) pattern"])
        #expect(Self.named { $0.tracks.remove(at: 1) } == ["No more bass: track removed"])
        #expect(Self.bass { $0.instrument = .slapBass } == ["A new sound (bass): instrument synth bass → slap bass"])
        #expect(Self.bass { $0.pattern = .walking } == ["Plays a different part (bass): pattern disco octaves → walking"])
        #expect(Self.bass { $0.steps = "x...x...x...x..." } == ["A rhythm of its own (bass): custom rhythm (step pattern)"])
        #expect(Self.bass { $0.muted = true } == ["Silenced (bass): muted"])
        #expect(Self.bass { $0.octave -= 1 } == ["Lower (bass): down 1 octave"])
        #expect(Self.bass { $0.transpose = 2 } == ["The tune moves up (bass): transposed +2 semitones"])
        #expect(Self.bass { $0.rate = .sixteenth }.first?.hasPrefix("Quicker notes (bass): note rate ") == true)
        #expect(Self.bass { $0.volume = 0.5; $0.fx.reverb = 0.6 } == ["Quieter (bass): volume \(Int(Self.song.tracks[1].volume * 100))% → 50%", "More space around it (bass): reverb \(Int(Self.song.tracks[1].fx.reverb * 100))% → 60%"])
    }

    @Test func `every part of a track that can change has a plain name and a real term`() {
        // Each stored value of a track, moved one way and the other.
        var edits: [(String, (inout Track) -> Void)] = [
            ("instrument", { $0.instrument = .acidBass }), ("pattern", { $0.pattern = .walking }), ("steps", { $0.steps = "x..............." }),
            ("octave", { $0.octave += 1 }), ("transpose", { $0.transpose -= 3 }), ("muted", { $0.muted.toggle() }), ("rate", { $0.rate = .quarter }),
            ("melodyId", { $0.melodyId = "m1" }), ("lyrics", { $0.lyrics = "la la" }),
            ("volume", { $0.volume = 0.11 }), ("humanize", { $0.humanize = 0.77 }), ("swing", { $0.swing = 0.33 }),
        ]
        for field in Fx.fields { edits.append((field.name, { $0.fx[keyPath: field.path] = 0.37 })) }
        for field in Dials.fields {
            edits.append((field.name, { $0.dials[keyPath: field.path] = 0.6 }))
            edits.append((field.name, { $0.dials[keyPath: field.path] = -0.6 }))
        }
        // Nothing a track holds is left out of that list (its id and role are what it is, not something that changes).
        let held = Set(Mirror(reflecting: Self.song.tracks[1]).children.compactMap { $0.label?.trimmingCharacters(in: ["_"]) })
        #expect(held.subtracting(["id", "role", "fx", "dials"]) == Set(edits.map(\.0)).subtracting(Fx.fields.map(\.name) + Dials.fields.map(\.name)))
        var plains = Set<String>()
        for (field, edit) in edits {
            let changes = { var after = Self.song; edit(&after.tracks[1]); return nameChanges(from: Self.song, to: after) }()
            #expect(changes.count == 1, "\(field): \(changes)")
            guard let change = changes.first else { continue }
            #expect(change.plain.hasSuffix("(bass)") && !change.term.isEmpty && change.plain != change.term, "\(field)")
            // The plain name is not the term over again.
            #expect(!change.plain.lowercased().contains(field.lowercased()) || field == "fills", "\(field): \(change.plain)")
            plains.insert(change.plain)
        }
        #expect(plains.count == edits.count)
    }

    @Test func `a take or words taken away are not named as if they had come`() {
        let sung = DialsTests.song { $0.tracks[1].melodyId = "m1"; $0.tracks[1].lyrics = "la la" }
        #expect(nameChanges(from: sung, to: Self.song).map(\.line) == ["No longer plays what was sung (bass): recorded take removed", "Sings the words it was sung with (bass): lyrics cleared"])
    }

    @Test func `turned down is named as well as turned up, and the same thing done to every part is said once`() {
        let wet = DialsTests.song { $0.tracks = $0.tracks.map { $0.with { $0.fx.reverb = 0.8; $0.fx.distortion = 0.5; $0.swing = 0.4; $0.fx.filter = 0.5 } } }
        let dry = wet.with { song in song.tracks = song.tracks.map { $0.with { $0.fx.reverb = 0.1; $0.fx.distortion = 0; $0.swing = 0; $0.fx.filter = 1 } } }
        #expect(nameChanges(from: wet, to: dry).map(\.line) == [
            "Straighter (every part): swing 40% → 0%", "Drier, closer (every part): reverb 80% → 10%",
            "Cleaner (every part): distortion 50% → 0%", "Brighter, more open (every part): low-pass filter 50% → 100%",
        ])
        #expect(Self.named { $0.tracks[0].swing = 0.3; $0.tracks[1].swing = 0.3 } == ["Bouncier (drums, bass): swing 0% → 30%"])
    }

    @Test func `the song's shape`() throws {
        let arranged = applyOps(Self.song, [Op(.arrangeSong)], takes: []).song
        let made = nameChanges(from: Self.song, to: arranged).map(\.line)
        #expect(made.count == 1 && made[0].hasPrefix("Now a whole song: arrangement: intro "))
        let staying = arranged.with { $0.form?.looping = 1 }
        #expect(nameChanges(from: arranged, to: staying).map(\.line) == ["Stays on the \(arranged.sections[1].name): looping one section"])
        #expect(nameChanges(from: staying, to: arranged).map(\.line) == ["Plays all the way through again: section loop off"])
        #expect(nameChanges(from: arranged, to: arranged.with { $0.form?.sections.removeLast() }).first?.plain == "A new shape for the song")
        #expect(nameChanges(from: arranged, to: Self.song).map(\.line) == ["Back to one loop: arrangement cleared"])
    }

    // MARK: When words run out

    @Test func `what's missing is the first thing a producer would notice`() {
        func missing(_ roles: [Role], form: Bool = false, dials: Bool = false) -> String {
            var song = Song.empty()
            song.tracks = roles.map { Track($0) }
            if dials { song.tracks[0].dials.complexity = 0.5 }
            if form { song = applyOps(song, [Op(.arrangeSong)], takes: []).song }
            return whatsMissing(in: song).say
        }
        #expect(missing([]) == "give me a disco beat")
        #expect(missing([.bass, .chords]) == "add some drums")
        #expect(missing([.drums, .chords]) == "add a bass line")
        #expect(missing([.drums, .bass, .lead]) == "add some chords")
        #expect(missing([.drums, .bass, .pad]) == "add an arp")
        #expect(missing([.drums, .bass, .keys, .arp]) == "make it a song")
        #expect(missing([.drums, .bass, .keys, .vocal], form: true) == "make the drums busier")
        #expect(missing([.drums, .bass, .keys, .vocal], form: true, dials: true) == "try a few grooves")
        // A part that's muted isn't there to the ear.
        #expect(whatsMissing(in: DialsTests.song { $0.tracks[0].muted = true }).line == "The drums is there, but silenced. Try saying “unmute the drums”")
    }

    @Test(arguments: ["unmute the drums", "bring the drums back", "Bring back the drums"])
    func `a silenced part comes back when asked`(line: String) {
        let song = DialsTests.song { $0.tracks[0].muted = true }
        let intent = parseLocally(line, song: song, context: LocalContext(takes: [], lastTrackId: nil, library: LibraryView(current: "", saved: [])))
        #expect(nameChanges(from: song, to: applyOps(song, intent.ops, takes: []).song).map(\.line) == ["Back in (drums): unmuted"])
        #expect(parseLocally("mute the drums", song: Self.song, context: LocalContext(takes: [], lastTrackId: nil, library: LibraryView(current: "", saved: []))).ops.map(\.action) == [.removeTrack])
    }

    @Test func `you could say: three things that fit the song as it is`() {
        #expect(youCouldSay(.empty(), lastTrackId: nil, isTrying: false) == ["give me a disco beat", "add some chords", "add a bass line"])
        #expect(youCouldSay(Self.song, lastTrackId: "bass", isTrying: false) == ["add an arp", "try a few bass lines", "make it happier"])
        #expect(youCouldSay(Self.song.with { $0.key = "C major" }, lastTrackId: nil, isTrying: false) == ["add an arp", "try a few drum beats", "make it sadder"])
        #expect(youCouldSay(Self.song, lastTrackId: "chords", isTrying: false)[1] == "try a few chords")
        #expect(youCouldSay(Self.song.with { $0.key = "C lydian" }, lastTrackId: nil, isTrying: false)[2] == "make it sadder")
        // A part with nothing to try leaves room for the tempo, never for an undo there may be nothing behind.
        #expect(youCouldSay(Song.empty().with { $0.tracks = [Track(.lead)]; $0.bpm = 170 }, lastTrackId: nil, isTrying: false) == ["add some drums", "make it happier", "make it slower"])
        #expect(youCouldSay(Self.song, lastTrackId: "bass", isTrying: true) == ["the second one", "none of them", "some more"])
    }

    @Test func `every sentence the app suggests is one it understands without Claude`() {
        var songs = [Song.empty(), Self.song, Self.song.with { $0.key = "C major" }, applyOps(Self.song, [Op(.addTrack, track: Track(.arp)), Op(.arrangeSong)], takes: []).song]
        for roles in [[Role.bass], [.drums], [.drums, .bass], [.drums, .bass, .keys], [.drums, .bass, .keys, .lead], [.lead, .pad, .vocal]] {
            songs.append(Song.empty().with { song in song.tracks = roles.map { Track($0) } })
        }
        // Each part silenced in turn, each mode, and a fast song.
        songs += Self.song.tracks.indices.map { at in Self.song.with { $0.tracks[at].muted = true } }
        songs += modesByBrightness.map { mode in Self.song.with { $0.key = "C \(mode.rawValue)" } } + [Self.song.with { $0.bpm = 180 }]
        for song in songs {
            for last in [nil] + song.tracks.map({ Optional($0.id) }) {
                for line in youCouldSay(song, lastTrackId: last, isTrying: false) + [whatsMissing(in: song).say] {
                    let intent = parseLocally(line, song: song, context: LocalContext(takes: [], lastTrackId: last, library: LibraryView(current: "", saved: [])))
                    let tries = parseAudition(line, song: song, lastTrackId: last, isTrying: false) != nil
                    #expect(tries || nameChanges(from: song, to: applyOps(song, intent.ops, takes: []).song).isEmpty == false, "“\(line)” with \(song.tracks.map(\.id))")
                }
            }
        }
        for line in youCouldSay(Self.song, lastTrackId: nil, isTrying: true) {
            #expect(parseAudition(line, song: Self.song, lastTrackId: nil, isTrying: true) != nil)
        }
    }

    @Test(arguments: [
        ("What can I say?", Question.whatToSay), ("help", .whatToSay), ("I don't know what to say", .whatToSay), ("what can you do", .whatToSay),
        ("what should I do next?", .whatToSay), ("What's missing?", .whatsMissing), ("what does it need", .whatsMissing), ("any ideas?", .whatsMissing),
        ("I’m stuck", .whatsMissing), ("what would you add", .whatsMissing), ("what next", .whatsMissing), ("what else can I say", .whatToSay),
        ("I need help", .whatToSay), ("is anything missing?", .whatsMissing), ("now what", .whatsMissing), ("give me an idea", .whatsMissing),
    ])
    func `questions about what to say`(line: String, question: Question) {
        #expect(parseQuestion(line) == question)
    }

    @Test(arguments: ["help me make it sadder", "what can I say to make it faster", "the bass is missing something", "it needs something darker", "add what's missing", "what key is this in"])
    func `a request that only sounds like a question is read as itself`(line: String) {
        #expect(parseQuestion(line) == nil)
    }
}

private extension Song {
    func with(_ change: (inout Song) -> Void) -> Song {
        var copy = self
        change(&copy)
        return copy
    }
}
