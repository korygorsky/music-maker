import AVFoundation
import LumoraAudio
import LumoraCore
import Testing
@testable import LumoraStudio

@MainActor
struct SongRenderTests {
    /// A small song made the way the measuring tool makes one: sentences through the offline rules.
    static func song(_ sentences: String...) -> Song {
        var song = Song.empty()
        for sentence in sentences {
            let context = LocalContext(takes: [], lastTrackId: nil, library: LibraryView(current: "", saved: []))
            song = applyOps(song, parseLocally(sentence, song: song, context: context).ops, takes: []).song
        }
        return song
    }

    static func level(_ buffer: AVAudioPCMBuffer) -> Double {
        MixMeter.measure(buffer).loudness ?? -.infinity
    }

    @Test func `renders the seconds asked for and a tail`() async throws {
        let song = Self.song("D minor 7 two bars into F major 7 into G", "bring in a bass line")
        let audio = try await SongRender.render(song, seconds: 2, library: nil)
        #expect(abs(Double(audio.frameLength) / audio.format.sampleRate - (2 + SongRender.tail)) < 0.01)
        #expect(Self.level(audio) > -60)
    }

    @Test func `a loop is heard twice, a song with sections once`() {
        var song = Self.song("D minor 7 two bars into F major 7 into G", "bring in a bass line")
        #expect(SongRender.length(of: song) == 2 * songSeconds(song))
        song.form = SongForm(sections: [Section(name: "verse", bars: 8, silent: []), Section(name: "chorus", bars: 8, silent: [])], looping: nil)
        #expect(SongRender.length(of: song) == songSeconds(song))
    }

    @Test func `a paused song still renders`() async throws {
        var song = Self.song("D minor 7 two bars into F major 7 into G", "bring in a bass line")
        song.playing = false
        #expect(Self.level(try await SongRender.render(song, seconds: 2, library: nil)) > -60)
    }

    @Test func `a part alone is quieter than the mix, and a part that isn't there is silence`() async throws {
        let song = Self.song("D minor 7 two bars into F major 7 into G", "bring in a bass line", "classic house piano")
        let mix = Self.level(try await SongRender.render(song, seconds: 4, library: nil))
        let bass = Self.level(try await SongRender.render(song, seconds: 4, library: nil, solo: "bass"))
        #expect(bass < mix)
        #expect(bass > -60)
        #expect(Self.level(try await SongRender.render(song, seconds: 4, library: nil, solo: "nobody")) == -.infinity)
    }
}
