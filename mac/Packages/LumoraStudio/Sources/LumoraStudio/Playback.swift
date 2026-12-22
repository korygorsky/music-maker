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
    public private(set) var isRunning = false
    /// Notes sent to the tunnel so far.
    public private(set) var notesDrawn = 0
    /// The energy the tunnel last got.
    public private(set) var tunnelEnergy = 0.0

    private let scheduler: LumoraCore.Scheduler
    private var feed: NoteSubscription?
    private static let energyInterval: Duration = .milliseconds(16) // a frame at 60 Hz, as the web app read it

    init(engine: AudioEngine, scheduler: LumoraCore.Scheduler) {
        self.engine = engine
        self.scheduler = scheduler
        feed = engine.onSchedule { [weak self] note, heardAt in
            guard let self else { return }
            tunnel.play(TunnelNote(note, heardAt: heardAt))
            notesDrawn += 1
        }
    }

    func start() throws {
        guard !isRunning else { return }
        try engine.start()
        isRunning = true
        followEnergy()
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

    private func followEnergy() {
        tunnelEnergy = engine.energy
        tunnel.setEnergy(Float(tunnelEnergy))
        _ = scheduler.schedule(after: Self.energyInterval) { [weak self] in self?.followEnergy() }
    }
}
