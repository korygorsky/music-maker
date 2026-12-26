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
    /// What was last handed to the engine.
    private var sound: SongSound?
    private var isHeld = false

    init(engine: AudioEngine) {
        self.engine = engine
        tunnel.followEnergy { Float(engine.energy) }
        feed = engine.onSchedule { [weak self] note, heardAt in
            guard let self else { return }
            tunnel.play(TunnelNote(note, heardAt: heardAt))
            notesDrawn += 1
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
        engine.show(next.tracks, source: next.source, bpm: song.bpm, landing: waits ? .onBar : .now)
        // The make-up doesn't wait for the bar line with the notes: up to a bar early, and a dB or two.
        engine.makeup = next.mix.makeup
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
