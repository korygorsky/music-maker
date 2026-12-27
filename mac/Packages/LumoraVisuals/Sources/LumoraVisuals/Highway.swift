// The road: the song's notes laid out ahead of the line they sound on, and what is written along it. Drawing the
// writing is in HighwaySigns.swift.
import LumoraCore
import simd

/// What the road is drawn from: which score plays from which step, as whatever plays the song says it
/// (`Arrival`), and the song's position. The layout is a function of those alone, so what is seen is what is
/// heard, a pause or a jump moves the road with it, and a frame can be checked exactly.
struct Highway {
    /// One note or hit on the road.
    struct Mark: Equatable {
        var trackID: String
        var role: Role
        /// A drum or percussion hit; nil for a pitched note.
        var hit: DrumHit?
        /// When it sounds and for how long, in steps.
        var start: Double
        var length: Double
        var velocity: Float
        /// Where it sits across its lane, from -0.5 (the left edge) to 0.5, and how much of the lane it covers.
        var across: Float
        var span: Float
        /// Part of a change that hasn't landed yet, and not what plays now: drawn as a ghost until it lands.
        var isComing = false
    }

    /// The line notes land on as they sound: near the bottom of the picture, the road ahead above it.
    static let strikeZ: Float = -1.5
    /// How far a sixteenth is on the road, in world units.
    static let unitsPerStep: Float = 1
    /// Notes are drawn this many bars ahead of the line.
    static let barsAhead = 8
    /// A note that began this many bars back can still be sounding (a chord held for eight bars); one that began
    /// earlier is dropped.
    static let barsBehind = 8
    /// A hit is a moment; it is drawn this long, in steps, so it can be seen.
    static let hitLength = 0.35
    /// The most notes of a chord drawn: enough to read the harmony moving.
    static let chordNotes = 4

    /// The scores that have taken over, each from its step, oldest first; the first plays from the start.
    private(set) var playing: [(from: Int, score: Score)] = []
    /// The score waiting for a bar line, and the bar line when it's known.
    private(set) var coming: (score: Score, step: Int?)?
    /// The parts with a lane, left to right: those of every score on the road, in the order they came. A part
    /// keeps its lane while another arrives or leaves.
    private(set) var lanes: [String] = []
    /// The part that's pointed at, if one is.
    var pointed: String?
    /// Every note from `barsBehind` behind the line to `barsAhead` ahead, as of the last `move`.
    private(set) var marks: [Mark] = []
    /// What stands along the road ahead, in the order it comes: from the next bar line to `barsAhead` ahead.
    private(set) var signs: [Sign] = []
    /// The notes of each bar, worked out once, and the bar `marks` was put together for.
    private var bars: [Int: [Mark]] = [:]
    private var bar: Int?

    var isEmpty: Bool { playing.isEmpty && coming == nil }

    mutating func show(_ score: Score, _ arrival: Arrival) {
        switch arrival {
        case .now:
            playing = [(.min, score)]
            coming = nil
        case .waiting(let step):
            coming = (score, step)
        case .landed(let step):
            playing.removeAll { $0.from >= step }
            playing.append((step, score))
            coming = nil
        }
        relay()
    }

    /// The score that plays a step: the one waiting once its bar is reached, or the last to have taken over by then.
    func score(at step: Int) -> Score? { coming(at: step) ?? landed(at: step) }

    /// The waiting score, from the step it lands on when that's known.
    private func coming(at step: Int) -> Score? {
        guard let coming, let from = coming.step, step >= from else { return nil }
        return coming.score
    }

    /// The song as it is at a step: the last score to have taken over by then.
    private func landed(at step: Int) -> Score? { playing.last { $0.from <= step }?.score }

    /// The step a waiting change lands on, when it's known.
    var landingStep: Int? { coming?.step }

    /// Where a pitch (a MIDI note, with any fraction) sits across the space it's given, from the left: two octaves
    /// wide, so a line's shape reads, and coming round again past that.
    static func across(pitch: Double) -> Float {
        let span = 24.0
        return (Float((pitch - (pitch / span).rounded(.down) * span) / (span - 1)) - 0.5) * 0.75
    }

