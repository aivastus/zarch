import Foundation
import simd

enum ModelId: Int {
    case debris = 0
    case miniDrone = 1
    case lander = 2
    case waterBeast = 3
    case pest = 4
    case mutant = 5
    case superMutant = 6
    case seederFly = 7
    case seederLand = 8
    case bomber = 9
    case virusBomb = 10
    case fighter = 11
    case fighterDmg = 12
    case radarDish = 13
    case radarBase = 14
    case attractor = 15
    case missile = 16
    case mothership = 17
    case fishR0 = 18
    case fishR1 = 19
    case fishL0 = 20
    case fishL1 = 21
}

struct ModelFace {
    let nx: Int16
    let ny: Int16
    let nz: Int16
    let v0: Int
    let v1: Int
    let v2: Int
    let color: UInt8
}

struct ModelMesh {
    let flags: UInt16
    let vertices: [SIMD3<Int16>]
    let faces: [ModelFace]

    var hasRotation: Bool { (flags & 0x0100) != 0 }
    var castsShadow: Bool { (flags & 0x0200) != 0 }
}

struct SfxDesc {
    let duration: UInt16
    let sfxId: Int16
    let priority: Int16
    let nextSfx: UInt16
    let volFixed: Int16
    let volDelta: Int16
    let waveOff: UInt16
    let perFixed: UInt16
    let perDelta: Int16
}

struct WaveGroup {
    let count: Int
    let delayStart: Int16
    let delayStep: Int16
    let velShift: Int
    let enemyKind: UInt8
}

final class VirusAssets {
    let titleScreen: [UInt8]       // 320x200 4-bit indices
    let palettes: [[SIMD4<Float>]] // 18 x 16 RGBA float
    let palettesU32: [[UInt32]]    // 18 x 16 RGBA8
    let sinLut: [Int16]            // 1024
    let atanLut: [UInt16]          // 128
    let sqrtLut: [UInt16]          // 2048
    let font: [UInt8]              // 108 * 10
    let launchpadMap: [UInt8]      // 80
    let virusColors: [UInt8]       // 8
    let models: [ModelMesh]        // 43
    let sceneryTable: [UInt8]      // 64
    let audioWaves: [[Int8]]       // 9 PCM samples
    let audioSfx: [SfxDesc]        // 56 SFX descriptors
    let waves: [[WaveGroup]]       // 16 attack waves

    static func locateAssetsDir() -> URL {
        // 1. Inside Virus.app/Contents/Resources/assets
        if let res = Bundle.main.resourceURL {
            let bundled = res.appendingPathComponent("assets")
            if FileManager.default.fileExists(atPath: bundled.appendingPathComponent("models.bin").path) {
                return bundled
            }
        }
        // 2. Relative to executable / CWD
        let fm = FileManager.default
        let candidates = [
            URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("assets"),
            URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("../assets"),
            URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("assets"),
            URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("../../../assets"),
            URL(fileURLWithPath: "/Users/pk/aivastus/zarch/assets"),
        ]
        for url in candidates {
            if fm.fileExists(atPath: url.appendingPathComponent("models.bin").path) {
                return url
            }
        }
        fatalError("Could not locate extracted Virus assets directory (run `python3 tools/extract_virus.py` first).")
    }

