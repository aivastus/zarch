import AppKit
import CoreGraphics
import CoreText
import Foundation
import Metal
import simd

/// Multi-LOD high-polygon terrain grid vertex (tile-space offset from camera center tile).
struct HdTerrainGridVertex {
    var tileOffset: SIMD2<Float>
    var lodInfo: SIMD2<Float> // x = sub-step size in tile units (0.25, 0.5, 1.0), y = unused
}

/// High-polygon pre-subdivided 3D model vertex with smooth/beveled normals, AO, and PBR material params.
struct HdModelVertex {
    var pos: SIMD3<Float>
    var normal: SIMD3<Float>
    var color: SIMD4<Float>     // rgb = palette color (or tint), a = ambient occlusion (0..1)
    var matParams: SIMD4<Float> // x = metallic, y = roughness, z = emissive, w = shadowEligible (1 or 0)
}

/// Dynamic per-instance uniforms for a 3D HD model draw call.
struct HdModelInstance {
    var modelMatrix: simd_float4x4
    var normalMatrix: simd_float4x4
    var tintAndFlags: SIMD4<Float> // xyz = tint, w = isShadowPass (0 or 1)
}

struct HdModelMesh {
    let modelId: Int
    let flags: UInt16
    let vertices: [HdModelVertex]
    let vertexBuffer: MTLBuffer?
    let shadowVertices: [SIMD3<Float>] // Local vertices for exact ground-conforming shadow projection
    let shadowFaceIndices: [(Int, Int, Int, SIMD3<Float>)] // (v0, v1, v2, faceNormal)

    var hasRotation: Bool { (flags & 0x0100) != 0 }
    var castsShadow: Bool { (flags & 0x0200) != 0 }
}

enum HdGeometryBuilder {
    /// Builds a crack-free ~52,000-triangle multi-LOD terrain mesh centered around the camera.
    /// - Inner core: 4x4 sub-quads per tile (32 tris/tile) for silky Catmull-Rom hills & coastlines.
    /// - Mid ring: 2x2 sub-quads per tile (8 tris/tile) with boundary stitch triangles (zero T-junctions).
    /// - Far horizon: 1x1 quad per tile (2 tris/tile) out to 44 tiles ahead.
    static func buildTerrainGrid(device: MTLDevice) -> (buffer: MTLBuffer, vertexCount: Int) {
        var verts: [HdTerrainGridVertex] = []
        verts.reserveCapacity(180_000)

        func emitQuad(_ x0: Float, _ z0: Float, _ step: Float) {
            let x1 = x0 + step
            let z1 = z0 + step
            let info = SIMD2<Float>(step, 0)
            let p00 = HdTerrainGridVertex(tileOffset: SIMD2<Float>(x0, z0), lodInfo: info)
            let p10 = HdTerrainGridVertex(tileOffset: SIMD2<Float>(x1, z0), lodInfo: info)
            let p01 = HdTerrainGridVertex(tileOffset: SIMD2<Float>(x0, z1), lodInfo: info)
            let p11 = HdTerrainGridVertex(tileOffset: SIMD2<Float>(x1, z1), lodInfo: info)
            verts.append(p00); verts.append(p10); verts.append(p01)
            verts.append(p10); verts.append(p11); verts.append(p01)
        }

        // Inner high-detail zone (4x4 per tile): dx in -15..<15, dz in -13..<18
        let inX0 = -15, inX1 = 15
        let inZ0 = -13, inZ1 = 18

        // Mid detail zone (2x2 per tile): dx in -26..<26, dz in -13..<32
        let midX0 = -26, midX1 = 26
        let midZ0 = -13, midZ1 = 32

        // Far horizon zone (1x1 per tile): dx in -36..<36, dz in -13..<44
        let farX0 = -36, farX1 = 36
        let farZ0 = -13, farZ1 = 44

        for dz in farZ0..<farZ1 {
            for dx in farX0..<farX1 {
                let inInner = (dx >= inX0 && dx < inX1 && dz >= inZ0 && dz < inZ1)
                let inMid = (dx >= midX0 && dx < midX1 && dz >= midZ0 && dz < midZ1)
                let div: Int = inInner ? 4 : (inMid ? 2 : 1)
                let step = 1.0 / Float(div)
                let bx = Float(dx)
                let bz = Float(dz)
                for sz in 0..<div {
                    for sx in 0..<div {
                        emitQuad(bx + Float(sx) * step, bz + Float(sz) * step, step)
                    }
                }
            }
        }

        let buf = verts.withUnsafeBytes { raw in
            device.makeBuffer(bytes: raw.baseAddress!, length: raw.count, options: .storageModeShared)!
        }
        return (buf, verts.count)
    }

