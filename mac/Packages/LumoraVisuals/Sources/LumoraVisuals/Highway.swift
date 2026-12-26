// The road: the song's notes laid out ahead of the line they sound on.
import LumoraCore
import simd

/// What the highway draws from: the score the engine plays, and the one on its way with the step it takes over
/// at. Everything on the road is a pure function of these and the song's position, so what is seen is what is
/// heard, a pause or a jump moves the road with it, and a frame can be checked exactly.
struct Highway {
    /// One note or hit on the road.
    struct Mark: Equatable {
        var role: Role
        /// A drum or percussion hit; nil for a pitched note.
        var hit: DrumHit?
        /// When it sounds and for how long, in steps.
        var start: Double
        var length: Double
        var velocity: Float
        /// Where it sits across the road, and how wide.
        var x: Float
        var width: Float
    }

    /// The line notes land on as they sound: near the bottom of the picture, the road ahead above it.
    static let strikeZ: Float = -1.5
    /// How far a sixteenth is on the road, in world units.
    static let unitsPerStep: Float = 1
    /// Notes are drawn from the bar behind the line to this many bars ahead.
    static let barsAhead = 8
    /// A hit is a moment; it is drawn this long, in steps, so it can be seen.
    static let hitLength = 0.35
    /// The most notes of a chord drawn: enough to read the harmony moving.
    static let chordNotes = 4

    private(set) var score: Score?
    private(set) var coming: (score: Score, step: Int)?
    /// The notes of each bar, worked out once.
    private var bars: [Int: [Mark]] = [:]

    /// Draws this score from `step` on (nil: from now), on top of whatever was already on its way.
    mutating func show(_ shown: Score, from step: Int?) {
        if let step { coming = (shown, step) } else { (score, coming) = (shown, nil) }
        bars.removeAll(keepingCapacity: true)
    }

    /// The parts with a lane, left to right: the song's, then any on their way. A part keeps its lane while
    /// another arrives.
    var lanes: [String] {
        var ids = score?.tracks.map(\.id) ?? []
        for track in coming?.score.tracks ?? [] where !ids.contains(track.id) { ids.append(track.id) }
        return ids
    }

    /// Where a distance along the road is drawn: `steps` ahead of the line (negative: past it).
    static func z(stepsAhead steps: Double) -> Float { strikeZ - Float(steps) * unitsPerStep }

    /// The score that plays a step: the one on its way from the step it lands on.
    private func score(at step: Int) -> Score? {
        if let coming, step >= coming.step { return coming.score }
        return score
    }

    /// Moves to `position`: the score on its way takes over once its step is reached. Returns every mark from
    /// the bar behind the line to `barsAhead` ahead, in time order within each bar.
    mutating func marks(at position: Double) -> [Mark] {
        if let coming, position >= Double(coming.step) { (score, self.coming) = (coming.score, nil) }
        guard score != nil || coming != nil else { return [] }
        let bar = Int((position / Double(stepsPerBar)).rounded(.down))
        let wanted = max(0, bar - 1)...(bar + Self.barsAhead)
        bars = bars.filter { wanted.contains($0.key) }
        let lanes = lanes
        var marks: [Mark] = []
        for bar in wanted {
            if bars[bar] == nil { bars[bar] = Self.marks(inBar: bar, lanes: lanes, score: score(at:)) }
            marks += bars[bar] ?? []
        }
        return marks
    }

    /// The marks that sound after `from` and by `to`, in steps: what crossed the line in a frame.
    static func crossed(_ marks: [Mark], from: Double, to: Double) -> [Mark] {
        marks.filter { $0.start > from && $0.start <= to }
    }

    private static func marks(inBar bar: Int, lanes: [String], score: (Int) -> Score?) -> [Mark] {
        let laneWidth = Layout.laneWidth / Float(max(lanes.count, 1))
        var marks: [Mark] = []
        for step in (bar * stepsPerBar)..<((bar + 1) * stepsPerBar) {
            for note in score(step)?.notes(in: step..<(step + 1)) ?? [] {
                guard let lane = lanes.firstIndex(of: note.trackID) else { continue }
                let center = -Layout.laneWidth / 2 + laneWidth * (Float(lane) + 0.5)
                let start = Double(step) + note.event.offset
                let velocity = Float(note.event.velocity)
                switch note.event {
                case .hit(let hit):
                    // Each drum has its own place across the lane: the kick on the left, the hats on the right.
                    // except the kick, which is a bar the width of the lane: the beat is the widest thing on the road.
                    let slots = DrumHit.allCases
                    let slot = (Float(slots.firstIndex(of: hit.hit) ?? 0) + 0.5) / Float(slots.count) - 0.5
                    let wide = hit.hit == .kick
                    marks.append(Mark(role: note.role, hit: hit.hit, start: start, length: hitLength, velocity: velocity,
                                      x: center + (wide ? 0 : slot * laneWidth * 0.8),
                                      width: laneWidth * (wide ? 0.9 : 0.8 / Float(slots.count) * 0.9)))
                case .note(let played):
                    // A chord's notes are thinner, so they read as several and not one slab.
                    let width = max(0.07, laneWidth * (played.midis.count > 1 ? 0.09 : 0.14))
                    for midi in played.midis.sorted().prefix(chordNotes) {
                        // Pitch across the lane, low on the left: two octaves wide, so a line's shape reads.
                        let across = Float(midi.positiveModulo(24)) / 23 - 0.5
                        marks.append(Mark(role: note.role, hit: nil, start: start, length: max(played.len, hitLength), velocity: velocity,
                                          x: center + across * laneWidth * 0.75, width: width))
                    }
                }
            }
        }
        return marks
    }
}

