// The song laid out along the bottom, with a playhead: its sections when it has them, else the chords of its
// loop. Click or drag along it to jump.
import LumoraAudio
import LumoraCore
import Observation

/// A song as a row of parts, and where a step falls along it.
public struct SongMap: Equatable, Sendable {
    public struct Part: Equatable, Identifiable, Sendable {
        public let id: Int
        /// A section's name, or a chord.
        public let label: String
        public let startBar: Int
        public let bars: Int
    }

    public let parts: [Part]
    public let totalBars: Int
    /// The parts are sections; else they're the chords of one loop.
    public let isSong: Bool
    /// The section being stayed on, if one is: the playhead keeps to it.
    public let looping: Int?
    public let bpm: Double

    public init(_ song: Song) {
        bpm = song.bpm
        if let timeline = Timeline(song) {
            parts = timeline.spans.enumerated().map { Part(id: $0, label: $1.name.replacing("_", with: " "), startBar: $1.startBar, bars: $1.bars) }
            (totalBars, isSong, looping) = (timeline.totalBars, true, timeline.looping)
            return
        }
        var start = 0
        var chords: [Part] = []
        for slot in song.progression where slot.bars > 0 {
            chords.append(Part(id: chords.count, label: slot.chord, startBar: start, bars: slot.bars))
            start += slot.bars
        }
        parts = chords.isEmpty ? [Part(id: 0, label: "", startBar: 0, bars: song.loopBars)] : chords
        (totalBars, isSong, looping) = (song.loopBars, false, nil)
    }

    /// The bars the playhead goes round: the section being looped, else all of them.
    public var played: Range<Int> {
        looping.map { parts[$0].startBar..<parts[$0].startBar + parts[$0].bars } ?? 0..<totalBars
    }

    /// Where a step since play falls, in bars from the left.
    public func bar(atStep step: Double) -> Double {
        let length = Double(played.count * stepsPerBar)
        let within = step.truncatingRemainder(dividingBy: length)
        return Double(played.lowerBound) + (within < 0 ? within + length : within) / Double(stepsPerBar)
    }

    /// The step to carry on from to be at the top of `bar`. A bar outside a looped section goes to its nearest end.
    public func step(forBar bar: Int) -> Int {
        (min(max(bar, played.lowerBound), played.upperBound - 1) - played.lowerBound) * stepsPerBar
    }

    /// The part a bar is in.
    public func part(atBar bar: Double) -> Part {
        parts.last { Double($0.startBar) <= bar } ?? parts[0]
    }

    /// "verse, bar 3 of 16", or "Dm7, bar 2 of 4" in a loop.
    public func placeText(atBar bar: Double) -> String {
        let part = part(atBar: bar)
        let within = isSong ? (Int(bar) - part.startBar + 1, part.bars) : (Int(bar) + 1, totalBars)
        return "\(part.label.isEmpty ? "" : part.label + ", ")bar \(within.0) of \(within.1)"
    }

    /// How far in and how long, as clocks: "1:12 / 3:22". A loop says its bar instead: "2 / 4".
    public func clockText(atBar bar: Double) -> String {
        guard isSong else { return "\(Int(bar) + 1) / \(totalBars)" }
        let barSeconds = 240 / bpm
        return "\(LumoraCore.clockText(bar * barSeconds)) / \(LumoraCore.clockText(Double(totalBars) * barSeconds))"
    }
}

@MainActor
@Observable
public final class SongStrip {
    public private(set) var map = SongMap(.empty())
    @ObservationIgnored private let engine: AudioEngine

    init(engine: AudioEngine) { self.engine = engine }

    func show(_ song: Song) {
        let next = SongMap(song)
        if next != map { map = next }
    }

    /// Where the playhead is, in bars from the left; nil while nothing plays. It moves all the time, so it's
    /// asked for each frame, not observed.
    public func bar() -> Double? { engine.position.map(map.bar(atStep:)) }

    func jump(toBar bar: Int) { engine.seek(toStep: map.step(forBar: bar)) }
}
