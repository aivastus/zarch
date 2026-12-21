import Foundation
import simd

struct TerrainSample {
    let height: Int16
    let color: UInt8
}

final class VirusTerrain {
    static let seaLevel: Int16 = 0x0560
    static let shoreLevel: Int16 = 0x0510
    static let launchpadY: Int16 = 0x0420

    let assets: VirusAssets
    var worldId: Int = -1
    var heightMap = [UInt8](repeating: 0, count: 256 * 256)
    var tileMap = [UInt8](repeating: 0, count: 256 * 256)
    var radarMap = [UInt8](repeating: 0, count: 64 * 64)
    var mutatedTargets: [SIMD3<Int16>?] = Array(repeating: nil, count: 4)

    var currentMutatedTarget: SIMD3<Int16>? { mutatedTargets[0] }

    init(assets: VirusAssets) {
        self.assets = assets
    }

    var padLimit: UInt16 { worldId == 0 ? 0x0900 : 0x0A00 }

    func launchpadColor(_ wx: UInt16, _ wz: UInt16) -> UInt8 {
        let tx = Int((wx >> 8) & 0x0F)
        let tz = Int((wz >> 8) & 0x0F)
        let idx = min(tz * 8 + tx, assets.launchpadMap.count - 1)
        return assets.launchpadMap[idx]
    }

    func sampleExact(_ wx: UInt16, _ wz: UInt16) -> TerrainSample {
        let lim = padLimit
        if wx < lim && wz < lim {
            return TerrainSample(height: Self.launchpadY, color: launchpadColor(wx, wz))
        }
        let x = wx
        let z = wz
        let x2 = x &<< 1
        let z2 = z &<< 1
        let x4 = x2 &<< 1
        let z4 = z2 &<< 1

        var sum: Int32 = 0
        sum += Int32(sin16(x &- z2, assets))
        sum += Int32(sin16(x2 &+ z &+ x, assets))
        sum += Int32(sin16(z2 &- x2 &+ z, assets))
        sum += Int32(sin16(x4 &- z4 &- z, assets) >> 1)
        sum += Int32(sin16(z2 &- x4 &- x, assets) >> 1)
        sum += Int32(sin16(x4 &+ x2 &+ z4 &+ z, assets) >> 1)
        let x11 = (x4 &<< 1) &+ x &+ x2
        sum += Int32(sin16(x11 &- z4 &- z2 &- z, assets) >> 2)
        sum += Int32(sin16((z4 &<< 1) &+ x11 &+ z2 &+ z, assets) >> 2)

        let sum16 = Int16(truncatingIfNeeded: sum)
        var h: Int16
        switch worldId {
        case 0:
            h = (0 &- (sum16 >> 7)) &+ 0x0520
        case 1:
            h = (sum16 >> 6) &+ 0x0700
        default:
            var v = 0 &- (sum16 >> 6)
            if v >= 0 { v = 0 &- v }
            h = v &+ 0x0600
        }

        if h <= Self.shoreLevel {
            return TerrainSample(height: h, color: 9)
        } else if h > Self.seaLevel {
            return TerrainSample(height: Self.seaLevel, color: 8)
        } else {
            return TerrainSample(height: h, color: 7)
        }
    }

