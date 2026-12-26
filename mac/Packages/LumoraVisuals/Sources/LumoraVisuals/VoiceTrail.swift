// The pitch being sung, as a trail rising from the line.
import simd

/// While someone sings, where their pitch has been for the last moments: each frame's pitch starts at the line,
/// across the whole road by how high it is (not the sung part's lane: that part may have none yet), and rises and
/// fades as it ages. The line of it is the shape of what was sung.
struct VoiceTrail {
    struct Point: Equatable {
        /// Seconds since it was sung.
        var age: Double
        /// A MIDI note with its fraction.
        var pitch: Double
    }

    /// How long a point lasts, in seconds, and how far it rises in that time, in world units.
    static let seconds = 1.5
    static let rise: Float = 1.2
    /// The most points kept: a frame's worth each at 120 frames a second.
    static let capacity = 180
    private(set) var points: [Point] = []

    mutating func advance(singing pitch: Double?, dt: Double) {
        for i in points.indices { points[i].age += dt }
        points.removeAll { $0.age > Self.seconds }
        guard let pitch else { return }
        if points.count >= Self.capacity { points.removeFirst() }
        points.append(Point(age: 0, pitch: pitch))
    }

    func solids(into solids: inout [SolidInstance]) {
        let color = linearRGB(hex: NoteMapping.hex(for: .vocal))
        for point in points {
            let young = Float(1 - point.age / Self.seconds)
            let size: Float = 0.03 + 0.05 * young
            solids.append(SolidInstance(
                model: .translation([
                    Highway.across(pitch: point.pitch) * Layout.laneWidth, Highway.roadY + 0.12 + Float(point.age / Self.seconds) * Self.rise, Highway.strikeZ,
                ]) * .scale([size * 1.6, size, size]),
                color: SIMD4(color * (0.4 + 0.4 * young) * young, young)
            ))
        }
    }
}
