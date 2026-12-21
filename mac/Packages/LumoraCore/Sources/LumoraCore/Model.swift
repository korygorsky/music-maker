// Read-only facts about a song, used by playback, the editor and the visuals alike (src/song/model.ts).

import Foundation

public let defaultBPM: Double = 120
public let defaultLoopBars = 4

extension Song {
    /// A blank song: C minor at 120, no chords, no parts, playing.
    public static func empty() -> Song {
        Song(bpm: defaultBPM, key: "C minor", style: "none", progression: [], tracks: [], playing: true)
    }

    /// Bars in one pass of the loop: the progression's, or four when there are no chords.
    public var loopBars: Int {
        let bars = progression.reduce(0) { $0 + $1.bars }
        return bars > 0 ? bars : defaultLoopBars
    }
}

extension Track {
    /// The words a vocal track sings: its own lyrics if it has any, else the words of the take it plays.
    public func sungLyrics<S: Sequence>(takes: S) -> String? where S.Element == MelodyTake {
        if let lyrics { return lyrics }
        guard let melodyId, !melodyId.isEmpty else { return nil }
        for take in takes where take.id == melodyId { return take.lyrics.isEmpty ? nil : take.lyrics }
        return nil
    }
}

/// Styles both interpreters know. The offline rules use the numbers; the system prompt is rendered from the
/// same table, so Claude and the rules agree on what "disco" means.
public struct StyleSpec: Equatable, Sendable {
    public var name: String
    public var bpm: Double
    public var drums: Pattern
    public var feel: String
}

public let styles: [StyleSpec] = [
    StyleSpec(name: "disco", bpm: 122, drums: .disco, feel: "pulse or offbeat chords, disco_octaves bass"),
    StyleSpec(name: "house", bpm: 124, drums: .house, feel: "house_stabs piano"),
    StyleSpec(name: "techno", bpm: 130, drums: .fourOnFloor, feel: "dark, filtered, repetitive"),
    StyleSpec(name: "funk", bpm: 108, drums: .breakbeat, feel: "live bass"),
    StyleSpec(name: "lofi", bpm: 82, drums: .halftime, feel: "filter ~0.5, swing ~0.3"),
    StyleSpec(name: "pop", bpm: 118, drums: .fourOnFloor, feel: "sustained chords"),
    StyleSpec(name: "hiphop", bpm: 92, drums: .halftime, feel: "swing ~0.2"),
    StyleSpec(name: "jazz", bpm: 110, drums: .liveGroove, feel: "walking bass, electric piano"),
]

/// A style by name, if both interpreters know it.
public func style(named name: String) -> StyleSpec? { styles.first { $0.name == name } }
