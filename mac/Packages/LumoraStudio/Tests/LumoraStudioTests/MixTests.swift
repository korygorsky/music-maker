import AVFoundation
import LumoraAudio
import LumoraCore
import Testing
@testable import LumoraStudio

/// The mix nobody asked for: parts placed by role, the whole song brought to one loudness.
@MainActor
struct MixTests {
    static let chords = "D minor 7, two bars, into F major 7, into G"

    static func song(_ sentences: String...) -> Song { SpokenSong.make(saying: sentences).song }

    @Test func `the drums and bass sit over the chords, and what decorates sits back`() {
        #expect(Mix.level(of: .drums) > Mix.level(of: .bass))
        #expect(Mix.level(of: .bass) > Mix.level(of: .chords))
        #expect(Mix.level(of: .chords) > Mix.level(of: .pad))
        #expect(Mix.level(of: .lead) > Mix.level(of: .chords))
        // The low end and the tune stay in the middle.
        for role in [Role.drums, .bass, .lead, .vocal] { #expect(Mix.pan(of: role) == 0) }
        let mix = Mix(song: Self.song(Self.chords, "add a bass", "add an arp"))
        #expect(mix.places["bass"]?.trim == Mix.level(of: .bass) && mix.places["arp"]?.pan == Mix.pan(of: .arp))
    }

    @Test func `the more that plays, the less is added; a muted part doesn't count, and a part turned up does`() {
        let one = Self.song(Self.chords)
        var band = Self.song(Self.chords, "add a bass", "add drums", "add an arp")
        #expect(Mix(song: one).makeup > Mix(song: band).makeup)
        let full = Mix(song: band).makeup

        band.tracks[2].muted = true
        #expect(Mix(song: band).makeup > full)
        band.tracks[2].muted = false
        band.tracks[2].volume = 1
        #expect(Mix(song: band).makeup < full)
    }

    @Test func `a lone quiet part isn't pushed to a band's loudness, and nothing playing asks for nothing`() {
        var song = Self.song(Self.chords, "add a pad")
        song.tracks[0].muted = true
        song.tracks[1].volume = 0.1
        #expect(Mix(song: song).makeup == Mix.makeupRange.upperBound)
        song.tracks[1].muted = true
        #expect(Mix(song: song).makeup == 0)
        // Two parts of one id (a song file edited by hand) don't trip it.
        song.tracks.append(song.tracks[0])
        #expect(Mix(song: song).places.count == 2)
    }

    @Test(arguments: ["disco", "lofi", "jazz"])
    func `a song comes out at the loudness streaming plays at, under the peak ceiling`(style: String) async throws {
        let song = Self.song("make it \(style)", Self.chords, "add a bass", "add drums", "add a pad")
        let measured = MixMeter.measure(try await SongRender.render(song, seconds: 4, library: nil))
        #expect(abs(try #require(measured.loudness) - Mix.loudness) < 1)
        #expect(try #require(measured.truePeak) < -1 && measured.clippedSamples == 0)
    }

    @Test func `chords alone come out as loud as the band, where they were 10 dB under it`() async throws {
        let alone = MixMeter.measure(try await SongRender.render(Self.song(Self.chords), seconds: 4, library: nil))
        #expect(abs(try #require(alone.loudness) - Mix.loudness) < 1)
        // Unmixed is the instruments as they come, and unmastered goes by the estimate alone: within a few dB.
        let estimated = MixMeter.measure(try await SongRender.render(Self.song(Self.chords), seconds: 4, library: nil, mastered: false))
        #expect(abs(try #require(estimated.loudness) - Mix.loudness) < 5)
        let asItComes = MixMeter.measure(try await SongRender.render(Self.song(Self.chords), seconds: 4, library: nil, mixed: false))
        #expect(try #require(asItComes.loudness) < Mix.loudness - 6)
    }

    @Test func `in the mix the parts keep their order by role whatever their instruments`() async throws {
        let song = Self.song("make it disco", Self.chords, "add a bass", "add drums", "add a pad")
        func alone(_ id: String) async throws -> Double {
            try #require(MixMeter.measure(try await SongRender.render(song, seconds: 4, library: nil, solo: id, mastered: false)).loudness)
        }
        let (drums, chords, pad) = (try await alone("drums"), try await alone("chords"), try await alone("pad"))
        #expect(drums > chords && chords > pad)
        // A part alone keeps the song's make-up (here the estimate): quieter than the song, not brought up to it.
        #expect(pad < Mix.loudness - 6)
    }
}
