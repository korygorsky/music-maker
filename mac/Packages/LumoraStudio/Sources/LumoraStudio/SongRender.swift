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

    /// Renders the song from its first bar, offline, through the same engine and master the app plays through.
    /// The notes stop at the end and ring out through the tail. A section being looped is ignored: this is
    /// the whole song.
    /// - Parameters:
    ///   - seconds: how much of the song to render; nil renders it through once (a song with no sections:
    ///     its loop twice, so parts that vary between passes are heard).
    ///   - library: where recorded instruments come from; nil plays every instrument's synth patch.
    ///   - solo: a track's id, to hear that part alone. The master still reacts to what it's given, so a
    ///     part alone isn't exactly its share of the mix.
    ///   - mixed: false is the instruments as they come: no levelling, no places, no make-up.
    ///   - mastered: listen to the whole song and correct the make-up until it is at `Mix.loudness`. The app,
    ///     playing live, can't listen ahead: it goes by `Mix`'s estimate, which is within a few dB.
    public static func render(
        _ song: Song, takes: [MelodyTake] = [], seconds: Double? = nil, library: SampleLibrary?, solo: String? = nil,
        mixed: Bool = true, mastered: Bool = true
    ) async throws -> AVAudioPCMBuffer {
        var whole = song
        whole.playing = true
        whole.form?.looping = nil
        var heard = whole
        if let solo {
            guard heard.tracks.contains(where: { $0.id == solo }) else { throw Failure.noSuchPart(solo) }
            for i in heard.tracks.indices where heard.tracks[i].id != solo { heard.tracks[i].muted = true }
        }
        let length = seconds ?? length(of: whole)
        let lastStep = Int((length * whole.bpm / 60 * 4).rounded(.up))
        // A part heard alone keeps its place, and the make-up, of the whole song's mix.
        let mix = mixed ? Mix(song: whole) : .flat

        func pass(_ song: Song, makeup: Double) async throws -> AVAudioPCMBuffer {
            let engine = try AudioEngine(mode: .offline, library: library, levelled: mixed)
            let sound = SongSound(song: song, takes: takes, mix: mix)
            engine.makeup = makeup
            let source = sound.source
            engine.bpm = song.bpm
            engine.setStepSource { track, step in step < lastStep ? source(track, step) : [] }
            engine.setTracks(sound.tracks)
            await engine.samplesLoaded()
            engine.play()
            return try engine.render(seconds: engine.startLead + length + tail)
        }

        var makeup = mix.makeup
        var last: AVAudioPCMBuffer?
        if mixed, mastered {
            // The limiter gives back less than it's pushed, so one correction can fall short: up to three.
            for _ in 0..<3 {
                let audio = try await pass(whole, makeup: makeup)
                last = audio
                guard let loudness = MixMeter.measure(audio).loudness else { break }
                let correction = Mix.loudness - loudness
                let corrected = min(Mix.makeupRange.upperBound, max(Mix.makeupRange.lowerBound, makeup + correction))
                if abs(correction) < 0.3 || corrected == makeup { break }
                makeup = corrected
                last = nil
            }
        }
        if solo == nil, let last { return last }
        return try await pass(heard, makeup: makeup)
    }

    /// The length `render` uses when none is given.
    public static func length(of song: Song) -> Double {
        song.sections.isEmpty ? 2 * songSeconds(song) : songSeconds(song)
    }
}

/// A song made by saying sentences to the offline rules, as someone with no network would: how the tools and
/// tests write a reference song down.
@MainActor
public enum SpokenSong {
    /// Says each sentence in turn to `song`. Returns the song it leaves and what should be known about it:
    /// each warning from an edit, and each sentence the rules found nothing to do for.
    public static func make(from song: Song = .empty(), takes: [MelodyTake] = [], name: String = "", saying sentences: [String]) -> (song: Song, warnings: [String]) {
        let session = Session()
        session.load(song, takes: takes)
        var warnings: [String] = []
        for sentence in sentences {
            let context = LocalContext(takes: session.takes, lastTrackId: session.lastTrackId, library: LibraryView(current: name, saved: []))
            let intent = parseLocally(sentence, song: session.song, context: context)
            if intent.ops.isEmpty { warnings.append("the offline rules found nothing to do for “\(sentence)”") }
            warnings += session.apply(said: sentence, intent: intent).result.warnings
        }
        return (session.song, warnings)
    }
}
