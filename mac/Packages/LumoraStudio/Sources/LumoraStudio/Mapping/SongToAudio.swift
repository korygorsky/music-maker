// LumoraCore's song as LumoraAudio plays it.
import LumoraAudio
import LumoraCore

/// Everything the engine needs from a song: its tracks' settings and where their notes come from.
struct SongSound {
    var score: Score
    var tracks: [TrackSettings]
    var source: StepSource
    var mix: Mix

    /// `mix` is the song's own unless one is given (a part heard alone keeps the place it has in the song).
    init(song: Song, takes: [MelodyTake], mix: Mix? = nil) {
        let mix = mix ?? Mix(song: song)
        self.mix = mix
        let places = mix.places
        // The score works every chord and rhythm out once, here; the scheduler's thread only looks them up.
        let score = Score(song: song, takes: takes)
        self.score = score
        tracks = score.tracks.map { TrackSettings($0, takes: takes, place: places[$0.id]) }
        source = { id, step in score.events(for: id, at: step) }
    }
}

extension TrackSettings {
    init(_ track: Track, takes: [MelodyTake], place: (trim: Double, pan: Double)? = nil) {
        self.init(
            id: track.id, role: track.role, instrument: track.instrument,
            volume: track.volume, muted: track.muted, fx: track.fx, lyrics: track.sungLyrics(takes: takes),
            trim: place?.trim ?? 0, pan: place?.pan ?? 0
        )
    }
}
