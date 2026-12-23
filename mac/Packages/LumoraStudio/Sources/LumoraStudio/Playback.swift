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
    /// The form of the song that's playing, to say which section it's in.
    private var form: Form?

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
        let playedThrough = form.map { $0.looping == nil } ?? false
        form = Form(song)
        // A loop that has just become a song, or a song let go from one section, starts from the top: the
        // intro is what's heard first, not wherever the loop happened to be.
        let fromTheTop = form.map { $0.looping == nil } == true && !playedThrough
        if song.playing, engine.isPlaying, fromTheTop { engine.stop() }
        if song.playing != engine.isPlaying {
            if song.playing { engine.play() } else { engine.stop() }
        }
    }

    /// Where the song is, for a song with sections: "verse 3/16", the bar within the section.
    public var sectionText: String? {
        guard let place = form?.place(at: engine.currentStep) else { return nil }
        return "\(place.span.name) \(place.barInSection + 1)/\(place.span.bars)"
    }
}
