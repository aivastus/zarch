import Foundation
import Metal
import MetalKit
import simd

struct Vertex3D {
    var pos: SIMD3<Float>
    var normal: SIMD3<Float>
    var color: SIMD4<Float>
}

struct Vertex2D {
    var pos: SIMD2<Float>
    var uv: SIMD2<Float>
    var color: SIMD4<Float>
}

struct Uniforms3D {
    var viewProj: simd_float4x4
    var sunDir: SIMD4<Float>
    var fogColor: SIMD4<Float>
    var fogParams: SIMD4<Float> // x=start, y=end, z=lightingMix (0=flat, 1=lit), w=time
}

private let metalShaderSource = """
#include <metal_stdlib>
using namespace metal;

struct Vertex3D {
    float3 pos;
    float3 normal;
    float4 color;
};

struct Uniforms3D {
    float4x4 viewProj;
    float4 sunDir;
    float4 fogColor;
    float4 fogParams;
};

struct Out3D {
    float4 pos [[position]];
    float4 color;
    float depth;
};

vertex Out3D vertex_3d(const device Vertex3D* verts [[buffer(0)]],
                       constant Uniforms3D& u [[buffer(1)]],
                       uint vid [[vertex_id]]) {
    Vertex3D v = verts[vid];
    Out3D out;
    out.pos = u.viewProj * float4(v.pos, 1.0);
    out.depth = v.pos.z;

    float3 n = normalize(v.normal);
    float ndl = max(dot(n, normalize(u.sunDir.xyz)), 0.0);
    // Warm sunlit diffuse + cool sky/ground ambient hemisphere (Zarch-inspired lighting)
    float hemi = mix(0.55, 1.0, clamp(-n.y * 0.5 + 0.5, 0.0, 1.0));
    float shade = mix(1.0, clamp(0.42 * hemi + 0.72 * ndl, 0.28, 1.25), u.fogParams.z);
    // Unlit emissive pass when normal is zero (particles, shadows) or sentinel z < -1.5 (un-fogged stars)
    bool isStar = (v.normal.z < -1.5);
    bool unlit = isStar || (length(v.normal) < 0.01);
    out.depth = isStar ? 0.0 : v.pos.z;
    float3 rgb = unlit ? v.color.rgb : clamp(v.color.rgb * shade, 0.0, 1.0);
    out.color = float4(rgb, v.color.a);
    return out;
}

fragment float4 fragment_3d(Out3D in [[stage_in]],
                            constant Uniforms3D& u [[buffer(1)]]) {
    float fogStart = u.fogParams.x;
    float fogEnd = u.fogParams.y;
    float f = clamp((in.depth - fogStart) / max(fogEnd - fogStart, 1.0), 0.0, 1.0);
    float3 rgb = mix(in.color.rgb, u.fogColor.rgb, f * f);
    return float4(rgb, in.color.a);
}

struct Vertex2D {
    float2 pos;
    float2 uv;
    float4 color;
};

struct Out2D {
    float4 pos [[position]];
    float2 uv;
    float4 color;
};

vertex Out2D vertex_2d(const device Vertex2D* verts [[buffer(0)]],
                       uint vid [[vertex_id]]) {
    Vertex2D v = verts[vid];
    Out2D out;
    out.pos = float4(v.pos, 0.0, 1.0);
    out.uv = v.uv;
    out.color = v.color;
    return out;
}

fragment float4 fragment_2d_solid(Out2D in [[stage_in]]) {
    return in.color;
}

fragment float4 fragment_2d_tex(Out2D in [[stage_in]],
                                texture2d<float> tex [[texture(0)]]) {
    constexpr sampler s(mag_filter::nearest, min_filter::nearest, address::clamp_to_edge);
    return tex.sample(s, in.uv) * in.color;
}
"""

final class MetalRenderer {
    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    let assets: VirusAssets

    let pipeline3DOpaque: MTLRenderPipelineState
    let pipeline3DAlpha: MTLRenderPipelineState
    let pipeline2DSolid: MTLRenderPipelineState
    let pipeline2DTex: MTLRenderPipelineState
    let depthStateOpaque: MTLDepthStencilState
    let depthStateAlpha: MTLDepthStencilState
    let depthState2D: MTLDepthStencilState

    let titleTexture: MTLTexture
    let radarTexture: MTLTexture
    let fontTexture: MTLTexture
    var radarRgba = [UInt32](repeating: 0xFF00_0000, count: 64 * 64)

    // Dynamic vertex batches (pre-reserved to avoid per-frame allocations)
    var vertsOpaque: [Vertex3D] = []
    var vertsShadow: [Vertex3D] = []
    var verts2DSolid: [Vertex2D] = []
    var verts2DFont: [Vertex2D] = []

    // Persistent 3D night-sky starfield
    var stars: [(pos: SIMD3<Float>, size: Float, col: SIMD4<Float>)] = []

    // User-toggleable hardware 3D enhancements
    var extendedHorizon: Bool = true   // V: 36x36 GPU horizon vs Classic 10x10 carpet
    var zarchLighting: Bool = true     // L: Directional 3D lighting vs Pure Amiga flat
    let sampleCount: Int = 4

