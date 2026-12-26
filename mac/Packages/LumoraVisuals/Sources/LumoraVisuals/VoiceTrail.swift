// The pitch being sung, as a trail rising from the line.
import simd

/// While someone sings, where their pitch has been for the last moments: each frame's pitch starts at the line,
/// across the road by how high it is, and rises and fades as it ages. The line of it is the shape of what was sung.
struct VoiceTrail {
    struct Point: Equatable {
        /// Seconds since it was sung.
        var age: Double
        /// A MIDI note with its fraction.
        var pitch: Double
    }

    /// How long a point lasts, in seconds, and how far it rises in that time, in world units.
    static let seconds = 1.5
    static let rise: Float = 2.2
    /// The most points kept: a frame's worth each at 120 frames a second.
    static let capacity = 180
    /// The pitches the road's width covers, low on the left, as a note's place in its lane does.
    static let semitones = 24.0

    private(set) var points: [Point] = []

    mutating func advance(singing pitch: Double?, dt: Double) {
        for i in points.indices { points[i].age += dt }
        points.removeAll { $0.age > Self.seconds }
        guard let pitch else { return }
        if points.count >= Self.capacity { points.removeFirst() }
        points.append(Point(age: 0, pitch: pitch))
    }

    /// Where a pitch sits across the road, from -0.5 to 0.5.
    static func across(_ pitch: Double) -> Float {
        let inSpan = pitch - (pitch / semitones).rounded(.down) * semitones
        return (Float(inSpan / (semitones - 1)) - 0.5) * 0.75
    }

    func solids(into solids: inout [SolidInstance]) {
        let color = linearRGB(hex: NoteMapping.hex(for: .vocal))
        for point in points {
            let young = Float(1 - point.age / Self.seconds)
            let size: Float = 0.03 + 0.05 * young
            solids.append(SolidInstance(
                model: .translation([
                    Self.across(point.pitch) * Layout.laneWidth, Highway.roadY + 0.12 + Float(point.age / Self.seconds) * Self.rise, Highway.strikeZ,
                ]) * .scale([size * 1.6, size, size]),
                color: SIMD4(color * (0.5 + 0.7 * young) * young, young)
            ))
        }
    }
}
