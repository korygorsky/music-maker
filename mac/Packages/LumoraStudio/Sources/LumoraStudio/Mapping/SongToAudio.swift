// LumoraCore's song as LumoraAudio plays it.
import LumoraAudio
import LumoraCore

/// Everything the engine needs from a song: its tracks' settings and where their notes come from.
struct SongSound {
    var tracks: [TrackSettings]
    var source: StepSource
    /// The song's sections laid out, when it has any.
    var timeline: Timeline?

    init(song: Song, takes: [MelodyTake]) {
        // A song edited by hand could repeat an id; the engine keeps one track per id, so the first wins.
        var byID: [String: Track] = [:]
        tracks = []
        for track in song.tracks where byID[track.id] == nil {
            byID[track.id] = track
            tracks.append(TrackSettings(track, takes: takes))
        }
        // The arrangement works every chord and rhythm out once, here; the scheduler's thread only looks them up.
        let arrangement = Arrangement(song: song, takes: takes)
        timeline = arrangement.timeline
        source = { [byID] id, step in
            byID[id].map { arrangement.events(for: $0, at: step) } ?? []
        }
    }
}

extension TrackSettings {
    init(_ track: Track, takes: [MelodyTake]) {
        self.init(
            id: track.id, role: track.role, instrument: track.instrument,
            volume: track.volume, muted: track.muted, fx: track.fx, lyrics: track.sungLyrics(takes: takes)
        )
    }
}
