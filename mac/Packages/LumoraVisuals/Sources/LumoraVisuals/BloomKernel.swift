import Foundation

/// UnrealBloomPass's numbers (three r187), which tunnel.ts used with strength 0.55–1.2, radius 0.5, threshold 0.82.
enum Bloom {
    static let threshold: Float = 0.82
    /// Each mip's Gaussian kernel, in texels of that mip.
    static let kernelRadii = [6, 10, 14, 18, 22]
    static var mipCount: Int { kernelRadii.count }

    /// The mips' sizes: half the scene, then halving (rounding as `Math.round` does).
    static func mipSizes(width: Int, height: Int) -> [(width: Int, height: Int)] {
        var w = width, h = height
        return kernelRadii.map { _ in
            w = max(1, (w + 1) / 2)
            h = max(1, (h + 1) / 2)
            return (w, h)
        }
    }
}

/// One mip's blur: a Gaussian with sigma = radius / 3, its taps merged in pairs so each pair is one bilinear fetch.
struct BloomKernel: Equatable {
    /// The most merged pairs one blur can take (`BlurParameters.Pairs`; the shader's array is this long).
    static let maxPairs = BlurParameters.Pairs.count

    let centerWeight: Float
    /// Distance of each merged pair from the center, in texels.
    let offsets: [Float]
    /// Weight of each merged pair (applied to the fetch on each side).
    let weights: [Float]

    init(radius: Int) {
        let sigma = Double(radius) / 3
        let coefficients = (0..<radius).map { i in
            0.39894 * exp(-0.5 * Double(i * i) / (sigma * sigma)) / sigma
        }
        var offsets: [Float] = []
        var weights: [Float] = []
        for i in stride(from: 1, to: radius, by: 2) {
            let a = coefficients[i]
            let b = i + 1 < radius ? coefficients[i + 1] : 0
            offsets.append(Float((Double(i) * a + Double(i + 1) * b) / (a + b)))
            weights.append(Float(a + b))
        }
        centerWeight = Float(coefficients[0])
        self.offsets = offsets
        self.weights = weights
    }

    /// The total weight across the kernel (about 1: the blur keeps brightness).
    var totalWeight: Float {
        centerWeight + 2 * weights.reduce(0, +)
    }

    /// The shader's parameters for blurring along `direction` into a mip of `size` texels.
    func parameters(direction: SIMD2<Float>, size: (width: Int, height: Int)) -> BlurParameters {
        var pairs = BlurParameters.Pairs(repeating: .zero)
        let count = min(offsets.count, pairs.count)
        for i in 0..<count {
            pairs[i] = [offsets[i], weights[i]]
        }
        return BlurParameters(
            texelStep: direction / SIMD2(Float(size.width), Float(size.height)),
            centerWeight: centerWeight,
            pairCount: Int32(count),
            pairs: pairs
        )
    }
}
