// Small songs and tracks the ported tests share (the TypeScript tests' discoSong and makeTrack overrides).

@testable import LumoraCore

/// The song from the video: D minor 7 for two bars, into F major 7, into G.
func discoSong() -> Song {
    var song = Song.empty()
    song.bpm = 122
    song.key = "D minor"
    song.progression = [ChordSlot(chord: "Dm7", bars: 2), ChordSlot(chord: "Fmaj7", bars: 1), ChordSlot(chord: "G", bars: 1)]
    return song
}

/// makeTrack(role, overrides): a role's default track, changed.
func track(_ role: Role, id: String? = nil, _ change: (inout Track) -> Void = { _ in }) -> Track {
    Track(role, id: id).with(change)
}

func take(_ id: String, bars: Int = 4, startBar: Int = 0, notes: [MelodyNote] = [], lyrics: String = "") -> MelodyTake {
    MelodyTake(id: id, bars: bars, startBar: startBar, notes: notes, lyrics: lyrics)
}

extension StepEvent {
    var note: NoteEvent? {
        if case .note(let n) = self { return n }
        return nil
    }
}
