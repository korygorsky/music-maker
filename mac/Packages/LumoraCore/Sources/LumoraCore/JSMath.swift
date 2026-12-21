// JavaScript's Math.sin, bit for bit. The patterns' pseudo-random "feel" hashes sin(), and Darwin's sin() differs
// from V8's in the last bit for a few percent of inputs, which shifts humanized timing and, now and then, which
// note a random arp picks. V8 computes sin with a port of fdlibm, built by clang, which on Apple silicon fuses
// a*b+c into one fused multiply-add wherever a single C expression allows it. This is the same fdlibm with the
// same fusions written out as fma(), so it matches node on arm64 exactly (checked on 1.78 million inputs,
// from tiny to 1e308). On x86 V8 doesn't fuse, so goldens must be made on Apple silicon.
//
// ====================================================
// Copyright (C) 1993 by Sun Microsystems, Inc. All rights reserved.
//
// Developed at SunSoft, a Sun Microsystems, Inc. business.
// Permission to use, copy, modify, and distribute this
// software is freely granted, provided that this notice
// is preserved.
// ====================================================

import Foundation

enum JSMath {
    /// Math.sin as V8 computes it (fdlibm 5.3).
    static func sin(_ x: Double) -> Double {
        let ix = highWord(x) & 0x7fff_ffff
        if ix <= 0x3fe9_21fb { return kernelSin(x, 0, iy: 0) }
        if ix >= 0x7ff0_0000 { return x - x } // NaN or infinity
        let (n, y0, y1) = remPio2(x)
        switch n & 3 {
        case 0: return kernelSin(y0, y1, iy: 1)
        case 1: return kernelCos(y0, y1)
        case 2: return -kernelSin(y0, y1, iy: 1)
        default: return -kernelCos(y0, y1)
        }
    }

    // MARK: - bits

    private static func highWord(_ x: Double) -> Int32 { Int32(bitPattern: UInt32(x.bitPattern >> 32)) }
    private static func lowWord(_ x: Double) -> UInt32 { UInt32(truncatingIfNeeded: x.bitPattern) }
    private static func withWords(high: Int32, low: UInt32) -> Double {
        Double(bitPattern: UInt64(UInt32(bitPattern: high)) << 32 | UInt64(low))
    }

    // MARK: - kernels, |x| <= pi/4

    private static let s1 = -1.66666666666666324348e-01
    private static let s2 = 8.33333333332248946124e-03
    private static let s3 = -1.98412698298579493134e-04
    private static let s4 = 2.75573137070700676789e-06
    private static let s5 = -2.50507602534068634195e-08
    private static let s6 = 1.58969099521155010221e-10

    private static func kernelSin(_ x: Double, _ y: Double, iy: Int) -> Double {
        let ix = highWord(x) & 0x7fff_ffff
        if ix < 0x3e40_0000, Int32(x) == 0 { return x } // |x| < 2**-27
        let z = x * x
        let v = z * x
        let r = fma(z, fma(z, fma(z, fma(z, s6, s5), s4), s3), s2)
        if iy == 0 { return fma(v, fma(z, r, s1), x) }
        return x - fma(-v, s1, fma(z, fma(0.5, y, -(v * r)), -y))
    }

    private static let c1 = 4.16666666666666019037e-02
    private static let c2 = -1.38888888888741095749e-03
    private static let c3 = 2.48015872894767294178e-05
    private static let c4 = -2.75573143513906633035e-07
    private static let c5 = 2.08757232129817482790e-09
    private static let c6 = -1.13596475577881948265e-11

    private static func kernelCos(_ x: Double, _ y: Double) -> Double {
        let ix = highWord(x) & 0x7fff_ffff
        if ix < 0x3e40_0000, Int32(x) == 0 { return 1 } // |x| < 2**-27
        let z = x * x
        let r = z * fma(z, fma(z, fma(z, fma(z, fma(z, c6, c5), c4), c3), c2), c1)
        if ix < 0x3fd3_3333 { return 1 - fma(0.5, z, -fma(z, r, -(x * y))) } // |x| < 0.3
        let qx = ix > 0x3fe9_0000 ? 0.28125 : withWords(high: ix - 0x0020_0000, low: 0) // x/4
        let hz = fma(0.5, z, -qx)
        let a = 1 - qx
        return a - (hz - fma(z, r, -(x * y)))
    }

    // MARK: - argument reduction: x - n*pi/2

    private static let invpio2 = 6.36619772367581382433e-01
    private static let pio2_1 = 1.57079632673412561417e+00
    private static let pio2_1t = 6.07710050650619224932e-11
    private static let pio2_2 = 6.07710050630396597660e-11
    private static let pio2_2t = 2.02226624879595063154e-21
    private static let pio2_3 = 2.02226624871116645580e-21
    private static let pio2_3t = 8.47842766036889956997e-32

