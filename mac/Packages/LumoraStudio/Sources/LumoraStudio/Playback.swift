// What plays the song and what draws it: the audio engine and the tunnel's input, which is handed the same score
// and reads the engine's clock.
import LumoraAudio
import LumoraCore
import LumoraVisuals

@MainActor
public final class Playback {
    public let engine: AudioEngine
    public let tunnel = TunnelInput()
    /// The sound is up: the device started and time is moving.
    public var isRunning: Bool { engine.isRunning }
    /// What was last handed to the engine.
    private var sound: SongSound?
    private var isHeld = false

    init(engine: AudioEngine) {
        self.engine = engine
        tunnel.followEnergy { Float(engine.energy) }
        tunnel.followPosition { [engine] in engine.heardPosition(atHost: $0) }
        // The road draws what the engine plays: every change in where the latest song's notes play from goes to
        // it. A landing is told before the next song is handed over, so `sound` is always the one it's about.
        engine.onArrival = { [weak self] arrival in
            guard let self, let sound else { return }
            tunnel.show(sound.score, arrival)
        }
    }

    /// Plays this song from here on. New notes (a part, an instrument, a pattern, chords, a key, sections) and
    /// a new tempo come in on the next bar line; levels, effects and mutes are heard at once.
    func update(_ song: Song, takes: [MelodyTake]) {
        tunnel.setTempo(song.bpm)
        let next = SongSound(song: song, takes: takes)
        let isGoing = engine.isPlaying && song.playing
        // An empty song has no bar to protect: its first notes start at once, from the top of a bar.
        let fromNothing = sound?.tracks.isEmpty ?? true
        let sameSong = sound.map { next.score.playsTheSameNotes(as: $0.score) } ?? false
            && abs(engine.settledBpm - song.bpm) <= 0.01
        // With something already waiting, this goes on top of it and takes the same bar line.
        let waits = isGoing && !fromNothing && (engine.comingStep != nil || !sameSong)
        let wasWaiting = engine.comingStep != nil
        // A level or an effect alone leaves the road as it is; a mute takes notes off it.
        let sameRoad = sameSong && sound?.score.song.tracks.map(\.muted) == song.tracks.map(\.muted)
        engine.show(next.tracks, source: next.source, bpm: song.bpm,
                    makeup: Mix.makeup(for: song, takes: takes, recorded: engine.library != nil), landing: waits ? .onBar : .now)
        sound = next
        // Also when what was waiting has come in at once with this.
        if !sameRoad || (wasWaiting && !waits) { tunnel.show(next.score, engine.arrival) }
        // Not under someone singing: the take is counting bars from where the song was.
        if isGoing, fromNothing, !next.tracks.isEmpty, !isHeld { engine.seek(toStep: 0) }
        if song.playing != engine.isPlaying {
            if song.playing { engine.play() } else { engine.stop() }
        }
    }

    /// Nothing lands while a take is being sung: the singer is counting bars of the song as it was.
    func hold(_ on: Bool) {
        isHeld = on
        engine.holdLanding(on)
    }

    /// Starts the song again from its first bar, if it's playing: a loop that has just become a song is heard
    /// from its intro, not from wherever the loop happened to be.
    func playFromTheTop() {
        guard engine.isPlaying else { return }
        engine.stop()
        engine.play()
    }
}
