// What is written along the road and on the glass: chord names, section gates, and where the song is among its bars.
import simd

extension Highway {
    /// How a section's or a part's name is written: "Verse", as it was said.
    static func title(_ section: String) -> String { section.prefix(1).uppercased() + section.dropFirst() }

    /// The gate's two posts and its beam.
    static let solidsPerGate = 3
    /// The most pips drawn. A longer section gets one pip for every two bars, or however many it takes.
    static let mostPips = 32

    /// Where things sit on the glass, in `Label.Place.screen`'s units (1 is the top edge).
    private enum Glass {
        /// The chord sounding now: bottom left, this far in from the left edge.
        static let chordInset: Float = 0.12
        static let chordY: Float = -0.74
        static let chordHeight: Float = 0.16
        /// The section and the bar count: top middle, with the pips under them.
        static let countY: Float = 0.86
        static let countHeight: Float = 0.085
        /// Half the space between the section's name and the count, where the dot sits.
        static let countGap: Float = 0.05
        static let pipY: Float = 0.775
        static let pipHeight: Float = 0.022
        static let pipSpacing: Float = 0.075
        /// How much of the picture's width the pips may take.
        static let pipsWidest: Float = 0.9
        /// Words on the glass stay under the glow's threshold, so their letters are sharp. The lit pip, and a
        /// gate's name as it arrives, are over it and glow.
        static let ink: Float = 0.78
    }

    /// Everything written, for a road moved to `position`. `aspect` is the picture's width over its height.
    func signs(at position: Double, aspect: Float, labels: inout [Label], solids: inout [SolidInstance]) {
        for sign in signs {
            let ahead = Double(sign.step) - position
            switch sign.kind {
            case .chord: labels.append(Self.chordName(sign.text, stepsAhead: ahead))
            case .section: Self.gate(sign.text, stepsAhead: ahead, labels: &labels, solids: &solids)
            }
        }
        if let chord = chord(at: position) {
            // The one sounding now, by the line: beside the road it would run off the picture.
            labels.append(Label(
                text: chord, place: .screen([-aspect + Glass.chordInset, Glass.chordY]), anchor: .leading,
                height: Glass.chordHeight, color: SIMD4(repeating: Glass.ink)
            ))
        }
        if let here = whereabouts(at: position) { Self.count(here, aspect: aspect, into: &labels) }
        laneNames(into: &labels)
    }

    static let laneNameRise: Float = 0.3

    /// Each part's name standing over its lane at the line; a muted part's is dim, and one that's pointed at is
    /// bigger than the rest. Nearer than the line is under
    /// the app's footer.
    private func laneNames(into labels: inout [Label]) {
        for (lane, part) in lanes.enumerated() {
            let (left, width) = edges(ofLane: lane)
            labels.append(Label(
                text: Self.title(part), place: .world([left + width / 2, Self.roadY + Self.laneNameRise, Self.strikeZ]),
                // The one pointed at stands taller; the others step back while it does.
                height: min(0.14, width * 0.22) * (part == pointed ? 1.4 : 1),
                color: SIMD4(repeating: isMuted(part) ? 0.3 : pointed == nil || part == pointed ? Glass.ink : Glass.ink * 0.55)
            ))
        }
    }

    /// A chord to come, standing left of the road at the bar it starts on. It dims as it reaches the line, where
    /// it would leave the picture and the glass takes it over.
    private static func chordName(_ name: String, stepsAhead ahead: Double) -> Label {
        let seen = fade(stepsAhead: ahead) * 0.6 * Float(min(1, ahead / 4))
        // Its end is held clear of the road, so a long name grows away from it.
        return Label(
            text: name, place: .world([-Layout.laneWidth / 2 - 0.2, roadY + 0.3, z(stepsAhead: ahead)]), anchor: .trailing,
            height: 0.36, color: SIMD4(repeating: seen)
        )
    }

    /// The next section: a gate across the road at its first bar, in its colour, with its name over it.
    private static func gate(_ section: String, stepsAhead ahead: Double, labels: inout [Label], solids: inout [SolidInstance]) {
        let seen = fade(stepsAhead: ahead)
        let z = z(stepsAhead: ahead)
        let color = SIMD4(NoteMapping.tint(ofSection: section) * 0.75 * seen, seen)
        let (height, post, edge): (Float, Float, Float) = (3.2, 0.1, Layout.laneWidth / 2 + 0.15)
        for side: Float in [-1, 1] {
            solids.append(SolidInstance(
                model: .translation([side * edge, Layout.laneY + height / 2, z]) * .scale([post, height, post]), color: color
            ))
        }
        solids.append(SolidInstance(
            model: .translation([0, Layout.laneY + height, z]) * .scale([edge * 2 + post, post, post]), color: color
        ))
        labels.append(Label(
            text: title(section), place: .world([0, Layout.laneY + height + 0.45, z]), height: 0.6, color: SIMD4(repeating: seen)
        ))
    }

    /// Top middle of the glass: "Verse · bar 3 of 8" over a row of pips, this bar's lit. The name and the count
    /// are separate words, so the count is drawn once for every section as long.
    private static func count(_ here: Whereabouts, aspect: Float, into labels: inout [Label]) {
        let ink = SIMD4<Float>(repeating: Glass.ink)
        let count = "bar \(here.bar + 1) of \(here.bars)"
        if let section = here.section {
            labels.append(Label(text: title(section), place: .screen([-Glass.countGap, Glass.countY]), anchor: .trailing, height: Glass.countHeight, color: ink))
            labels.append(Label(text: "·", place: .screen([0, Glass.countY]), height: Glass.countHeight, color: ink))
            labels.append(Label(text: count, place: .screen([Glass.countGap, Glass.countY]), anchor: .leading, height: Glass.countHeight, color: ink))
        } else {
            labels.append(Label(text: count, place: .screen([0, Glass.countY]), height: Glass.countHeight, color: ink))
        }
        let barsAPip = (here.bars + mostPips - 1) / mostPips
        let pips = (here.bars + barsAPip - 1) / barsAPip
        let lit = here.bar / barsAPip
        let spacing = min(Glass.pipSpacing, 2 * aspect * Glass.pipsWidest / Float(pips))
        for pip in 0..<pips {
            let brightness: Float = pip == lit ? 1 : pip < lit ? 0.45 : 0.18
            labels.append(Label(
                text: nil, place: .screen([(Float(pip) - Float(pips - 1) / 2) * spacing, Glass.pipY]), height: Glass.pipHeight,
                width: spacing * 0.7, color: SIMD4(repeating: brightness)
            ))
        }
    }
}
