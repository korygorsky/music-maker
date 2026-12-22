// LumoraCore's song as LumoraAudio plays it. The two packages have their own types with the same names and the
// same raw values (the web app's words), so the enums map by raw value; the tests check that every case does.
import LumoraAudio
import LumoraCore

/// Everything the engine needs from a song: its tracks' settings and where their notes come from.
struct SongSound {
    var tracks: [TrackSettings]
    var source: StepSource

    init(song: Song, takes: [MelodyTake]) {
        // A song edited by hand could repeat an id; the engine keeps one track per id, so the first wins.
        var byID: [String: LumoraCore.Track] = [:]
        tracks = []
        for track in song.tracks where byID[track.id] == nil {
            byID[track.id] = track
            tracks.append(TrackSettings(track, takes: takes))
        }
        // The arrangement works every chord and rhythm out once, here; the scheduler's thread only looks them up.
        let arrangement = Arrangement(song: song, takes: takes)
        source = { [byID] id, step in
            byID[id].map { arrangement.events(for: $0, at: step).map(LumoraAudio.StepEvent.init) } ?? []
        }
    }
}

extension TrackSettings {
    init(_ track: LumoraCore.Track, takes: [MelodyTake]) {
        self.init(
            id: track.id, role: sameCase(track.role), instrument: sameCase(track.instrument),
            volume: track.volume, muted: track.muted, fx: LumoraAudio.Fx(track.fx), lyrics: track.sungLyrics(takes: takes)
        )
    }
}

extension LumoraAudio.Fx {
    init(_ fx: LumoraCore.Fx) {
        self.init(reverb: fx.reverb, delay: fx.delay, phaser: fx.phaser, leslie: fx.leslie,
                  chorus: fx.chorus, distortion: fx.distortion, filter: fx.filter)
    }
}

extension LumoraAudio.StepEvent {
    init(_ event: LumoraCore.StepEvent) {
        switch event {
        case .note(let n):
            self = .note(NoteEvent(midis: n.midis, len: n.len, velocity: n.velocity, offset: n.offset, index: n.index))
        case .hit(let h):
            self = .hit(HitEvent(hit: sameCase(h.hit), velocity: h.velocity, offset: h.offset))
        }
    }
}

/// The case with the same raw value in another package's copy of an enum.
func sameCase<From: RawRepresentable, To: RawRepresentable>(_ value: From, as: To.Type = To.self) -> To
where From.RawValue == String, To.RawValue == String {
    guard let match = To(rawValue: value.rawValue) else {
        preconditionFailure("\(To.self) has no “\(value.rawValue)”: the packages' types have drifted apart")
    }
    return match
}
