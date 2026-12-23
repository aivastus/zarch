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
    var matParams: SIMD4<Float> // x = metallic, y = roughness, z = emissive, w = windSwayWeight (0..1)
}

/// Dynamic per-instance uniforms for a 3D HD model draw call.
struct HdModelInstance {
    var modelMatrix: simd_float4x4
    var normalMatrix: simd_float4x4
    var tintAndFlags: SIMD4<Float> // xyz = tint, w = isShadowPass (0 or 1)
    var windParams: SIMD4<Float>   // x = worldPhase, y = windAmplitude, z = unused, w = unused
}

/// HDR aerodynamic ribbon trail vertex (Lander wingtips, missiles, fighters, bombers).
struct RibbonVertexHD {
    var pos: SIMD3<Float>
    var uv: SIMD2<Float>    // x = normalized age (0 = head, 1 = tail), y = across (-1..+1)
    var color: SIMD4<Float> // rgb = color, a = HDR radiance gain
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
    /// Builds a watertight, crack-free multi-LOD terrain mesh centered around the camera.
    /// Power-of-2 nested rings (8x8 -> 4x4 -> 2x2 -> 1x1) with exact 2:1 edge stitching (zero T-junctions).
    static func buildTerrainGrid(device: MTLDevice) -> (buffer: MTLBuffer, vertexCount: Int) {
        var verts: [HdTerrainGridVertex] = []
        verts.reserveCapacity(190_000)

        @inline(__always)
        func emitTri(_ x0: Float, _ z0: Float, _ x1: Float, _ z1: Float, _ x2: Float, _ z2: Float, _ step: Float) {
            let info = SIMD2<Float>(step, 0)
            verts.append(HdTerrainGridVertex(tileOffset: SIMD2<Float>(x0, z0), lodInfo: info))
            verts.append(HdTerrainGridVertex(tileOffset: SIMD2<Float>(x1, z1), lodInfo: info))
            verts.append(HdTerrainGridVertex(tileOffset: SIMD2<Float>(x2, z2), lodInfo: info))
        }

        @inline(__always)
        func lodDiv(_ dx: Int, _ dz: Int) -> Int {
            if dx < -40 || dx >= 40 || dz < -14 || dz >= 44 { return 0 }
            if dx >= -8 && dx < 8 && dz >= -10 && dz < 11 { return 8 }
            if dx >= -15 && dx < 15 && dz >= -14 && dz < 18 { return 4 }
            if dx >= -26 && dx < 26 && dz >= -14 && dz < 32 { return 2 }
            return 1
        }

        for dz in (-14)..<44 {
            for dx in (-40)..<40 {
                let div = lodDiv(dx, dz)
                let step = 1.0 / Float(div)
                let fx = Float(dx)
                let fz = Float(dz)
                if div == 1 {
                    emitTri(fx, fz, fx + 1, fz, fx, fz + 1, step)
                    emitTri(fx + 1, fz, fx + 1, fz + 1, fx, fz + 1, step)
                    continue
                }
                let nB = lodDiv(dx, dz - 1)
                let nT = lodDiv(dx, dz + 1)
                let nL = lodDiv(dx - 1, dz)
                let nR = lodDiv(dx + 1, dz)
                let coarseB = nB > 0 && nB < div
                let coarseT = nT > 0 && nT < div
                let coarseL = nL > 0 && nL < div
                let coarseR = nR > 0 && nR < div

                var bz = 0
                while bz < div {
                    var bx = 0
                    while bx < div {
                        let x0 = fx + Float(bx) * step, x1 = x0 + step, x2 = x0 + 2.0 * step
                        let z0 = fz + Float(bz) * step, z1 = z0 + step, z2 = z0 + 2.0 * step
                        if bz == 0 && coarseB {
                            emitTri(x0, z0, x2, z0, x1, z1, step)
                        } else {
                            emitTri(x0, z0, x1, z0, x1, z1, step)
                            emitTri(x1, z0, x2, z0, x1, z1, step)
                        }
                        if bx + 2 == div && coarseR {
                            emitTri(x2, z0, x2, z2, x1, z1, step)
                        } else {
                            emitTri(x2, z0, x2, z1, x1, z1, step)
                            emitTri(x2, z1, x2, z2, x1, z1, step)
                        }
                        if bz + 2 == div && coarseT {
                            emitTri(x2, z2, x0, z2, x1, z1, step)
                        } else {
                            emitTri(x2, z2, x1, z2, x1, z1, step)
                            emitTri(x1, z2, x0, z2, x1, z1, step)
                        }
                        if bx == 0 && coarseL {
                            emitTri(x0, z2, x0, z0, x1, z1, step)
                        } else {
                            emitTri(x0, z2, x0, z1, x1, z1, step)
                            emitTri(x0, z1, x0, z0, x1, z1, step)
                        }
                        bx += 2
                    }
                    bz += 2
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
            // Compute raw float positions & shadow faces from original Virus silhouette for classic shadow fallback
            let rawPos = mesh.vertices.map { SIMD3<Float>(Float($0.x), Float($0.y), Float($0.z)) }
            var shadFaces: [(Int, Int, Int, SIMD3<Float>)] = []
            shadFaces.reserveCapacity(mesh.faces.count)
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
                shadFaces.append((f.v0, f.v1, f.v2, fn))
            }

            // SIGGRAPH #5: Bespoke high-polygon procedural meshes for foliage, lit cottages, gazebo, rockets & radar!
            if let procVerts = buildProceduralSceneryMesh(modelIdx: idx) {
                let vbuf: MTLBuffer? = procVerts.isEmpty ? nil : procVerts.withUnsafeBytes { raw in
                    device.makeBuffer(bytes: raw.baseAddress!, length: raw.count, options: .storageModeShared)
                }
                result.append(HdModelMesh(
                    modelId: idx,
                    flags: mesh.flags,
                    vertices: procVerts,
                    vertexBuffer: vbuf,
                    shadowVertices: rawPos,
                    shadowFaceIndices: shadFaces
                ))
                continue
            }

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
                var minX: Float = 1e9, maxX: Float = -1e9, minY: Float = 1e9, maxY: Float = -1e9
                for v in mesh.vertices {
                    minX = min(minX, Float(v.x)); maxX = max(maxX, Float(v.x))
                    minY = min(minY, Float(v.y)); maxY = max(maxY, Float(v.y))
                }
                let aspect = (maxX - minX) / max(1.0, maxY - minY)
                if aspect > 1.05 && mesh.faces.count >= 6 {
                    isHouse = true
                }
            }

            let organicRound = !isSharpCraft && !isHouse
            let subdivLevels = (idx == ModelId.debris.rawValue) ? 1 : 2 // 2 levels = 16x triangles!

            var minY: Float = 1e9, maxY: Float = -1e9
            for p in rawPos {
                minY = min(minY, p.y) // top of model (Y-down!)
                maxY = max(maxY, p.y) // bottom of model (Y-down!)
            }
            let heightSpan = max(1.0, maxY - minY)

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
                return SIMD4<Float>(metallic, roughness, emissive, 0.0)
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

            for (fi, f) in mesh.faces.enumerated() {
                let fn = faceNormals[fi]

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

    // MARK: - SIGGRAPH #5: Procedural 2026 Foliage & Lit Architectural Meshes

    /// Returns a bespoke high-poly procedural mesh for iconic Virus scenery/architectural models,
    /// preserving exact Virus footprints, heights (Y-down: 0 = ground, -H = top), and color harmonies.
    private static func buildProceduralSceneryMesh(modelIdx: Int) -> [HdModelVertex]? {
        var verts: [HdModelVertex] = []

        func pushTri(
            _ p0: SIMD3<Float>, _ n0: SIMD3<Float>, _ ao0: Float, _ w0: Float,
            _ p1: SIMD3<Float>, _ n1: SIMD3<Float>, _ ao1: Float, _ w1: Float,
            _ p2: SIMD3<Float>, _ n2: SIMD3<Float>, _ ao2: Float, _ w2: Float,
            col: SIMD3<Float>, met: Float, rough: Float, emis: Float
        ) {
            verts.append(HdModelVertex(pos: p0, normal: simd_normalize(n0), color: SIMD4<Float>(col, ao0), matParams: SIMD4<Float>(met, rough, emis, w0)))
            verts.append(HdModelVertex(pos: p1, normal: simd_normalize(n1), color: SIMD4<Float>(col, ao1), matParams: SIMD4<Float>(met, rough, emis, w1)))
            verts.append(HdModelVertex(pos: p2, normal: simd_normalize(n2), color: SIMD4<Float>(col, ao2), matParams: SIMD4<Float>(met, rough, emis, w2)))
        }

        func pushFlatTri(
            _ p0: SIMD3<Float>, _ p1: SIMD3<Float>, _ p2: SIMD3<Float>,
            col: SIMD3<Float>, ao: Float = 0.90, met: Float = 0.08, rough: Float = 0.72, emis: Float = 0.0,
            w0: Float = 0, w1: Float = 0, w2: Float = 0,
            outwardHint: SIMD3<Float>? = nil
        ) {
            var n = simd_cross(p1 - p0, p2 - p0)
            let l = simd_length(n)
            n = l > 0.0001 ? n / l : SIMD3<Float>(0, -1, 0)
            if let hint = outwardHint, simd_dot(n, hint) < 0 { n = -n }
            pushTri(p0, n, ao, w0, p1, n, ao, w1, p2, n, ao, w2, col: col, met: met, rough: rough, emis: emis)
        }

        func pushQuad(
            _ p0: SIMD3<Float>, _ p1: SIMD3<Float>, _ p2: SIMD3<Float>, _ p3: SIMD3<Float>,
            col: SIMD3<Float>, ao: Float = 0.90, met: Float = 0.08, rough: Float = 0.72, emis: Float = 0.0,
            w0: Float = 0, w1: Float = 0, w2: Float = 0, w3: Float = 0,
            outwardHint: SIMD3<Float>? = nil
        ) {
            pushFlatTri(p0, p1, p2, col: col, ao: ao, met: met, rough: rough, emis: emis, w0: w0, w1: w1, w2: w2, outwardHint: outwardHint)
            pushFlatTri(p0, p2, p3, col: col, ao: ao, met: met, rough: rough, emis: emis, w0: w0, w1: w2, w2: w3, outwardHint: outwardHint)
        }

        func pushFrustum(
            yBot: Float, yTop: Float, rBot: Float, rTop: Float, sides: Int,
            centerBot: SIMD2<Float> = .zero, centerTop: SIMD2<Float> = .zero,
            colBot: SIMD3<Float>, colTop: SIMD3<Float>,
            aoBot: Float = 0.70, aoTop: Float = 0.95,
            wBot: Float = 0.0, wTop: Float = 0.0,
            met: Float = 0.05, rough: Float = 0.78, emis: Float = 0.0,
            capTop: Bool = false, capBot: Bool = false
        ) {
            let dy = yTop - yBot // negative since Y points up as negative
            let dr = rBot - rTop
            for i in 0..<sides {
                let a0 = Float(i) * (2.0 * Float.pi / Float(sides))
                let a1 = Float(i + 1) * (2.0 * Float.pi / Float(sides))
                let c0 = cos(a0), s0 = sin(a0)
                let c1 = cos(a1), s1 = sin(a1)
                let b0 = SIMD3<Float>(centerBot.x + c0 * rBot, yBot, centerBot.y + s0 * rBot)
                let b1 = SIMD3<Float>(centerBot.x + c1 * rBot, yBot, centerBot.y + s1 * rBot)
                let t0 = SIMD3<Float>(centerTop.x + c0 * rTop, yTop, centerTop.y + s0 * rTop)
                let t1 = SIMD3<Float>(centerTop.x + c1 * rTop, yTop, centerTop.y + s1 * rTop)
                let n0 = simd_normalize(SIMD3<Float>(c0 * abs(dy), -dr, s0 * abs(dy)))
                let n1 = simd_normalize(SIMD3<Float>(c1 * abs(dy), -dr, s1 * abs(dy)))
                let colMid = (colBot + colTop) * 0.5
                pushTri(b0, n0, aoBot, wBot, b1, n1, aoBot, wBot, t1, n1, aoTop, wTop, col: colMid, met: met, rough: rough, emis: emis)
                pushTri(b0, n0, aoBot, wBot, t1, n1, aoTop, wTop, t0, n0, aoTop, wTop, col: colMid, met: met, rough: rough, emis: emis)
                if capTop && rTop > 0.5 {
                    let tc = SIMD3<Float>(centerTop.x, yTop, centerTop.y)
                    let nu = SIMD3<Float>(0, -1, 0)
                    pushTri(tc, nu, aoTop, wTop, t0, nu, aoTop, wTop, t1, nu, aoTop, wTop, col: colTop, met: met, rough: rough, emis: emis)
                }
                if capBot && rBot > 0.5 {
                    let bc = SIMD3<Float>(centerBot.x, yBot, centerBot.y)
                    let nd = SIMD3<Float>(0, 1, 0)
                    pushTri(bc, nd, aoBot, wBot, b1, nd, aoBot, wBot, b0, nd, aoBot, wBot, col: colBot, met: met, rough: rough, emis: emis)
                }
            }
        }

        func pushBox(
            x0: Float, x1: Float, y0: Float, y1: Float, z0: Float, z1: Float,
            col: SIMD3<Float>, ao: Float = 0.88, met: Float = 0.08, rough: Float = 0.70, emis: Float = 0.0
        ) {
            // y0 = higher (more negative), y1 = lower (closer to 0)
            let p000 = SIMD3<Float>(x0, y1, z0), p100 = SIMD3<Float>(x1, y1, z0)
            let p101 = SIMD3<Float>(x1, y1, z1), p001 = SIMD3<Float>(x0, y1, z1)
            let p010 = SIMD3<Float>(x0, y0, z0), p110 = SIMD3<Float>(x1, y0, z0)
            let p111 = SIMD3<Float>(x1, y0, z1), p011 = SIMD3<Float>(x0, y0, z1)
            pushQuad(p000, p100, p110, p010, col: col, ao: ao, met: met, rough: rough, emis: emis, outwardHint: SIMD3<Float>(0, 0, -1))
            pushQuad(p101, p001, p011, p111, col: col, ao: ao, met: met, rough: rough, emis: emis, outwardHint: SIMD3<Float>(0, 0, 1))
            pushQuad(p001, p000, p010, p011, col: col, ao: ao, met: met, rough: rough, emis: emis, outwardHint: SIMD3<Float>(-1, 0, 0))
            pushQuad(p100, p101, p111, p110, col: col, ao: ao, met: met, rough: rough, emis: emis, outwardHint: SIMD3<Float>(1, 0, 0))
            pushQuad(p010, p110, p111, p011, col: col, ao: min(1.0, ao + 0.08), met: met, rough: rough, emis: emis, outwardHint: SIMD3<Float>(0, -1, 0))
        }

        // ---- 1. LAYERED WIND-SWAYING CONIFERS / PINES (24, 26, infected 40, 41) ----
        func buildConifer(height: Float, maxR: Float, baseCol: SIMD3<Float>, tipCol: SIMD3<Float>, trunkCol: SIMD3<Float>, infected: Bool) {
            // Tapered textured bark trunk (extended down to y = +44 underground so hillside trees never float!)
            pushFrustum(yBot: 44, yTop: -height * 0.36, rBot: maxR * 0.24, rTop: maxR * 0.11, sides: 8,
                        colBot: trunkCol * 0.65, colTop: trunkCol, aoBot: 0.52, aoTop: 0.82,
                        wBot: 0.0, wTop: 0.12, met: 0.02, rough: 0.88)

            // 5 overlapping scalloped 10-sided evergreen branch whorls tapering to crown tip
            let tiers = 5
            let sides = 10
            for t in 0..<tiers {
                let frac = Float(t) / Float(tiers)
                let nextFrac = Float(t + 1) / Float(tiers)
                let yB = -height * (0.20 + frac * 0.68)
                let yT = (t == tiers - 1) ? -height : -height * (0.20 + nextFrac * 0.76)
                let rB = maxR * (1.0 - frac * 0.74)
                let rT = (t == tiers - 1) ? 0.0 : maxR * (1.0 - nextFrac * 0.82) * 0.42
                let twist = Float(t) * 0.62
                let colTier = simd_mix(baseCol, tipCol, SIMD3<Float>(repeating: frac))
                let emis: Float = infected ? (0.18 + 0.42 * frac) : 0.0
                let wB = pow(max(0.0, -yB / height), 1.65)
                let wT = pow(max(0.0, -yT / height), 1.65)

                for i in 0..<sides {
                    let a0 = twist + Float(i) * (2.0 * Float.pi / Float(sides))
                    let a1 = twist + Float(i + 1) * (2.0 * Float.pi / Float(sides))
                    let aMid = (a0 + a1) * 0.5
                    // Scalloped bough flare on alternating vertices
                    let sc0: Float = (i % 2 == 0) ? 1.08 : 0.86
                    let sc1: Float = ((i + 1) % 2 == 0) ? 1.08 : 0.86
                    let dip0: Float = (i % 2 == 0) ? 12.0 : 0.0
                    let dip1: Float = ((i + 1) % 2 == 0) ? 12.0 : 0.0

                    let b0 = SIMD3<Float>(cos(a0) * rB * sc0, yB + dip0, sin(a0) * rB * sc0)
                    let b1 = SIMD3<Float>(cos(a1) * rB * sc1, yB + dip1, sin(a1) * rB * sc1)
                    let t0 = SIMD3<Float>(cos(a0) * rT, yT, sin(a0) * rT)
                    let t1 = SIMD3<Float>(cos(a1) * rT, yT, sin(a1) * rT)
                    let outH = SIMD3<Float>(cos(aMid), -0.45, sin(aMid))
                    let aoB: Float = 0.68 + 0.14 * frac
                    let aoT: Float = 0.90 + 0.10 * frac

                    if t == tiers - 1 {
                        let apex = SIMD3<Float>(0, yT, 0)
                        pushFlatTri(b0, b1, apex, col: colTier * 1.08, ao: aoT, met: 0.03, rough: 0.78, emis: emis, w0: wB, w1: wB, w2: wT, outwardHint: outH)
                    } else {
                        pushQuad(b0, b1, t1, t0, col: colTier, ao: (aoB + aoT) * 0.5, met: 0.03, rough: 0.78, emis: emis, w0: wB, w1: wB, w2: wT, w3: wT, outwardHint: outH)
                    }
                    // Dark underside skirt for rich grounded silhouette depth
                    let innerC = SIMD3<Float>(0, yB - 8.0, 0)
                    pushFlatTri(b1, b0, innerC, col: colTier * 0.48, ao: 0.55, met: 0.02, rough: 0.88, emis: 0.0, w0: wB, w1: wB, w2: wB * 0.8, outwardHint: SIMD3<Float>(0, 1, 0))
                }
            }
        }

        // ---- 2. TROPICAL ARCHING PALM TREES (22, 25, infected 38, 42) ----
        func buildPalm(height: Float, frondLen: Float, frondCol: SIMD3<Float>, tipCol: SIMD3<Float>, trunkCol: SIMD3<Float>, infected: Bool) {
            let segs = 7
            let leanX: Float = height * 0.08
            let leanZ: Float = height * 0.04
            var crownCenter = SIMD2<Float>(0, 0)

            // Underground root anchor so hillside palms never hover above steep slopes
            pushFrustum(yBot: 48, yTop: 0, rBot: 29.0, rTop: 26.0, sides: 7,
                        colBot: trunkCol * 0.65, colTop: trunkCol * 0.85,
                        aoBot: 0.52, aoTop: 0.62, wBot: 0.0, wTop: 0.0, met: 0.02, rough: 0.88)
            for s in 0..<segs {
                let f0 = Float(s) / Float(segs)
                let f1 = Float(s + 1) / Float(segs)
                let y0 = -f0 * height * 0.94
                let y1 = -f1 * height * 0.94
                let c0 = SIMD2<Float>(sin(f0 * 1.45) * leanX, sin(f0 * 1.1) * leanZ)
                let c1 = SIMD2<Float>(sin(f1 * 1.45) * leanX, sin(f1 * 1.1) * leanZ)
                let r0 = 26.0 * (1.0 - f0 * 0.45)
                let r1 = 26.0 * (1.0 - f1 * 0.45)
                let ringTint: Float = (s % 2 == 0) ? 0.90 : 1.04
                pushFrustum(yBot: y0, yTop: y1, rBot: r0, rTop: r1, sides: 7,
                            centerBot: c0, centerTop: c1,
                            colBot: trunkCol * ringTint * 0.85, colTop: trunkCol * ringTint,
                            aoBot: 0.60 + 0.25 * f0, aoTop: 0.60 + 0.25 * f1,
                            wBot: pow(f0, 1.7) * 0.72, wTop: pow(f1, 1.7) * 0.72,
                            met: 0.02, rough: 0.86)
                crownCenter = c1
            }

            let crownY = -height * 0.94
            let crownPos = SIMD3<Float>(crownCenter.x, crownY, crownCenter.y)
            // Coconuts / glowing alien spore pods tucked under the crown
            let podCol = infected ? SIMD3<Float>(1.0, 0.24, 0.14) : SIMD3<Float>(0.36, 0.24, 0.10)
            let podEmis: Float = infected ? 1.15 : 0.0
            for k in 0..<4 {
                let a = Float(k) * (Float.pi * 0.5) + 0.35
                let pc = crownCenter + SIMD2<Float>(cos(a) * 18.0, sin(a) * 18.0)
                pushFrustum(yBot: crownY + 26.0, yTop: crownY + 4.0, rBot: 8.0, rTop: 12.0, sides: 6,
                            centerBot: pc, centerTop: pc, colBot: podCol * 0.8, colTop: podCol,
                            aoBot: 0.65, aoTop: 0.85, wBot: 0.72, wTop: 0.72,
                            met: 0.05, rough: 0.65, emis: podEmis, capTop: true, capBot: true)
            }

            // 9 sculpted gracefully arching multi-segment palm fronds
            let frondCount = 9
            let frondSegs = 4
            for i in 0..<frondCount {
                let yaw = Float(i) * (2.0 * Float.pi / Float(frondCount)) + (i % 2 == 0 ? 0.12 : -0.08)
                let dir = SIMD3<Float>(cos(yaw), 0, sin(yaw))
                let side = SIMD3<Float>(-sin(yaw), 0, cos(yaw))
                let tierLift: Float = (i % 2 == 0) ? 0.42 : 0.18
                let lenScale: Float = (i % 2 == 0) ? 0.94 : 1.06

                var prevMid = crownPos
                var prevL = crownPos - side * 8.0
                var prevR = crownPos + side * 8.0
                var prevW: Float = 0.74

                for s in 1...frondSegs {
                    let u = Float(s) / Float(frondSegs)
                    let reach = frondLen * lenScale * u
                    // Graceful upward launch then parabolic tropical droop
                    let archY = -height * 0.14 * sin(u * Float.pi * 0.85) * tierLift + height * 0.28 * u * u
                    let halfW = frondLen * 0.17 * sin(u * Float.pi * 0.92) + (s == frondSegs ? 0.0 : 4.0)
                    let droopSide: Float = 12.0 * u * u
                    let curMid = crownPos + dir * reach + SIMD3<Float>(0, archY, 0)
                    let curL = curMid - side * halfW + SIMD3<Float>(0, droopSide, 0)
                    let curR = curMid + side * halfW + SIMD3<Float>(0, droopSide, 0)
                    let colSeg = simd_mix(frondCol, tipCol, SIMD3<Float>(repeating: u))
                    let emis: Float = infected ? (0.15 + 0.55 * u) : 0.0
                    let curW = 0.74 + 0.42 * u

                    let upHintL = simd_normalize(SIMD3<Float>(0, -1, 0) - side * 0.35)
                    let upHintR = simd_normalize(SIMD3<Float>(0, -1, 0) + side * 0.35)
                    pushQuad(prevMid, prevL, curL, curMid, col: colSeg, ao: 0.78 + 0.20 * u, met: 0.03, rough: 0.68, emis: emis, w0: prevW, w1: prevW, w2: curW, w3: curW, outwardHint: upHintL)
                    pushQuad(prevMid, curMid, curR, prevR, col: colSeg * 0.94, ao: 0.78 + 0.20 * u, met: 0.03, rough: 0.68, emis: emis, w0: prevW, w1: curW, w2: curW, w3: prevW, outwardHint: upHintR)

                    prevMid = curMid; prevL = curL; prevR = curR; prevW = curW
                }
            }
        }

        // ---- 3. COASTAL FERN / SHRUB ROSETTE (23, infected 39) ----
        func buildShrub(radius: Float, height: Float, baseCol: SIMD3<Float>, tipCol: SIMD3<Float>, infected: Bool) {
            let count = 10
            for i in 0..<count {
                let yaw = Float(i) * (2.0 * Float.pi / Float(count)) + Float(i % 3) * 0.14
                let upper = (i % 2 == 0)
                let dir = SIMD3<Float>(cos(yaw), 0, sin(yaw))
                let side = SIMD3<Float>(-sin(yaw), 0, cos(yaw))
                let r = radius * (upper ? 0.76 : 1.05)
                let h = height * (upper ? 1.05 : 0.68)

                let p0L = -side * 12.0
                let p0R = side * 12.0
                let p1L = dir * (r * 0.55) - side * (r * 0.22) + SIMD3<Float>(0, -h * 0.78, 0)
                let p1R = dir * (r * 0.55) + side * (r * 0.22) + SIMD3<Float>(0, -h * 0.78, 0)
                let pTip = dir * r + SIMD3<Float>(0, -h * (upper ? 0.96 : 0.42), 0)
                let upHint = simd_normalize(SIMD3<Float>(0, -1, 0) + dir * 0.25)
                let emis: Float = infected ? 0.50 : 0.0

                pushQuad(p0L, p0R, p1R, p1L, col: baseCol, ao: 0.72, met: 0.03, rough: 0.76, emis: emis * 0.4, w0: 0.0, w1: 0.0, w2: 0.55, w3: 0.55, outwardHint: upHint)
                pushFlatTri(p1L, p1R, pTip, col: tipCol, ao: 0.95, met: 0.03, rough: 0.72, emis: emis, w0: 0.55, w1: 0.55, w2: 0.95, outwardHint: upHint)
            }
        }

        // ---- 4. LIT TWILIGHT VILLAGE HOUSE / COTTAGE (27, 28) ----
        func buildHouse(halfW: Float, halfD: Float, wallH: Float, roofH: Float) {
            let stoneCol = SIMD3<Float>(0.34, 0.34, 0.38)
            let wallCol  = SIMD3<Float>(0.80, 0.78, 0.73)
            let trimCol  = SIMD3<Float>(0.36, 0.24, 0.16)
            let roofCol  = SIMD3<Float>(0.72, 0.18, 0.14)
            let ridgeCol = SIMD3<Float>(0.48, 0.14, 0.12)
            let winGlow  = SIMD3<Float>(1.00, 0.76, 0.32) // Warm twilight interior window glow!

            // Deep anchored stone foundation plinth (extends to y = +115 underground so cliffside cottages NEVER float!)
            pushBox(x0: -halfW - 10, x1: halfW + 10, y0: -22, y1: 115, z0: -halfD - 10, z1: halfD + 10, col: stoneCol, ao: 0.68, met: 0.05, rough: 0.85)
            // Main plastered walls
            pushBox(x0: -halfW, x1: halfW, y0: -wallH, y1: -22, z0: -halfD, z1: halfD, col: wallCol, ao: 0.88, met: 0.04, rough: 0.74)

            // Gable end triangles (left & right X ends)
            let ridgeY = -wallH - roofH
            let gl0 = SIMD3<Float>(-halfW, -wallH, -halfD), gl1 = SIMD3<Float>(-halfW, -wallH, halfD), glTop = SIMD3<Float>(-halfW, ridgeY, 0)
            let gr0 = SIMD3<Float>(halfW, -wallH, -halfD),  gr1 = SIMD3<Float>(halfW, -wallH, halfD),  grTop = SIMD3<Float>(halfW, ridgeY, 0)
            pushFlatTri(gl0, gl1, glTop, col: wallCol * 0.94, ao: 0.88, met: 0.04, rough: 0.76, outwardHint: SIMD3<Float>(-1, 0, 0))
            pushFlatTri(gr1, gr0, grTop, col: wallCol * 0.94, ao: 0.88, met: 0.04, rough: 0.76, outwardHint: SIMD3<Float>(1, 0, 0))

            // Overhanging pitched terracotta roof planes + ridge beam
            let ovX: Float = 18.0, ovZ: Float = 20.0, eaveDrop: Float = 12.0
            let rFL = SIMD3<Float>(-halfW - ovX, -wallH + eaveDrop, -halfD - ovZ)
            let rFR = SIMD3<Float>( halfW + ovX, -wallH + eaveDrop, -halfD - ovZ)
            let rBL = SIMD3<Float>(-halfW - ovX, -wallH + eaveDrop,  halfD + ovZ)
            let rBR = SIMD3<Float>( halfW + ovX, -wallH + eaveDrop,  halfD + ovZ)
            let rTL = SIMD3<Float>(-halfW - ovX, ridgeY - 4, 0)
            let rTR = SIMD3<Float>( halfW + ovX, ridgeY - 4, 0)
            pushQuad(rFL, rFR, rTR, rTL, col: roofCol, ao: 0.94, met: 0.06, rough: 0.62, outwardHint: SIMD3<Float>(0, -0.7, -0.7))
            pushQuad(rBR, rBL, rTL, rTR, col: roofCol * 0.92, ao: 0.94, met: 0.06, rough: 0.62, outwardHint: SIMD3<Float>(0, -0.7, 0.7))
            pushBox(x0: -halfW - ovX, x1: halfW + ovX, y0: ridgeY - 12, y1: ridgeY + 2, z0: -9, z1: 9, col: ridgeCol, ao: 0.95, met: 0.08, rough: 0.68)

            // Brick chimney rising from roof slope
            let chX = halfW * 0.48
            pushBox(x0: chX - 18, x1: chX + 18, y0: ridgeY - 44, y1: -wallH - roofH * 0.35, z0: -halfD * 0.45 - 16, z1: -halfD * 0.45 + 16, col: SIMD3<Float>(0.52, 0.24, 0.18), ao: 0.86, met: 0.04, rough: 0.82)

            // Timber front door (-Z side, facing player)
            let doorW: Float = 22.0
            pushBox(x0: -doorW, x1: doorW, y0: -96, y1: -22, z0: -halfD - 5, z1: -halfD + 2, col: trimCol, ao: 0.75, met: 0.06, rough: 0.78)

            // Glowing warm HDR cottage windows on front (-Z), back (+Z), and gable sides (±X)!
            let winY0: Float = -wallH + 22
            let winY1: Float = -wallH + 66
            let winCols: [Float] = halfW > 160 ? [-halfW * 0.56, halfW * 0.56] : [-halfW * 0.46, halfW * 0.46]
            for wx in winCols {
                let hw: Float = 20.0
                // Frame + HDR lit glass on -Z and +Z
                pushBox(x0: wx - hw - 4, x1: wx + hw + 4, y0: winY0 - 4, y1: winY1 + 4, z0: -halfD - 4, z1: -halfD + 1, col: trimCol, ao: 0.80, met: 0.05, rough: 0.72)
                pushBox(x0: wx - hw, x1: wx + hw, y0: winY0, y1: winY1, z0: -halfD - 6, z1: -halfD - 2, col: winGlow, ao: 1.0, met: 0.15, rough: 0.18, emis: 1.38)
                pushBox(x0: wx - hw - 4, x1: wx + hw + 4, y0: winY0 - 4, y1: winY1 + 4, z0: halfD - 1, z1: halfD + 4, col: trimCol, ao: 0.80, met: 0.05, rough: 0.72)
                pushBox(x0: wx - hw, x1: wx + hw, y0: winY0, y1: winY1, z0: halfD + 2, z1: halfD + 6, col: winGlow, ao: 1.0, met: 0.15, rough: 0.18, emis: 1.38)
            }
            // Side windows on -X and +X
            let sw: Float = 24.0
            pushBox(x0: -halfW - 6, x1: -halfW - 2, y0: winY0, y1: winY1, z0: -sw, z1: sw, col: winGlow, ao: 1.0, met: 0.15, rough: 0.18, emis: 1.32)
            pushBox(x0:  halfW + 2, x1:  halfW + 6, y0: winY0, y1: winY1, z0: -sw, z1: sw, col: winGlow, ao: 1.0, met: 0.15, rough: 0.18, emis: 1.32)
        }

        // ---- 5. OCTAGONAL GAZEBO / PAVILION WITH WARM LANTERN (29) ----
        func buildGazebo() {
            let stoneCol = SIMD3<Float>(0.56, 0.54, 0.52)
            let pillarCol = SIMD3<Float>(0.90, 0.88, 0.82)
            let goldCol = SIMD3<Float>(0.92, 0.76, 0.18)
            let orangeCol = SIMD3<Float>(0.84, 0.30, 0.12)
            // Raised octagonal stone deck with deep buried foundation skirt (anchors solidly on cliff edges!)
            pushFrustum(yBot: 115, yTop: -24, rBot: 132, rTop: 118, sides: 8, colBot: stoneCol * 0.62, colTop: stoneCol, aoBot: 0.54, aoTop: 0.90, met: 0.05, rough: 0.80, capTop: true)
            // 6 slender columns
            for i in 0..<6 {
                let a = Float(i) * (2.0 * Float.pi / 6.0)
                let c = SIMD2<Float>(cos(a) * 96.0, sin(a) * 96.0)
                pushFrustum(yBot: -24, yTop: -158, rBot: 9.5, rTop: 7.5, sides: 6, centerBot: c, centerTop: c, colBot: pillarCol * 0.86, colTop: pillarCol, aoBot: 0.74, aoTop: 0.94, met: 0.10, rough: 0.55)
            }
            // Striped 8-sided tented pagoda canopy
            let sides = 8
            let apex = SIMD3<Float>(0, -258, 0)
            for i in 0..<sides {
                let a0 = Float(i) * (2.0 * Float.pi / Float(sides))
                let a1 = Float(i + 1) * (2.0 * Float.pi / Float(sides))
                let aM = (a0 + a1) * 0.5
                let b0 = SIMD3<Float>(cos(a0) * 134, -154, sin(a0) * 134)
                let b1 = SIMD3<Float>(cos(a1) * 134, -154, sin(a1) * 134)
                let m0 = SIMD3<Float>(cos(a0) * 62, -206, sin(a0) * 62)
                let m1 = SIMD3<Float>(cos(a1) * 62, -206, sin(a1) * 62)
                let col = (i % 2 == 0) ? goldCol : orangeCol
                let outH = SIMD3<Float>(cos(aM), -0.65, sin(aM))
                pushQuad(b0, b1, m1, m0, col: col, ao: 0.92, met: 0.08, rough: 0.58, outwardHint: outH)
                pushFlatTri(m0, m1, apex, col: col * 1.06, ao: 0.98, met: 0.08, rough: 0.55, outwardHint: outH)
            }
            // Warm glowing lantern suspended beneath canopy
            pushFrustum(yBot: -130, yTop: -154, rBot: 11, rTop: 14, sides: 8, colBot: SIMD3<Float>(1.0, 0.80, 0.36), colTop: SIMD3<Float>(1.0, 0.88, 0.50), aoBot: 1.0, aoTop: 1.0, met: 0.10, rough: 0.20, emis: 1.55, capBot: true)
        }

        // ---- 6. SLEEK RETRO-FUTURISTIC LAUNCHPAD ROCKET (30) ----
        func buildRocket() {
            let hullRed = SIMD3<Float>(0.88, 0.16, 0.16)
            let hullCream = SIMD3<Float>(0.92, 0.90, 0.84)
            let finGold = SIMD3<Float>(0.94, 0.84, 0.18)
            let metalDark = SIMD3<Float>(0.22, 0.24, 0.28)
            let beaconCyan = SIMD3<Float>(0.36, 0.92, 1.0)
            // Engine bell nozzle
            pushFrustum(yBot: -18, yTop: -68, rBot: 44, rTop: 26, sides: 14, colBot: metalDark * 0.7, colTop: metalDark, aoBot: 0.55, aoTop: 0.78, met: 0.85, rough: 0.28)
            // Sculpted curved fuselage rings (lathe profile matching classic Virus rocket silhouette!)
            let profile: [(y: Float, r: Float, col: SIMD3<Float>, bandEmis: Float)] = [
                (-64,  38, hullRed,    0.0),
                (-128, 60, hullRed,    0.0),
                (-220, 62, hullRed,    0.0),
                (-294, 51, hullCream,  0.0),
                (-308, 48, beaconCyan, 0.52),
                (-322, 44, hullCream,  0.0),
                (-408, 18, hullRed,    0.0),
                (-454,  2, hullCream,  0.0),
            ]
            for i in 0..<(profile.count - 1) {
                let a = profile[i], b = profile[i + 1]
                let isRing = (a.bandEmis > 0.01)
                let segColA = isRing ? beaconCyan : a.col
                let segColB = isRing ? beaconCyan : b.col
                pushFrustum(yBot: a.y, yTop: b.y, rBot: a.r, rTop: b.r, sides: 16,
                            colBot: segColA, colTop: segColB, aoBot: 0.78 + 0.03 * Float(i), aoTop: 0.82 + 0.03 * Float(i),
                            met: 0.68, rough: 0.24, emis: a.bandEmis, capTop: i == profile.count - 2)
            }
            // 4 beveled golden delta stabilizer fins touching the launchpad at y = 0
            for k in 0..<4 {
                let a = Float(k) * (Float.pi * 0.5) + Float.pi * 0.25
                let dir = SIMD3<Float>(cos(a), 0, sin(a))
                let side = SIMD3<Float>(-sin(a), 0, cos(a)) * 6.5
                let pBaseIn = dir * 32.0 + SIMD3<Float>(0, -68, 0)
                let pBaseOut = dir * 116.0 + SIMD3<Float>(0, 0, 0)
                let pMidOut = dir * 108.0 + SIMD3<Float>(0, -96, 0)
                let pTopIn = dir * 56.0 + SIMD3<Float>(0, -238, 0)
                pushQuad(pBaseIn + side, pBaseOut + side, pMidOut + side, pTopIn + side, col: finGold, ao: 0.90, met: 0.58, rough: 0.28, outwardHint: side)
                pushQuad(pBaseOut - side, pBaseIn - side, pTopIn - side, pMidOut - side, col: finGold * 0.92, ao: 0.88, met: 0.58, rough: 0.28, outwardHint: -side)
                pushQuad(pBaseOut - side, pBaseOut + side, pMidOut + side, pMidOut - side, col: finGold * 1.06, ao: 0.95, met: 0.65, rough: 0.25, outwardHint: dir)
                pushQuad(pMidOut - side, pMidOut + side, pTopIn + side, pTopIn - side, col: finGold * 1.06, ao: 0.96, met: 0.65, rough: 0.25, outwardHint: simd_normalize(dir + SIMD3<Float>(0, -0.7, 0)))
            }
        }

        // ---- 7. METALLIC RADAR TOWER (14) & PARABOLIC DISH WITH BEACON (13) ----
        func buildRadarBase() {
            let tealDark = SIMD3<Float>(0.02, 0.44, 0.52)
            let tealBright = SIMD3<Float>(0.08, 0.72, 0.80)
            let steel = SIMD3<Float>(0.36, 0.40, 0.46)
            pushFrustum(yBot: 96, yTop: -28, rBot: 102, rTop: 80, sides: 8, colBot: steel * 0.60, colTop: steel, aoBot: 0.52, aoTop: 0.82, met: 0.72, rough: 0.36, capTop: true)
            pushFrustum(yBot: -28, yTop: -190, rBot: 72, rTop: 46, sides: 8, colBot: tealDark, colTop: tealBright, aoBot: 0.74, aoTop: 0.90, met: 0.66, rough: 0.28)
            pushFrustum(yBot: -186, yTop: -206, rBot: 54, rTop: 54, sides: 8, colBot: steel, colTop: steel * 1.1, aoBot: 0.84, aoTop: 0.92, met: 0.80, rough: 0.26, capTop: true)
            pushFrustum(yBot: -206, yTop: -358, rBot: 42, rTop: 24, sides: 8, colBot: tealDark * 1.1, colTop: tealBright, aoBot: 0.84, aoTop: 0.96, met: 0.70, rough: 0.26, capTop: true)
        }

        func buildRadarDish() {
            // Smooth 16-segment concave parabolic dish facing +Z (exact Virus dish orientation!)
            let dishCol = SIMD3<Float>(0.84, 0.87, 0.92)
            let backCol = SIMD3<Float>(0.34, 0.38, 0.44)
            let beaconRed = SIMD3<Float>(1.0, 0.16, 0.14)
            let rings: [(r: Float, z: Float)] = [(0, -48), (68, -36), (146, -6), (222, 42), (274, 96)]
            let sides = 16
            for ri in 0..<(rings.count - 1) {
                let r0 = rings[ri].r, z0 = rings[ri].z
                let r1 = rings[ri + 1].r, z1 = rings[ri + 1].z
                for i in 0..<sides {
                    let a0 = Float(i) * (2.0 * Float.pi / Float(sides))
                    let a1 = Float(i + 1) * (2.0 * Float.pi / Float(sides))
                    let aM = (a0 + a1) * 0.5
                    let p00 = SIMD3<Float>(cos(a0) * r0, sin(a0) * r0 * 0.34, z0)
                    let p10 = SIMD3<Float>(cos(a1) * r0, sin(a1) * r0 * 0.34, z0)
                    let p01 = SIMD3<Float>(cos(a0) * r1, sin(a0) * r1 * 0.34, z1)
                    let p11 = SIMD3<Float>(cos(a1) * r1, sin(a1) * r1 * 0.34, z1)
                    let frontH = simd_normalize(SIMD3<Float>(-cos(aM) * 0.28, -sin(aM) * 0.12, 1.0))
                    if ri == 0 {
                        pushFlatTri(p00, p01, p11, col: dishCol, ao: 0.94, met: 0.76, rough: 0.24, outwardHint: frontH)
                        pushFlatTri(p00 + SIMD3<Float>(0, 0, -10), p11 + SIMD3<Float>(0, 0, -10), p01 + SIMD3<Float>(0, 0, -10), col: backCol, ao: 0.72, met: 0.70, rough: 0.38, outwardHint: -frontH)
                    } else {
                        pushQuad(p00, p10, p11, p01, col: dishCol * (0.94 + 0.06 * Float(ri) / 4.0), ao: 0.92, met: 0.76, rough: 0.24, outwardHint: frontH)
                        let off = SIMD3<Float>(0, 0, -10)
                        pushQuad(p10 + off, p00 + off, p01 + off, p11 + off, col: backCol, ao: 0.72, met: 0.70, rough: 0.38, outwardHint: -frontH)
                    }
                }
            }
            // Central receiver feedhorn & glowing HDR red aviation beacon
            pushBox(x0: -14, x1: 14, y0: -14, y1: 14, z0: -48, z1: 145, col: backCol, ao: 0.85, met: 0.80, rough: 0.28)
            pushBox(x0: -18, x1: 18, y0: -18, y1: 18, z0: 145, z1: 188, col: beaconRed, ao: 1.0, met: 0.20, rough: 0.18, emis: 1.85)
        }

        switch modelIdx {
        case 13: buildRadarDish()
        case 14: buildRadarBase()
        case 22: buildPalm(height: 372, frondLen: 175, frondCol: SIMD3<Float>(0.10, 0.56, 0.16), tipCol: SIMD3<Float>(0.34, 0.78, 0.18), trunkCol: SIMD3<Float>(0.42, 0.30, 0.16), infected: false)
        case 23: buildShrub(radius: 128, height: 132, baseCol: SIMD3<Float>(0.04, 0.44, 0.42), tipCol: SIMD3<Float>(0.18, 0.76, 0.56), infected: false)
        case 24: buildConifer(height: 410, maxR: 96, baseCol: SIMD3<Float>(0.04, 0.48, 0.44), tipCol: SIMD3<Float>(0.14, 0.78, 0.62), trunkCol: SIMD3<Float>(0.38, 0.26, 0.14), infected: false)
        case 25: buildPalm(height: 556, frondLen: 196, frondCol: SIMD3<Float>(0.08, 0.54, 0.18), tipCol: SIMD3<Float>(0.30, 0.76, 0.22), trunkCol: SIMD3<Float>(0.40, 0.28, 0.15), infected: false)
        case 26: buildConifer(height: 342, maxR: 88, baseCol: SIMD3<Float>(0.08, 0.46, 0.16), tipCol: SIMD3<Float>(0.24, 0.74, 0.24), trunkCol: SIMD3<Float>(0.38, 0.26, 0.14), infected: false)
        case 27: buildHouse(halfW: 210, halfD: 156, wallH: 138, roofH: 88)
        case 28: buildHouse(halfW: 128, halfD: 152, wallH: 138, roofH: 84)
        case 29: buildGazebo()
        case 30: buildRocket()
        case 38: buildPalm(height: 396, frondLen: 175, frondCol: SIMD3<Float>(0.58, 0.08, 0.14), tipCol: SIMD3<Float>(0.96, 0.28, 0.10), trunkCol: SIMD3<Float>(0.28, 0.12, 0.14), infected: true)
        case 39: buildShrub(radius: 126, height: 158, baseCol: SIMD3<Float>(0.56, 0.06, 0.18), tipCol: SIMD3<Float>(0.98, 0.24, 0.18), infected: true)
        case 40: buildConifer(height: 410, maxR: 98, baseCol: SIMD3<Float>(0.54, 0.08, 0.14), tipCol: SIMD3<Float>(0.98, 0.30, 0.12), trunkCol: SIMD3<Float>(0.28, 0.12, 0.14), infected: true)
        case 41: buildConifer(height: 342, maxR: 88, baseCol: SIMD3<Float>(0.48, 0.10, 0.26), tipCol: SIMD3<Float>(0.96, 0.20, 0.44), trunkCol: SIMD3<Float>(0.28, 0.12, 0.16), infected: true)
        case 42: buildPalm(height: 556, frondLen: 196, frondCol: SIMD3<Float>(0.56, 0.08, 0.18), tipCol: SIMD3<Float>(0.98, 0.26, 0.16), trunkCol: SIMD3<Float>(0.26, 0.12, 0.14), infected: true)
        default: return nil
        }

        return verts
    }
}

/// High-DPI 2026 Virus-Authentic Chamfered Vector Font Atlas reconstructed directly from
/// David Braben's original 1988 `assets/font.bin` bitmap glyphs!
/// Uses edge-directed 45° diagonal bridging + crisp outer bevel chamfers + subtle vertical
/// chrome gradient & drop shadow so every glyph is razor-sharp at Retina DPI while staying
/// 100% unmistakably *Virus* (zero generic rounded website typography).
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

    init(device: MTLDevice, assets: VirusAssets) {
        let cw = 64, ch = 64, cCols = 16, cRows = 6
        let texW = cCols * cw // 1024
        let texH = cRows * ch // 384

        var pixels = [UInt8](repeating: 0, count: texW * texH * 4)
        var infos: [GlyphInfo] = []
        infos.reserveCapacity(96)

        // Helper: sample original 8x9 Virus glyph pixel safely
        func bit(_ glyphIdx: Int, _ x: Int, _ y: Int) -> Bool {
            if x < 0 || x >= 8 || y < 0 || y >= 9 { return false }
            let rowByte = assets.font[glyphIdx * 10 + y]
            return (rowByte & (0x80 >> x)) != 0
        }

        // Edge-directed sub-pixel coverage for a glyph at fractional 8x9 coordinates (gx, gy):
        // - Keeps square architectural shoulders sharp (authentic 1988 Virus look!)
        // - Smoothly bridges diagonal staircases (V, W, R, A, K, X, Z, /, \) with clean 45° vector slopes
        // - Adds subtle 45° chamfer on exposed convex outer corners for sculpted sci-fi hardware crispness
        func sampleGlyphCoverage(_ glyphIdx: Int, _ gx: Float, _ gy: Float) -> Float {
            let ix = Int(floor(gx))
            let iy = Int(floor(gy))
            let fx = gx - Float(ix) // 0..1 within pixel
            let fy = gy - Float(iy)

            let c = bit(glyphIdx, ix, iy)
            let n = bit(glyphIdx, ix, iy - 1)
            let s = bit(glyphIdx, ix, iy + 1)
            let w = bit(glyphIdx, ix - 1, iy)
            let e = bit(glyphIdx, ix + 1, iy)
            let nw = bit(glyphIdx, ix - 1, iy - 1)
            let ne = bit(glyphIdx, ix + 1, iy - 1)
            let sw = bit(glyphIdx, ix - 1, iy + 1)
            let se = bit(glyphIdx, ix + 1, iy + 1)

            if c {
                // Inside solid pixel: apply subtle 45° corner chamfer ONLY on exposed convex outer corners
                // that are NOT bridging a diagonal stroke
                let chSize: Float = 0.22
                var cov: Float = 1.0
                if !n && !w && !nw {
                    cov = min(cov, clamp((fx + fy - chSize) * 4.5, 0.0, 1.0))
                }
                if !n && !e && !ne {
                    cov = min(cov, clamp(((1.0 - fx) + fy - chSize) * 4.5, 0.0, 1.0))
                }
                if !s && !w && !sw {
                    cov = min(cov, clamp((fx + (1.0 - fy) - chSize) * 4.5, 0.0, 1.0))
                }
                if !s && !e && !se {
                    cov = min(cov, clamp(((1.0 - fx) + (1.0 - fy) - chSize) * 4.5, 0.0, 1.0))
                }
                return cov
            } else {
                // Empty pixel: fill 45° diagonal bevel bridges where two orthogonal neighbors are solid
                // (e.g. diagonal legs of V, W, R, A, X, Z, K) while preserving crisp L-joints!
                var cov: Float = 0.0
                // Top-left bridge: N & W solid, and diagonal continuation (not an enclosed box corner)
                if n && w && (!se || (nw && !e && !s)) {
                    let d = 0.56 - (fx + fy)
                    cov = max(cov, clamp(d * 5.0, 0.0, 1.0))
                }
                // Top-right bridge: N & E solid
                if n && e && (!sw || (ne && !w && !s)) {
                    let d = 0.56 - ((1.0 - fx) + fy)
                    cov = max(cov, clamp(d * 5.0, 0.0, 1.0))
                }
                // Bottom-left bridge: S & W solid
                if s && w && (!ne || (sw && !e && !n)) {
                    let d = 0.56 - (fx + (1.0 - fy))
                    cov = max(cov, clamp(d * 5.0, 0.0, 1.0))
                }
                // Bottom-right bridge: S & E solid
                if s && e && (!nw || (se && !w && !n)) {
                    let d = 0.56 - ((1.0 - fx) + (1.0 - fy))
                    cov = max(cov, clamp(d * 5.0, 0.0, 1.0))
                }
                return cov
            }
        }

        @inline(__always)
        func clamp(_ v: Float, _ lo: Float, _ hi: Float) -> Float {
            min(hi, max(lo, v))
        }

        // Supersample 3x3 per texel for ultra-crisp anti-aliased Retina edges!
        let ssOffsets: [(Float, Float)] = [
            (-0.33, -0.33), (0.0, -0.33), (0.33, -0.33),
            (-0.33,  0.00), (0.0,  0.00), (0.33,  0.00),
            (-0.33,  0.33), (0.0,  0.33), (0.33,  0.33),
        ]

        for idx in 0..<96 {
            let col = idx % cCols
            let row = idx / cCols
            let baseX = col * cw
            let baseY = row * ch

            // Find horizontal ink bounds to pack cleanly while preserving Virus's iconic wide proportions
            let rawAdv = assets.font[idx * 10 + 9]
            let advPx: Float = (idx == 0) ? 4.4 : Float(rawAdv > 0 ? rawAdv : 6)
            // Scale 8x9 original grid into 64x64 cell with crisp padding for shadow
            let scaleX: Float = 6.2
            let scaleY: Float = 6.0
            let padX: Float = 3.0
            let padY: Float = 6.0

            for py in 0..<ch {
                for px in 0..<cw {
                    var fgAcc: Float = 0.0
                    var shAcc: Float = 0.0
                    for (ox, oy) in ssOffsets {
                        let gx = (Float(px) + ox - padX) / scaleX
                        let gy = (Float(py) + oy - padY) / scaleY
                        fgAcc += sampleGlyphCoverage(idx, gx, gy)
                        // Sharp 1988 Amiga drop-shadow offset down-right
                        let sgx = (Float(px) + ox - padX - 2.6) / scaleX
                        let sgy = (Float(py) + oy - padY - 2.8) / scaleY
                        shAcc += sampleGlyphCoverage(idx, sgx, sgy)
                    }
                    let fg = fgAcc / 9.0
                    let sh = (shAcc / 9.0) * 0.85

                    // Subtle metallic vertical chrome sheen (bright crisp top -> slightly richer bottom)
                    let yNorm = clamp((Float(py) - padY) / (7.0 * scaleY), 0.0, 1.0)
                    let bevelShade: Float = 1.0 - 0.16 * yNorm

                    // Composite white-beveled glyph over dark shadow (premultiplied-compatible straight RGBA)
                    let outAlpha = clamp(fg + sh * (1.0 - fg), 0.0, 1.0)
                    let outLum: Float = outAlpha > 0.001 ? clamp((fg * bevelShade) / outAlpha, 0.0, 1.0) : 0.0

                    let pIdx = ((baseY + py) * texW + (baseX + px)) * 4
                    let cByte = UInt8(outLum * 255.0)
                    let aByte = UInt8(outAlpha * 255.0)
                    pixels[pIdx + 0] = cByte
                    pixels[pIdx + 1] = cByte
                    pixels[pIdx + 2] = cByte
                    pixels[pIdx + 3] = aByte
                }
            }

            let u0 = Float(baseX) / Float(texW)
            let v0 = Float(baseY) / Float(texH)
            let u1 = Float(baseX + cw) / Float(texW)
            let v1 = Float(baseY + ch) / Float(texH)
            let advNorm = clamp((advPx * scaleX + 3.5) / Float(cw), 0.34, 0.96)
            infos.append(GlyphInfo(u0: u0, v0: v0, u1: u1, v1: v1, advanceNorm: advNorm))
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