    init(device: MTLDevice, assets: VirusAssets, pixelFormat: MTLPixelFormat = .bgra8Unorm) throws {
        self.device = device
        self.assets = assets
        guard let q = device.makeCommandQueue() else { throw NSError(domain: "Metal", code: 1) }
        self.commandQueue = q

        let lib = try device.makeLibrary(source: metalShaderSource, options: nil)
        let v3 = lib.makeFunction(name: "vertex_3d")!
        let f3 = lib.makeFunction(name: "fragment_3d")!
        let v2 = lib.makeFunction(name: "vertex_2d")!
        let f2s = lib.makeFunction(name: "fragment_2d_solid")!
        let f2t = lib.makeFunction(name: "fragment_2d_tex")!

        // 3D Opaque pipeline (4x MSAA + Depth)
        let d3 = MTLRenderPipelineDescriptor()
        d3.vertexFunction = v3
        d3.fragmentFunction = f3
        d3.colorAttachments[0].pixelFormat = pixelFormat
        d3.depthAttachmentPixelFormat = .depth32Float
        d3.rasterSampleCount = sampleCount
        pipeline3DOpaque = try device.makeRenderPipelineState(descriptor: d3)

        // 3D Alpha-blended pipeline (shadows, glow particles)
        let d3a = MTLRenderPipelineDescriptor()
        d3a.vertexFunction = v3
        d3a.fragmentFunction = f3
        d3a.colorAttachments[0].pixelFormat = pixelFormat
        d3a.colorAttachments[0].isBlendingEnabled = true
        d3a.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        d3a.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        d3a.colorAttachments[0].sourceAlphaBlendFactor = .one
        d3a.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        d3a.depthAttachmentPixelFormat = .depth32Float
        d3a.rasterSampleCount = sampleCount
        pipeline3DAlpha = try device.makeRenderPipelineState(descriptor: d3a)

        // 2D Solid overlay pipeline
        let d2s = MTLRenderPipelineDescriptor()
        d2s.vertexFunction = v2
        d2s.fragmentFunction = f2s
        d2s.colorAttachments[0].pixelFormat = pixelFormat
        d2s.colorAttachments[0].isBlendingEnabled = true
        d2s.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        d2s.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        d2s.depthAttachmentPixelFormat = .depth32Float
        d2s.rasterSampleCount = sampleCount
        pipeline2DSolid = try device.makeRenderPipelineState(descriptor: d2s)

        // 2D Textured overlay pipeline (Title screen, Radar, Bitmap Font Atlas)
        let d2t = MTLRenderPipelineDescriptor()
        d2t.vertexFunction = v2
        d2t.fragmentFunction = f2t
        d2t.colorAttachments[0].pixelFormat = pixelFormat
        d2t.colorAttachments[0].isBlendingEnabled = true
        d2t.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        d2t.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        d2t.depthAttachmentPixelFormat = .depth32Float
        d2t.rasterSampleCount = sampleCount
        pipeline2DTex = try device.makeRenderPipelineState(descriptor: d2t)

        let dsOp = MTLDepthStencilDescriptor()
        dsOp.depthCompareFunction = .lessEqual
        dsOp.isDepthWriteEnabled = true
        depthStateOpaque = device.makeDepthStencilState(descriptor: dsOp)!

        let dsAl = MTLDepthStencilDescriptor()
        dsAl.depthCompareFunction = .less
        dsAl.isDepthWriteEnabled = true
        depthStateAlpha = device.makeDepthStencilState(descriptor: dsAl)!

        let ds2d = MTLDepthStencilDescriptor()
        ds2d.depthCompareFunction = .always
        ds2d.isDepthWriteEnabled = false
        depthState2D = device.makeDepthStencilState(descriptor: ds2d)!

        // Create Title Screen texture (320x200 RGBA8)
        let titleDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 320, height: 200, mipmapped: false)
        let tTex = device.makeTexture(descriptor: titleDesc)!
        var titleRgba = [UInt32](repeating: 0xFF00_0000, count: 320 * 200)
        let pal0 = assets.palettesU32[0]
        for i in 0..<(320 * 200) { titleRgba[i] = pal0[Int(assets.titleScreen[i] & 15)] }
        titleRgba.withUnsafeBytes { raw in
            tTex.replace(region: MTLRegionMake2D(0, 0, 320, 200), mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: 320 * 4)
        }
        titleTexture = tTex

