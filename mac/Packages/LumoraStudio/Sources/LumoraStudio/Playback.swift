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
    /// The parts as they'll stand once a waiting change has landed. Until then the parts on their way out
    /// stay, so they play to the bar line.
    private var tracksAfterLanding: [TrackSettings]?

    init(engine: AudioEngine) {
        self.engine = engine
        tunnel.followEnergy { Float(engine.energy) }
        feed = engine.onSchedule { [weak self] note, heardAt in
            guard let self else { return }
            tunnel.play(TunnelNote(note, heardAt: heardAt))
            notesDrawn += 1
            settle()
        }
    }

    /// Plays this song from here on. New notes (a part, a pattern, chords, a key, sections) come in on the
    /// next bar line, and a new tempo eases in over that bar; levels, effects and mutes are heard at once.
    func update(_ song: Song, takes: [MelodyTake]) {
        settle()
        tunnel.setTempo(song.bpm)
        let next = SongSound(song: song, takes: takes)
        let newTempo = abs(engine.settledBpm - song.bpm) > 0.01 ? song.bpm : nil
        let sameNotes = sound.map { next.score.playsTheSameNotes(as: $0.score) } ?? false
        // Out of silence there is no bar to protect: the first notes start at once, from the top of a bar.
        let fromSilence = !(sound?.tracks.contains { !$0.muted } ?? false)
        // With something already waiting, this goes on top of it and takes the same bar line.
        if engine.isPlaying, song.playing, !fromSilence, engine.comingStep != nil || !sameNotes {
            let staying = Set(next.tracks.map(\.id))
            engine.setTracks(next.tracks + (sound?.tracks ?? []).filter { !staying.contains($0.id) })
            engine.land(source: next.source, bpm: newTempo)
            tracksAfterLanding = next.tracks
        } else {
            let eases = engine.isPlaying && song.playing && !fromSilence
            engine.setStepSource(next.source)
            engine.setTracks(next.tracks)
            tracksAfterLanding = nil
            if let newTempo { if eases { engine.land(bpm: newTempo) } else { engine.bpm = newTempo } }
            if fromSilence, engine.isPlaying, song.playing, !next.tracks.isEmpty { engine.seek(toStep: 0) }
        }
        sound = next
        if song.playing != engine.isPlaying {
            if song.playing { engine.play() } else { engine.stop() }
        }
    }

    /// Nothing lands while a take is being sung: the singer is counting bars of the song as it was.
    func hold(_ on: Bool) { engine.holdLanding(on) }

    /// Once a change has landed, the parts it took out can go.
    private func settle() {
        guard let tracks = tracksAfterLanding, engine.comingStep == nil else { return }
        tracksAfterLanding = nil
        engine.setTracks(tracks)
    }

    /// Starts the song again from its first bar, if it's playing: a loop that has just become a song is heard
    /// from its intro, not from wherever the loop happened to be.
    func playFromTheTop() {
        guard engine.isPlaying else { return }
        engine.stop()
        engine.play()
    }
}
