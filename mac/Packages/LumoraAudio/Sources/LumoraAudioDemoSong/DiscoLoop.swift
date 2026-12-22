// A 4-bar disco loop for listening and for tests: Dm7 - Fmaj7 - G (two bars) with bass, drums and an arp.
// A stand-in for Core's patterns until LumoraCore lands; the rhythms are the web app's tables.
import LumoraCore
import LumoraAudio

public enum DiscoLoop {
    public static let bpm = 118.0
    public static let bars = 4

    /// Chord voicings per bar (Dm7, Fmaj7, G, G) and the bass root under each.
    static let chords: [[Int]] = [[50, 53, 57, 60], [53, 57, 60, 64], [55, 59, 62], [55, 59, 62]]
    static let roots = [38, 41, 43, 43]

    public static let tracks: [TrackSettings] = [
        TrackSettings(id: "chords", role: .chords, instrument: .electricPiano, volume: 0.7,
                      fx: Fx(reverb: 0.3, chorus: 0.35, filter: 0.85)),
        TrackSettings(id: "bass", role: .bass, instrument: .liveBass, volume: 0.8, fx: Fx(reverb: 0.05)),
        TrackSettings(id: "drums", role: .drums, instrument: .kitDisco, volume: 0.8, fx: Fx(reverb: 0.1)),
        TrackSettings(id: "arp", role: .arp, instrument: .sparkle, volume: 0.5, fx: Fx(reverb: 0.25, delay: 0.3)),
    ]

    private static func hits(_ pattern: String, at step: Int) -> Double? {
        let c = Array(pattern)[step % stepsPerBar]
        return switch c { case "x": 1; case "o": 0.7; case "g": 0.25; default: nil }
    }

    /// What each track plays at an absolute step: the web app's "offbeat" chords, "disco_octaves" bass,
    /// "disco" drums and an "up" arp at 1/16.
    public static let source: StepSource = { id, absStep in
        let step = absStep % stepsPerBar
        let bar = (absStep / stepsPerBar) % bars
        switch id {
        case "chords":
            guard let v = hits("..x...x...x...x.", at: step) else { return [] }
            return [.note(NoteEvent(midis: chords[bar], len: 1.5, velocity: v * 0.9))]
        case "bass":
            guard let v = hits("x.o.x.o.x.o.x.o.", at: step) else { return [] }
            return [.note(NoteEvent(midis: [roots[bar] + (v < 1 ? 12 : 0)], len: 1.6, velocity: v))]
        case "drums":
            let kit: [(DrumHit, String)] = [(.kick, "x...x...x...x..."), (.snare, "....x.......x..."),
                                            (.ohh, "..x...x...x...x."), (.chh, "o..oo..oo..oo..o")]
            return kit.compactMap { hit, pattern in hits(pattern, at: step).map { .hit(HitEvent(hit: hit, velocity: $0)) } }
        case "arp":
            let pool = chords[bar].map { $0 + 24 }
            return [.note(NoteEvent(midis: [pool[absStep % pool.count]], len: 0.9, velocity: step % 4 == 0 ? 0.9 : 0.65))]
        default:
            return []
        }
    }
}