    /// Puts the line at `position`: `marks` is then the road around it.
    mutating func move(to position: Double) {
        let now = Int((position / Double(stepsPerBar)).rounded(.down))
        guard now != bar else { return }
        // Before the song's start there are no bars; a position far before it still has a road.
        let wanted = max(0, now - Self.barsBehind)...max(0, now + Self.barsAhead)
        // A score nothing on the road plays any more is forgotten, and its parts give up their lanes.
        let first = wanted.lowerBound * stepsPerBar
        if let current = playing.lastIndex(where: { $0.from <= first }), current > 0 {
            playing.removeFirst(current)
            relay()
        }
        bar = now
        bars = bars.filter { wanted.contains($0.key) }
        marks.removeAll(keepingCapacity: true)
        signs.removeAll(keepingCapacity: true)
        for bar in wanted {
            if bars[bar] == nil { bars[bar] = notes(inBar: bar) }
            marks += bars[bar] ?? []
            if bar > now { signs += signs(atBar: bar) }
        }
    }

    /// Something written on the road at a bar line.
    struct Sign: Equatable {
        enum Kind: Equatable {
            /// A chord's name, where it starts.
            case chord
            /// A section's name, where it starts: a gate across the road.
            case section
        }

        var kind: Kind
        var text: String
        var step: Int
    }

    /// The score whose chords and sections are written at a step: the one that plays it, when it has any part.
    /// Nothing is written for a song with no parts, nor before the song's start.
    private func scoreWritten(at step: Int) -> Score? {
        guard step >= 0, let score = score(at: step), !score.tracks.isEmpty else { return nil }
        return score
    }

    private func signs(atBar bar: Int) -> [Sign] {
        let step = bar * stepsPerBar
        guard let score = scoreWritten(at: step) else { return [] }
        var signs: [Sign] = []
        if let place = score.place(at: step), place.barInSection == 0 {
            signs.append(Sign(kind: .section, text: place.span.name, step: step))
        }
        if let chord = score.chord(at: step), chord.barInSlot == 0 {
            signs.append(Sign(kind: .chord, text: chord.chord.symbol, step: step))
        }
        return signs
    }

    /// Where the song is among its bars: the section the line is in and the bar within it, or with no sections
    /// the bar within the chords' round.
    struct Whereabouts: Equatable {
        /// The section's name; nil for a song with none.
        var section: String?
        /// Counted from 0.
        var bar: Int
        var bars: Int
    }

    func whereabouts(at position: Double) -> Whereabouts? {
        let step = Int(position.rounded(.down))
        guard let score = scoreWritten(at: step) else { return nil }
        if let place = score.place(at: step) {
            return Whereabouts(section: place.span.name, bar: place.barInSection, bars: place.span.bars)
        }
        return Whereabouts(section: nil, bar: (step / stepsPerBar) % score.loopBars, bars: score.loopBars)
    }

    /// The name of the chord sounding at a position, asked of the score that plays it, so a score that takes
    /// over in the middle of a chord changes it at once.
    func chord(at position: Double) -> String? {
        let step = Int(position.rounded(.down))
        return scoreWritten(at: step)?.chord(at: step)?.chord.symbol
    }

    /// Whether two notes on a step are the same part playing the same thing, however hard or exactly on time.
    private static func isSameSound(_ a: Score.Note, _ b: Score.Note) -> Bool {
        guard a.trackID == b.trackID else { return false }
        switch (a.event, b.event) {
        case (.hit(let a), .hit(let b)): return a.hit == b.hit
        case (.note(let a), .note(let b)): return a.midis == b.midis
        default: return false
        }
    }

    /// The marks that sound after `from` and by `to`, in steps: what crossed the line in a frame.
    static func crossed(_ marks: [Mark], from: Double, to: Double) -> [Mark] {
        marks.filter { $0.start > from && $0.start <= to }
    }

    /// What is on the road changed: lay it out again.
    private mutating func relay() {
        var ids: [String] = []
        let scores = playing.map(\.score) + [coming].compactMap { $0?.step == nil ? nil : $0?.score }
        for track in scores.flatMap(\.tracks) where !ids.contains(track.id) { ids.append(track.id) }
        lanes = ids
        bars.removeAll(keepingCapacity: true)
        bar = nil
    }

