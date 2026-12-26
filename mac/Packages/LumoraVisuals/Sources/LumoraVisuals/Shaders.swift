// The tunnel's Metal shaders, compiled when the renderer starts (a few milliseconds, once). They live in a Swift
// string rather than a .metal file so the package builds the same way under `swift build` and inside the app's
// Xcode project, with no metallib to bundle, and so every number Swift and Metal share comes from one place:
// the `\#(...)` interpolations below.
enum Shaders {
    /// Segments around each ring.
    static let ringSegments = 160
    static var ringVertexCount: Int { 2 * (ringSegments + 1) }

    static let source = #"""
    #include <metal_stdlib>
    using namespace metal;

    // Mirrors ShaderTypes.swift.
    struct FrameUniforms {
        float4x4 viewProjection;
        float time, energy, kick, aspect;
        float2 sceneSize;
        float bloomStrength, padding;
        float4 tint;
    };
    struct LabelInstance { float4x4 model; float4 uv; float4 color; float4 space; };
    struct RingInstance { float4x4 model; float4 color; float innerRadius, outerRadius; float2 padding; };
    struct SolidInstance { float4x4 model; float4 color; };
    struct SparkInstance { float3 position; float size; };

    constant uint RING_SEGMENTS = \#(ringSegments);
    constant float LANE_Y = \#(Layout.laneY);
    constant float LANE_WIDTH = \#(Layout.laneWidth);
    constant float LANE_LENGTH = \#(Layout.laneLength);
    constant float LANE_CENTER_Z = \#(Layout.laneCenterZ);
    constant int BLOOM_MIPS = \#(Bloom.mipCount);
    constant int BLUR_MAX_PAIRS = \#(BloomKernel.maxPairs);
    // UnrealBloomPass (three r187) adds 3 × strength × 0.6 of each mip at radius 0.5.
    constant float BLOOM_GAIN = 1.8;

    // ---- Background: the pink-violet cloud the tunnel flies through (tunnel.ts's background shader). ----------

    struct FullscreenOut {
        float4 position [[position]];
        float2 uv; // 0 at the bottom left, as in GLSL
    };

    vertex FullscreenOut fullscreenVertex(uint vid [[vertex_id]]) {
        float2 p = float2((vid << 1) & 2, vid & 2);
        FullscreenOut out;
        out.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
        out.uv = p;
        return out;
    }

    static float hash(float2 p) { return fract(precise::sin(dot(p, float2(127.1, 311.7))) * 43758.5453); }

    static float noise(float2 p) {
        float2 i = floor(p), f = fract(p);
        f = f * f * (3.0 - 2.0 * f);
        return mix(mix(hash(i), hash(i + float2(1, 0)), f.x), mix(hash(i + float2(0, 1)), hash(i + float2(1, 1)), f.x), f.y);
    }

    fragment float4 backgroundFragment(FullscreenOut in [[stage_in]], constant FrameUniforms &u [[buffer(0)]]) {
        float t = u.time, energy = u.energy, kick = u.kick, aspect = u.aspect;
        float2 p = (in.uv - float2(0.5, 0.56)) * float2(aspect, 1.0);
        float r = length(p);
        float clouds = noise(p * 2.5 + float2(t * 0.05, -t * 0.03)) * 0.6 + noise(p * 6.0 - t * 0.08) * 0.4;
        float3 hot = float3(1.0, 0.22, 0.48);
        float3 magenta = float3(0.82, 0.14, 0.74);
        float3 violet = float3(0.33, 0.09, 0.66);
        float shift = 0.5 + 0.5 * sin(t * 0.07) + energy * 0.3;
        float3 col = mix(mix(hot, magenta, saturate(shift)), violet, smoothstep(0.1, 1.1, r + clouds * 0.25));
        col += float3(1.0, 0.8, 0.95) * (0.16 + kick * 0.2) * exp(-r * 8.0);
        col *= 0.42 + 0.3 * clouds + energy * 0.2;
        return float4(col * u.tint.rgb, 1.0);
    }

