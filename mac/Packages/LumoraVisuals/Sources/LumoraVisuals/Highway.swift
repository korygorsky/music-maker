// The road: the song's notes laid out ahead of the line they sound on.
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
    /// Every note from `barsBehind` behind the line to `barsAhead` ahead, as of the last `move`.
    private(set) var marks: [Mark] = []
    /// What is written along the road, in the order it comes: from `barsBehind` behind, so the chord sounding
    /// now is among them, to `barsAhead` ahead.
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

    /// The score that plays a step: the last to have taken over by then, or the one waiting once its bar is reached.
    func score(at step: Int) -> Score? {
        if let coming, let from = coming.step, step >= from { return coming.score }
        return playing.last { $0.from <= step }?.score
    }

    /// Puts the line at `position`: `marks` is then the road around it.
    mutating func move(to position: Double) {
        let now = Int((position / Double(stepsPerBar)).rounded(.down))
        guard now != bar else { return }
        let wanted = max(0, now - Self.barsBehind)...(now + Self.barsAhead)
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
            signs += Self.signs(atBar: bar, of: score(at: bar * stepsPerBar))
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

    private static func signs(atBar bar: Int, of score: Score?) -> [Sign] {
        guard let score else { return [] }
        let step = bar * stepsPerBar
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
        guard let score = score(at: step) else { return nil }
        if let place = score.place(at: step) {
            return Whereabouts(section: place.span.name, bar: place.barInSection, bars: place.span.bars)
        }
        guard score.loopBars > 0, !score.tracks.isEmpty else { return nil }
        return Whereabouts(section: nil, bar: (step / stepsPerBar) % score.loopBars, bars: score.loopBars)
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
            for note in score(at: step)?.notes(in: step..<(step + 1)) ?? [] {
                let start = Double(step) + note.event.offset
                let velocity = Float(note.event.velocity)
                func mark(_ hit: DrumHit?, length: Double, across: Float, span: Float) -> Mark {
                    Mark(trackID: note.trackID, role: note.role, hit: hit, start: start, length: length, velocity: velocity,
                         across: across, span: span)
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
                    // Pitch across the lane, low on the left: two octaves wide, so a line's shape reads. A chord's
                    // notes are thinner, so they read as several and not one slab.
                    let span: Float = played.midis.count > 1 ? 0.09 : 0.14
                    for midi in played.midis.sorted().prefix(Self.chordNotes) {
                        let across = (Float(midi.positiveModulo(24)) / 23 - 0.5) * 0.75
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
        let width = Layout.laneWidth / Float(lanes.count)
        let left = -Layout.laneWidth / 2 + width * Float(lane)
        return (left + width * (0.5 + mark.across), max(0.07, width * mark.span))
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
        solids.append(SolidInstance(
            model: .translation([x, Self.roadY + 0.05, Self.z(stepsAhead: max(0, ahead)) - length / 2]) * .scale([width, 0.07, length]),
            color: SIMD4(color * seen, seen)
        ))
        guard ahead <= 0 else { return }
        let flare = 0.6 + 1.6 * Float(exp(ahead / Self.flareSteps)) * mark.velocity
        solids.append(SolidInstance(
            model: .translation([x, Self.roadY + 0.09, Self.strikeZ]) * .scale([width * 1.25, 0.12, 0.3]),
            color: SIMD4(color * flare, 1)
        ))
    }
}

/// What is written along the road: chord names, section gates, and where the song is among its bars.
extension Highway {
    /// The colour a section gives the tunnel, as what the background is multiplied by. The verse is the tunnel's
    /// own pink; the others lean away from it, each its own way, and a name nobody knows gets one by its letters.
    static func tint(ofSection name: String?) -> SIMD3<Float> {
        guard let name = name?.lowercased() else { return .one }
        let known: [(String, SIMD3<Float>)] = [
            ("intro", [0.78, 0.92, 1.3]), ("verse", [1, 1, 1]), ("pre", [1.15, 1.0, 0.85]), ("chorus", [1.35, 0.95, 0.72]),
            ("hook", [1.35, 0.95, 0.72]), ("bridge", [0.72, 1.12, 1.22]), ("break", [0.68, 1.1, 1.05]), ("build", [1.2, 1.08, 0.78]),
            ("drop", [1.4, 0.85, 0.85]), ("solo", [1.1, 1.15, 0.8]), ("outro", [0.85, 0.8, 1.25]),
        ]
        if let match = known.first(where: { name.contains($0.0) }) { return match.1 }
        let others: [SIMD3<Float>] = [[0.8, 1.1, 1.15], [1.2, 1.0, 0.8], [0.9, 0.85, 1.25], [1.1, 1.12, 0.85]]
        return others[name.unicodeScalars.reduce(0) { ($0 + Int($1.value)) % others.count }]
    }

    /// How a section's name is written: "Verse", as it was said.
    static func written(_ section: String) -> String { section.prefix(1).uppercased() + section.dropFirst() }

    func signs(at position: Double, labels: inout [Label], solids: inout [SolidInstance]) {
        // The chord sounding now is written on the glass until the next arrives; the ones to come stand at their bars.
        let sounding = signs.last { $0.kind == .chord && Double($0.step) <= position }
        let edge = Layout.laneWidth / 2
        for sign in signs {
            let ahead = Double(sign.step) - position
            switch sign.kind {
            case .chord:
                if sign == sounding {
                    // On the glass by the line: beside the road it would run off the picture's edge.
                    labels.append(Label(text: sign.text, place: .screen([-1.15, -0.74]), height: 0.16, color: SIMD4(repeating: 0.78)))
                }
                guard ahead > 0 else { continue }
                // Kept under the glow's threshold, so the letters stay sharp; gone as it reaches the line, where
                // it would leave the picture and the glass takes it over.
                let seen = Self.fade(stepsAhead: ahead) * 0.6 * Float(min(1, ahead / 4))
                labels.append(Label(
                    text: sign.text, place: .world([-edge - 0.6, Self.roadY + 0.3, Self.z(stepsAhead: ahead)]),
                    height: 0.36, color: SIMD4(repeating: seen)
                ))
            case .section:
                // A gate is driven through: gone once it's passed.
                guard ahead > 0 else { continue }
                let seen = Self.fade(stepsAhead: ahead)
                let z = Self.z(stepsAhead: ahead)
                let color = SIMD4(Self.tint(ofSection: sign.text) * 0.75 * seen, seen)
                let (height, post): (Float, Float) = (3.2, 0.1)
                for x in [-edge - 0.15, edge + 0.15] {
                    solids.append(SolidInstance(
                        model: .translation([x, Layout.laneY + height / 2, z]) * .scale([post, height, post]), color: color
                    ))
                }
                solids.append(SolidInstance(
                    model: .translation([0, Layout.laneY + height, z]) * .scale([Layout.laneWidth + 0.3 + post, post, post]), color: color
                ))
                labels.append(Label(
                    text: Self.written(sign.text), place: .world([0, Layout.laneY + height + 0.45, z]), height: 0.6,
                    color: SIMD4(repeating: seen)
                ))
            }
        }
        guard let here = whereabouts(at: position) else { return }
        // On the glass, top middle: the section and the bar in it, over a pip for every bar, this one lit.
        let count = "bar \(here.bar + 1) of \(here.bars)"
        labels.append(Label(
            text: here.section.map { "\(Self.written($0))  ·  \(count)" } ?? count, place: .screen([0, 0.86]), height: 0.085,
            color: SIMD4(repeating: 0.78)
        ))
        let pips = min(here.bars, Self.mostPips)
        let gap: Float = min(0.075, 2.4 / Float(pips))
        for pip in 0..<pips {
            let lit: Float = pip == here.bar % pips ? 1 : pip < here.bar % pips ? 0.45 : 0.18
            labels.append(Label(
                text: nil, place: .screen([(Float(pip) - Float(pips - 1) / 2) * gap, 0.775]), height: 0.022,
                width: gap * 0.7, color: SIMD4(repeating: lit)
            ))
        }
    }

    /// The most pips drawn; a longer section's pips come round again.
    static let mostPips = 32
    /// The gate's two posts and its beam.
    static let solidsPerGate = 3
}

