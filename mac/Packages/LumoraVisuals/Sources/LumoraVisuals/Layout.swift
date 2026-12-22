/// The tunnel's fixed geometry and pool sizes, in world units (the same numbers as `src/visuals/tunnel.ts`).
/// The shaders read the lane's numbers from here too (`Shaders.source` interpolates them).
enum Layout {
    static let ringCount = 22
    static let ringGap: Float = 7
    /// How far back the ring train reaches; a ring that passes the camera wraps back by this much.
    static let far: Float = -Float(ringCount) * ringGap
    static let ringY: Float = 0.6
    static let blockCapacity = 260
    static let sparkCapacity = 400
    static let drifterCount = 7
    /// Where note blocks appear: far enough down the lane not to fill the lens.
    static let spawnZ: Float = -5
    /// How far a block travels before it is gone.
    static let blockRun: Float = 85

    /// The lane: a strip on the floor, 6 wide and 140 long, centered at z = -68.
    static let laneY: Float = -1.55
    static let laneWidth: Float = 6
    static let laneLength: Float = 140
    static let laneCenterZ: Float = -68
}