    // ---- The lane: a glowing strip on the floor, bright near the camera. -----------------------------------------

    struct LaneOut {
        float4 position [[position]];
        float2 uv; // x across the lane, y from near (0) to far (1)
    };

    vertex LaneOut laneVertex(uint vid [[vertex_id]], constant FrameUniforms &u [[buffer(0)]]) {
        float2 corner = float2(vid & 1, vid >> 1);
        float nearZ = LANE_CENTER_Z + LANE_LENGTH * 0.5;
        float3 world = float3((corner.x - 0.5) * LANE_WIDTH, LANE_Y, nearZ - corner.y * LANE_LENGTH);
        LaneOut out;
        out.position = u.viewProjection * float4(world, 1.0);
        out.uv = corner;
        return out;
    }

    fragment float4 laneFragment(LaneOut in [[stage_in]]) {
        float across = abs(in.uv.x - 0.5) * 2.0;
        float body = smoothstep(1.0, 0.55, across);
        float edge = smoothstep(0.08, 0.0, abs(across - 0.92)) * 0.8;
        float center = smoothstep(0.05, 0.0, across) * 0.5;
        float fade = pow(1.0 - in.uv.y, 2.2) * smoothstep(0.0, 0.04, in.uv.y);
        float alpha = (body * 0.22 + edge * 0.7 + center * 0.35) * fade;
        return float4(float3(1.0, 0.93, 0.97) * alpha, 0.0); // additive
    }

    // ---- Rings, the halo, and the drifting dots: flat annuli. -------------------------------------------------------

    struct ColorOut {
        float4 position [[position]];
        float4 color;
    };

