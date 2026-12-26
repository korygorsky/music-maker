// LumoraCore's song as LumoraAudio plays it.
import LumoraAudio
import LumoraCore

/// Everything the engine needs from a song: its tracks' settings and where their notes come from.
struct SongSound {
    var score: Score
    var tracks: [TrackSettings]
    var source: StepSource
    /// What brings these parts together to the mix's loudness, in dB.
    var makeup: Double

    init(song: Song, takes: [MelodyTake]) {
        makeup = Mix.makeup(for: song)
        // The score works every chord and rhythm out once, here; the scheduler's thread only looks them up.
        let score = Score(song: song, takes: takes)
        self.score = score
        tracks = score.tracks.map { TrackSettings($0, takes: takes) }
        source = { id, step in score.events(for: id, at: step) }
    }
}

extension TrackSettings {
    /// The part as the mix places it.
    init(_ track: Track, takes: [MelodyTake]) {
        let place = Mix.place(of: track.role)
        self.init(
            id: track.id, role: track.role, instrument: track.instrument,
            volume: track.volume, muted: track.muted, fx: track.fx, lyrics: track.sungLyrics(takes: takes),
            trim: place.trim, pan: place.pan
        )
    }
}