    /// Unclamped 8-wave Fourier height including true underwater seafloor bathymetry (for Beer-Lambert optical water).
    func sampleBathymetry(_ wx: UInt16, _ wz: UInt16) -> Float {
        let lim = padLimit
        if wx < lim && wz < lim { return Float(Self.launchpadY) }
        let x = wx, z = wz
        let x2 = x &<< 1, z2 = z &<< 1
        let x4 = x2 &<< 1, z4 = z2 &<< 1
        var sum: Int32 = 0
        sum += Int32(sin16(x &- z2, assets))
        sum += Int32(sin16(x2 &+ z &+ x, assets))
        sum += Int32(sin16(z2 &- x2 &+ z, assets))
        sum += Int32(sin16(x4 &- z4 &- z, assets) >> 1)
        sum += Int32(sin16(z2 &- x4 &- x, assets) >> 1)
        sum += Int32(sin16(x4 &+ x2 &+ z4 &+ z, assets) >> 1)
        let x11 = (x4 &<< 1) &+ x &+ x2
        sum += Int32(sin16(x11 &- z4 &- z2 &- z, assets) >> 2)
        sum += Int32(sin16((z4 &<< 1) &+ x11 &+ z2 &+ z, assets) >> 2)
        let sum16 = Int16(truncatingIfNeeded: sum)
        let h: Int16
        switch worldId {
        case 0: h = (0 &- (sum16 >> 7)) &+ 0x0520
        case 1: h = (sum16 >> 6) &+ 0x0700
        default:
            var v = 0 &- (sum16 >> 6)
            if v >= 0 { v = 0 &- v }
            h = v &+ 0x0600
        }
        return Float(h)
    }

    func sampleCached(_ wx: UInt16, _ wz: UInt16) -> TerrainSample {
        let lim = padLimit
        if wx < lim && wz < lim {
            return TerrainSample(height: Self.launchpadY, color: launchpadColor(wx, wz))
        }
        let tx = Int(wx >> 8)
        let tz = Int(wz >> 8)
        let b = UInt16(heightMap[tz * 256 + tx])
        let h = Int16(bitPattern: (b &<< 3) &+ 0xFD68)
        if h <= Self.shoreLevel {
            let band = UInt8(((UInt16(bitPattern: h) >> 3) & 3) + 9)
            return TerrainSample(height: h, color: band)
        } else if h >= Self.seaLevel {
            return TerrainSample(height: h, color: 8)
        } else {
            return TerrainSample(height: h, color: 7)
        }
    }

    func tileIndexAt(_ wx: UInt16, _ wz: UInt16) -> Int {
        let tx = Int((wx &+ 0x80) >> 8)
        let tz = Int((wz &+ 0x80) >> 8)
        return tz * 256 + tx
    }

    static func worldToRadar(_ wx: UInt16, _ wz: UInt16) -> (x: Int, y: Int) {
        let rx = Int((wx &+ 0x8000) >> 10) & 63
        let ry = Int((0 &- (wz &+ 0x8000)) >> 10) & 63
        return (rx, ry)
    }

    func generate(worldId newWorld: Int, prng: inout VirusPrng) {
        let changed = (worldId != newWorld)
        worldId = newWorld
        if changed {
            for tz in 0..<256 {
                for tx in 0..<256 {
                    let s = sampleExact(UInt16(tx << 8), UInt16(tz << 8))
                    let q = (UInt16(bitPattern: s.height) &- 0xFD61) >> 3
                    heightMap[tz * 256 + tx] = UInt8(truncatingIfNeeded: q)
                }
            }
        }

        tileMap = [UInt8](repeating: 0, count: 256 * 256)
        mutatedTargets = Array(repeating: nil, count: 4)

        let placements: [(Int, UInt8)] = [
            (0x120, 4), (0x080, 1), (0x100, 5), (0x300, 6), (0x180, 3),
            (0x100, 2), (0x070, 7), (0x060, 8), (0x050, 9),
        ]
        for (cnt, kind) in placements {
            for _ in 0...cnt {
                let r = prng.nextU16()
                let tx = r & 0xFF
                let tz = r >> 8
                let s = sampleCached(tx << 8, tz << 8)
                if s.height <= Self.shoreLevel && s.height != Self.launchpadY {
                    let idx = Int(tz) * 256 + Int(tx)
                    tileMap[idx] = (tileMap[idx] & 0xE0) | kind
                }
            }
        }

        // Optional water beast
        let wr = prng.nextU16()
        let wtx = wr & 0xFF
        let wtz = wr >> 8
        if sampleExact(wtx << 8, wtz << 8).color == 8 {
            tileMap[Int(wtz) * 256 + Int(wtx)] = 0x0C
        }

        // Launchpad beacons
        tileMap[0x0107] = 0x0A
        tileMap[0x0307] = 0x0A
        tileMap[0x0507] = 0x0A

        // 8x8 grid of 64 radar towers
        var rz = 0x06
        while rz < 256 {
            var rx = 0x06
            while rx < 256 {
                tileMap[rz * 256 + rx] = 0x0B
                rx += 0x20
            }
            rz += 0x20
        }

        // 64x64 relief-shaded radar map
        var prevH: Int16 = 0
        var wz: UInt32 = 0
        while wz < 0x10000 {
            var wx: UInt32 = 0
            while wx < 0x10000 {
                let s = sampleCached(UInt16(wx), UInt16(wz))
                let rc = Self.worldToRadar(UInt16(wx), UInt16(wz))
                var col: UInt8 = 6
                if s.color == 8 {
                    col = 8
                } else if s.color == 7 || (s.color >= 9 && s.color <= 12) {
                    col = s.height < prevH ? 10 : 9
                }
                radarMap[rc.y * 64 + rc.x] = col
                prevH = s.height
                wx += 0x0400
            }
            wz += 0x0400
        }
    }

