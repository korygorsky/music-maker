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
    /// The scores the road may still be told about, by the engine's number for the show that brought each.
    private var scores: [Int: Score] = [:]
    private var isHeld = false

    init(engine: AudioEngine) {
        self.engine = engine
        tunnel.followEnergy { Float(engine.energy) }
        tunnel.followPosition { [engine] in engine.heardPosition(atHost: $0) }
        // The road draws what the engine plays: every change in which score plays from where goes to it.
        engine.onArrival = { [weak self] show, arrival in
            guard let self, let score = scores[show] else { return }
            tunnel.show(score, arrival)
            if case .waiting = arrival { return }
            // It plays now, so the ones before it are done with. One shown since may still be waiting, and the
            // road has just been told nothing is.
            scores = scores.filter { $0.key >= show }
            if let newest = scores.keys.max(), newest > show, let waiting = scores[newest] { tunnel.show(waiting, engine.arrival) }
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
        let show = engine.show(next.tracks, source: next.source, bpm: song.bpm,
                               makeup: Mix.makeup(for: song, takes: takes, recorded: engine.library != nil), landing: waits ? .onBar : .now)
        scores[show] = next.score
        // A level or an effect alone leaves the road as it is; a mute takes notes off it.
        let sameRoad = sameSong && sound?.score.song.tracks.map(\.muted) == song.tracks.map(\.muted)
        if !sameRoad { tunnel.show(next.score, engine.arrival) }
        // Not under someone singing: the take is counting bars from where the song was.
        if isGoing, fromNothing, !next.tracks.isEmpty, !isHeld { engine.seek(toStep: 0) }
        sound = next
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
