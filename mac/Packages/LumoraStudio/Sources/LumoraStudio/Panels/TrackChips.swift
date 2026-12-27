// The tracks, bottom left (TrackChips in src/ui/overlays.ts): one chip per track, flashing on its notes.
import LumoraCore
import Observation

/// One track's chip. Its own object, so a flash redraws that chip and not the others.
@MainActor
@Observable
public final class TrackChip: Identifiable {
    public nonisolated let id: String
    public private(set) var instrument: String
    public private(set) var badges: [String]
    public private(set) var isMuted: Bool
    /// It's the part pointed at: what "it" means.
    public fileprivate(set) var isPointed = false
    /// Goes up with each note heard.
    public private(set) var hits = 0

    init(_ track: Track) {
        id = track.id
        instrument = Self.name(track.instrument)
        badges = Self.badges(track)
        isMuted = track.muted
    }

    func update(_ track: Track) {
        instrument = Self.name(track.instrument)
        badges = Self.badges(track)
        isMuted = track.muted
    }

    func flash() { hits += 1 }

    private static func name(_ instrument: Instrument) -> String { instrument.rawValue.replacing("_", with: " ") }

    /// The effects worth pointing out: reverb and delay are on nearly everything, and an open filter is off.
    static func badges(_ track: Track) -> [String] {
        var on = Fx.fields.filter { field in
            let amount = track.fx[keyPath: field.path]
            return switch field.name {
            case "reverb", "delay": false
            case "filter": amount < 0.95
            default: amount > 0.05
            }
        }.map(\.name)
        if track.humanize >= 0.35 { on.append("live") }
        return on
    }
}

@MainActor
@Observable
public final class TrackChips {
    public private(set) var chips: [TrackChip] = []

    func show(_ song: Song, pointed: String? = nil) {
        defer { for chip in chips where chip.isPointed != (chip.id == pointed) { chip.isPointed = chip.id == pointed } }
        let known = Dictionary(uniqueKeysWithValues: chips.map { ($0.id, $0) })
        var seen = Set<String>()
        let next = song.tracks.filter { seen.insert($0.id).inserted }.map { track in
            let chip = known[track.id] ?? TrackChip(track)
            chip.update(track)
            return chip
        }
        if next.map(\.id) != chips.map(\.id) { chips = next }
    }

    func flash(_ trackID: String) { chips.first { $0.id == trackID }?.flash() }
}
