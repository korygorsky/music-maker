// A song rendered to audio without playing it: what export will write, and what the measuring tool reads.
import AVFoundation
import LumoraAudio
import LumoraCore

@MainActor
public enum SongRender {
    public enum Failure: Error, CustomStringConvertible {
        case noSuchPart(String)

        public var description: String {
            switch self {
            case .noSuchPart(let id): "the song has no part called \(id)"
            }
        }
    }

    /// How long the last notes are left to ring.
    public static let tail = 2.5

    /// Renders the song from its first bar, offline, through the same engine and master the app plays through,
    /// mixed as the app mixes it. The notes stop at the end and ring out through the tail. A section being
    /// looped is ignored: this is the whole song.
    /// - Parameters:
    ///   - seconds: how much of the song to render; nil renders it through once (a song with no sections:
    ///     its loop twice, so parts that vary between passes are heard).
    ///   - library: where recorded instruments come from; nil plays every instrument's synth patch.
    ///   - givingWay: render in short stretches, letting the app's own work run between them.
    ///   - solo: a track's id, to hear that part alone, at the place and under the make-up it has in the
    ///     whole song. The master still reacts to what it's given, so it isn't exactly its share of the mix.
    public static func render(
        _ song: Song, takes: [MelodyTake] = [], seconds: Double? = nil, library: SampleLibrary?, solo: String? = nil, givingWay: Bool = false
    ) async throws -> AVAudioPCMBuffer {
        var heard = song
        heard.playing = true
        heard.form?.looping = nil
        let makeup = Mix.makeup(for: heard, takes: takes, recorded: library != nil)
        if let solo {
            guard heard.tracks.contains(where: { $0.id == solo }) else { throw Failure.noSuchPart(solo) }
            for i in heard.tracks.indices where heard.tracks[i].id != solo { heard.tracks[i].muted = true }
        }
        let length = seconds ?? length(of: heard)
        let sound = SongSound(song: heard, takes: takes)
        let engine = try await engine(playing: sound.tracks, source: sound.source, bpm: heard.bpm, for: length, library: library)
        engine.makeup = makeup
        let total = engine.startLead + length + tail
        return givingWay ? try await renderGivingWay(engine, seconds: total) : try engine.render(seconds: total)
    }

    /// The same audio, rendered a couple of seconds at a time with a pause between, so an app that is playing
    /// and drawing while a whole song is rendered isn't held up by it.
    private static func renderGivingWay(_ engine: AudioEngine, seconds: Double) async throws -> AVAudioPCMBuffer {
        var whole: AVAudioPCMBuffer?
        var left = seconds
        while left > 0 {
            let slice = try engine.render(seconds: min(2, left))
            guard slice.frameLength > 0 else { break }
            left -= Double(slice.frameLength) / slice.format.sampleRate
            if whole == nil {
                whole = AVAudioPCMBuffer(pcmFormat: slice.format, frameCapacity: AVAudioFrameCount((seconds + 4) * slice.format.sampleRate))
            }
            guard let whole, whole.frameLength + slice.frameLength <= whole.frameCapacity else { break }
            for channel in 0..<Int(slice.format.channelCount) {
                (whole.floatChannelData![channel] + Int(whole.frameLength)).update(from: slice.floatChannelData![channel], count: Int(slice.frameLength))
            }
            whole.frameLength += slice.frameLength
            await Task.yield()
        }
        guard let whole else { return try engine.render(seconds: 0) }
        return whole
    }

    /// An offline engine about to play these parts from the first bar, their notes stopping after `length`
    /// seconds. Its recordings are loaded.
    static func engine(
        playing tracks: [TrackSettings], source: @escaping StepSource, bpm: Double, for length: Double,
        library: SampleLibrary?, levelled: Bool = true
    ) async throws -> AudioEngine {
        let lastStep = Int((length * bpm / 60 * 4).rounded(.up))
        let engine = try AudioEngine(mode: .offline, library: library, levelled: levelled)
        engine.bpm = bpm
        engine.setStepSource { track, step in step < lastStep ? source(track, step) : [] }
        engine.setTracks(tracks)
        await engine.samplesLoaded()
        engine.play()
        return engine
    }

    /// The length `render` uses when none is given.
    public static func length(of song: Song) -> Double {
        song.sections.isEmpty ? 2 * songSeconds(song) : songSeconds(song)
    }
}
