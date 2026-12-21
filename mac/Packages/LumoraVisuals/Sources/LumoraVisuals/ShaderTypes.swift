import simd

// The structs the shaders read. Their layout must match the ones at the top of `Shaders.swift`: every field is a
// 16-byte vector or a 4×4 matrix, so Swift and Metal lay them out the same way with no padding rules to remember.

struct FrameUniforms {
    var viewProjection: float4x4
    /// x: seconds of animation, y: energy 0–1, z: kick 0–1, w: aspect (width / height).
    var params: SIMD4<Float>
    /// x, y: scene size in pixels; z: bloom strength.
    var viewport: SIMD4<Float>
}

/// A flat ring (or a disc, with inner radius 0) in its own xy plane.
struct RingInstance {
    var model: float4x4
    /// Premultiplied: rgb × opacity, and alpha = how much it covers what's behind (0 adds light, like the
    /// tunnel's additive rings).
    var color: SIMD4<Float>
    /// x: inner radius, y: outer radius.
    var radii: SIMD4<Float>
}

/// A box: the unit cube, transformed.
struct SolidInstance {
    var model: float4x4
    /// Premultiplied, as for rings.
    var color: SIMD4<Float>
}

struct SparkInstance {
    /// xyz: world position, w: size in world units.
    var position: SIMD4<Float>
}

/// Everything drawn in one frame, rebuilt each frame into storage that keeps its capacity.
struct SceneInstances {
    var uniforms = FrameUniforms(viewProjection: matrix_identity_float4x4, params: .zero, viewport: .zero)
    var rings: [RingInstance] = []
    var solids: [SolidInstance] = []
    var sparks: [SparkInstance] = []

    mutating func removeAll() {
        rings.removeAll(keepingCapacity: true)
        solids.removeAll(keepingCapacity: true)
        sparks.removeAll(keepingCapacity: true)
    }
}