    func infectAt(_ wx: UInt16, _ wz: UInt16) {
        let gx = (wx & 0xFF00) &+ 0x0100
        let gz = (wz & 0xFF00) &+ 0x0100
        let s = sampleCached(gx, gz)
        if s.height > Self.shoreLevel || s.height == Self.launchpadY { return }

        let rc = Self.worldToRadar(wx, wz)
        if radarMap[rc.y * 64 + rc.x] != 0 {
            radarMap[rc.y * 64 + rc.x] = 12
        }

        let idx = tileIndexAt(wx, wz)
        tileMap[idx] |= 0x20
        let obj = tileMap[idx] & 0x1F
        if obj >= 1 && obj < 4 {
            let pos = SIMD3<Int16>(Int16(bitPattern: wx), s.height &- 0x00B8, Int16(bitPattern: wz))
            if let emptyIdx = mutatedTargets.firstIndex(where: { $0 == nil }) {
                mutatedTargets[emptyIdx] = pos
            } else {
                mutatedTargets[3] = pos
            }
        }
    }

    func blackoutRadarSector(_ wx: UInt16, _ wz: UInt16) {
        var bx = ((wx &+ 0x1000) & 0xE000) &- 0x1000
        var bz = ((wz &+ 0x1000) & 0xE000) &- 0x0A00
        for _ in 0..<8 {
            for _ in 0..<8 {
                let rc = Self.worldToRadar(bx, bz)
                radarMap[rc.y * 64 + rc.x] = 0
                bx &+= 0x0400
            }
            bx &-= 0x2000
            bz &+= 0x0400
        }
    }

    func updateMutatedQueue() {
        guard let t0 = mutatedTargets[0] else {
            // Pull next non-nil target forward if slot 0 is empty
            if mutatedTargets[1] != nil || mutatedTargets[2] != nil || mutatedTargets[3] != nil {
                mutatedTargets[0] = mutatedTargets[1]
                mutatedTargets[1] = mutatedTargets[2]
                mutatedTargets[2] = mutatedTargets[3]
                mutatedTargets[3] = nil
            }
            return
        }
        let tb = tileMap[tileIndexAt(UInt16(bitPattern: t0.x), UInt16(bitPattern: t0.z))]
        let obj = tb & 0x1F
        if obj == 0 || (obj & 0x10) != 0 {
            mutatedTargets[0] = mutatedTargets[1]
            mutatedTargets[1] = mutatedTargets[2]
            mutatedTargets[2] = mutatedTargets[3]
            mutatedTargets[3] = nil
        }
    }

    func countInfectedTiles() -> Int {
        var c = 0
        for b in tileMap where (b & 0x20) != 0 { c += 1 }
        return c
    }

    var totalLandEstimate: Int {
        switch worldId {
        case 0: return 0x9000
        case 1: return 0x64BA
        default: return 0xCB89
        }
    }
}
