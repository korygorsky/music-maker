import Foundation
import simd

/// sRGB hex to linear RGB, the way three.js reads a material's hex color.
func linearRGB(hex: UInt32) -> SIMD3<Float> {
    func decode(_ byte: UInt32) -> Float {
        let c = Float(byte & 0xFF) / 255
        return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }
    return SIMD3(decode(hex >> 16), decode(hex >> 8), decode(hex))
}

extension Int {
    /// `self mod n`, never negative (Swift's `%`, like JavaScript's, keeps the sign).
    func positiveModulo(_ n: Int) -> Int {
        let r = self % n
        return r < 0 ? r + n : r
    }
}

extension float4x4 {
    static func translation(_ t: SIMD3<Float>) -> float4x4 {
        float4x4(columns: ([1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, 0], [t.x, t.y, t.z, 1]))
    }

    static func scale(_ s: SIMD3<Float>) -> float4x4 {
        float4x4(diagonal: [s.x, s.y, s.z, 1])
    }

    /// three.js's default Euler order, "XYZ": the matrix is Rx · Ry · Rz.
    static func rotationXYZ(_ r: SIMD3<Float>) -> float4x4 {
        let x = float4x4(simd_quatf(angle: r.x, axis: [1, 0, 0]))
        let y = float4x4(simd_quatf(angle: r.y, axis: [0, 1, 0]))
        let z = float4x4(simd_quatf(angle: r.z, axis: [0, 0, 1]))
        return x * y * z
    }

    /// A right-handed perspective projection into Metal's clip space (depth 0 at near, 1 at far).
    static func perspective(fovyRadians fovy: Float, aspect: Float, near: Float, far: Float) -> float4x4 {
        let ys = 1 / tan(fovy * 0.5)
        let xs = ys / aspect
        let zs = far / (near - far)
        return float4x4(columns: ([xs, 0, 0, 0], [0, ys, 0, 0], [0, 0, zs, -1], [0, 0, zs * near, 0]))
    }

    /// A right-handed view matrix looking from `eye` at `target`.
    static func lookAt(eye: SIMD3<Float>, target: SIMD3<Float>, up: SIMD3<Float>) -> float4x4 {
        let f = normalize(target - eye)
        let s = normalize(cross(f, up))
        let u = cross(s, f)
        return float4x4(columns: (
            [s.x, u.x, -f.x, 0],
            [s.y, u.y, -f.y, 0],
            [s.z, u.z, -f.z, 0],
            [-dot(s, eye), -dot(u, eye), dot(f, eye), 1]
        ))
    }
}

/// A small seeded generator, so captures and tests see the same sparks and drifters every run.
struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform in [0, 1), like `Math.random()`.
    mutating func unit() -> Float {
        Float(next() >> 40) / Float(1 << 24)
    }
}
