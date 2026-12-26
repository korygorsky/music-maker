// What plays the song and what draws it: the audio engine, the tunnel's input, and the feed between them
// (engine.update, the onNote wiring and meter() in main.ts).
import LumoraAudio
import LumoraCore
import LumoraVisuals

@MainActor
public final class Playback {
    public let engine: AudioEngine
    public let tunnel = TunnelInput()
    /// The sound is up: the device started and time is moving.
    public var isRunning: Bool { engine.isRunning }
    /// Notes sent to the tunnel so far.
    public private(set) var notesDrawn = 0
    private var feed: NoteSubscription?

    init(engine: AudioEngine) {
        self.engine = engine
        tunnel.followEnergy { Float(engine.energy) }
        feed = engine.onSchedule { [weak self] note, heardAt in
            guard let self else { return }
            tunnel.play(TunnelNote(note, heardAt: heardAt))
            notesDrawn += 1
        }
    }

    /// Plays this song from here on: the new parts come in on the next step, without missing a beat.
    func update(_ song: Song, takes: [MelodyTake]) {
        if abs(engine.bpm - song.bpm) > 0.01 { engine.bpm = song.bpm }
        tunnel.setTempo(song.bpm)
        let sound = SongSound(song: song, takes: takes)
        engine.setStepSource(sound.source)
        engine.setTracks(sound.tracks)
        if song.playing != engine.isPlaying {
            if song.playing { engine.play() } else { engine.stop() }
        }
    }

    /// Starts the song again from its first bar, if it's playing: a loop that has just become a song is heard
    /// from its intro, not from wherever the loop happened to be.
    func playFromTheTop() {
        guard engine.isPlaying else { return }
        engine.stop()
        engine.play()
    }
}
