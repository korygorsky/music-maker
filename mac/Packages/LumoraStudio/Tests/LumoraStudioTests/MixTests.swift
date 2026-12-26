import AVFoundation
import LumoraAudio
import LumoraCore
import Testing
@testable import LumoraStudio

/// The mix nobody asked for: parts placed by role, the whole song brought to one loudness. Every render here
/// is what the app plays: one pass, the make-up estimated from what's in the song.
@MainActor
struct MixTests {
    static let chords = "D minor 7, two bars, into F major 7, into G"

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

    @Test func `the more that plays, the less is added; a muted part doesn't count, and a part turned up does`() {
        var band = Self.song(Self.chords, "add a bass", "add drums", "add an arp")
        #expect(Mix.makeup(for: Self.song(Self.chords)) > Mix.makeup(for: band))
        let full = Mix.makeup(for: band)

        band.tracks[2].muted = true
        #expect(Mix.makeup(for: band) > full)
        band.tracks[2].muted = false
        band.tracks[2].volume = 1
        #expect(Mix.makeup(for: band) < full)
    }

    @Test func `a busy beat counts for more than a sparse one, and a fast one for more than a slow one`() {
        var song = Self.song(Self.chords, "add drums")
        song.tracks[1].instrument = .kitDisco
        song.tracks[1].pattern = .disco
        let busy = Mix.makeup(for: song)
        song.tracks[1].pattern = .fourOnFloor
        #expect(Mix.makeup(for: song) > busy + 2)
        // Steps of the part's own aren't measured: they count as the role's usual beat.
        song.tracks[1].pattern = .disco
        song.tracks[1].steps = "x---x---x---x---"
        #expect(Mix.makeup(for: song) > busy + 2)
        song.tracks[1].steps = nil
        song.bpm *= 1.5
        #expect(Mix.makeup(for: song) < busy)
        // Every pattern a role offers has been measured, but a tune, which has nothing to play alone.
        for role in Role.allCases where role != .drums {
            #expect(Set(role.patterns).subtracting([.melody]).isSubset(of: Set((Mix.fill[role] ?? [:]).keys)), "\(role)")
        }
        for kit in Role.drums.instruments { #expect(Set(Mix.beats[kit, default: [:]].keys) == Set(Role.drums.patterns), "\(kit)") }
    }

    @Test func `a lone quiet part isn't pushed to a band's loudness, and nothing playing asks for nothing`() {
        var song = Self.song(Self.chords, "add a pad")
        song.tracks[0].muted = true
        song.tracks[1].volume = 0.05
        #expect(Mix.makeup(for: song) == AudioEngine.mostMakeup)
        song.tracks[1].muted = true
        #expect(Mix.makeup(for: song) == 0)
    }

    // The disco kit's beats were measured on its recordings, which a test doesn't have: `mac/mix-check.sh`
    // checks it, and the rest with their recordings.
    @Test(arguments: ["lofi", "jazz", "house"])
    func `a band comes out near the loudness streaming plays at, under the peak ceiling`(style: String) async throws {
        let heard = try await Self.measure(Self.song("make it \(style)", Self.chords, "add a bass", "add drums", "add a pad"))
        #expect(abs(try #require(heard.loudness) - Mix.loudness) < 1.5)
        #expect(try #require(heard.truePeak) < -1 && heard.clippedSamples == 0)
    }

    @Test func `chords alone come out as loud as the band, where they were 16 dB under it`() async throws {
        let heard = try await Self.measure(Self.song(Self.chords))
        #expect(abs(try #require(heard.loudness) - Mix.loudness) < 1.5)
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

/// The measured tables against the instruments as they are now: a changed patch shows up here.
@MainActor
struct CalibrationTests {
    @Test(arguments: [(Instrument.subBass, Role.bass), (.kit909, .drums), (.clap, .perc)])
    func `an instrument still measures what the engine's table says`(instrument: Instrument, role: Role) async throws {
        let level = try #require(try await Calibration.level(of: instrument, as: role))
        #expect(abs(level - (try #require(InstrumentLevel.measured[instrument])).synth) < 0.5)
    }

    @Test func `a piano is measured struck and a pad held: neither reads as quiet as its weak side`() async throws {
        let piano = try #require(InstrumentLevel.measured[.housePiano]).synth
        let pad = try #require(InstrumentLevel.measured[.pad]).synth
        #expect(abs(try #require(try await Calibration.level(of: .housePiano, as: .chords)) - piano) < 0.5)
        #expect(abs(try #require(try await Calibration.level(of: .pad, as: .chords)) - pad) < 0.5)
    }

    @Test func `a pattern still fills what the mix's table says`() async throws {
        #expect(abs(try #require(try await Calibration.fill(of: .stabs, as: .chords)) - (try #require(Mix.fill[.chords]?[.stabs]))) < 0.5)
    }

    @Test func `every instrument is measured once, in the first role that offers it`() {
        let measured = Calibration.instruments
        #expect(Set(measured.map(\.instrument)) == Set(Instrument.allCases) && measured.count == Instrument.allCases.count)
        #expect(measured.first { $0.instrument == .kit909 }?.role == .drums)
    }
}