    vertex ColorOut ringVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                               const device RingInstance *rings [[buffer(1)]],
                               constant FrameUniforms &u [[buffer(0)]]) {
        RingInstance ring = rings[iid];
        float angle = float(vid >> 1) / float(RING_SEGMENTS) * 2.0 * M_PI_F;
        float radius = (vid & 1) ? ring.outerRadius : ring.innerRadius;
        float4 local = float4(cos(angle) * radius, sin(angle) * radius, 0.0, 1.0);
        ColorOut out;
        out.position = u.viewProjection * (ring.model * local);
        out.color = ring.color;
        return out;
    }

    fragment float4 colorFragment(ColorOut in [[stage_in]]) { return in.color; }

    // ---- Boxes: note blocks and the drifting staircases. ------------------------------------------------------------

    constant float3 CUBE[8] = {
        float3(-0.5, -0.5, -0.5), float3(0.5, -0.5, -0.5), float3(0.5, 0.5, -0.5), float3(-0.5, 0.5, -0.5),
        float3(-0.5, -0.5, 0.5), float3(0.5, -0.5, 0.5), float3(0.5, 0.5, 0.5), float3(-0.5, 0.5, 0.5),
    };
    constant ushort CUBE_INDEX[36] = {
        4, 5, 6, 4, 6, 7,  1, 0, 3, 1, 3, 2,  5, 1, 2, 5, 2, 6,
        0, 4, 7, 0, 7, 3,  3, 7, 6, 3, 6, 2,  0, 1, 5, 0, 5, 4,
    };

    vertex ColorOut solidVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                const device SolidInstance *solids [[buffer(1)]],
                                constant FrameUniforms &u [[buffer(0)]]) {
        SolidInstance solid = solids[iid];
        ColorOut out;
        out.position = u.viewProjection * (solid.model * float4(CUBE[CUBE_INDEX[vid]], 1.0));
        out.color = solid.color;
        return out;
    }

    // ---- Labels: words from the label texture, standing in the tunnel or on the glass. ----------------------------

    struct LabelOut {
        float4 position [[position]];
        float2 uv;
        float4 color;
    };

    vertex LabelOut labelVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                const device LabelInstance *labels [[buffer(1)]],
                                constant FrameUniforms &u [[buffer(0)]]) {
        LabelInstance label = labels[iid];
        float2 corner = float2(vid & 1, vid >> 1); // a strip: top left, top right, bottom left, bottom right
        float4 placed = label.model * float4(corner.x - 0.5, 0.5 - corner.y, 0.0, 1.0);
        LabelOut out;
        out.position = label.space.x > 0.5 ? placed : u.viewProjection * placed;
        out.uv = label.uv.xy + corner * label.uv.zw;
        out.color = label.color;
        return out;
    }

    fragment float4 labelFragment(LabelOut in [[stage_in]], texture2d<float> atlas [[texture(0)]]) {
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        return in.color * atlas.sample(s, in.uv).r;
    }

    // ---- Sparks: square points sized by distance, like three.js PointsMaterial. --------------------------------

    struct SparkOut {
        float4 position [[position]];
        float size [[point_size]];
    };

    vertex SparkOut sparkVertex(uint vid [[vertex_id]],
                                const device SparkInstance *sparks [[buffer(1)]],
                                constant FrameUniforms &u [[buffer(0)]]) {
        SparkInstance spark = sparks[vid];
        SparkOut out;
        out.position = u.viewProjection * float4(spark.position, 1.0);
        out.size = max(1.0, spark.size * (u.sceneSize.y * 0.5) / max(out.position.w, 0.001));
        return out;
    }

    fragment float4 sparkFragment() {
        return float4(float3(1.0, 0.905, 0.965) * 0.8, 0.0); // 0xfff4fb at 0.8, additive
    }

    // ---- Bloom: UnrealBloomPass (three r187), ported. ----------------------------------------------------------
    // A luminosity high pass at half size, then five mips, each a separable Gaussian of the one above it, with
    // kernels growing from 6 to 22 texels. The composite adds them all back over the scene.

    constexpr sampler linearClamp(filter::linear, address::clamp_to_edge);

    static float2 texUV(FullscreenOut in) { return float2(in.uv.x, 1.0 - in.uv.y); }

    fragment float4 bloomHighPass(FullscreenOut in [[stage_in]], texture2d<float> scene [[texture(0)]],
                                  constant float &threshold [[buffer(0)]]) {
        float3 c = scene.sample(linearClamp, texUV(in)).rgb;
        float luminance = dot(c, float3(0.2126729, 0.7151522, 0.0721750)); // three.js luminance()
        return float4(c * smoothstep(threshold, threshold + 0.01, luminance), 1.0);
    }

    struct BlurParams {
        float2 texelStep; // one texel of the destination, along the blur's direction
        float centerWeight;
        int pairCount;
        float2 pairs[BLUR_MAX_PAIRS]; // x: offset in texels, y: weight (two Gaussian taps in one bilinear fetch)
    };

    fragment float4 bloomBlur(FullscreenOut in [[stage_in]], texture2d<float> source [[texture(0)]],
                              constant BlurParams &p [[buffer(0)]]) {
        float2 uv = texUV(in);
        float3 sum = source.sample(linearClamp, uv).rgb * p.centerWeight;
        for (int i = 0; i < p.pairCount; i++) {
            float2 offset = p.texelStep * p.pairs[i].x;
            sum += (source.sample(linearClamp, uv + offset).rgb + source.sample(linearClamp, uv - offset).rgb) * p.pairs[i].y;
        }
        return float4(sum, 1.0);
    }

    // ---- Composite: the scene, scaled to the window, plus its bloom. The sRGB target encodes the result. -------

    fragment float4 compositeFragment(FullscreenOut in [[stage_in]], texture2d<float> scene [[texture(0)]],
                                      array<texture2d<float>, BLOOM_MIPS> mips [[texture(1)]],
                                      constant FrameUniforms &u [[buffer(0)]]) {
        float2 uv = texUV(in);
        float3 bloom = 0.0;
        for (int i = 0; i < BLOOM_MIPS; i++) bloom += mips[i].sample(linearClamp, uv).rgb;
        float3 c = scene.sample(linearClamp, uv).rgb + bloom * u.bloomStrength * BLOOM_GAIN;
        return float4(saturate(c), 1.0);
    }
    """#
}
