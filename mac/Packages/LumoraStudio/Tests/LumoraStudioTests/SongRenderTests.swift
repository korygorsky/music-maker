import AVFoundation
import LumoraAudio
import LumoraCore
import Testing
@testable import LumoraStudio

@MainActor
struct SongRenderTests {
    static func song(_ sentences: String...) -> Song { SpokenSong.make(saying: sentences).song }

    static func level(_ buffer: AVAudioPCMBuffer) -> Double {
        MixMeter.measure(buffer).loudness ?? -.infinity
    }

    @Test func `renders the seconds asked for, then lets the last notes ring out`() async throws {
        let song = Self.song("D minor 7 two bars into F major 7 into G", "bring in a bass line")
        // One pass of the four-bar loop, so no held chord runs past the end.
        let seconds = songSeconds(song)
        let audio = try await SongRender.render(song, seconds: seconds, library: nil)
        let rate = audio.format.sampleRate
        #expect(abs(Double(audio.frameLength) / rate - (seconds + SongRender.tail)) < 0.06)
        let samples = Array(UnsafeBufferPointer(start: audio.floatChannelData![0], count: Int(audio.frameLength)))
        func level(_ from: Double, _ to: Double) -> Double {
            let part = samples[Int(from * rate)..<Int(to * rate)]
            return 10 * log10(Double(part.reduce(0) { $0 + $1 * $1 }) / Double(part.count) + 1e-12)
        }
        // No note starts after the loop ends, so the end of the tail is far quieter than the song.
        #expect(level(0.5, seconds) > -60)
        #expect(level(seconds + 2, seconds + 2.5) < level(0.5, seconds) - 30)
    }

    @Test func `a section being looped doesn't stand in for the song`() async throws {
        var song = Self.song("D minor 7 two bars into F major 7 into G", "bring in a bass line")
        song.form = SongForm(sections: [Section(name: "intro", bars: 4, silent: ["bass", "chords"]), Section(name: "chorus", bars: 4)], looping: 1)
        let audio = try await SongRender.render(song, seconds: 3, library: nil)
        #expect(Self.level(audio) == -.infinity)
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

    @Test func `a part alone is quieter than the mix, and a part that isn't there is refused`() async throws {
        let song = Self.song("D minor 7 two bars into F major 7 into G", "bring in a bass line", "classic house piano")
        let mix = Self.level(try await SongRender.render(song, seconds: 4, library: nil))
        let bass = Self.level(try await SongRender.render(song, seconds: 4, library: nil, solo: "bass"))
        #expect(bass < mix)
        #expect(bass > -60)
        await #expect(throws: SongRender.Failure.self) { _ = try await SongRender.render(song, seconds: 4, library: nil, solo: "nobody") }
    }
}