    /// High words of n*pi/2 for n = 1...32.
    private static let npio2hw: [Int32] = (1...32).map { highWord(Double($0) * (Double.pi / 2)) }

    private static func remPio2(_ x: Double) -> (Int32, Double, Double) {
        let hx = highWord(x)
        let ix = hx & 0x7fff_ffff
        if ix < 0x4002_d97c { // |x| < 3pi/4: n = +-1
            if hx > 0 {
                var z = x - pio2_1
                if ix != 0x3ff9_21fb {
                    let y0 = z - pio2_1t
                    return (1, y0, (z - y0) - pio2_1t)
                }
                z -= pio2_2
                let y0 = z - pio2_2t
                return (1, y0, (z - y0) - pio2_2t)
            }
            var z = x + pio2_1
            if ix != 0x3ff9_21fb {
                let y0 = z + pio2_1t
                return (-1, y0, (z - y0) + pio2_1t)
            }
            z += pio2_2
            let y0 = z + pio2_2t
            return (-1, y0, (z - y0) + pio2_2t)
        }
        if ix <= 0x4139_21fb { // |x| ~<= 2**19 * pi/2
            var t = abs(x)
            let n = Int32(fma(t, invpio2, 0.5))
            let fn = Double(n)
            var r = fma(-fn, pio2_1, t)
            var w = fn * pio2_1t // first round: good to 85 bits
            var y0: Double
            if n < 32, ix != npio2hw[Int(n) - 1] {
                y0 = r - w // quick check, no cancellation
            } else {
                let j = ix >> 20
                y0 = r - w
                var i = j - ((highWord(y0) >> 20) & 0x7ff)
                if i > 16 { // second round: good to 118 bits
                    t = r
                    w = fn * pio2_2
                    r = t - w
                    w = fma(fn, pio2_2t, -((t - r) - w))
                    y0 = r - w
                    i = j - ((highWord(y0) >> 20) & 0x7ff)
                    if i > 49 { // third round: 151 bits
                        t = r
                        w = fn * pio2_3
                        r = t - w
                        w = fma(fn, pio2_3t, -((t - r) - w))
                        y0 = r - w
                    }
                }
            }
            let y1 = (r - y0) - w
            return hx < 0 ? (-n, -y0, -y1) : (n, y0, y1)
        }
        // Large arguments: break |x| into three 24-bit pieces and reduce with the long table of 2/pi.
        let e0 = (ix >> 20) - 1046 // ilogb(x) - 23
        var z = withWords(high: ix - (e0 << 20), low: lowWord(x))
        var tx = [Double](repeating: 0, count: 3)
        for i in 0..<2 {
            tx[i] = Double(Int32(z))
            z = (z - tx[i]) * two24
        }
        tx[2] = z
        var nx = 3
        while tx[nx - 1] == 0 { nx -= 1 }
        let (n, y0, y1) = kernelRemPio2(tx, e0: Int(e0), nx: nx)
        return hx < 0 ? (-n, -y0, -y1) : (n, y0, y1)
    }

    private static let two24 = 16_777_216.0
    private static let twon24 = 5.96046447753906250000e-08

    /// 2/pi in 24-bit pieces.
    private static let twoOverPi: [Int32] = [
        0xA2F983,0x6E4E44,0x1529FC,0x2757D1,0xF534DD,0xC0DB62,0x95993C,0x439041,
        0xFE5163,0xABDEBB,0xC561B7,0x246E3A,0x424DD2,0xE00649,0x2EEA09,0xD1921C,
        0xFE1DEB,0x1CB129,0xA73EE8,0x8235F5,0x2EBB44,0x84E99C,0x7026B4,0x5F7E41,
        0x3991D6,0x398353,0x39F49C,0x845F8B,0xBDF928,0x3B1FF8,0x97FFDE,0x05980F,
        0xEF2F11,0x8B5A0A,0x6D1F6D,0x367ECF,0x27CB09,0xB74F46,0x3F669E,0x5FEA2D,
        0x7527BA,0xC7EBE5,0xF17B3D,0x0739F7,0x8A5292,0xEA6BFB,0x5FB11F,0x8D5D08,
        0x560330,0x46FC7B,0x6BABF0,0xCFBC20,0x9AF436,0x1DA9E3,0x91615E,0xE61B08,
        0x659985,0x5F14A0,0x68408D,0xFFD880,0x4D7327,0x310606,0x1556CA,0x73A8C9,
        0x60E27B,0xC08C6B
    ]

    /// pi/2 in 24-bit pieces.
    private static let pio2Pieces: [Double] = [
        1.57079625129699707031e+00, 7.54978941586159635335e-08, 5.39030252995776476554e-15,
        3.28200341580791294123e-22, 1.27065575308067607349e-29, 1.22933308981111328932e-36,
        2.73370053816464559624e-44, 2.16741683877804819444e-51,
    ]

