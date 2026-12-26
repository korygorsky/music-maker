// A song rendered to audio without playing it: what export will write, and what the measuring tool reads.
import AVFoundation
import LumoraAudio
import LumoraCore

@MainActor
public enum SongRender {
    /// How long the last notes are left to ring.
    public static let tail = 2.5

    /// Renders the song from its first bar, offline, through the same engine and master the app plays through.
    /// - Parameters:
    ///   - seconds: how much to render before the tail; nil renders the song through once (a song with no
    ///     sections: its loop twice, so parts that vary between passes are heard).
    ///   - library: where recorded instruments come from; nil plays every instrument's synth patch.
    ///   - solo: a track's id, to hear that part alone. The master still reacts to what it's given, so a
    ///     part alone isn't exactly its share of the mix.
    ///   - file: appended to, if given.
    public static func render(
        _ song: Song, takes: [MelodyTake] = [], seconds: Double? = nil, library: SampleLibrary?, solo: String? = nil,
        into file: AVAudioFile? = nil
    ) async throws -> AVAudioPCMBuffer {
        var heard = song
        heard.playing = true
        if let solo {
            for i in heard.tracks.indices where heard.tracks[i].id != solo { heard.tracks[i].muted = true }
        }
        let engine = try AudioEngine(mode: .offline, library: library)
        let sound = SongSound(song: heard, takes: takes)
        engine.bpm = heard.bpm
        engine.setStepSource(sound.source)
        engine.setTracks(sound.tracks)
        await engine.samplesLoaded()
        engine.play()
        return try engine.render(seconds: (seconds ?? length(of: song)) + tail, into: file)
    }

    /// The length `render` uses when none is given.
    public static func length(of song: Song) -> Double {
        song.sections.isEmpty ? 2 * songSeconds(song) : songSeconds(song)
    }
}