        // Create Radar texture (64x64 RGBA8)
        let radarDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 64, height: 64, mipmapped: false)
        radarTexture = device.makeTexture(descriptor: radarDesc)!

        // Create Font Atlas texture (16x8 grid of 8x9 glyphs -> 128x72 RGBA8 white-alpha mask)
        let fontDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 128, height: 72, mipmapped: false)
        let fTex = device.makeTexture(descriptor: fontDesc)!
        var fontRgba = [UInt32](repeating: 0, count: 128 * 72)
        for g in 0..<108 {
            let gx = (g % 16) * 8
            let gy = (g / 16) * 9
            for r in 0..<9 {
                let bits = assets.font[g * 10 + r]
                for b in 0..<8 {
                    if (bits & (0x80 >> b)) != 0 {
                        fontRgba[(gy + r) * 128 + (gx + b)] = 0xFFFF_FFFF
                    }
                }
            }
        }
        fontRgba.withUnsafeBytes { raw in
            fTex.replace(region: MTLRegionMake2D(0, 0, 128, 72), mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: 128 * 4)
        }
        fontTexture = fTex

        vertsOpaque.reserveCapacity(65536)
        vertsShadow.reserveCapacity(16384)
        verts2DSolid.reserveCapacity(4096)
        verts2DFont.reserveCapacity(8192)

        // Generate crisp 3D night-sky starfield (un-fogged, placed far behind terrain)
        var sp = VirusPrng(s0: 0x9E37_79B9, s1: 0x85EB_CA6B)
        for _ in 0..<180 {
            let sx = Float(sp.nextWord()) * 0.34
            let sy = -abs(Float(sp.nextWord())) * 0.16 - 500.0
            let sz = Float(sp.nextU16() & 0x0FFF) + 12000.0
            let br: Float = 0.50 + Float(sp.nextU16() & 0xFF) / 512.0
            let size: Float = (sp.nextU16() & 3) == 0 ? 22.0 : 14.0
            stars.append((SIMD3<Float>(sx, sy, sz), size, SIMD4<Float>(br, br, min(1.0, br * 1.1), 1.0)))
        }
    }

    /// Exact projection matrix matching Virus's camera (`sx = 256*x/z + 160`, `sy = 256*y/z + 70` in 320x200)
    /// adapted cleanly for arbitrary widescreen/4:3 viewport aspect ratio.
    func makeVirusProjection(aspect: Float, near: Float = 96.0, far: Float = 18000.0) -> simd_float4x4 {
        // Virus vertical FOV matches 256 / 100 = 2.56 -> y scale = 2.56 (Y-down world -> Y-up Metal NDC)
        let fy: Float = 2.56
        let fx: Float = fy / aspect
        // Horizon sits at y = 16 + 70 = 86 out of 200 -> NDC y = 1 - 2*(86/200) = +0.14
        let cy: Float = 0.14
        let q = far / (far - near)
        return simd_float4x4(columns: (
            SIMD4<Float>(fx, 0, 0, 0),
            SIMD4<Float>(0, -fy, 0, 0),   // Virus Y points down, Metal NDC Y points up!
            SIMD4<Float>(0, cy, q, 1),    // Left-handed +Z forward
            SIMD4<Float>(0, 0, -near * q, 0)
        ))
    }

    func draw(game: VirusGameEngine, alpha: Float, passDescriptor: MTLRenderPassDescriptor, viewportSize: CGSize, drawable: MTLDrawable?) {
        guard let cmd = commandQueue.makeCommandBuffer(),
              let enc = cmd.makeRenderCommandEncoder(descriptor: passDescriptor)
        else { return }

        let w = max(Float(viewportSize.width), 1.0)
        let h = max(Float(viewportSize.height), 1.0)
        let aspect = w / h

        vertsOpaque.removeAll(keepingCapacity: true)
        vertsShadow.removeAll(keepingCapacity: true)
        verts2DSolid.removeAll(keepingCapacity: true)
        verts2DFont.removeAll(keepingCapacity: true)

        let palIdx = game.paletteIndex
        let brightness: Float = palIdx == 0 ? 1.0 : (palIdx == 3 ? 0.55 : max(0.0, 1.0 - Float(palIdx) * 0.1))

        // Clear to deep space navy/black
        let skyColor = SIMD4<Float>(0.012, 0.016, 0.042, 1.0) * brightness

        // Build 3D scene & 2D overlays depending on game mode
        var uniforms = Uniforms3D(
            viewProj: makeVirusProjection(aspect: aspect),
            sunDir: SIMD4<Float>(0.45, -0.78, -0.43, 0),
            fogColor: skyColor,
            fogParams: SIMD4<Float>(
                extendedHorizon ? 3600.0 : 9000.0,
                extendedHorizon ? 7800.0 : 12000.0,
                zarchLighting ? 1.0 : 0.0,
                Float(game.frame) + alpha
            )
        )

        switch game.mode {
        case .titleSplash:
            let tint = SIMD4<Float>(brightness, brightness, brightness, 1.0)
            drawTexturedFullscreen(enc: enc, texture: titleTexture, tint: tint, aspect: aspect)
            if game.modeTimer > 18 {
                addText(80, 189, color: assets.colorRGBA(15), text: "Press SPACE or CLICK to play")
            }
            flush2DOverlay(enc: enc)

        case .menuLander:
            buildStarfield(camX: 0, camZ: 0)
            let pRad = lerpAngleRad(game.prevMenuPitch, game.menuPitch, alpha)
            let yRad = lerpAngleRad(game.prevMenuYaw, game.menuYaw, alpha)
            let mz = Float(game.prevMenuZ) + Float(game.menuZ &- game.prevMenuZ) * alpha
            let rot = Mat3Fixed.fromPitchYawFloat(pRad, yRad)
            emitModel3D(modelIdx: ModelId.lander.rawValue, rot: rot, pos: SIMD3<Float>(0, 18, mz),
                        terrain: nil, camX: 0, camY: 0, camZ: 0, paletteIdx: 0)
            flush3DScene(enc: enc, uniforms: &uniforms)

            addHudBar(game: game, fullWidth: true)
            addText(52, 4, color: assets.colorRGBA(3), text: "VIRUS")
            addText(104, 4, color: assets.colorRGBA(4), text: "(ZARCH)  -  Metal 3D Edition")
            addText(60, 150, color: assets.colorRGBA(15), text: "LMB: Thrust   RMB: Fire   M: Missile")
            addText(48, 164, color: assets.colorRGBA(7), text: "CLICK or SPACE to Start   D: Demo Mode")
            addText(44, 178, color: assets.colorRGBA(5), text: "V: Horizon   L: Lighting   F: Fullscreen")
            flush2DOverlay(enc: enc)

        case .playing, .dying, .waveClear, .gameOver:
            buildWorld3D(game: game, alpha: alpha)
            flush3DScene(enc: enc, uniforms: &uniforms)
            buildWorldHud(game: game, alpha: alpha, enc: enc)
            flush2DOverlay(enc: enc)

        case .highScores:
            let tint = SIMD4<Float>(0.38, 0.38, 0.42, 1.0)
            drawTexturedFullscreen(enc: enc, texture: titleTexture, tint: tint, aspect: aspect)
            addText(4, 38, color: assets.colorRGBA(15), text: "Scores which I have deigned to take note of:")
            for (i, e) in game.highScores.enumerated() {
                let y = Float(60 + i * 10)
                addText(54, y, color: assets.colorRGBA(7), text: String(format: "%6d", e.score))
                addText(130, y, color: assets.colorRGBA(15), text: e.name)
            }
            addText(76, 178, color: assets.colorRGBA(15), text: "<Press SPACE or CLICK>")
            flush2DOverlay(enc: enc)
        }

        enc.endEncoding()
        if let drawable = drawable {
            cmd.present(drawable)
        }
        cmd.commit()
    }

    // MARK: - 3D World Geometry Builder

    private func buildStarfield(camX: Float, camZ: Float) {
        let starNormal = SIMD3<Float>(0, 0, -2) // Unlit + un-fogged sentinel
        for s in stars {
            var px = s.pos.x - (camX * 0.04).truncatingRemainder(dividingBy: 9000)
            if px < -9000 { px += 18000 } else if px > 9000 { px -= 18000 }
            let p = SIMD3<Float>(px, s.pos.y, s.pos.z)
            let hs = s.size
            let p0 = p + SIMD3<Float>(-hs, -hs, 0)
            let p1 = p + SIMD3<Float>(hs, -hs, 0)
            let p2 = p + SIMD3<Float>(hs, hs, 0)
            let p3 = p + SIMD3<Float>(-hs, hs, 0)
            vertsOpaque.append(Vertex3D(pos: p0, normal: starNormal, color: s.col))
            vertsOpaque.append(Vertex3D(pos: p1, normal: starNormal, color: s.col))
            vertsOpaque.append(Vertex3D(pos: p2, normal: starNormal, color: s.col))
            vertsOpaque.append(Vertex3D(pos: p0, normal: starNormal, color: s.col))
            vertsOpaque.append(Vertex3D(pos: p2, normal: starNormal, color: s.col))
            vertsOpaque.append(Vertex3D(pos: p3, normal: starNormal, color: s.col))
        }
    }

    private func buildWorld3D(game: VirusGameEngine, alpha: Float) {
        let a = game.paused ? 1.0 : alpha
        let camXf = lerpWrap16(game.prevCamX, game.camX, a)
        let camYf = lerpWrap16(game.prevCamY, game.camY, a)
        let camZf = lerpWrap16(game.prevCamZ, game.camZ, a)

        buildStarfield(camX: camXf, camZ: camZf)

        let terrain = game.terrain
        let palIdx = game.mode == .playing || game.mode == .dying ? 0 : 3
        let halfTiles = extendedHorizon ? 18 : 5
        let nearTiles = extendedHorizon ? 13 : 4
        let farTiles = extendedHorizon ? 26 : 6

        let centerTx = Int(floor(camXf / 256.0))
        let centerTz = Int(floor(camZf / 256.0))
        let fracX = camXf - Float(centerTx) * 256.0
        let fracZ = camZf - Float(centerTz) * 256.0

        let radarSpin = Mat3Fixed.fromPitchYawFloat(0, (Float(game.frame) + a) * (1024.0 * Float.pi * 2.0 / 65536.0))

        // Emit hardware 3D terrain mesh + scenery objects
        let zRange = (-nearTiles)..<farTiles
        let xRange = (-halfTiles)..<halfTiles

        for dz in zRange {
            let tz0 = (centerTz + dz) & 255
            let tz1 = (centerTz + dz + 1) & 255
            let rz0 = Float(dz * 256) - fracZ + Float(0x0E00)
            let rz1 = rz0 + 256.0
            if rz1 < 120.0 { continue }

            for dx in xRange {
                let tx0 = (centerTx + dx) & 255
                let tx1 = (centerTx + dx + 1) & 255
                let rx0 = Float(dx * 256) - fracX
                let rx1 = rx0 + 256.0

                let s00 = terrain.sampleCached(UInt16(tx0 << 8), UInt16(tz0 << 8))
                let s10 = terrain.sampleCached(UInt16(tx1 << 8), UInt16(tz0 << 8))
                let s01 = terrain.sampleCached(UInt16(tx0 << 8), UInt16(tz1 << 8))
                let s11 = terrain.sampleCached(UInt16(tx1 << 8), UInt16(tz1 << 8))

                let tb = terrain.tileMap[tz0 * 256 + tx0]
                var colIdx = s00.color
                if (tb & 0x20) != 0 {
                    colIdx = assets.virusColors[Int((UInt16(bitPattern: s00.height) >> 3) & 7)]
                }
                var col = assets.colorRGBA(colIdx, paletteIndex: palIdx)

                // Subtle water shimmer in Metal 3D mode
                if colIdx == 8 && zarchLighting {
                    let wave = sin((Float(tx0 + tz0) * 0.7) + (Float(game.frame) + a) * 0.14) * 0.04
                    col.x = max(0, min(1, col.x + wave))
                    col.y = max(0, min(1, col.y + wave))
                    col.z = max(0, min(1, col.z + wave * 1.4))
                }

                let p00 = SIMD3<Float>(rx0, Float(s00.height) - camYf, rz0)
                let p10 = SIMD3<Float>(rx1, Float(s10.height) - camYf, rz0)
                let p01 = SIMD3<Float>(rx0, Float(s01.height) - camYf, rz1)
                let p11 = SIMD3<Float>(rx1, Float(s11.height) - camYf, rz1)

                // Compute exact outward-upward face normals (Virus Y points down, so up is -Y)
                let nA = simd_normalize(simd_cross(p10 - p00, p01 - p00))
                let nB = simd_normalize(simd_cross(p11 - p10, p01 - p10))

                vertsOpaque.append(Vertex3D(pos: p00, normal: nA, color: col))
                vertsOpaque.append(Vertex3D(pos: p10, normal: nA, color: col))
                vertsOpaque.append(Vertex3D(pos: p01, normal: nA, color: col))

                vertsOpaque.append(Vertex3D(pos: p10, normal: nB, color: col))
                vertsOpaque.append(Vertex3D(pos: p11, normal: nB, color: col))
                vertsOpaque.append(Vertex3D(pos: p01, normal: nB, color: col))

                // Emit 3D scenery object on this vertex if present
                let obj = tb & 0x1F
                if obj != 0 && rz0 > 300.0 && rz0 < (extendedHorizon ? 6400.0 : 3200.0) {
                    let basePos = p00
                    if obj == 0x0B {
                        emitModel3D(modelIdx: ModelId.radarBase.rawValue, rot: nil, pos: basePos,
                                    terrain: terrain, camX: camXf, camY: camYf, camZ: camZf, paletteIdx: palIdx)
                        emitModel3D(modelIdx: ModelId.radarDish.rawValue, rot: radarSpin, pos: basePos + SIMD3<Float>(0, -336, 0),
                                    terrain: terrain, camX: camXf, camY: camYf, camZ: camZf, paletteIdx: palIdx)
                    } else if obj == 0x0C {
                        emitModel3D(modelIdx: ModelId.waterBeast.rawValue, rot: radarSpin, pos: basePos,
                                    terrain: terrain, camX: camXf, camY: camYf, camZ: camZf, paletteIdx: palIdx)
                    } else {
                        let mIdx = assets.sceneryTable[Int(tb & 0x3F)]
                        if mIdx != 0xFF {
                            emitModel3D(modelIdx: Int(mIdx), rot: nil, pos: basePos,
                                        terrain: terrain, camX: camXf, camY: camYf, camZ: camZf, paletteIdx: palIdx)
                        }
                    }
                }
            }
        }

        // Player Lander (smoothly interpolated 60/120 Hz!)
        if !game.landerDead {
            let lx = lerpWrap16(game.prevLanderX, game.landerX, a)
            let ly = lerpWrap16(game.prevLanderY, game.landerY, a)
            let lz = lerpWrap16(game.prevLanderZ, game.landerZ, a)
            let relL = worldToCam(wx: lx, wy: ly, wz: lz, camX: camXf, camY: camYf, camZ: camZf)
            let pRad = lerpAngleRad(game.prevLanderPitch, game.landerPitch, a)
            let yRad = lerpAngleRad(game.prevLanderYaw, game.landerYaw, a)
            let rot = Mat3Fixed.fromPitchYawFloat(pRad, yRad)
            emitModel3D(modelIdx: ModelId.lander.rawValue, rot: rot, pos: relL,
                        terrain: terrain, camX: camXf, camY: camYf, camZ: camZf, paletteIdx: palIdx)
        }

        // Enemies & Homing Missiles
        let maxDrawZ: Float = extendedHorizon ? 6800.0 : 3600.0
        for e in game.enemies where e.active {
            guard let mid = e.modelId else { continue }
            let ex = lerpWrap16(e.prevX, e.x, a)
            let ey = lerpWrap16(e.prevY, e.y, a)
            let ez = lerpWrap16(e.prevZ, e.z, a)
            let rel = worldToCam(wx: ex, wy: ey, wz: ez, camX: camXf, camY: camYf, camZ: camZf)
            if rel.z > 200.0 && rel.z < maxDrawZ && abs(rel.x) < maxDrawZ {
                emitModel3D(modelIdx: mid.rawValue, rot: e.modelMat.toFloat3x3(), pos: rel,
                            terrain: terrain, camX: camXf, camY: camYf, camZ: camZf, paletteIdx: palIdx)
            }
        }

        // Particles (3D models + glowing 3D billboards + ground shadows)
        let tumbleRot = game.matTumble.toFloat3x3()
        let wobbleRot = game.matWobble.toFloat3x3()
        for p in game.particles {
            if p.kind == .scorePopup { continue }
            let px = lerpWrap16(p.prevX, p.x, a)
            let py = lerpWrap16(p.prevY, p.y, a)
            let pz = lerpWrap16(p.prevZ, p.z, a)
            let rel = worldToCam(wx: px, wy: py, wz: pz, camX: camXf, camY: camYf, camZ: camZf)
            if rel.z < 140.0 || rel.z > maxDrawZ || abs(rel.x) > maxDrawZ { continue }

            switch p.kind {
            case .virusBomb:
                emitModel3D(modelIdx: ModelId.virusBomb.rawValue, rot: wobbleRot, pos: rel,
                            terrain: terrain, camX: camXf, camY: camYf, camZ: camZf, paletteIdx: palIdx)
            case .debris3D:
                emitModel3D(modelIdx: ModelId.debris.rawValue, rot: tumbleRot, pos: rel,
                            terrain: terrain, camX: camXf, camY: camYf, camZ: camZf, paletteIdx: palIdx)
            case .fishR:
                let mid: ModelId = (game.frame & 1) != 0 ? .fishR0 : .fishR1
                emitModel3D(modelIdx: mid.rawValue, rot: tumbleRot, pos: rel,
                            terrain: terrain, camX: camXf, camY: camYf, camZ: camZf, paletteIdx: palIdx)
            case .fishL:
                let mid: ModelId = (game.frame & 1) != 0 ? .fishL0 : .fishL1
                emitModel3D(modelIdx: mid.rawValue, rot: tumbleRot, pos: rel,
                            terrain: terrain, camX: camXf, camY: camYf, camZ: camZf, paletteIdx: palIdx)
            default:
                let sz: Float = (p.kind == .playerBullet || p.kind == .enemyBullet) ? 14.0 : 12.0
                let col = assets.colorRGBA(p.color, paletteIndex: palIdx)
                emitBillboardQuad(center: rel, halfSize: sz, color: col, into: &vertsOpaque)
                if let gy = p.groundY {
                    let sPos = SIMD3<Float>(rel.x, Float(gy) - camYf - 4.0, rel.z)
                    emitBillboardQuad(center: sPos, halfSize: sz * 0.85, color: SIMD4<Float>(0, 0, 0, 0.72), into: &vertsShadow)
                }
            }
        }

        // Attractor 3D jagged lightning beams
        var bPrng = VirusPrng(s0: UInt32(game.frame) &* 2654435761 &+ 1, s1: 0x1337_BEEF)
        for b in game.beams {
            let p0 = worldToCam(wx: Float(b.x0), wy: Float(b.y0), wz: Float(b.z0), camX: camXf, camY: camYf, camZ: camZf)
            let p4 = worldToCam(wx: Float(b.x1), wy: Float(b.y1), wz: Float(b.z1), camX: camXf, camY: camYf, camZ: camZf)
            var pts = [p0, p0, p0, p0, p4]
            for k in 1...3 {
                let t = Float(k) * 0.25
                let j = SIMD3<Float>(Float(bPrng.nextWord() >> 8), Float(bPrng.nextWord() >> 8), Float(bPrng.nextWord() >> 8))
                pts[k] = simd_mix(p0, p4, SIMD3<Float>(repeating: t)) + j
            }
            for k in 0..<4 {
                emitBeamSegment(a: pts[k], b: pts[k + 1], halfWidth: 10.0, color: SIMD4<Float>(0.9, 0.96, 1.0, 1.0))
            }
        }
    }

    private func worldToCam(wx: Float, wy: Float, wz: Float, camX: Float, camY: Float, camZ: Float) -> SIMD3<Float> {
        var dx = (wx - camX).truncatingRemainder(dividingBy: 65536.0)
        if dx > 32768.0 { dx -= 65536.0 } else if dx < -32768.0 { dx += 65536.0 }
        var dz = (wz - camZ).truncatingRemainder(dividingBy: 65536.0)
        if dz > 32768.0 { dz -= 65536.0 } else if dz < -32768.0 { dz += 65536.0 }
        return SIMD3<Float>(dx, wy - camY, dz + Float(0x0E00))
    }

    private func emitModel3D(
        modelIdx: Int,
        rot: simd_float3x3?,
        pos: SIMD3<Float>,
        terrain: VirusTerrain?,
        camX: Float, camY: Float, camZ: Float,
        paletteIdx: Int
    ) {
        let mesh = assets.models[modelIdx]
        let useRot = mesh.hasRotation && rot != nil
        let doShadow = mesh.castsShadow && terrain != nil

        var worldVerts = [SIMD3<Float>](repeating: .zero, count: mesh.vertices.count)
        var shadVerts = [SIMD3<Float>](repeating: .zero, count: mesh.vertices.count)

        for (vi, v) in mesh.vertices.enumerated() {
            var lv = SIMD3<Float>(Float(v.x), Float(v.y), Float(v.z))
            if useRot, let r = rot { lv = r * lv }
            let wp = pos + lv
            worldVerts[vi] = wp

            if doShadow, let t = terrain {
                let gx = UInt16(truncatingIfNeeded: Int32(floor(wp.x + camX)))
                let gz = UInt16(truncatingIfNeeded: Int32(floor(wp.z + camZ - Float(0x0E00))))
                let gy = useRot ? t.sampleExact(gx, gz).height : t.sampleCached(gx, gz).height
                // Lift shadow slightly (-6 units in Y-down) to avoid Z-fighting with terrain
                shadVerts[vi] = SIMD3<Float>(wp.x, Float(gy) - camY - 6.0, wp.z)
            }
        }

        // Emit shadows
        if doShadow {
            let shadCol = SIMD4<Float>(0, 0, 0, 0.72)
            for f in mesh.faces {
                var drawShad = true
                if useRot, let r = rot {
                    let fn = r * SIMD3<Float>(Float(f.nx), Float(f.ny), Float(f.nz))
                    drawShad = fn.y >= 0
                }
                if drawShad {
                    vertsShadow.append(Vertex3D(pos: shadVerts[f.v0], normal: .zero, color: shadCol))
                    vertsShadow.append(Vertex3D(pos: shadVerts[f.v1], normal: .zero, color: shadCol))
                    vertsShadow.append(Vertex3D(pos: shadVerts[f.v2], normal: .zero, color: shadCol))
                }
            }
        }

        // Emit solid 3D model faces
        for f in mesh.faces {
            var fn = SIMD3<Float>(Float(f.nx), Float(f.ny), Float(f.nz))
            if useRot, let r = rot {
                fn = r * fn
                if simd_dot(fn, pos) > 0 { continue } // Backface cull matching original ($678ba)
            }
            let len = simd_length(fn)
            let norm = len > 0.001 ? fn / len : SIMD3<Float>(0, -1, 0)
            let col = assets.colorRGBA(f.color, paletteIndex: paletteIdx)
            vertsOpaque.append(Vertex3D(pos: worldVerts[f.v0], normal: norm, color: col))
            vertsOpaque.append(Vertex3D(pos: worldVerts[f.v1], normal: norm, color: col))
            vertsOpaque.append(Vertex3D(pos: worldVerts[f.v2], normal: norm, color: col))
        }
    }

    private func emitBillboardQuad(center: SIMD3<Float>, halfSize: Float, color: SIMD4<Float>, into buf: inout [Vertex3D]) {
        let p0 = center + SIMD3<Float>(-halfSize, -halfSize, 0)
        let p1 = center + SIMD3<Float>(halfSize, -halfSize, 0)
        let p2 = center + SIMD3<Float>(halfSize, halfSize, 0)
        let p3 = center + SIMD3<Float>(-halfSize, halfSize, 0)
        buf.append(Vertex3D(pos: p0, normal: .zero, color: color))
        buf.append(Vertex3D(pos: p1, normal: .zero, color: color))
        buf.append(Vertex3D(pos: p2, normal: .zero, color: color))
        buf.append(Vertex3D(pos: p0, normal: .zero, color: color))
        buf.append(Vertex3D(pos: p2, normal: .zero, color: color))
        buf.append(Vertex3D(pos: p3, normal: .zero, color: color))
    }

    private func emitBeamSegment(a: SIMD3<Float>, b: SIMD3<Float>, halfWidth: Float, color: SIMD4<Float>) {
        let dir = b - a
        var perp = SIMD3<Float>(-dir.y, dir.x, 0)
        let l = simd_length(perp)
        perp = l > 0.001 ? (perp / l) * halfWidth : SIMD3<Float>(halfWidth, 0, 0)
        vertsOpaque.append(Vertex3D(pos: a - perp, normal: .zero, color: color))
        vertsOpaque.append(Vertex3D(pos: a + perp, normal: .zero, color: color))
        vertsOpaque.append(Vertex3D(pos: b + perp, normal: .zero, color: color))
        vertsOpaque.append(Vertex3D(pos: a - perp, normal: .zero, color: color))
        vertsOpaque.append(Vertex3D(pos: b + perp, normal: .zero, color: color))
        vertsOpaque.append(Vertex3D(pos: b - perp, normal: .zero, color: color))
    }

    private func flush3DScene(enc: MTLRenderCommandEncoder, uniforms: inout Uniforms3D) {
        if !vertsOpaque.isEmpty {
            enc.setRenderPipelineState(pipeline3DOpaque)
            enc.setDepthStencilState(depthStateOpaque)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms3D>.stride, index: 1)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms3D>.stride, index: 1)
            vertsOpaque.withUnsafeBytes { raw in
                if let buf = device.makeBuffer(bytes: raw.baseAddress!, length: raw.count, options: .storageModeShared) {
                    enc.setVertexBuffer(buf, offset: 0, index: 0)
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertsOpaque.count)
                }
            }
        }
        if !vertsShadow.isEmpty {
            enc.setRenderPipelineState(pipeline3DAlpha)
            enc.setDepthStencilState(depthStateAlpha)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms3D>.stride, index: 1)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms3D>.stride, index: 1)
            vertsShadow.withUnsafeBytes { raw in
                if let buf = device.makeBuffer(bytes: raw.baseAddress!, length: raw.count, options: .storageModeShared) {
                    enc.setVertexBuffer(buf, offset: 0, index: 0)
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertsShadow.count)
                }
            }
        }
    }

    // MARK: - 2D HUD, Radar & Bitmap Font Overlay (Virtual 320x200 Coordinates)

    private func toNdc(_ x: Float, _ y: Float) -> SIMD2<Float> {
        SIMD2<Float>((x / 160.0) - 1.0, 1.0 - (y / 100.0))
    }

    private func addRect(_ x: Float, _ y: Float, _ w: Float, _ h: Float, color: SIMD4<Float>) {
        let p0 = toNdc(x, y), p1 = toNdc(x + w, y)
        let p2 = toNdc(x + w, y + h), p3 = toNdc(x, y + h)
        verts2DSolid.append(Vertex2D(pos: p0, uv: .zero, color: color))
        verts2DSolid.append(Vertex2D(pos: p1, uv: .zero, color: color))
        verts2DSolid.append(Vertex2D(pos: p2, uv: .zero, color: color))
        verts2DSolid.append(Vertex2D(pos: p0, uv: .zero, color: color))
        verts2DSolid.append(Vertex2D(pos: p2, uv: .zero, color: color))
        verts2DSolid.append(Vertex2D(pos: p3, uv: .zero, color: color))
    }

    @discardableResult
    private func addGlyph(_ x: Float, _ y: Float, color: SIMD4<Float>, ch: UInt8) -> Float {
        if ch < 0x20 || ch >= 0x20 + 108 { return 5 }
        let idx = Int(ch - 0x20)
        let adv = Float(assets.font[idx * 10 + 9])
        let gx = Float((idx % 16) * 8)
        let gy = Float((idx / 16) * 9)
        let u0 = gx / 128.0, v0 = gy / 72.0
        let u1 = (gx + 8.0) / 128.0, v1 = (gy + 9.0) / 72.0
        let p0 = toNdc(x, y), p1 = toNdc(x + 8, y)
        let p2 = toNdc(x + 8, y + 9), p3 = toNdc(x, y + 9)
        verts2DFont.append(Vertex2D(pos: p0, uv: SIMD2<Float>(u0, v0), color: color))
        verts2DFont.append(Vertex2D(pos: p1, uv: SIMD2<Float>(u1, v0), color: color))
        verts2DFont.append(Vertex2D(pos: p2, uv: SIMD2<Float>(u1, v1), color: color))
        verts2DFont.append(Vertex2D(pos: p0, uv: SIMD2<Float>(u0, v0), color: color))
        verts2DFont.append(Vertex2D(pos: p2, uv: SIMD2<Float>(u1, v1), color: color))
        verts2DFont.append(Vertex2D(pos: p3, uv: SIMD2<Float>(u0, v1), color: color))
        return adv
    }

    private func addText(_ x: Float, _ y: Float, color: SIMD4<Float>, text: String) {
        var cx = x
        for b in text.utf8 {
            cx += addGlyph(cx, y, color: color, ch: b)
        }
    }

    private func addHudBar(game: VirusGameEngine, fullWidth: Bool) {
        let x0: Float = fullWidth ? 0 : 64
        let bw: Float = 320 - x0
        addRect(x0, 0, bw, 1, color: assets.colorRGBA(4))
        addRect(x0, 1, bw, 1, color: assets.colorRGBA(14))
        addRect(x0, 2, bw, 12, color: assets.colorRGBA(6))
        addRect(x0, 14, bw, 1, color: assets.colorRGBA(14))
        addRect(x0, 15, bw, 1, color: assets.colorRGBA(4))
        if fullWidth { return }

        addText(80, 0, color: assets.colorRGBA(4), text: "score")
        addText(205, 0, color: assets.colorRGBA(4), text: "wave")
        addText(262, 0, color: assets.colorRGBA(4), text: "hi-score")

        let sc = "\(game.score)"
        addText(max(66, 112 - Float(sc.count) * 8), 7, color: assets.colorRGBA(15), text: sc)
        addText(218, 7, color: assets.colorRGBA(15), text: "\(game.wave + 1)")
        addText(262, 7, color: assets.colorRGBA(15), text: "\(game.highScore)")

        if game.lives > 1 {
            for i in 0..<min(Int(game.lives - 1), 7) {
                _ = addGlyph(Float(172 - i * 8), 3, color: assets.colorRGBA(9), ch: 0x7B)
            }
        }
        for i in 0..<min(Int(game.missiles), 8) {
            _ = addGlyph(Float(200 - i * 8), 3, color: assets.colorRGBA(3), ch: 0x7F)
        }
    }

    private func buildWorldHud(game: VirusGameEngine, alpha: Float, enc: MTLRenderCommandEncoder) {
        // Upload live 64x64 radar map + blips
        let pal = assets.palettesU32[game.paletteIndex == 0 ? 0 : 3]
        for i in 0..<(64 * 64) {
            radarRgba[i] = pal[Int(game.terrain.radarMap[i] & 15)]
        }
        for b in game.blips {
            let rc = VirusTerrain.worldToRadar(b.wx, b.wz)
            if game.terrain.radarMap[rc.y * 64 + rc.x] != 0 {
                let c = pal[Int(b.color & 15)]
                radarRgba[rc.y * 64 + rc.x] = c
                if rc.x + 1 < 64 { radarRgba[rc.y * 64 + rc.x + 1] = c }
            }
        }
        radarRgba.withUnsafeBytes { raw in
            radarTexture.replace(region: MTLRegionMake2D(0, 0, 64, 64), mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: 64 * 4)
        }
        drawTexturedRect(enc: enc, texture: radarTexture, x: 0, y: 0, w: 64, h: 64, tint: SIMD4<Float>(1, 1, 1, 1))

        addHudBar(game: game, fullWidth: false)

        // Fuel bar (orange)
        var showFuel = game.fuel > 0
        if game.landerAirborne && game.fuel <= 0x02AA {
            showFuel = game.fuel < 0x0155 ? (game.frame & 2) == 0 : (game.frame & 4) == 0
        }
        if showFuel {
            addRect(64, 17, Float(game.fuel >> 4), 2, color: assets.colorRGBA(11))
        }
        // Altitude bar (green)
        let altRaw = (Int32(VirusTerrain.seaLevel) - Int32(game.landerY)) >> 7
        if altRaw >= 0 {
            addRect(64, 20, Float(min(altRaw, 250)), 2, color: assets.colorRGBA(2))
        }

        // Floating 3D score popups
        let a = game.paused ? 1.0 : alpha
        let camXf = lerpWrap16(game.prevCamX, game.camX, a)
        let camYf = lerpWrap16(game.prevCamY, game.camY, a)
        let camZf = lerpWrap16(game.prevCamZ, game.camZ, a)
        for p in game.particles where p.kind == .scorePopup {
            let rel = worldToCam(wx: Float(p.x), wy: Float(p.y), wz: Float(p.z), camX: camXf, camY: camYf, camZ: camZf)
            if rel.z > 200 && rel.z < 5000 {
                let sx = (rel.x * 256.0) / rel.z + 160.0
                let sy = (rel.y * 256.0) / rel.z + 86.0
                addText(sx, sy, color: assets.colorRGBA(15), text: "\(p.value)")
            }
        }

        // Mode banners
        if game.paused {
            addRect(114, 86, 92, 22, color: SIMD4<Float>(0, 0, 0, 0.72))
            addText(134, 92, color: assets.colorRGBA(15), text: "PAUSED")
        } else if game.mode == .waveClear {
            addRect(68, 66, 184, 110, color: SIMD4<Float>(0, 0, 0, 0.78))
            addText(84, 74, color: assets.colorRGBA(15), text: "Attack Wave \(game.wave) Completed")
            addText(88, 98, color: assets.colorRGBA(3), text: "Infected:   \(game.tallyInfected)")
            addText(88, 112, color: assets.colorRGBA(2), text: "Uninfected: \(game.tallyUninfected)")
            addText(88, 132, color: assets.colorRGBA(7), text: "Bonus:      \(game.tallyBonus)")
            if game.tallyRemaining <= 0 {
                addText(76, 158, color: assets.colorRGBA(15), text: "<Press SPACE or CLICK>")
            }
        } else if game.mode == .gameOver || (game.mode == .dying && game.lives <= 1 && game.modeTimer >= 16) {
            addRect(108, 88, 104, 24, color: SIMD4<Float>(0, 0, 0, 0.72))
            addText(128, 96, color: assets.colorRGBA(15), text: "GAME OVER")
            if game.mode == .gameOver {
                addText(76, 174, color: assets.colorRGBA(15), text: "<Press SPACE or CLICK>")
            }
        } else if game.demoMode {
            addText(114, 188, color: assets.colorRGBA(7), text: "DEMO - CLICK TO PLAY")
        }
    }

    private func drawTexturedFullscreen(enc: MTLRenderCommandEncoder, texture: MTLTexture, tint: SIMD4<Float>, aspect: Float) {
        // Maintain crisp 4:3 aspect letterboxing for the original 320x200 title art
        let targetAspect: Float = 4.0 / 3.0
        var sx: Float = 1.0, sy: Float = 1.0
        if aspect > targetAspect { sx = targetAspect / aspect } else { sy = aspect / targetAspect }
        let quad: [Vertex2D] = [
            Vertex2D(pos: SIMD2<Float>(-sx, sy), uv: SIMD2<Float>(0, 0), color: tint),
            Vertex2D(pos: SIMD2<Float>(sx, sy), uv: SIMD2<Float>(1, 0), color: tint),
            Vertex2D(pos: SIMD2<Float>(sx, -sy), uv: SIMD2<Float>(1, 1), color: tint),
            Vertex2D(pos: SIMD2<Float>(-sx, sy), uv: SIMD2<Float>(0, 0), color: tint),
            Vertex2D(pos: SIMD2<Float>(sx, -sy), uv: SIMD2<Float>(1, 1), color: tint),
            Vertex2D(pos: SIMD2<Float>(-sx, -sy), uv: SIMD2<Float>(0, 1), color: tint),
        ]
        enc.setRenderPipelineState(pipeline2DTex)
        enc.setDepthStencilState(depthState2D)
        enc.setFragmentTexture(texture, index: 0)
        enc.setVertexBytes(quad, length: MemoryLayout<Vertex2D>.stride * quad.count, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
    }

    private func drawTexturedRect(enc: MTLRenderCommandEncoder, texture: MTLTexture, x: Float, y: Float, w: Float, h: Float, tint: SIMD4<Float>) {
        let p0 = toNdc(x, y), p1 = toNdc(x + w, y)
        let p2 = toNdc(x + w, y + h), p3 = toNdc(x, y + h)
        let quad: [Vertex2D] = [
            Vertex2D(pos: p0, uv: SIMD2<Float>(0, 0), color: tint),
            Vertex2D(pos: p1, uv: SIMD2<Float>(1, 0), color: tint),
            Vertex2D(pos: p2, uv: SIMD2<Float>(1, 1), color: tint),
            Vertex2D(pos: p0, uv: SIMD2<Float>(0, 0), color: tint),
            Vertex2D(pos: p2, uv: SIMD2<Float>(1, 1), color: tint),
            Vertex2D(pos: p3, uv: SIMD2<Float>(0, 1), color: tint),
        ]
        enc.setRenderPipelineState(pipeline2DTex)
        enc.setDepthStencilState(depthState2D)
        enc.setFragmentTexture(texture, index: 0)
        enc.setVertexBytes(quad, length: MemoryLayout<Vertex2D>.stride * quad.count, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
    }

    private func flush2DOverlay(enc: MTLRenderCommandEncoder) {
        if !verts2DSolid.isEmpty {
            enc.setRenderPipelineState(pipeline2DSolid)
            enc.setDepthStencilState(depthState2D)
            verts2DSolid.withUnsafeBytes { raw in
                if let buf = device.makeBuffer(bytes: raw.baseAddress!, length: raw.count, options: .storageModeShared) {
                    enc.setVertexBuffer(buf, offset: 0, index: 0)
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: verts2DSolid.count)
                }
            }
        }
        if !verts2DFont.isEmpty {
            enc.setRenderPipelineState(pipeline2DTex)
            enc.setDepthStencilState(depthState2D)
            enc.setFragmentTexture(fontTexture, index: 0)
            verts2DFont.withUnsafeBytes { raw in
                if let buf = device.makeBuffer(bytes: raw.baseAddress!, length: raw.count, options: .storageModeShared) {
                    enc.setVertexBuffer(buf, offset: 0, index: 0)
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: verts2DFont.count)
                }
            }
        }
    }
}