    init(dir: URL = VirusAssets.locateAssetsDir()) throws {
        func load(_ name: String) throws -> Data {
            try Data(contentsOf: dir.appendingPathComponent(name))
        }
        func readU16(_ d: Data, _ o: Int) -> UInt16 {
            UInt16(d[o]) | (UInt16(d[o + 1]) << 8)
        }
        func readI16(_ d: Data, _ o: Int) -> Int16 {
            Int16(bitPattern: readU16(d, o))
        }
        func readU32(_ d: Data, _ o: Int) -> UInt32 {
            UInt32(d[o]) | (UInt32(d[o + 1]) << 8) | (UInt32(d[o + 2]) << 16) | (UInt32(d[o + 3]) << 24)
        }

        titleScreen = [UInt8](try load("title_screen.bin"))
        font = [UInt8](try load("font.bin"))
        launchpadMap = [UInt8](try load("launchpad_map.bin"))
        sceneryTable = [UInt8](try load("scenery_table.bin"))

        // Palettes (18 x 16 RGB444)
        let palData = try load("palettes.bin")
        var pals: [[SIMD4<Float>]] = []
        var pals32: [[UInt32]] = []
        for p in 0..<18 {
            var rowF: [SIMD4<Float>] = []
            var rowU: [UInt32] = []
            for c in 0..<16 {
                let w = readU16(palData, p * 32 + c * 2)
                let r4 = UInt32((w >> 8) & 0xF)
                let g4 = UInt32((w >> 4) & 0xF)
                let b4 = UInt32(w & 0xF)
                let r = (r4 << 4) | r4
                let g = (g4 << 4) | g4
                let b = (b4 << 4) | b4
                rowF.append(SIMD4<Float>(Float(r) / 255.0, Float(g) / 255.0, Float(b) / 255.0, 1.0))
                rowU.append(0xFF00_0000 | (b << 16) | (g << 8) | r) // RGBA8 little-endian for MTLTexture
            }
            pals.append(rowF)
            pals32.append(rowU)
        }
        palettes = pals
        palettesU32 = pals32

        // LUTs
        let sinData = try load("sin_lut.bin")
        sinLut = (0..<1024).map { readI16(sinData, $0 * 2) }
        let atanData = try load("atan_lut.bin")
        atanLut = (0..<128).map { readU16(atanData, $0 * 2) }
        let sqrtData = try load("sqrt_lut.bin")
        sqrtLut = (0..<2048).map { readU16(sqrtData, $0 * 2) }

        let vcData = try load("virus_colors.bin")
        virusColors = (0..<8).map { UInt8(readU16(vcData, $0 * 2)) }

        // 43 3D Models
        let modData = try load("models.bin")
        let numModels = Int(readU16(modData, 0))
        var loadedModels: [ModelMesh] = []
        loadedModels.reserveCapacity(numModels)
        for i in 0..<numModels {
            let off = Int(readU32(modData, 4 + i * 4))
            let flags = readU16(modData, off)
            let nv = Int(readU16(modData, off + 2))
            let nf = Int(readU16(modData, off + 4))
            var verts: [SIMD3<Int16>] = []
            verts.reserveCapacity(nv)
            let vStart = off + 8
            for vi in 0..<nv {
                let b = vStart + vi * 6
                verts.append(SIMD3<Int16>(readI16(modData, b), readI16(modData, b + 2), readI16(modData, b + 4)))
            }
            var faces: [ModelFace] = []
            faces.reserveCapacity(nf)
            let fStart = vStart + nv * 6
            for fi in 0..<nf {
                let b = fStart + fi * 10
                faces.append(ModelFace(
                    nx: readI16(modData, b),
                    ny: readI16(modData, b + 2),
                    nz: readI16(modData, b + 4),
                    v0: Int(modData[b + 6]),
                    v1: Int(modData[b + 7]),
                    v2: Int(modData[b + 8]),
                    color: modData[b + 9]
                ))
            }
            loadedModels.append(ModelMesh(flags: flags, vertices: verts, faces: faces))
        }
        models = loadedModels

        // Audio waveforms
        let awData = try load("audio_waves.bin")
        let nWaves = Int(readU32(awData, 0))
        let pcmBase = 4 + nWaves * 8
        var aw: [[Int8]] = []
        for i in 0..<nWaves {
            let off = Int(readU32(awData, 4 + i * 8))
            let len = Int(readU32(awData, 4 + i * 8 + 4))
            var samples = [Int8](repeating: 0, count: len)
            for k in 0..<len {
                samples[k] = Int8(bitPattern: awData[pcmBase + off + k])
            }
            aw.append(samples)
        }
        audioWaves = aw

        // 56 SFX descriptors
        let sfxData = try load("audio_sfx.bin")
        audioSfx = (0..<56).map { i in
            let b = i * 18
            return SfxDesc(
                duration: readU16(sfxData, b),
                sfxId: readI16(sfxData, b + 2),
                priority: readI16(sfxData, b + 4),
                nextSfx: readU16(sfxData, b + 6),
                volFixed: readI16(sfxData, b + 8),
                volDelta: readI16(sfxData, b + 10),
                waveOff: readU16(sfxData, b + 12),
                perFixed: readU16(sfxData, b + 14),
                perDelta: readI16(sfxData, b + 16)
            )
        }

        // 16 Attack Waves
        let wData = try load("waves.bin")
        let nAttackWaves = Int(readU16(wData, 0))
        var wList: [[WaveGroup]] = []
        for wi in 0..<nAttackWaves {
            let off = Int(readU16(wData, 2 + wi * 2))
            let gCount = Int(readU16(wData, off))
            var groups: [WaveGroup] = []
            for gi in 0..<gCount {
                let b = off + 2 + gi * 10
                groups.append(WaveGroup(
                    count: Int(readU16(wData, b)),
                    delayStart: readI16(wData, b + 2),
                    delayStep: readI16(wData, b + 4),
                    velShift: Int(readU16(wData, b + 6)),
                    enemyKind: UInt8(readU16(wData, b + 8))
                ))
            }
            wList.append(groups)
        }
        waves = wList
    }

    func colorRGBA(_ index: UInt8, paletteIndex: Int = 0) -> SIMD4<Float> {
        let pal = palettes[paletteIndex]
        if index < 16 {
            return pal[Int(index)]
        }
        // Dithered shades 16..23 blend k and k+8 cleanly in 3D GPU mode
        let c0 = pal[Int(index & 7)]
        let c1 = pal[Int((index & 7) | 8)]
        return (c0 + c1) * 0.5
    }
}
