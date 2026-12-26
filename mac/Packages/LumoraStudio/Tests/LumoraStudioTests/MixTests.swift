import AVFoundation
import LumoraAudio
import LumoraCore
import Testing
@testable import LumoraStudio

/// The mix nobody asked for: parts placed by role, the whole song brought to one loudness. Every render here
/// is what the app plays: one pass, the make-up estimated from what's in the song.
@MainActor
struct MixTests {
    nonisolated static let chords = "D minor 7, two bars, into F major 7, into G"

    static func song(_ sentences: String...) -> Song { SpokenSong.make(saying: sentences).song }

    static func measure(_ song: Song, solo: String? = nil) async throws -> MixMeasurement {
        MixMeter.measure(try await SongRender.render(song, seconds: 6, library: nil, solo: solo))
    }

    @Test func `the drums and bass sit over the chords, and what decorates sits back`() {
        #expect(Mix.level(of: .drums) > Mix.level(of: .bass))
        #expect(Mix.level(of: .bass) > Mix.level(of: .chords))
        #expect(Mix.level(of: .chords) > Mix.level(of: .pad))
        #expect(Mix.level(of: .lead) > Mix.level(of: .chords))
        // The low end and the tune stay in the middle.
        for role in [Role.drums, .bass, .lead, .vocal] { #expect(Mix.pan(of: role) == 0) }
    }

    @Test(arguments: Role.allCases)
    func `a part at its role's usual volume sits at its role's level: the balance has one owner`(role: Role) {
        let track = Track(role)
        let settings = TrackSettings(track, takes: [])
        #expect(abs(settings.trim + InstrumentLevel.turned(track.volume) - Mix.level(of: role)) < 1e-9)
        #expect(settings.pan == Mix.pan(of: role))
        #expect(Mix.turned(track) == 0)
        #expect(Mix.turned(track.with { $0.volume = track.volume / 2 }) < -9)
    }

    static func makeup(_ song: Song, takes: [MelodyTake] = []) -> Double { Mix.makeup(for: song, takes: takes, recorded: false) }

    @Test func `the more that plays, the less is added; a muted part doesn't count, and a part turned up does`() {
        var band = Self.song(Self.chords, "add a bass", "add drums", "add an arp")
        #expect(Self.makeup(Self.song(Self.chords)) > Self.makeup(band))
        let full = Self.makeup(band)

        band.tracks[2].muted = true
        #expect(Self.makeup(band) > full)
        band.tracks[2].muted = false
        band.tracks[2].volume = 1
        #expect(Self.makeup(band) < full)
    }

    @Test func `a part with nothing to play doesn't count: a vocal nobody has sung yet leaves the song as loud`() {
        let song = Self.song(Self.chords, "add a bass")
        var waiting = song
        waiting.tracks.append(Track(.vocal))
        #expect(Self.makeup(waiting) == Self.makeup(song))
        // Once there is a take with notes in it, the voice counts.
        waiting.tracks[2].melodyId = "take1"
        let empty = MelodyTake(id: "take1", bars: 4, startBar: 0, notes: [], lyrics: "")
        #expect(Self.makeup(waiting, takes: [empty]) == Self.makeup(song))
        let sung = MelodyTake(id: "take1", bars: 4, startBar: 0, notes: [MelodyNote(step: 0, len: 4, midi: 62, velocity: 0.8)], lyrics: "la")
        #expect(Self.makeup(waiting, takes: [sung]) < Self.makeup(song))
    }

    @Test func `what a part plays counts: a busy beat, a faster song, a piano held for the bar`() {
        var song = Self.song(Self.chords, "add drums")
        song.tracks[1].instrument = .kitDisco
        song.tracks[1].pattern = .disco
        let busy = Mix.makeup(for: song, takes: [], recorded: true)
        song.tracks[1].pattern = .fourOnFloor
        #expect(Mix.makeup(for: song, takes: [], recorded: true) > busy + 2)
        // Drums keep to their pattern whatever steps they were given, as the score plays them.
        song.tracks[1].pattern = .disco
        song.tracks[1].steps = "x---x---x---x---"
        #expect(Mix.makeup(for: song, takes: [], recorded: true) == busy)
        song.tracks[1].steps = nil
        song.bpm *= 1.5
        #expect(Mix.makeup(for: song, takes: [], recorded: true) < busy)

        var piano = Self.song(Self.chords, "add a bass")
        let synth = Self.makeup(piano)
        piano.tracks[0].instrument = .housePiano
        #expect(Self.makeup(piano) > synth + 1)
        piano.tracks[0].pattern = .pulse
        #expect(abs(Self.makeup(piano) - synth) < 1.5)
        // Steps of the chords' own aren't measured: they count as the usual pattern, held for the bar.
        let struck = Self.makeup(piano)
        piano.tracks[0].steps = "x.x.x.x.x.x.x.x."
        #expect(Self.makeup(piano) > struck + 1)
    }

    @Test func `a lone quiet part isn't pushed to a band's loudness, and nothing playing asks for nothing`() {
        var song = Self.song(Self.chords, "add a pad")
        song.tracks[0].muted = true
        song.tracks[1].volume = 0.05
        #expect(Self.makeup(song) == AudioEngine.mostMakeup)
        song.tracks[1].muted = true
        #expect(Self.makeup(song) == 0)
    }

    // Rendered with every instrument's synth patch, which is what the estimate is told. `mac/mix-check.sh`
    // checks eighteen songs with their recordings.
    @Test(arguments: [
        ["make it lofi", chords, "add a bass", "add drums", "add a pad"],
        ["make it house", chords, "add a bass", "add drums", "add a pad"],
        // Not the usual instruments or patterns: a struck piano, a plucked arp, a half-time beat.
        ["make it disco", chords, "make the chords a piano", "add a bass", "add drums", "add keys", "make the keys an organ"],
        ["make it techno", chords, "add a bass", "make the bass a slap bass", "add drums", "make the drums half time", "add an arp", "make the arp a pluck"],
        [chords],
        [chords, "make the chords a piano", "add a bass"],
    ])
    func `a song comes out near the loudness streaming plays at, under the peak ceiling`(sentences: [String]) async throws {
        let (song, warnings) = SpokenSong.make(saying: sentences)
        #expect(warnings.isEmpty)
        let heard = try await Self.measure(song)
        // An estimate: what the limiter does to drum peaks is a fitted number, not a measured one. Without
        // the mix these songs sat from 2 to 16 dB under.
        #expect(abs(try #require(heard.loudness) - Mix.loudness) < 2)
        #expect(try #require(heard.truePeak) < -1 && heard.clippedSamples == 0)
    }

    @Test func `an instrument sits at its role's level whichever it is: a synth lead where a saw lead would`() async throws {
        let line = [62, 65, 69, 72, 69, 65, 62, 65, 65, 69, 72, 69, 67, 71, 74, 71]
        let take = MelodyTake(id: "take1", bars: 4, startBar: 0, notes: line.enumerated().map { MelodyNote(step: $0.offset * 4, len: 3, midi: $0.element, velocity: 0.8) }, lyrics: "")
        func alone(_ instrument: Instrument) async throws -> Double {
            var song = Self.song(Self.chords)
            song.tracks.append(Track(.lead).with { $0.instrument = instrument; $0.melodyId = "take1"; $0.fx = Fx() })
            return try #require(MixMeter.measure(try await SongRender.render(song, takes: [take], seconds: 6, library: nil, solo: "lead")).loudness)
        }
        #expect(abs(try await alone(.synth) - (try await alone(.sawLead))) < 1.5)
    }

    @Test func `in the mix the parts keep their order by role, and a part alone keeps the song's make-up`() async throws {
        let song = Self.song("make it jazz", Self.chords, "add a bass", "add drums", "add a pad")
        func alone(_ id: String) async throws -> Double { try #require(try await Self.measure(song, solo: id).loudness) }
        let (bass, chords, pad) = (try await alone("bass"), try await alone("chords"), try await alone("pad"))
        #expect(bass > chords && chords > pad)
        // The bass and the chords are their roles' distance apart, give or take what the master does: the
        // instruments were brought to one loudness first. (The pad's reverb and chorus add to it.)
        #expect(abs((bass - chords) - (Mix.level(of: .bass) - Mix.level(of: .chords))) < 1.5)
        // Quieter than the song, not brought up to its loudness.
        #expect(pad < Mix.loudness - 6)
    }
}

/// The measured table against the instruments as they are now: a changed patch or pattern shows up here.
/// (`lumora-measure --calibrate` measures all of it, in under a minute.)
@MainActor
struct CalibrationTests {
    @Test(arguments: [(Instrument.pad, Role.pad), (.clap, .perc)])
    func `an instrument still measures what the engine's table says`(instrument: Instrument, role: Role) async throws {
        let now = try #require(try await Calibration.sound(of: instrument, as: role))
        let table = try #require(InstrumentLevel.measured[role]?[instrument]).synth
        #expect(abs(now.level - table.level) < 0.5)
        for (pattern, fill) in table.patterns { #expect(abs(try #require(now.patterns[pattern]) - fill) < 0.5, "\(pattern)") }
    }
}