    private func notes(inBar bar: Int) -> [Mark] {
        var marks: [Mark] = []
        for step in (bar * stepsPerBar)..<((bar + 1) * stepsPerBar) {
            // From the step a waiting change lands on, the road is the change's. What it plays there that the
            // song as it is wouldn't is what's coming.
            let replaced = coming(at: step) == nil ? nil : landed(at: step)?.notes(in: step..<(step + 1)) ?? []
            for note in score(at: step)?.notes(in: step..<(step + 1)) ?? [] {
                let start = Double(step) + note.event.offset
                let velocity = Float(note.event.velocity)
                let isComing = replaced.map { !$0.contains { Self.isSameSound($0, note) } } ?? false
                func mark(_ hit: DrumHit?, length: Double, across: Float, span: Float) -> Mark {
                    Mark(trackID: note.trackID, role: note.role, hit: hit, start: start, length: length, velocity: velocity,
                         across: across, span: span, isComing: isComing)
                }
                switch note.event {
                case .hit(let hit) where hit.hit == .kick:
                    // The kick is a bar the width of the lane: the beat is the widest thing on the road.
                    marks.append(mark(.kick, length: Self.hitLength, across: 0, span: 0.9))
                case .hit(let hit):
                    // Every other drum has its own place across the lane.
                    let slots = DrumHit.allCases
                    let slot = (Float(slots.firstIndex(of: hit.hit) ?? 0) + 0.5) / Float(slots.count) - 0.5
                    marks.append(mark(hit.hit, length: Self.hitLength, across: slot * 0.8, span: 0.72 / Float(slots.count)))
                case .note(let played):
                    // Pitch across the lane, low on the left. A chord's notes are thinner, so they read as several
                    // and not one slab.
                    let span: Float = played.midis.count > 1 ? 0.09 : 0.14
                    for midi in played.midis.sorted().prefix(Self.chordNotes) {
                        let across = Self.across(pitch: Double(midi))
                        marks.append(mark(nil, length: max(played.len, Self.hitLength), across: across, span: span))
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
    /// The most boxes one mark makes: the note, and its flare at the line.
    static let solidsPerMark = 2
    /// A ghost's brightness against a note's, and how much of what's behind it it hides.
    static let ghostLight: Float = 0.6
    static let ghostCover: Float = 0.4

    /// Where a waiting change lands: a bright line across the road, with the ghosts beyond it.
    func landingLine(at position: Double, into solids: inout [SolidInstance]) {
        guard let step = landingStep else { return }
        let ahead = Double(step) - position
        guard ahead > 0, ahead < Double(Self.barsAhead * stepsPerBar) else { return }
        let seen = Self.fade(stepsAhead: ahead)
        solids.append(SolidInstance(
            model: .translation([0, Self.roadY + 0.03, Self.z(stepsAhead: ahead)]) * .scale([Layout.laneWidth * 1.04, 0.04, 0.22]),
            color: SIMD4(SIMD3(repeating: 1.2 * seen), seen)
        ))
    }

    /// Where a distance along the road is drawn: `steps` ahead of the line (negative: past it).
    static func z(stepsAhead steps: Double) -> Float { strikeZ - Float(steps) * unitsPerStep }

    /// Full near the line, fading out over the last two bars of the road and over what has passed the line.
    static func fade(stepsAhead: Double) -> Float {
        if stepsAhead < 0 { return Float(max(0, 1 + stepsAhead / seenBehind)) }
        let end = Double(barsAhead * stepsPerBar)
        return Float(min(1, max(0, (end - stepsAhead) / Double(2 * stepsPerBar))))
    }

    /// The beat lines, the bar lines, the lanes' edges and the line notes land on, for a road at `position`.
    func lines(at position: Double, kick: Float, into solids: inout [SolidInstance]) {
        func strip(z: Float, depth: Float, brightness: Float, lift: Float = 0) {
            solids.append(SolidInstance(
                model: .translation([0, Self.roadY + lift, z]) * .scale([Layout.laneWidth, 0.01, depth]),
                color: SIMD4(repeating: brightness)
            ))
        }
        let first = max(0, Int((position - Self.seenBehind).rounded(.up)))
        for step in first...(max(first, Int(position)) + Self.barsAhead * stepsPerBar) where step % 4 == 0 {
            let ahead = Double(step) - position
            let onBar = step % stepsPerBar == 0
            strip(z: Self.z(stepsAhead: ahead), depth: onBar ? 0.16 : 0.05, brightness: (onBar ? 0.5 : 0.16) * Self.fade(stepsAhead: ahead))
        }
        strip(z: Self.strikeZ, depth: 0.14, brightness: 0.85 + kick * 0.15, lift: 0.02)
        let length = Float(Self.barsAhead * stepsPerBar) * Self.unitsPerStep
        for edge in 0...max(lanes.count, 1) {
            let x = -Layout.laneWidth / 2 + Layout.laneWidth * Float(edge) / Float(max(lanes.count, 1))
            solids.append(SolidInstance(
                model: .translation([x, Self.roadY, Self.strikeZ - length / 2 + 3]) * .scale([0.025, 0.01, length + 6]),
                color: SIMD4(repeating: 0.1)
            ))
        }
    }

    /// Where a mark sits across the road, by its part's lane as the lanes are now; nil when its part has none.
    func place(_ mark: Mark) -> (x: Float, width: Float)? {
        guard let lane = lanes.firstIndex(of: mark.trackID) else { return nil }
        let (left, width) = edges(ofLane: lane)
        return (left + width * (0.5 + mark.across), max(0.07, width * mark.span))
    }

    /// A lane's left edge and its width.
    func edges(ofLane lane: Int) -> (left: Float, width: Float) {
        let width = Layout.laneWidth / Float(lanes.count)
        return (-Layout.laneWidth / 2 + width * Float(lane), width)
    }

    /// How much of the road can be clicked: from just this side of the line (nearer is under the app's footer) to
    /// a few bars on. Further off the lanes are too thin to tell apart, and a click would pick one by chance.
    static let clickable = (near: Float(0.3), bars: 3)

    /// The part whose lane a point on the road is in, where the road can be clicked.
    func lane(atX x: Float, z: Float) -> String? {
        let far = Self.z(stepsAhead: Double(Self.clickable.bars * stepsPerBar))
        guard !lanes.isEmpty, z <= Self.strikeZ + Self.clickable.near, z >= far else { return nil }
        let lane = Int(((x + Layout.laneWidth / 2) / Layout.laneWidth * Float(lanes.count)).rounded(.down))
        return lanes.indices.contains(lane) ? lanes[lane] : nil
    }

    /// Whether a part is muted, in the latest score: a mute is heard at once, though with another change waiting
    /// it reaches the road as part of what waits.
    func isMuted(_ part: String) -> Bool {
        (coming?.score ?? playing.last?.score)?.tracks.first { $0.id == part }?.muted ?? false
    }

    /// A mark as a bar on the road: as long as it lasts, reaching the line as it sounds. The line takes it in: what
    /// has sounded is gone, and where it meets the line it flares, brightest as it starts.
    func solids(for mark: Mark, at position: Double, into solids: inout [SolidInstance]) {
        let ahead = mark.start - position
        let left = min(mark.length, ahead + mark.length) // what hasn't sounded yet
        guard left > 0, ahead < Double(Self.barsAhead * stepsPerBar), let (x, width) = place(mark) else { return }
        // Premultiplied, so a note fading in at the far end comes out of the clear, not the dark.
        let seen = Self.fade(stepsAhead: max(0, ahead))
        let color = linearRGB(hex: NoteMapping.hex(for: mark.role)) * (0.5 + mark.velocity * 0.4)
        let length = Float(left) * Self.unitsPerStep * 0.92
        // What's coming is a ghost: fainter and see-through, solid once it lands.
        let (light, cover): (Float, Float) = mark.isComing ? (Self.ghostLight, Self.ghostCover) : (1, 1)
        solids.append(SolidInstance(
            model: .translation([x, Self.roadY + 0.05, Self.z(stepsAhead: max(0, ahead)) - length / 2]) * .scale([width, 0.07, length]),
            color: SIMD4(color * seen * light, seen * cover)
        ))
        guard ahead <= 0 else { return }
        let flare = 0.6 + 1.6 * Float(exp(ahead / Self.flareSteps)) * mark.velocity
        solids.append(SolidInstance(
            model: .translation([x, Self.roadY + 0.09, Self.strikeZ]) * .scale([width * 1.25, 0.12, 0.3]),
            color: SIMD4(color * flare, 1)
        ))
    }
}
