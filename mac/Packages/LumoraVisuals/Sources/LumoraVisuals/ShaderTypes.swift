import simd

// The structs the shaders read. Each must match its twin at the top of `Shaders.source` field for field; the
// tests check every stride. Swift lays out these Float, SIMD and matrix fields the way Metal does.

struct FrameUniforms {
    var viewProjection: float4x4
    /// Seconds of animation.
    var time: Float
    /// 0–1, smoothed.
    var energy: Float
    /// 0–1, decaying after each kick.
    var kick: Float
    /// Output width / height.
    var aspect: Float
    /// The scene's size in pixels.
    var sceneSize: SIMD2<Float>
    var bloomStrength: Float
    var padding: Float = 0
    /// What the background's colours are multiplied by: the section's colour, 1 for none.
    var tint: SIMD4<Float> = .one
}

/// A flat ring (or a disc, with inner radius 0) in its own xy plane.
struct RingInstance {
    var model: float4x4
    /// Premultiplied: rgb × opacity, and alpha = how much it covers what's behind (0 adds light, like the
    /// tunnel's additive rings).
    var color: SIMD4<Float>
    var innerRadius: Float
    var outerRadius: Float
    var padding: SIMD2<Float> = .zero
}

/// A box: the unit cube, transformed.
struct SolidInstance {
    var model: float4x4
    /// Premultiplied, as for rings.
    var color: SIMD4<Float>
}

/// A word from the label texture, or a plain rectangle: the unit square, transformed.
struct LabelInstance {
    var model: float4x4
    /// Where it is in the label texture: origin and size.
    var uv: SIMD4<Float>
    /// Premultiplied.
    var color: SIMD4<Float>
    /// x is 1 when `model` already gives a place on the glass, 0 when it gives one in the tunnel.
    var space: SIMD4<Float>
}

struct SparkInstance {
    var position: SIMD3<Float>
    /// In world units.
    var size: Float
}

/// One mip's blur, along one direction.
struct BlurParameters {
    /// Room for the longest kernel (22 texels: 11 pairs). The shader's array is sized from this.
    typealias Pairs = InlineArray<12, SIMD2<Float>>

    /// One texel of the destination, along the blur's direction, in texture coordinates.
    var texelStep: SIMD2<Float>
    var centerWeight: Float
    var pairCount: Int32
    /// Each merged pair of taps: x is its offset in texels, y its weight.
    var pairs: Pairs
}