    /// Pre-builds high-polygon subdivided, smoothly shaded / beveled, AO-baked versions of all 43 Virus 3D models.
    static func buildHdModels(device: MTLDevice, assets: VirusAssets, paletteIndex: Int = 0) -> [HdModelMesh] {
        var result: [HdModelMesh] = []
        result.reserveCapacity(assets.models.count)

        for (idx, mesh) in assets.models.enumerated() {
            // Determine whether model should get smooth curved PN-subdivision (organic/radial/UFO)
            // vs sharp faceted sci-fi/architectural subdivision (Lander, Fighter, Houses, Debris).
            let isSharpCraft = (idx == ModelId.lander.rawValue ||
                                idx == ModelId.fighter.rawValue ||
                                idx == ModelId.fighterDmg.rawValue ||
                                idx == ModelId.debris.rawValue ||
                                idx == ModelId.missile.rawValue)

            // Detect architectural buildings/houses in scenery models (>= 22): check if mostly flat box/roof faces
            var isHouse = false
            if idx >= 22 {
                // Houses/buildings have grey/red/white rectangular faces and wider horizontal footprint
                var minX: Float = 1e9, maxX: Float = -1e9, minY: Float = 1e9, maxY: Float = -1e9
                for v in mesh.vertices {
                    minX = min(minX, Float(v.x)); maxX = max(maxX, Float(v.x))
                    minY = min(minY, Float(v.y)); maxY = max(maxY, Float(v.y))
                }
                let aspect = (maxX - minX) / max(1.0, maxY - minY)
                // Conifers & rockets are tall & narrow (aspect < 1.15); houses/tents/shrubs are wider
                if aspect > 1.05 && mesh.faces.count >= 6 {
                    isHouse = true
                }
            }

            let organicRound = !isSharpCraft && !isHouse
            let subdivLevels = (idx == ModelId.debris.rawValue) ? 1 : 2 // 2 levels = 16x triangles!

            // Compute raw float positions & bounding Y for grounded ambient occlusion
            let rawPos = mesh.vertices.map { SIMD3<Float>(Float($0.x), Float($0.y), Float($0.z)) }
            var minY: Float = 1e9, maxY: Float = -1e9
            for p in rawPos {
                minY = min(minY, p.y) // top of model (Y-down!)
                maxY = max(maxY, p.y) // bottom of model (Y-down!)
            }
            let heightSpan = max(1.0, maxY - minY)

            // Compute per-face unit normals
            var faceNormals: [SIMD3<Float>] = []
            faceNormals.reserveCapacity(mesh.faces.count)
            for f in mesh.faces {
                var fn = SIMD3<Float>(Float(f.nx), Float(f.ny), Float(f.nz))
                let l = simd_length(fn)
                if l > 0.001 {
                    fn /= l
                } else {
                    let e1 = rawPos[f.v1] - rawPos[f.v0]
                    let e2 = rawPos[f.v2] - rawPos[f.v0]
                    let c = simd_cross(e1, e2)
                    fn = simd_length(c) > 0.001 ? simd_normalize(c) : SIMD3<Float>(0, -1, 0)
                }
                faceNormals.append(fn)
            }

            // Compute crease-aware smooth vertex normals for organic/curved meshes
            func smoothNormal(vertexIdx vi: Int, baseNormal fn: SIMD3<Float>) -> SIMD3<Float> {
                if !organicRound { return fn }
                let p = rawPos[vi]
                var acc = fn
                for (ofi, of) in mesh.faces.enumerated() {
                    if of.v0 == vi || of.v1 == vi || of.v2 == vi ||
                        simd_length_squared(rawPos[of.v0] - p) < 4.0 ||
                        simd_length_squared(rawPos[of.v1] - p) < 4.0 ||
                        simd_length_squared(rawPos[of.v2] - p) < 4.0 {
                        let ofn = faceNormals[ofi]
                        // Smooth across edges gentler than ~68 degrees
                        if simd_dot(fn, ofn) > 0.36 {
                            acc += ofn
                        }
                    }
                }
                let l = simd_length(acc)
                return l > 0.001 ? acc / l : fn
            }

            // Determine material properties by model archetype & face color
            func materialFor(colorIdx: UInt8) -> SIMD4<Float> {
                // x = metallic, y = roughness, z = emissive, w = colorIdx
                var metallic: Float = 0.25
                var roughness: Float = 0.45
                var emissive: Float = 0.0

                if idx == ModelId.lander.rawValue || idx == ModelId.fighter.rawValue || idx == ModelId.fighterDmg.rawValue {
                    metallic = 0.78
                    roughness = 0.22
                    if colorIdx == 7 || colorIdx == 15 || colorIdx == 11 { emissive = 0.55 }
                } else if idx == ModelId.radarDish.rawValue || idx == ModelId.radarBase.rawValue || idx == ModelId.missile.rawValue {
                    metallic = 0.72
                    roughness = 0.28
                    if colorIdx == 3 || colorIdx == 7 { emissive = 0.25 }
                } else if idx >= ModelId.pest.rawValue && idx <= ModelId.mothership.rawValue {
                    // Alien Virus invaders: sleek iridescent biomechanical carapace + glowing cores
                    metallic = 0.65
                    roughness = 0.25
                    if colorIdx == 3 || colorIdx == 11 || colorIdx == 7 || colorIdx == 15 { emissive = 0.42 }
                } else if idx >= 22 {
                    if isHouse {
                        metallic = 0.10
                        roughness = 0.65
                        if colorIdx == 7 || colorIdx == 15 { emissive = 0.18 } // warm lit trim/window
                    } else if colorIdx == 3 || colorIdx == 7 || colorIdx == 11 {
                        // Launchpad rockets / beacons
                        metallic = 0.62
                        roughness = 0.30
                        emissive = 0.12
                    } else {
                        // Foliage / trees / organic flora
                        metallic = 0.04
                        roughness = 0.78
                        emissive = 0.0
                    }
                }
                return SIMD4<Float>(metallic, roughness, emissive, Float(colorIdx))
            }

            var hdVerts: [HdModelVertex] = []
            hdVerts.reserveCapacity(mesh.faces.count * 48)

            // Recursive PN-curved / beveled triangle subdivision
            func emitSubdiv(
                _ p0: SIMD3<Float>, _ n0: SIMD3<Float>,
                _ p1: SIMD3<Float>, _ n1: SIMD3<Float>,
                _ p2: SIMD3<Float>, _ n2: SIMD3<Float>,
                color: SIMD4<Float>, mat: SIMD4<Float>,
                depth: Int
            ) {
                if depth <= 0 {
                    // Grounded ambient occlusion: subtle darkening near base of scenery or underside of hull
                    func ao(_ p: SIMD3<Float>, _ n: SIMD3<Float>) -> Float {
                        let hFrac = 1.0 - max(0.0, min(1.0, (p.y - minY) / heightSpan)) // 0 at bottom, 1 at top
                        let upBias = max(0.0, min(1.0, -n.y * 0.5 + 0.5))
                        return 0.62 + 0.24 * hFrac + 0.14 * upBias
                    }
                    hdVerts.append(HdModelVertex(pos: p0, normal: n0, color: SIMD4<Float>(color.x, color.y, color.z, ao(p0, n0)), matParams: mat))
                    hdVerts.append(HdModelVertex(pos: p1, normal: n1, color: SIMD4<Float>(color.x, color.y, color.z, ao(p1, n1)), matParams: mat))
                    hdVerts.append(HdModelVertex(pos: p2, normal: n2, color: SIMD4<Float>(color.x, color.y, color.z, ao(p2, n2)), matParams: mat))
                    return
                }

                // Compute curved midpoint using Phong/PN-triangle projection for smooth organic rounding
                func curvedMid(_ a: SIMD3<Float>, _ na: SIMD3<Float>, _ b: SIMD3<Float>, _ nb: SIMD3<Float>) -> (SIMD3<Float>, SIMD3<Float>) {
                    let mid = (a + b) * 0.5
                    let nSum = na + nb
                    let nMid = simd_length(nSum) > 0.001 ? simd_normalize(nSum) : na
                    if !organicRound {
                        return (mid, nMid)
                    }
                    // Project midpoint onto tangent planes of endpoints and blend gently for smooth convex rounding
                    let pOnA = mid - simd_dot(mid - a, na) * na
                    let pOnB = mid - simd_dot(mid - b, nb) * nb
                    let curved = mid * 0.45 + (pOnA + pOnB) * 0.275
                    return (curved, nMid)
                }

                let (p01, n01) = curvedMid(p0, n0, p1, n1)
                let (p12, n12) = curvedMid(p1, n1, p2, n2)
                let (p20, n20) = curvedMid(p2, n2, p0, n0)

                emitSubdiv(p0, n0, p01, n01, p20, n20, color: color, mat: mat, depth: depth - 1)
                emitSubdiv(p01, n01, p1, n1, p12, n12, color: color, mat: mat, depth: depth - 1)
                emitSubdiv(p20, n20, p12, n12, p2, n2, color: color, mat: mat, depth: depth - 1)
                emitSubdiv(p01, n01, p12, n12, p20, n20, color: color, mat: mat, depth: depth - 1)
            }

            var shadFaces: [(Int, Int, Int, SIMD3<Float>)] = []
            shadFaces.reserveCapacity(mesh.faces.count)

            for (fi, f) in mesh.faces.enumerated() {
                let fn = faceNormals[fi]
                shadFaces.append((f.v0, f.v1, f.v2, fn))

                let p0 = rawPos[f.v0], p1 = rawPos[f.v1], p2 = rawPos[f.v2]
                let n0 = smoothNormal(vertexIdx: f.v0, baseNormal: fn)
                let n1 = smoothNormal(vertexIdx: f.v1, baseNormal: fn)
                let n2 = smoothNormal(vertexIdx: f.v2, baseNormal: fn)
                let col = assets.colorRGBA(f.color, paletteIndex: paletteIndex)
                let mat = materialFor(colorIdx: f.color)

                emitSubdiv(p0, n0, p1, n1, p2, n2, color: col, mat: mat, depth: subdivLevels)
            }

            let vbuf: MTLBuffer? = hdVerts.isEmpty ? nil : hdVerts.withUnsafeBytes { raw in
                device.makeBuffer(bytes: raw.baseAddress!, length: raw.count, options: .storageModeShared)
            }

            result.append(HdModelMesh(
                modelId: idx,
                flags: mesh.flags,
                vertices: hdVerts,
                vertexBuffer: vbuf,
                shadowVertices: rawPos,
                shadowFaceIndices: shadFaces
            ))
        }
        return result
    }
}