    /// fdlibm's __kernel_rem_pio2 for double precision (jk = 4).
    private static func kernelRemPio2(_ x: [Double], e0: Int, nx: Int) -> (Int32, Double, Double) {
        let jk = 4
        let jp = jk
        let jx = nx - 1
        let jv = max(0, (e0 - 3) / 24)
        var q0 = e0 - 24 * (jv + 1)
        var f = [Double](repeating: 0, count: 20)
        var q = [Double](repeating: 0, count: 20)
        var iq = [Int32](repeating: 0, count: 20)
        var fq = [Double](repeating: 0, count: 20)

        var j = jv - jx
        for i in 0...(jx + jk) {
            f[i] = j < 0 ? 0 : Double(twoOverPi[j])
            j += 1
        }
        for i in 0...jk {
            var fw = 0.0
            for j in 0...jx { fw = fma(x[j], f[jx + i - j], fw) }
            q[i] = fw
        }
        var jz = jk
        var n: Int32 = 0
        var ih: Int32 = 0
        var z = 0.0
        while true {
            // distill q[] into iq[] reversingly
            var i = 0
            var jj = jz
            z = q[jz]
            while jj > 0 {
                let fw = Double(Int32(twon24 * z))
                iq[i] = Int32(fma(-two24, fw, z))
                z = q[jj - 1] + fw
                i += 1
                jj -= 1
            }
            z = scalbn(z, q0)
            z = fma(-8.0, floor(z * 0.125), z)
            n = Int32(z)
            z -= Double(n)
            ih = 0
            if q0 > 0 {
                let k = iq[jz - 1] >> Int32(24 - q0)
                n += k
                iq[jz - 1] -= k << Int32(24 - q0)
                ih = iq[jz - 1] >> Int32(23 - q0)
            } else if q0 == 0 {
                ih = iq[jz - 1] >> 23
            } else if z >= 0.5 {
                ih = 2
            }
            if ih > 0 { // q > 0.5
                n += 1
                var carry: Int32 = 0
                for i in 0..<jz {
                    let v = iq[i]
                    if carry == 0 {
                        if v != 0 {
                            carry = 1
                            iq[i] = 0x100_0000 - v
                        }
                    } else {
                        iq[i] = 0xff_ffff - v
                    }
                }
                if q0 > 0 {
                    switch q0 {
                    case 1: iq[jz - 1] &= 0x7f_ffff
                    case 2: iq[jz - 1] &= 0x3f_ffff
                    default: break
                    }
                }
                if ih == 2 {
                    z = 1 - z
                    if carry != 0 { z -= scalbn(1.0, q0) }
                }
            }
            // check if recomputation is needed
            if z == 0 {
                var any: Int32 = 0
                var k = jz - 1
                while k >= jk { any |= iq[k]; k -= 1 }
                if any == 0 {
                    var terms = 1
                    while iq[jk - terms] == 0 { terms += 1 }
                    for i in (jz + 1)...(jz + terms) {
                        f[jx + i] = Double(twoOverPi[jv + i])
                        var fw = 0.0
                        for j in 0...jx { fw = fma(x[j], f[jx + i - j], fw) }
                        q[i] = fw
                    }
                    jz += terms
                    continue
                }
            }
            break
        }
        // chop off zero terms
        if z == 0 {
            jz -= 1
            q0 -= 24
            while iq[jz] == 0 {
                jz -= 1
                q0 -= 24
            }
        } else { // break z into 24-bit pieces if necessary
            z = scalbn(z, -q0)
            if z >= two24 {
                let fw = Double(Int32(twon24 * z))
                iq[jz] = Int32(fma(-two24, fw, z))
                jz += 1
                q0 += 24
                iq[jz] = Int32(fw)
            } else {
                iq[jz] = Int32(z)
            }
        }
        // convert the integer pieces to floating point
        var fw = scalbn(1.0, q0)
        var i = jz
        while i >= 0 {
            q[i] = fw * Double(iq[i])
            fw *= twon24
            i -= 1
        }
        // PIo2[0...jp] * q[jz...0]
        i = jz
        while i >= 0 {
            var acc = 0.0
            var k = 0
            while k <= jp, k <= jz - i {
                acc = fma(pio2Pieces[k], q[i + k], acc)
                k += 1
            }
            fq[jz - i] = acc
            i -= 1
        }
        // compress fq[] into y[]
        var sum = 0.0
        i = jz
        while i >= 0 { sum += fq[i]; i -= 1 }
        let y0 = ih == 0 ? sum : -sum
        sum = fq[0] - sum
        if jz >= 1 { for k in 1...jz { sum += fq[k] } }
        let y1 = ih == 0 ? sum : -sum
        return (n & 7, y0, y1)
    }
}
