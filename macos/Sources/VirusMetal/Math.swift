import Foundation
import simd

struct Mat3Fixed {
    var m: (Int16, Int16, Int16, Int16, Int16, Int16, Int16, Int16, Int16) = (
        32767, 0, 0,
        0, 32767, 0,
        0, 0, 32767
    )

    static func fromPitchYaw(_ pitch: UInt16, _ yaw: UInt16, assets: VirusAssets) -> Mat3Fixed {
        let sp = sin16(pitch, assets)
        let cp = cos16(pitch, assets)
        let sy = sin16(yaw, assets)
        let cy = cos16(yaw, assets)
        return Mat3Fixed(m: (
            mulQ15(cp, cy), 0 &- mulQ15(sp, cy), sy,
            sp, cp, 0,
            0 &- mulQ15(cp, sy), mulQ15(sp, sy), cy
        ))
    }

    func col0High() -> SIMD3<Int16> {
        SIMD3<Int16>(Int16(Int8(truncatingIfNeeded: m.0 >> 8)),
                     Int16(Int8(truncatingIfNeeded: m.3 >> 8)),
                     Int16(Int8(truncatingIfNeeded: m.6 >> 8)))
    }

    func col1High() -> SIMD3<Int16> {
        SIMD3<Int16>(Int16(Int8(truncatingIfNeeded: m.1 >> 8)),
                     Int16(Int8(truncatingIfNeeded: m.4 >> 8)),
                     Int16(Int8(truncatingIfNeeded: m.7 >> 8)))
    }

    func toFloat3x3() -> simd_float3x3 {
        let s: Float = 1.0 / 32768.0
        // Columns in simd_float3x3
        let c0 = SIMD3<Float>(Float(m.0) * s, Float(m.3) * s, Float(m.6) * s)
        let c1 = SIMD3<Float>(Float(m.1) * s, Float(m.4) * s, Float(m.7) * s)
        let c2 = SIMD3<Float>(Float(m.2) * s, Float(m.5) * s, Float(m.8) * s)
        return simd_float3x3(c0, c1, c2)
    }

    static func fromPitchYawFloat(_ pitchRad: Float, _ yawRad: Float) -> simd_float3x3 {
        let sp = sin(pitchRad), cp = cos(pitchRad)
        let sy = sin(yawRad), cy = cos(yawRad)
        let c0 = SIMD3<Float>(cp * cy, sp, -cp * sy)
        let c1 = SIMD3<Float>(-sp * cy, cp, sp * sy)
        let c2 = SIMD3<Float>(sy, 0, cy)
        return simd_float3x3(c0, c1, c2)
    }
}

@inline(__always)
func mulQ15(_ a: Int16, _ b: Int16) -> Int16 {
    let prod = Int32(a) * Int32(b)
    let hi = Int16(truncatingIfNeeded: prod >> 16)
    return hi &+ hi
}

@inline(__always)
func sin16(_ angle: UInt16, _ assets: VirusAssets) -> Int16 {
    assets.sinLut[Int(angle >> 6)]
}

@inline(__always)
func cos16(_ angle: UInt16, _ assets: VirusAssets) -> Int16 {
    sin16(angle &+ 0x4000, assets)
}

struct VirusPrng {
    var s0: UInt32 = 0x1234_ABDF
    var s1: UInt32 = 0x5678_E7F2

    mutating func reset() {
        s0 = 0x1234_ABDF
        s1 = 0x5678_E7F2
    }

    mutating func nextWord() -> Int16 {
        let d0 = s0
        let d1 = s1
        s0 = d0 &+ d1
        let swapped = (d0 >> 16) | (d0 << 16)
        s1 = swapped
        return Int16(bitPattern: UInt16(truncatingIfNeeded: swapped))
    }

    mutating func nextU16() -> UInt16 {
        UInt16(bitPattern: nextWord())
    }
}

func mouseToPitchYaw(_ mx: Int16, _ my: Int16, assets: VirusAssets) -> (pitch: UInt16, yaw: UInt16) {
    var d0: Int16 = (mx &- 128) &<< 8
    var d1: Int16 = (my &- 128) &<< 8
    var d2: UInt16 = 0
    if d0 < 0 { d2 ^= 0x6000; d0 = 0 &- d0 }
    if d1 < 0 { d2 ^= 0xE000; d1 = 0 &- d1 }

    let ax = UInt32(UInt16(bitPattern: d0))
    let ay = UInt32(UInt16(bitPattern: d1))
    var angle: UInt16 = 0
    if ax == ay {
        angle = 0x2000
    } else {
        var maj = ax
        var minv = ay
        if maj < minv {
            d2 ^= 0x2000
            swap(&maj, &minv)
        }
        if maj != 0 {
            let ratio = min(0xFFFF, (minv << 16) / maj)
            let idx = Int((ratio >> 9) & 0x7F)
            angle = assets.atanLut[idx]
        }
    }
    if (d2 & 0x2000) != 0 {
        d2 &+= 0x2000
        angle = 0 &- angle
    }
    let yaw = angle &+ d2
    let r2 = ax * ax + ay * ay
    let sqrtIdx = Int(((r2 >> 16) >> 5) & 0x7FF)
    var pitch = assets.sqrtLut[sqrtIdx]
    if pitch >= 0x4000 { pitch = 0x3FFF }
    pitch <<= 1
    return (pitch, yaw)
}

@inline(__always)
func manhattanDist(_ x0: Int16, _ y0: Int16, _ z0: Int16, _ x1: Int16, _ y1: Int16, _ z1: Int16) -> UInt16 {
    let dx = abs(Int32(x0 &- x1))
    let dy = abs(Int32(y0 &- y1))
    let dz = abs(Int32(z0 &- z1))
    let s = dx + dy + dz
    return s >= 0x7FFF ? 0x7FFF : UInt16(s)
}

@inline(__always)
func lerpWrap16(_ a: Int16, _ b: Int16, _ t: Float) -> Float {
    let diff = Int16(bitPattern: UInt16(bitPattern: b) &- UInt16(bitPattern: a))
    return Float(a) + Float(diff) * t
}

@inline(__always)
func lerpAngleRad(_ a: UInt16, _ b: UInt16, _ t: Float) -> Float {
    let diff = Int16(bitPattern: b &- a)
    let v = Float(a) + Float(diff) * t
    return v * (Float.pi * 2.0 / 65536.0)
}