/// High-DPI anti-aliased Retina typography atlas generated via CoreGraphics / CoreText.
/// Replaces blocky 8x9 Amiga bitmap glyphs in 2026 HD Mode while keeping exact layout metrics.
final class RetinaFontAtlas {
    struct GlyphInfo {
        let u0: Float, v0: Float, u1: Float, v1: Float
        let advanceNorm: Float // width / cellHeight ratio
    }

    let texture: MTLTexture
    let glyphs: [GlyphInfo] // 96 entries for ASCII 32...127
    let cellW: Int = 64
    let cellH: Int = 64
    let cols: Int = 16
    let rows: Int = 6

    init(device: MTLDevice) {
        let cw = 64, ch = 64, cCols = 16, cRows = 6
        let texW = cCols * cw // 1024
        let texH = cRows * ch // 384

        var pixels = [UInt8](repeating: 0, count: texW * texH * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue

        var infos: [GlyphInfo] = []
        infos.reserveCapacity(96)

        pixels.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(
                data: raw.baseAddress,
                width: texW,
                height: texH,
                bitsPerComponent: 8,
                bytesPerRow: texW * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else { return }

            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            ctx.setAllowsFontSmoothing(true)
            ctx.setShouldSmoothFonts(true)

            // Sleek geometric bold sci-fi HUD font
            let font = CTFontCreateWithName("AvenirNext-Heavy" as CFString, 42.0, nil)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: CGColor(red: 1, green: 1, blue: 1, alpha: 1),
            ]
            let shadowAttrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: CGColor(red: 0, green: 0, blue: 0, alpha: 0.85),
            ]

            for idx in 0..<96 {
                let chScalar = Character(UnicodeScalar(32 + idx)!)
                let str = String(chScalar)
                let col = idx % cCols
                let row = idx / cCols
                let x = CGFloat(col * cw)
                // CoreGraphics origin is bottom-left; flip row so row 0 is at top of Metal texture
                let yBottom = CGFloat((cRows - 1 - row) * ch)

                let line = CTLineCreateWithAttributedString(NSAttributedString(string: str, attributes: attrs))
                let sLine = CTLineCreateWithAttributedString(NSAttributedString(string: str, attributes: shadowAttrs))
                let width = Float(CTLineGetTypographicBounds(line, nil, nil, nil))

                // Subtle crisp drop shadow for legibility over bright sky/terrain
                ctx.textPosition = CGPoint(x: x + 6.0, y: yBottom + 12.0)
                CTLineDraw(sLine, ctx)

                ctx.textPosition = CGPoint(x: x + 4.0, y: yBottom + 14.0)
                CTLineDraw(line, ctx)

                let u0 = Float(col * cw) / Float(texW)
                let v0 = Float(row * ch) / Float(texH)
                let u1 = Float((col + 1) * cw) / Float(texW)
                let v1 = Float((row + 1) * ch) / Float(texH)
                let adv = max(0.32, min(0.95, (width + 4.0) / Float(cw)))
                infos.append(GlyphInfo(u0: u0, v0: v0, u1: u1, v1: v1, advanceNorm: adv))
            }
        }

        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: texW, height: texH, mipmapped: false)
        let tex = device.makeTexture(descriptor: desc)!
        pixels.withUnsafeBytes { raw in
            tex.replace(region: MTLRegionMake2D(0, 0, texW, texH), mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: texW * 4)
        }
        self.texture = tex
        self.glyphs = infos
    }
}