/// How the road looks: the lines on it and the notes, as the boxes the GPU draws.
extension Highway {
    /// Just above the lane's floor.
    static let roadY = Layout.laneY + 0.02
    /// How far past the line the road's lines are still drawn, in steps, fading as they go.
    static let seenBehind = 3.0
    /// How long a note's flare at the line takes to die down, in steps.
    static let flareSteps = 1.5

    /// The beat lines, the bar lines and the line notes land on, for a road at `position`.
    static func lines(at position: Double, lanes: Int, kick: Float, into solids: inout [SolidInstance]) {
        func strip(z: Float, depth: Float, brightness: Float, lift: Float = 0) {
            solids.append(SolidInstance(
                model: .translation([0, roadY + lift, z]) * .scale([Layout.laneWidth, 0.01, depth]),
                color: SIMD4(repeating: brightness)
            ))
        }
        let first = Int((position - seenBehind).rounded(.up))
        for step in max(0, first)...(Int(position) + barsAhead * stepsPerBar) where step % 4 == 0 {
            let far = fade(stepsAhead: Double(step) - position)
            if step % stepsPerBar == 0 {
                strip(z: z(stepsAhead: Double(step) - position), depth: 0.16, brightness: 0.5 * far)
            } else {
                strip(z: z(stepsAhead: Double(step) - position), depth: 0.05, brightness: 0.16 * far)
            }
        }
        strip(z: strikeZ, depth: 0.14, brightness: 0.85 + kick * 0.15, lift: 0.02)
        // The lanes' edges, the length of the road.
        let length = Float(barsAhead * stepsPerBar) * unitsPerStep
        for edge in 0...max(lanes, 1) {
            let x = -Layout.laneWidth / 2 + Layout.laneWidth * Float(edge) / Float(max(lanes, 1))
            solids.append(SolidInstance(
                model: .translation([x, roadY, strikeZ - length / 2 + 3]) * .scale([0.025, 0.01, length + 6]),
                color: SIMD4(repeating: 0.1)
            ))
        }
    }

    /// Full near the line, fading out over the last two bars of the road and over what has passed the line.
    static func fade(stepsAhead: Double) -> Float {
        if stepsAhead < 0 { return Float(max(0, 1 + stepsAhead / seenBehind)) }
        let end = Double(barsAhead * stepsPerBar)
        return Float(min(1, max(0, (end - stepsAhead) / Double(2 * stepsPerBar))))
    }

    /// A mark as a bar on the road: as long as it lasts, reaching the line as it sounds. The line takes it in: what
    /// has sounded is gone, and where it meets the line it flares, brightest as it starts.
    static func solids(for mark: Mark, at position: Double, into solids: inout [SolidInstance]) {
        let ahead = mark.start - position
        let left = min(mark.length, ahead + mark.length) // what hasn't sounded yet
        guard left > 0, ahead < Double(barsAhead * stepsPerBar) else { return }
        // Premultiplied, so a note fading in at the far end comes out of the clear, not the dark.
        let seen = fade(stepsAhead: max(0, ahead))
        let color = linearRGB(hex: NoteMapping.hex(for: mark.role)) * (0.5 + mark.velocity * 0.4)
        let length = Float(left) * unitsPerStep * 0.92
        solids.append(SolidInstance(
            model: .translation([mark.x, roadY + 0.05, z(stepsAhead: max(0, ahead)) - length / 2])
                * .scale([mark.width, 0.07, length]),
            color: SIMD4(color * seen, seen)
        ))
        guard ahead <= 0 else { return }
        let flare = 0.6 + 1.6 * Float(exp(ahead / flareSteps)) * mark.velocity
        solids.append(SolidInstance(
            model: .translation([mark.x, roadY + 0.09, strikeZ]) * .scale([mark.width * 1.25, 0.12, 0.3]),
            color: SIMD4(color * flare, 1)
        ))
    }
}
