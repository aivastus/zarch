import Foundation
import Metal
import MetalKit
import simd

struct Vertex3D {
    var pos: SIMD3<Float>
    var normal: SIMD3<Float>
    var color: SIMD4<Float>
}

struct ParticleVertexHD {
    var pos: SIMD3<Float>
    var uv: SIMD2<Float>
    var color: SIMD4<Float>
    var flags: SIMD2<Float> // x = glowSharpness (higher = tighter hot core), y = softSmoke (0 or 1)
}

struct Vertex2D {
    var pos: SIMD2<Float>
    var uv: SIMD2<Float>
    var color: SIMD4<Float>
}

struct Uniforms3D {
    var viewProj: simd_float4x4
    var lightViewProj: simd_float4x4
    var sunDir: SIMD4<Float>
    var fogColor: SIMD4<Float>
    var fogParams: SIMD4<Float>     // x=start, y=end, z=lightingMix (0=flat, 1=lit), w=time
    var thrusterPos: SIMD4<Float>   // xyz = camera-space pos, w = intensity (0..1)
    var thrusterCol: SIMD4<Float>   // rgb = warm orange-white, w = radius
    var flashPos: SIMD4<Float>      // xyz = camera-space pos, w = intensity (0..1)
    var flashCol: SIMD4<Float>      // rgb = explosion amber, w = radius
    var terrainInfo: SIMD4<Float>   // x = centerTx, y = centerTz, z = fracX, w = fracZ
    var cameraInfo: SIMD4<Float>    // x = camY, y = padLimitTiles (9 or 10), z = aspect, w = paletteDim (1.0 or 0.7)
    var shadowParams: SIMD4<Float>  // x = enabled (0/1), y = invShadowRes (1/2048), z = pcfRadiusTexels, w = shadowStrength
}

private let metalShaderSource = """
#include <metal_stdlib>
using namespace metal;

struct Vertex3D {
    float3 pos;
    float3 normal;
    float4 color;
};

struct HdTerrainGridVertex {
    float2 tileOffset;
    float2 lodInfo;
};

struct HdModelVertex {
    float3 pos;
    float3 normal;
    float4 color;     // rgb = base color, a = AO
    float4 matParams; // x = metallic, y = roughness, z = emissive, w = windSwayWeight (0..1)
};

struct HdModelInstance {
    float4x4 modelMatrix;
    float4x4 normalMatrix;
    float4 tintAndFlags;
    float4 windParams; // x = worldPhase, y = windAmplitude
};

struct RibbonVertexHD {
    float3 pos;
    float2 uv;    // x = age (0=head, 1=tail), y = across (-1..+1)
    float4 color; // rgb = tint, a = HDR radiance gain
};

struct ParticleVertexHD {
    float3 pos;
    float2 uv;
    float4 color;
    float2 flags;
};

struct Uniforms3D {
    float4x4 viewProj;
    float4x4 lightViewProj;
    float4 sunDir;
    float4 fogColor;
    float4 fogParams;
    float4 thrusterPos;
    float4 thrusterCol;
    float4 flashPos;
    float4 flashCol;
    float4 terrainInfo;
    float4 cameraInfo;
    float4 shadowParams;
};

// ============================================================================
// Utility Noise & Atmosphere Helpers
// ============================================================================

inline float hash21(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

// Jimenez SIGGRAPH 2014 Interleaved Gradient Noise (fast low-discrepancy per-pixel rotation)
inline float interleavedGradientNoise(float2 pos) {
    float3 magic = float3(0.06711056, 0.00583715, 52.9829189);
    return fract(magic.z * fract(dot(pos, magic.xy)));
}

// 16-tap Poisson Disk PCF Soft Shadow sampling with per-pixel IGN rotation & normal-offset bias
inline float sampleShadowPCF(
    depth2d<float> shadowMap,
    float4x4 lightVP,
    float3 camPos,
    float3 N,
    float3 L,
    float2 fragXY,
    float4 shadowParams
) {
    if (shadowParams.x < 0.5) return 1.0;

    // Slope-scaled normal offset eliminates self-shadowing acne while keeping crisp contact shadows
    float ndl = max(dot(N, L), 0.0);
    float normalBias = mix(34.0, 12.0, ndl);
    float4 lClip = lightVP * float4(camPos + N * normalBias, 1.0);
    float3 lNdc = lClip.xyz / max(lClip.w, 1e-5);

    float2 uv = float2(lNdc.x * 0.5 + 0.5, 0.5 - lNdc.y * 0.5);
    float z = lNdc.z;

    if (uv.x <= 0.01 || uv.x >= 0.99 || uv.y <= 0.01 || uv.y >= 0.99 || z <= 0.0 || z >= 1.0) {
        return 1.0;
    }

    // Smooth fadeout along the outer 8% of the shadow frustum (no hard square edge!)
    float edgeDist = min(min(uv.x, 1.0 - uv.x), min(uv.y, 1.0 - uv.y));
    float edgeFade = smoothstep(0.01, 0.09, edgeDist);

    constexpr sampler shadowSamp(coord::normalized, filter::linear, address::clamp_to_edge, compare_func::less_equal);

    // 16-tap Poisson Disk offsets
    const float2 poisson16[16] = {
        float2(-0.94201624, -0.39906216), float2( 0.94558609, -0.76890725),
        float2(-0.09418410, -0.92938870), float2( 0.34495938,  0.29387760),
        float2(-0.91588581,  0.45771432), float2(-0.81544232, -0.87912464),
        float2(-0.38277543,  0.27676845), float2( 0.97484398,  0.75648379),
        float2( 0.44323325, -0.97511554), float2( 0.53742981, -0.47373420),
        float2(-0.26496911, -0.41893023), float2( 0.79197514,  0.19090188),
        float2(-0.24188840,  0.99706507), float2(-0.81409955,  0.91437590),
        float2( 0.19984126,  0.78641367), float2( 0.14383161, -0.14100790)
    };

    float angle = interleavedGradientNoise(fragXY) * 6.2831853;
    float s = sin(angle), c = cos(angle);
    float2x2 rot = float2x2(float2(c, s), float2(-s, c));
    float radius = shadowParams.y * shadowParams.z;
    float depthBias = mix(0.0018, 0.0005, ndl);

    float lit = 0.0;
    for (int i = 0; i < 16; i++) {
        float2 off = (rot * poisson16[i]) * radius;
        lit += shadowMap.sample_compare(shadowSamp, uv + off, z - depthBias);
    }
    lit *= (1.0 / 16.0);

    float shadowFactor = mix(1.0 - shadowParams.w, 1.0, lit);
    return mix(1.0, shadowFactor, edgeFade);
}

inline float noise2D(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    float a = hash21(i);
    float b = hash21(i + float2(1.0, 0.0));
    float c = hash21(i + float2(0.0, 1.0));
    float d = hash21(i + float2(1.0, 1.0));
    return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

inline float fbm2(float2 p) {
    float v = 0.0;
    v += 0.60 * noise2D(p);
    v += 0.30 * noise2D(p * 2.13 + float2(7.3, 2.9));
    v += 0.10 * noise2D(p * 4.41 + float2(1.7, 9.2));
    return v;
}

inline float3 computePointLight(float3 worldCamPos, float3 N, float3 V, float3 lightPos, float3 lightCol, float intensity, float radius, float roughness) {
    if (intensity <= 0.001) return float3(0.0);
    float3 toL = lightPos - worldCamPos;
    float dist = length(toL);
    if (dist > radius) return float3(0.0);
    float3 L = toL / max(dist, 0.001);
    float atten = 1.0 - clamp(dist / radius, 0.0, 1.0);
    atten = atten * atten * intensity;
    float ndl = max(dot(N, L), 0.0);
    float3 H = normalize(L + V);
    float specPow = mix(10.0, 64.0, 1.0 - roughness);
    float spec = pow(max(dot(N, H), 0.0), specPow) * 0.45;
    return lightCol * (ndl + spec) * atten;
}

// ============================================================================
// 1. SIGGRAPH #3: Physically-Based Rayleigh + Mie Atmosphere & Exponential Height Fog
//    (Bruneton & Neyret 2008 / Hillaire SIGGRAPH 2020)
// ============================================================================

inline float henyeyGreenstein(float cosTheta, float g) {
    float g2 = g * g;
    float denom = max(1.0 + g2 - 2.0 * g * cosTheta, 0.04);
    return (1.0 - g2) / (4.0 * 3.14159265 * pow(denom, 1.5));
}

inline float3 evaluateAtmosphere(float3 rayDir, float3 sunDir) {
    // Virus Y points DOWN -> smooth altitude across planetary horizon (no sharp horizontal crease on menu screen)
    float below = max(rayDir.y, 0.0);
    float smoothAlt = sqrt(rayDir.y * rayDir.y + 0.0020);
    // Chapman-like optical airmass: dense twilight glow near horizon, cosmic deep indigo at zenith
    float airmass = 1.0 / (smoothAlt + 0.085);

    // Wavelength-dependent Rayleigh scattering (lambda^-4 -> rich twilight sapphire / deep indigo)
    float3 betaR = float3(0.038, 0.095, 0.245);
    float3 zenithDeep = float3(0.006, 0.011, 0.036);
    float3 rayleigh = zenithDeep + betaR * (1.0 - exp(-0.15 * airmass));

    // Twilight Mie forward scattering (Henyey-Greenstein) — warm amber-rose dusk glow without blowing out!
    float3 mieSun = normalize(float3(sunDir.x * 0.95, -0.055, 0.82));
    float cosTheta = dot(rayDir, mieSun);
    float miePhase = henyeyGreenstein(cosTheta, 0.68);
    float3 mieGlow = float3(0.95, 0.42, 0.22) * miePhase * exp(-smoothAlt * 5.8) * 0.44;

    // Subtle warm violet-rose twilight belt right along the planetary limb
    float limb = exp(-smoothAlt * 14.0);
    float3 limbTint = float3(0.085, 0.058, 0.115) * limb;

    float3 col = rayleigh + mieGlow + limbTint;
    return mix(col, zenithDeep * 1.25, smoothstep(0.0, 0.36, below));
}

inline float3 applyAerialPerspective(
    float3 lit,
    float3 camPos,
    float worldElev,
    float camY,
    float3 sunDir,
    float4 fogParams,
    float dim
) {
    float dist = length(camPos);
    float3 rayDir = camPos / max(dist, 1.0);
    // Match exact horizon scatter color so distant terrain melts invisibly into the sky dome
    float3 horizRay = normalize(float3(rayDir.x, min(rayDir.y, -0.008), rayDir.z));
    float3 atmosCol = evaluateAtmosphere(horizRay, sunDir) * dim;

    // 1. Exponential Height-Based Valley Mist (delicate twilight haze over low bays; crisp peaks!)
    float camElev = max(0.0, 1376.0 - camY);
    float fragElev = max(0.0, worldElev);
    const float hFalloff = 0.0095;
    float heightDensity = 0.5 * (exp(-camElev * hFalloff) + exp(-fragElev * hFalloff));
    float valleyBoost = smoothstep(220.0, 0.0, fragElev);
    float distRamp = smoothstep(2000.0, 8600.0, dist);
    float valleyMist = clamp(heightDensity * (0.40 + 0.60 * valleyBoost) * distRamp * 0.34, 0.0, 0.40);

    // 2. Far-distance aerial perspective transmittance
    float farF = clamp((dist - fogParams.x) / max(fogParams.y - fogParams.x, 1.0), 0.0, 1.0);
    float totalFog = clamp(1.0 - (1.0 - valleyMist) * (1.0 - farF * farF), 0.0, 1.0);

    // Subtle warm Mie in-scattering when looking toward the twilight sun azimuth
    float3 mieSun = normalize(float3(sunDir.x * 0.95, -0.055, 0.82));
    float sunInScatter = pow(max(dot(rayDir, mieSun), 0.0), 6.0);
    float3 mistCol = atmosCol + float3(0.14, 0.07, 0.04) * sunInScatter * valleyMist * dim;

    return mix(lit, mistCol, totalFog);
}

struct OutSky {
    float4 pos [[position]];
    float2 ndc;
};

vertex OutSky vertex_sky_hd(uint vid [[vertex_id]]) {
    float2 pts[3] = { float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0) };
    OutSky out;
    out.pos = float4(pts[vid], 0.9999, 1.0);
    out.ndc = pts[vid];
    return out;
}

fragment float4 fragment_sky_hd(OutSky in [[stage_in]],
                                constant Uniforms3D& u [[buffer(1)]]) {
    float aspect = max(u.cameraInfo.z, 0.5);
    float t = u.fogParams.w;
    float skyScroll = u.sunDir.w;

    // Reconstruct exact 3D camera view ray matching makeVirusProjection (fy=2.56, cy=0.14, Y-down)
    float fy = 2.56;
    float fx = fy / aspect;
    float3 rayDir = normalize(float3(in.ndc.x / fx, -(in.ndc.y - 0.14) / fy, 1.0));
    float upness = max(-rayDir.y, 0.0);

    // Physically-based Rayleigh + Mie atmospheric scattering
    float3 sky = evaluateAtmosphere(rayDir, u.sunDir.xyz);

    // Subtle high-altitude backlit twilight cirrus clouds (projected onto curved upper-atmosphere plane)
    if (upness > 0.015) {
        float2 cloudUV = rayDir.xz / (upness + 0.12) * 0.55;
        cloudUV.x += skyScroll * 0.0045 + t * 0.004;
        cloudUV.y += t * 0.0018;
        float c1 = fbm2(cloudUV * 2.2);
        float c2 = fbm2(cloudUV * 4.7 + float2(c1 * 1.4, -c1 * 0.9));
        float wisps = smoothstep(0.46, 0.78, c1 * 0.65 + c2 * 0.35);
        // Fade wisps gently near horizon and overhead so sky remains clean & open
        float wMask = wisps * smoothstep(0.015, 0.14, upness) * smoothstep(0.55, 0.12, upness);
        float3 mieSun = normalize(float3(u.sunDir.x * 0.95, -0.055, 0.82));
        float sunEdge = pow(max(dot(rayDir, mieSun), 0.0), 3.0);
        float3 cloudCol = mix(float3(0.09, 0.13, 0.26), float3(0.46, 0.28, 0.22), sunEdge * 0.85);
        sky = mix(sky, sky + cloudCol * 0.55, wMask * 0.65);
    }

    // Crisp multi-layer twinkling procedural starfield attenuated realistically by horizon airmass
    float starVis = smoothstep(0.03, 0.20, upness);
    if (starVis > 0.01) {
        float camScroll = skyScroll * 0.015;
        for (int layer = 0; layer < 2; layer++) {
            float scale = (layer == 0) ? 46.0 : 92.0;
            float2 sc = float2((in.ndc.x * aspect + camScroll * (layer == 0 ? 0.35 : 0.18)) * scale, in.ndc.y * scale);
            float2 cell = floor(sc);
            float2 f = fract(sc) - 0.5;
            float rnd = hash21(cell + float2(layer * 31.7, 17.3));
            if (rnd > (layer == 0 ? 0.968 : 0.978)) {
                float2 jitter = (float2(hash21(cell * 1.7 + 3.1), hash21(cell * 2.3 + 9.4)) - 0.5) * 0.65;
                float d = length(f - jitter);
                float twinkle = 0.72 + 0.28 * sin(t * (2.5 + rnd * 5.0) + rnd * 62.8);
                float core = smoothstep(layer == 0 ? 0.11 : 0.08, 0.0, d) * twinkle;
                float3 starTint = mix(float3(0.75, 0.88, 1.0), float3(1.0, 0.92, 0.76), fract(rnd * 37.0));
                sky += starTint * core * starVis * (layer == 0 ? 1.15 : 0.80);
            }
        }
    }

    sky *= u.cameraInfo.w;
    return float4(max(sky, 0.0), 1.0);
}

// ============================================================================
// 2. 2026 HD High-Polygon Catmull-Rom GPU Terrain + Animated PBR Water & Virus Veins
// ============================================================================

// Uniform C2 Cubic B-Spline (strictly convex-hull weights -> ZERO Catmull-Rom overshoot, ZERO floating sand dots, naturally rounded lakes!)
inline float cubicBSpline(float p0, float p1, float p2, float p3, float t) {
    float t2 = t * t;
    float t3 = t2 * t;
    float omt = 1.0 - t;
    float w0 = (omt * omt * omt) * (1.0 / 6.0);
    float w1 = (3.0 * t3 - 6.0 * t2 + 4.0) * (1.0 / 6.0);
    float w2 = (-3.0 * t3 + 3.0 * t2 + 3.0 * t + 1.0) * (1.0 / 6.0);
    float w3 = t3 * (1.0 / 6.0);
    return p0 * w0 + p1 * w1 + p2 * w2 + p3 * w3;
}

inline float2 sampleHeightPairRaw(texture2d<float> hTex, int tx, int tz) {
    uint2 coord = uint2(uint(tx) & 255u, uint(tz) & 255u);
    return hTex.read(coord).rg;
}

inline float2 sampleHeightBicubicPair(texture2d<float> hTex, float tileX, float tileZ, float padLimit) {
    float wxWrap = fmod(fmod(tileX, 256.0) + 256.0, 256.0);
    float wzWrap = fmod(fmod(tileZ, 256.0) + 256.0, 256.0);
    float padMax = padLimit - 1.0;
    if (wxWrap >= 0.0 && wxWrap <= padMax && wzWrap >= 0.0 && wzWrap <= padMax) {
        return float2(1056.0, 1056.0);
    }

    int ix = int(floor(tileX));
    int iz = int(floor(tileZ));
    float fx = tileX - float(ix);
    float fz = tileZ - float(iz);

    float rowB[4];
    for (int j = -1; j <= 2; j++) {
        float b0 = sampleHeightPairRaw(hTex, ix - 1, iz + j).y;
        float b1 = sampleHeightPairRaw(hTex, ix + 0, iz + j).y;
        float b2 = sampleHeightPairRaw(hTex, ix + 1, iz + j).y;
        float b3 = sampleHeightPairRaw(hTex, ix + 2, iz + j).y;
        rowB[j + 1] = cubicBSpline(b0, b1, b2, b3, fx);
    }
    float bathy = cubicBSpline(rowB[0], rowB[1], rowB[2], rowB[3], fz);
    // Clamp AFTER smooth C2 B-spline interpolation -> razor-clean shorelines with ZERO overshoot!
    float h = min(bathy, 1376.0);
    return float2(h, bathy);
}

inline float sampleHeightBicubic(texture2d<float> hTex, float tileX, float tileZ, float padLimit) {
    return sampleHeightBicubicPair(hTex, tileX, tileZ, padLimit).x;
}

// 7-Octave Directional Gerstner/Trochoidal Wave Spectrum with Analytical Derivatives (GTA VI-grade crisp ripples!)
// Returns float4(dxSlope, dzSlope, waveHeight, foamCrest)
inline float4 evaluateOceanWaves(float2 worldXZ, float t, float depthDamp) {
    // 7 non-harmonic directions & wavelengths so water never tiles visibly
    const float2 dirs[7] = {
        float2( 0.86,  0.51),
        float2(-0.62,  0.78),
        float2( 0.24, -0.97),
        float2(-0.92, -0.39),
        float2( 0.71, -0.70),
        float2(-0.35,  0.94),
        float2( 0.96, -0.28)
    };
    const float freqs[7]  = { 0.0115, 0.0175, 0.0290, 0.0480, 0.0820, 0.1420, 0.2450 };
    const float amps[7]   = { 3.60,   2.40,   1.35,   0.72,   0.38,   0.20,   0.11   };
    const float speeds[7] = { 2.05,   2.35,   2.80,   3.40,   4.10,   4.95,   5.80   };
    const float steep[7]  = { 0.036,  0.032,  0.028,  0.026,  0.024,  0.022,  0.018  };

    float h = 0.0;
    float gx = 0.0;
    float gz = 0.0;
    float crest = 0.0;
    for (int i = 0; i < 7; i++) {
        float atten = (i < 3) ? depthDamp : mix(0.32, 1.0, depthDamp);
        float ph = dot(worldXZ, dirs[i]) * freqs[i] + t * speeds[i];
        // Slight wave sharpening (trochoidal peaks, wider troughs)
        float s = sin(ph);
        float c = cos(ph);
        float sharp = 0.5 + 0.5 * s;
        float wH = (s + 0.22 * (sharp * sharp - 0.35)) * amps[i] * atten;
        float dPh = (c + 0.22 * sharp * c) * steep[i] * atten;
        h += wH;
        gx += dirs[i].x * dPh;
        gz += dirs[i].y * dPh;
        if (i < 4) crest += max(0.0, s) * atten * 0.28;
    }
    return float4(gx, gz, h, clamp(crest, 0.0, 1.0));
}

// Animated Cellular Voronoi Ridge Caustics (F2 - F1 thin luminous optical filaments!)
inline float voronoiCaustic(float2 p, float t) {
    float2 n = floor(p);
    float2 f = fract(p);
    float d1 = 8.0;
    float d2 = 8.0;
    for (int j = -1; j <= 1; j++) {
        for (int i = -1; i <= 1; i++) {
            float2 g = float2(float(i), float(j));
            float h = hash21(n + g);
            float2 o = 0.5 + 0.42 * sin(t * 1.35 + 6.2831 * float2(h, fract(h * 17.3)));
            float2 r = g + o - f;
            float d = length(r);
            if (d < d1) {
                d2 = d1;
                d1 = d;
            } else if (d < d2) {
                d2 = d;
            }
        }
    }
    // Sharp bright caustic web along Voronoi ridges where F2 - F1 -> 0
    float edge = d2 - d1;
    return exp(-edge * 12.5);
}

struct OutTerrainHD {
    float4 pos [[position]];
    float3 camPos;
    float3 normal;
    float2 worldTile;
    float worldHeight;
    float waterDepth;
    float padMask;
};

vertex OutTerrainHD vertex_terrain_hd(
    const device HdTerrainGridVertex* verts [[buffer(0)]],
    constant Uniforms3D& u [[buffer(1)]],
    texture2d<float> heightTex [[texture(0)]],
    uint vid [[vertex_id]]
) {
    HdTerrainGridVertex v = verts[vid];
    float centerTx = u.terrainInfo.x;
    float centerTz = u.terrainInfo.y;
    float fracX = u.terrainInfo.z;
    float fracZ = u.terrainInfo.w;
    float camY = u.cameraInfo.x;
    float padLimit = u.cameraInfo.y;
    float t = u.fogParams.w;

    float tileX = centerTx + v.tileOffset.x;
    float tileZ = centerTz + v.tileOffset.y;

    float2 hb = sampleHeightBicubicPair(heightTex, tileX, tileZ, padLimit);
    float h = hb.x;
    float waterDepth = max(0.0, hb.y - 1376.0);

    // Smooth continuous analytical-style gradient normal from bicubic heightfield
    float eps = 0.22;
    float hL = sampleHeightBicubic(heightTex, tileX - eps, tileZ, padLimit);
    float hR = sampleHeightBicubic(heightTex, tileX + eps, tileZ, padLimit);
    float hD = sampleHeightBicubic(heightTex, tileX, tileZ - eps, padLimit);
    float hU = sampleHeightBicubic(heightTex, tileX, tileZ + eps, padLimit);

    float span = 2.0 * eps * 256.0;
    float3 N = normalize(float3(hR - hL, -span, hU - hD));

    // Launchpad flat normal + mask
    float wxWrap = fmod(fmod(tileX, 256.0) + 256.0, 256.0);
    float wzWrap = fmod(fmod(tileZ, 256.0) + 256.0, 256.0);
    float padMax = padLimit - 1.0;
    float padMask = (wxWrap >= -0.02 && wxWrap <= padMax + 0.02 && wzWrap >= -0.02 && wzWrap <= padMax + 0.02) ? 1.0 : 0.0;
    if (padMask > 0.5) {
        N = float3(0.0, -1.0, 0.0);
    } else {
        float padNear = (wxWrap >= -0.35 && wxWrap <= padMax + 0.35 && wzWrap >= -0.35 && wzWrap <= padMax + 0.35) ? 1.0 : 0.0;
        if (padNear > 0.5) {
            N = normalize(mix(N, float3(0.0, -0.82, -0.57), 0.55));
        }
    }

    // Multi-directional Gerstner swell displacement (damped gently right at shoreline so beach meets seamlessly!)
    float finalH = h;
    if (hb.y > 1375.5 && padMask < 0.5) {
        float wx = tileX * 256.0;
        float wz = tileZ * 256.0;
        float depthDamp = smoothstep(0.0, 32.0, waterDepth);
        float4 wv = evaluateOceanWaves(float2(wx, wz), t, depthDamp);
        finalH = 1376.0 + wv.z;
    }

    float rx = v.tileOffset.x * 256.0 - fracX;
    float rz = v.tileOffset.y * 256.0 - fracZ + 3584.0;
    float3 camPos = float3(rx, finalH - camY, rz);

    OutTerrainHD out;
    out.pos = u.viewProj * float4(camPos, 1.0);
    out.camPos = camPos;
    out.normal = N;
    out.worldTile = float2(tileX, tileZ);
    out.worldHeight = h;
    out.waterDepth = waterDepth;
    out.padMask = padMask;
    return out;
}

vertex float4 vertex_terrain_shadow(
    const device HdTerrainGridVertex* verts [[buffer(0)]],
    constant Uniforms3D& u [[buffer(1)]],
    texture2d<float> heightTex [[texture(0)]],
    uint vid [[vertex_id]]
) {
    HdTerrainGridVertex v = verts[vid];
    float tileX = u.terrainInfo.x + v.tileOffset.x;
    float tileZ = u.terrainInfo.y + v.tileOffset.y;
    float h = sampleHeightBicubic(heightTex, tileX, tileZ, u.cameraInfo.y);
    float rx = v.tileOffset.x * 256.0 - u.terrainInfo.z;
    float rz = v.tileOffset.y * 256.0 - u.terrainInfo.w + 3584.0;
    float3 camPos = float3(rx, h - u.cameraInfo.x, rz);
    return u.lightViewProj * float4(camPos, 1.0);
}

fragment float4 fragment_terrain_hd(
    OutTerrainHD in [[stage_in]],
    constant Uniforms3D& u [[buffer(1)]],
    texture2d<float> metaTex [[texture(0)]],
    texture2d<float> padTex [[texture(1)]],
    depth2d<float> shadowMap [[texture(2)]],
    texture2d<float> heightTex [[texture(3)]]
) {
    constexpr sampler wrapLin(mag_filter::linear, min_filter::linear, address::repeat);
    constexpr sampler wrapNear(mag_filter::nearest, min_filter::nearest, address::repeat);

    float t = u.fogParams.w;
    float2 uvWorld = in.worldTile / 256.0;
    float4 metaLin = metaTex.sample(wrapLin, uvWorld);
    float4 metaNear = metaTex.sample(wrapNear, uvWorld);

    float3 N = normalize(in.normal);
    float3 V = normalize(-in.camPos);
    float3 L = normalize(u.sunDir.xyz);
    float3 H = normalize(L + V);

    float wx = in.worldTile.x * 256.0;
    float wz = in.worldTile.y * 256.0;

    // Evaluate exact per-fragment C2 B-spline bathymetry + gentle organic coastal micro-contour
    // -> eliminates ALL polygonal triangle edges & stair-steps along lakes and riverbanks!
    bool isPad = (in.padMask > 0.5);
    float padLimit = u.cameraInfo.y;
    float2 hbFrag = isPad ? float2(1056.0, 1056.0) : sampleHeightBicubicPair(heightTex, in.worldTile.x, in.worldTile.y, padLimit);
    float coastWarp = isPad ? 0.0 : (fbm2(in.worldTile * 2.6) - 0.5) * 9.0;
    float exactBathy = hbFrag.y + coastWarp;
    float elev = 1376.0 - min(exactBathy, 1376.0);
    float fragDepth = max(0.0, exactBathy - 1376.0);

    float3 albedo = float3(0.25, 0.55, 0.18);
    float roughness = 0.72;
    float metallic = 0.02;
    float3 emissive = float3(0.0);
    float3 sunOnlyEmissive = float3(0.0);

    bool isWater = (!isPad && fragDepth > 0.05);

    if (isPad) {
        // High-res concrete launchpad with crisp "H" markings & micro-tarmac grain
        float2 padTile = fmod(fmod(in.worldTile, 256.0) + 256.0, 256.0);
        float4 padCol = padTex.sample(wrapNear, (padTile + 0.001) / 16.0);
        float grain = (fbm2(in.worldTile * 14.0) - 0.5) * 0.08;
        // Subtle expansion-joint tile grid seams
        float2 tileFrac = abs(fract(padTile) - 0.5);
        float seam = smoothstep(0.475, 0.50, max(tileFrac.x, tileFrac.y));
        albedo = clamp(padCol.rgb * (1.0 - seam * 0.22) + grain, 0.0, 1.0);
        // White "H" paint gets slightly glossier sheen
        bool isPaint = (padCol.r > 0.85 && padCol.g > 0.85 && padCol.b > 0.85);
        roughness = isPaint ? 0.38 : 0.62;
        metallic = isPaint ? 0.08 : 0.15;
    } else if (isWater) {
        // GTA VI-Grade Optical Water: 7-Octave Analytical Waves, Snell Seafloor Refraction,
        // Beer-Lambert Absorption, Backlit Emerald SSS, F2-F1 Chromatic Caustics & Bank-Occluded Twilight Reflections!
        float depth = fragDepth;
        float shoreBlend = smoothstep(0.0, 12.0, depth);
        float depthDamp = smoothstep(0.0, 32.0, depth);
        float distFade = exp(-length(in.camPos) * 0.00014);

        // 1. 7-Octave analytical directional wave derivatives + dual-scrolling micro-capillary ripple sheen
        float4 wv = evaluateOceanWaves(float2(wx, wz), t, depthDamp);
        float2 capUV1 = float2(wx, wz) * 0.068 + float2(t * 0.42, -t * 0.31);
        float2 capUV2 = float2(wx * 0.80 - wz * 0.60, wx * 0.60 + wz * 0.80) * 0.115 + float2(-t * 0.55, t * 0.48);
        float c1 = noise2D(capUV1);
        float c1x = noise2D(capUV1 + float2(0.18, 0.0)) - c1;
        float c1z = noise2D(capUV1 + float2(0.0, 0.18)) - c1;
        float c2 = noise2D(capUV2);
        float c2x = noise2D(capUV2 + float2(0.18, 0.0)) - c2;
        float c2z = noise2D(capUV2 + float2(0.0, 0.18)) - c2;
        float capStrength = mix(0.05, 0.14, distFade) * mix(0.40, 1.0, shoreBlend);
        float gx = wv.x + (c1x + c2x * 0.75) * capStrength;
        float gz = wv.y + (c1z + c2z * 0.75) * capStrength;
        N = normalize(float3(gx, -1.0, gz));

        // 2. Physical Snell Refraction into water (IOR 1.333) -> refracted seafloor position!
        float3 refrDir = refract(-V, N, 1.0 / 1.333);
        float rayLen = depth / max(0.32, abs(refrDir.y));
        float2 refrXZ = float2(wx, wz) + refrDir.xz * min(rayLen, 160.0) * 0.42;

        // 3. Textured submerged golden sand + coastal stone pebbles + dual-layer F2-F1 RGB caustics
        float sandMacro = fbm2(refrXZ * 0.0045);
        float pebbleGrain = noise2D(refrXZ * 0.055);
        float3 shallowBed = float3(0.66, 0.57, 0.25) * (0.84 + 0.26 * sandMacro) * (0.90 + 0.18 * pebbleGrain);
        float3 deepBed = float3(0.18, 0.26, 0.22) * (0.85 + 0.25 * sandMacro);
        float3 seafloorCol = mix(shallowBed, deepBed, smoothstep(14.0, 88.0, depth));

        float causticMask = exp(-depth * 0.017) * smoothstep(0.6, 11.0, depth) * (0.45 + 0.55 * distFade);
        float2 caustUV1 = refrXZ * 0.028 + N.xz * 1.35;
        float2 caustUV2 = float2(refrXZ.x * 0.82 - refrXZ.y * 0.57, refrXZ.x * 0.57 + refrXZ.y * 0.82) * 0.020 - N.xz * 1.05;
        float cR = voronoiCaustic(caustUV1 + float2(0.042, 0.0), t) * 0.68 + voronoiCaustic(caustUV2 + float2(0.025, 0.0), -t * 0.85) * 0.48;
        float cG = voronoiCaustic(caustUV1, t) * 0.68 + voronoiCaustic(caustUV2, -t * 0.85) * 0.48;
        float cB = voronoiCaustic(caustUV1 - float2(0.042, 0.022), t) * 0.68 + voronoiCaustic(caustUV2 - float2(0.025, 0.012), -t * 0.85) * 0.48;
        float3 caustics = float3(cR, cG, cB) * float3(0.72, 0.98, 1.0) * causticMask * 0.92;

        // 4. Physical Beer-Lambert optical path absorption (through refracted rayLen, not just vertical depth!)
        float3 sigma = float3(0.032, 0.0102, 0.0044);
        float3 transmittance = exp(-rayLen * sigma);
        // Crystal aquamarine shallows -> deep emerald-teal -> rich abyssal sapphire
        float3 shallowScatter = float3(0.04, 0.44, 0.54);
        float3 abyssScatter   = float3(0.012, 0.065, 0.175);
        float3 volumeCol = mix(abyssScatter, shallowScatter, exp(-depth * 0.011));
        albedo = volumeCol * (1.0 - transmittance * 0.88) + seafloorCol * transmittance;
        sunOnlyEmissive += caustics * transmittance;

        // 5. Backlit Emerald-Turquoise Wave-Crest Subsurface Scattering (signature GTA VI / tropical ocean look!)
        float sssDir = pow(clamp(dot(V, normalize(-L + N * 0.48)), 0.0, 1.0), 3.0);
        float sssGrazing = pow(1.0 - max(dot(N, V), 0.0), 2.2);
        float sssCrest = clamp(wv.w * 0.75 + 0.25 * max(0.0, wv.z * 0.22), 0.0, 1.0);
        float3 sssCol = float3(0.04, 0.62, 0.56) * (sssDir * 0.55 + sssGrazing * 0.28) * sssCrest * shoreBlend * 0.65;
        sunOnlyEmissive += sssCol;

        // 6. Local Bathymetry Slope -> Cliff-Base Splash Foam & Realistic Bank Reflection Occlusion!
        float bL = sampleHeightBicubicPair(heightTex, in.worldTile.x - 0.18, in.worldTile.y, padLimit).y;
        float bR = sampleHeightBicubicPair(heightTex, in.worldTile.x + 0.18, in.worldTile.y, padLimit).y;
        float bD = sampleHeightBicubicPair(heightTex, in.worldTile.x, in.worldTile.y - 0.18, padLimit).y;
        float bU = sampleHeightBicubicPair(heightTex, in.worldTile.x, in.worldTile.y + 0.18, padLimit).y;
        float bankSlope = length(float2(bR - bL, bU - bD)) / 92.0; // > 0.6 = steep rocky cliff bank
        float bankReflOcc = 1.0 - smoothstep(0.35, 1.35, bankSlope) * exp(-depth * 0.032) * 0.58;

        // Delicate rolling beach swash ribbons + crisp whitewater where swells kiss steep cliffs + wispy wind-streaked whitecaps
        float swashPhase = sin(depth * 0.62 - t * 3.0 + c1 * 4.2) * 0.5 + 0.5;
        float beachSwash = smoothstep(0.56, 0.92, c2 * 0.55 + swashPhase * 0.58) * exp(-depth * 0.13) * smoothstep(0.0, 2.4, depth) * 0.62;
        float cliffSplash = smoothstep(0.45, 0.88, c1 * 0.6 + wv.w * 0.55) * smoothstep(0.50, 1.25, bankSlope) * exp(-depth * 0.18) * 0.52;
        float windStreak = fbm2(float2(wx * 0.008 + t * 0.18, wz * 0.022 - t * 0.12));
        float crestCap = smoothstep(0.76, 1.05, wv.w * 0.72 + windStreak * 0.48) * depthDamp * 0.16;
        float foam = clamp(beachSwash + cliffSplash + crestCap, 0.0, 0.76);
        albedo = mix(albedo, float3(0.86, 0.94, 1.0), foam);

        roughness = mix(0.04, 0.52, foam);
        metallic = 0.03;

        // 7. Schlick Fresnel (F0 = 0.02) Mirroring Rayleigh/Mie Twilight Sky + Cirrus Clouds + Bank Occlusion
        float ndv = max(dot(N, V), 0.0);
        float fresnel = 0.02 + 0.98 * pow(1.0 - ndv, 5.0);
        float3 reflDir = reflect(-V, N);
        reflDir.y = min(reflDir.y, -0.012);
        float3 rNorm = normalize(reflDir);
        float3 skyRefl = evaluateAtmosphere(rNorm, u.sunDir.xyz);
        // Mirror subtle backlit rose-gold twilight clouds on the water surface!
        float2 rCloudUV = rNorm.xz / max(0.08, -rNorm.y + 0.12) * 0.42 + float2(t * 0.014, -t * 0.005);
        float rCloud = smoothstep(0.44, 0.78, fbm2(rCloudUV * float2(1.5, 2.8)));
        float3 rCloudCol = mix(float3(0.28, 0.22, 0.46), float3(0.95, 0.46, 0.42), max(dot(rNorm, L), 0.0));
        skyRefl = mix(skyRefl, rCloudCol * 0.82, rCloud * 0.34 * smoothstep(-0.02, -0.35, rNorm.y));
        emissive += skyRefl * fresnel * bankReflOcc * (1.0 - foam * 0.78) * mix(0.55, 1.55, shoreBlend);

        // 8. Dual-Lobe Sunset Sun-Path Glitter: warm liquid sheen + dancing HDR diamond sparkles!
        float ndh = max(dot(N, H), 0.0);
        float broadGlint = pow(ndh, 52.0) * 0.38;
        float diamondSparkle = pow(ndh, 360.0) * 4.10;
        sunOnlyEmissive += float3(1.0, 0.84, 0.66) * (broadGlint + diamondSparkle) * (1.0 - foam) * shoreBlend;
    } else {
        // Real 2026 Organic Natural Terrain (zero checkerboard! domain-warped meadows, fractured granite cliffs, rippled beach dunes)
        float2 tileP = in.worldTile;
        float2 warp = float2(fbm2(tileP * 0.44), fbm2(tileP * 0.44 + float2(7.3, 13.1))) * 0.88;
        float macro = fbm2(tileP * 0.52 + warp);
        float mid = fbm2(tileP * 2.15 + warp * 0.45);
        float fine = fbm2(tileP * 8.2);
        float micro = noise2D(tileP * 24.0);
        float slope = 1.0 - clamp(-N.y, 0.0, 1.0); // 0 = flat, 1 = vertical cliff

        // Natural coastal-to-alpine palette honoring Virus's sunlit green/gold world without any grid pattern
        float3 beachDry   = float3(0.76, 0.67, 0.36); // Natural warm golden beach sand
        float3 coastalGrass = float3(0.36, 0.56, 0.22); // Sun-warmed coastal sedge grass
        float3 meadowDeep = float3(0.14, 0.46, 0.16); // Lush deep emerald pasture
        float3 meadowSun  = float3(0.28, 0.62, 0.18); // Sunlit clover & wild meadow
        float3 highland   = float3(0.56, 0.44, 0.20); // Warm highland heather & ochre soil
        float3 alpineCol  = float3(0.28, 0.38, 0.20); // High mountain pine-moss ridge

        // Organic patch variation across grass meadows (sweeping natural fields, zero grid!)
        float3 grassBiome = mix(meadowDeep, meadowSun, smoothstep(0.25, 0.78, macro * 0.68 + mid * 0.32));
        grassBiome = mix(grassBiome, coastalGrass, smoothstep(0.58, 0.88, mid) * 0.42);
        // Subtle wind-blown beach dune ripples near sea level
        float duneRipple = sin((wx * 0.045 + wz * 0.025) + macro * 5.0) * 0.5 + 0.5;
        float3 sandCol = beachDry * (0.92 + 0.14 * duneRipple) * (0.94 + 0.12 * micro);

        // Smooth natural altitude biome transitions (warped by macro noise so elevation lines curve organically!)
        float elevWarped = elev + (macro - 0.5) * 42.0;
        float3 land = mix(sandCol, grassBiome, smoothstep(8.0, 58.0, elevWarped));
        land = mix(land, highland, smoothstep(135.0, 310.0, elevWarped) * (0.40 + 0.60 * macro));
        land = mix(land, alpineCol, smoothstep(295.0, 480.0, elevWarped));

        // Realistic fractured granite / basalt cliffs with vertical fissures & moss ledges (no repeating stripes!)
        float rockBlend = smoothstep(0.14, 0.38, slope);
        float rockWarp = fbm2(float2(wx, wz) * 0.0055 + float2(elev * 0.004, -elev * 0.003));
        float fissure = abs(fbm2(float2(wx * 0.011 + wz * 0.007, elev * 0.016) + rockWarp * 1.4) - 0.5) * 2.0;
        float crackShade = smoothstep(0.05, 0.35, fissure);
        float3 graniteLight = float3(0.46, 0.44, 0.40);
        float3 basaltDark   = float3(0.20, 0.19, 0.21);
        float3 cliffRock = mix(basaltDark, graniteLight, clamp(rockWarp * 0.75 + fine * 0.35, 0.0, 1.0)) * (0.62 + 0.38 * crackShade);
        // Subtle emerald moss clinging to gentler upper rock ledges
        float ledgeMoss = smoothstep(0.42, 0.18, slope) * smoothstep(24.0, 80.0, elev) * smoothstep(0.42, 0.72, mid);
        cliffRock = mix(cliffRock, meadowDeep * 0.85, ledgeMoss * 0.65);
        land = mix(land, cliffRock, rockBlend);

        // Fine soil/grass blade/pebble micro-albedo detail
        land *= (0.86 + 0.24 * fine + (micro - 0.5) * 0.10);

        // Subtle wet darkened sand & rock collar right above the waterline so beach meets sea seamlessly!
        float wetShore = smoothstep(10.0, 0.6, elev);
        land *= mix(1.0, 0.66, wetShore);

        // Real gradient-bump micro-normal relief (finite-difference derivatives of fine grass & fractured rock!)
        float epsB = 0.06;
        float hC = fine * 0.65 + micro * 0.35;
        float hX = fbm2((tileP + float2(epsB, 0.0)) * 8.2) * 0.65 + noise2D((tileP + float2(epsB, 0.0)) * 24.0) * 0.35;
        float hZ = fbm2((tileP + float2(0.0, epsB)) * 8.2) * 0.65 + noise2D((tileP + float2(0.0, epsB)) * 24.0) * 0.35;
        float bumpAmp = mix(0.22, 0.58, rockBlend) * (1.0 - wetShore * 0.45);
        N = normalize(N + float3((hC - hX) * bumpAmp, 0.0, (hC - hZ) * bumpAmp));

        albedo = clamp(land, 0.0, 1.0);
        roughness = mix(mix(0.84, 0.68, rockBlend), 0.24, wetShore);
    }

    // Pulsing bioluminescent Virus Infection (smooth organic tendrils spreading across infected tiles!)
    float infect = max(metaLin.g, metaNear.g * 0.55);
    if (infect > 0.04 && !isWater) {
        float vein = sin(wx * 0.032 + sin(wz * 0.025 + t) * 2.4 - t * 2.6) * 0.5 + 0.5;
        float pulse = 0.72 + 0.28 * sin(t * 4.2 + (wx + wz) * 0.01);
        float3 virusBase = float3(0.68, 0.05, 0.16);
        float3 virusGlow = float3(1.0, 0.16, 0.42);
        float infMask = smoothstep(0.08, 0.72, infect);
        albedo = mix(albedo, mix(virusBase, virusGlow, vein * 0.65), infMask);
        // Bioluminescent HDR radiance (> 1.0) so infected crimson veins glow through Dual-Kawase bloom!
        emissive += virusGlow * pow(vein, 2.4) * infMask * pulse * 2.35;
        roughness = mix(roughness, 0.28, infMask);
    }

    // Main Sunlight + 16-Tap Rotated Poisson PCF Soft Shadows + Hemisphere Ambient GI
    float shadow = sampleShadowPCF(shadowMap, u.lightViewProj, in.camPos, N, L, in.pos.xy, u.shadowParams);
    float ndl = max(dot(N, L), 0.0);
    float hemi = clamp(-N.y * 0.5 + 0.5, 0.0, 1.0);
    float3 ambient = mix(float3(0.11, 0.13, 0.20), float3(0.29, 0.36, 0.52), hemi);
    float3 sunLight = float3(1.10, 1.02, 0.90) * ndl * shadow;

    float specPow = mix(12.0, 88.0, 1.0 - roughness);
    float specAmt = pow(max(dot(N, H), 0.0), specPow) * mix(0.12, 0.65, metallic) * shadow;
    float3 specCol = mix(float3(1.0), albedo, metallic) * specAmt;
    // Sun-glitter & submerged caustics are occluded in shadows; sky reflections stay naturally lit!
    emissive += sunOnlyEmissive * shadow;

    // Dynamic real-time point lights (Lander Thruster Flame + Explosion Flash!)
    float3 dynLight = computePointLight(in.camPos, N, V, u.thrusterPos.xyz, u.thrusterCol.rgb, u.thrusterPos.w, u.thrusterCol.w, roughness);
    dynLight += computePointLight(in.camPos, N, V, u.flashPos.xyz, u.flashCol.rgb, u.flashPos.w, u.flashCol.w, roughness);

    float3 lit = albedo * (ambient + sunLight + dynLight) + specCol + emissive;
    lit *= u.cameraInfo.w;

    // Physically-based Rayleigh/Mie aerial perspective + exponential valley height fog!
    float3 finalRgb = applyAerialPerspective(lit, in.camPos, elev, u.cameraInfo.x, u.sunDir.xyz, u.fogParams, u.cameraInfo.w);

    return float4(max(finalRgb, 0.0), 1.0);
}

// ============================================================================
// 3. 2026 HD Subdivided 3D Models (PBR Metallic, GPU Wind Sway, AO, Dynamic Lights)
// ============================================================================

inline float3 applyWindSway(float3 localPos, float swayWeight, float4 windParams, float timeSec) {
    if (swayWeight <= 0.001 || windParams.y <= 0.001) return localPos;
    float ph = windParams.x + timeSec * 1.95 + localPos.y * 0.006;
    float gust = sin(ph) * 0.68 + sin(ph * 2.13 + 1.4) * 0.32;
    float amp = swayWeight * windParams.y;
    return localPos + float3(gust * amp, 0.0, cos(ph * 0.85 + 0.7) * amp * 0.55);
}

struct OutModelHD {
    float4 pos [[position]];
    float3 camPos;
    float3 normal;
    float4 color;     // rgb = albedo, a = AO
    float4 matParams; // x = metallic, y = roughness, z = emissive, w = windSwayWeight
};

vertex OutModelHD vertex_model_hd(
    const device HdModelVertex* verts [[buffer(0)]],
    constant Uniforms3D& u [[buffer(1)]],
    constant HdModelInstance& inst [[buffer(2)]],
    uint vid [[vertex_id]]
) {
    HdModelVertex v = verts[vid];
    float3 swayedPos = applyWindSway(v.pos, v.matParams.w, inst.windParams, u.fogParams.w);
    float4 camP = inst.modelMatrix * float4(swayedPos, 1.0);
    float3 N = normalize((inst.normalMatrix * float4(v.normal, 0.0)).xyz);

    OutModelHD out;
    out.pos = u.viewProj * camP;
    out.camPos = camP.xyz;
    out.normal = N;
    out.color = float4(v.color.rgb * inst.tintAndFlags.rgb, v.color.a);
    out.matParams = v.matParams;
    return out;
}

vertex float4 vertex_model_shadow(
    const device HdModelVertex* verts [[buffer(0)]],
    constant Uniforms3D& u [[buffer(1)]],
    constant HdModelInstance& inst [[buffer(2)]],
    uint vid [[vertex_id]]
) {
    HdModelVertex v = verts[vid];
    float3 swayedPos = applyWindSway(v.pos, v.matParams.w, inst.windParams, u.fogParams.w);
    float4 camP = inst.modelMatrix * float4(swayedPos, 1.0);
    return u.lightViewProj * camP;
}

fragment float4 fragment_model_hd(
    OutModelHD in [[stage_in]],
    constant Uniforms3D& u [[buffer(1)]],
    depth2d<float> shadowMap [[texture(0)]]
) {
    float3 N = normalize(in.normal);
    float3 V = normalize(-in.camPos);
    // Double-sided safety for thin fronds / open hulls
    if (dot(N, V) < 0.0 && in.matParams.x < 0.20) {
        N = -N;
    }

    float3 L = normalize(u.sunDir.xyz);
    float3 H = normalize(L + V);

    float3 albedo = in.color.rgb;
    float ao = in.color.a;
    float metallic = in.matParams.x;
    float roughness = in.matParams.y;
    float emissiveAmt = in.matParams.z;

    // Sun diffuse + 16-Tap Rotated Poisson PCF Soft Shadows + cool sky/warm ground hemisphere GI
    float shadow = sampleShadowPCF(shadowMap, u.lightViewProj, in.camPos, N, L, in.pos.xy, u.shadowParams);
    float ndl = max(dot(N, L), 0.0);
    float hemi = clamp(-N.y * 0.5 + 0.5, 0.0, 1.0);
    float3 ambient = mix(float3(0.15, 0.17, 0.25), float3(0.38, 0.45, 0.58), hemi) * ao;
    float3 sunLight = float3(1.16, 1.08, 0.96) * ndl * shadow;

    // Crisp metallic specular highlight (occluded in shadow)
    float specPow = mix(10.0, 96.0, 1.0 - roughness);
    float spec = pow(max(dot(N, H), 0.0), specPow) * mix(0.18, 1.15, metallic) * shadow;
    float3 specCol = mix(float3(1.0), albedo * 1.15 + 0.2, metallic) * spec;

    // Subtle sci-fi Fresnel rim lighting (makes Lander, Rockets, & Enemies pop crisply!)
    float rim = pow(1.0 - max(dot(N, V), 0.0), 3.2) * mix(0.15, 0.58, metallic);
    float3 rimCol = mix(float3(0.35, 0.62, 1.0), albedo + 0.25, 0.45) * rim;

    // Dynamic Thruster & Explosion point lights
    float3 dynLight = computePointLight(in.camPos, N, V, u.thrusterPos.xyz, u.thrusterCol.rgb, u.thrusterPos.w, u.thrusterCol.w, roughness);
    dynLight += computePointLight(in.camPos, N, V, u.flashPos.xyz, u.flashCol.rgb, u.flashPos.w, u.flashCol.w, roughness);

    // Subtle metallic sky reflection tint + HDR emissive cores
    float3 skyEnv = mix(float3(0.08, 0.12, 0.24), float3(0.32, 0.48, 0.72), hemi) * metallic * 0.35 * ao;

    float3 lit = albedo * (ambient + sunLight + dynLight) + specCol * 1.25 + rimCol + skyEnv + albedo * (emissiveAmt * 2.1);
    lit *= u.cameraInfo.w;

    float worldY = in.camPos.y + u.cameraInfo.x;
    float worldElev = 1376.0 - worldY;
    float3 finalRgb = applyAerialPerspective(lit, in.camPos, worldElev, u.cameraInfo.x, u.sunDir.xyz, u.fogParams, u.cameraInfo.w);
    return float4(max(finalRgb, 0.0), 1.0);
}

// ============================================================================
// 4. 2026 HD Soft Volumetric Radial Glow Particles
// ============================================================================

struct OutParticleHD {
    float4 pos [[position]];
    float2 uv;
    float4 color;
    float2 flags;
};

vertex OutParticleHD vertex_particle_hd(
    const device ParticleVertexHD* verts [[buffer(0)]],
    constant Uniforms3D& u [[buffer(1)]],
    uint vid [[vertex_id]]
) {
    ParticleVertexHD v = verts[vid];
    OutParticleHD out;
    out.pos = u.viewProj * float4(v.pos, 1.0);
    out.uv = v.uv;
    out.color = v.color;
    out.flags = v.flags;
    return out;
}

fragment float4 fragment_particle_hd(OutParticleHD in [[stage_in]]) {
    float r2 = dot(in.uv, in.uv);
    if (r2 > 1.0) discard_fragment();
    float glow = exp(-r2 * in.flags.x) * (1.0 - r2);
    float isSmoke = in.flags.y;
    float core = exp(-r2 * 10.0) * (1.0 - isSmoke);
    float3 rgb = mix(in.color.rgb, float3(1.0, 0.98, 0.90), core * 0.75);
    // Radiate true HDR luminance (2.4..5.2) on hot plasma/fire/tracers; keep smoke <= 1.0
    float hdrGain = mix(mix(2.2, 4.8, core), 1.0, isSmoke);
    return float4(rgb * hdrGain, clamp(glow * in.color.a, 0.0, 1.0));
}

// ============================================================================
// 4b. SIGGRAPH #5: HDR Aerodynamic Wingtip & Missile Ribbon Trails
// ============================================================================

struct OutRibbonHD {
    float4 pos [[position]];
    float2 uv;
    float4 color;
};

vertex OutRibbonHD vertex_ribbon_hd(
    const device RibbonVertexHD* verts [[buffer(0)]],
    constant Uniforms3D& u [[buffer(1)]],
    uint vid [[vertex_id]]
) {
    RibbonVertexHD v = verts[vid];
    OutRibbonHD out;
    out.pos = u.viewProj * float4(v.pos, 1.0);
    out.uv = v.uv;
    out.color = v.color;
    return out;
}

fragment float4 fragment_ribbon_hd(OutRibbonHD in [[stage_in]]) {
    float ay = in.uv.y * in.uv.y;
    if (ay >= 1.0) discard_fragment();
    // Silky Gaussian cross-ribbon profile + tapered lengthwise fade + incandescent white core
    float across = exp(-ay * 5.0) * (1.0 - ay);
    float along = pow(clamp(1.0 - in.uv.x, 0.0, 1.0), 1.55);
    float core = exp(-ay * 16.0) * along;
    float3 rgb = mix(in.color.rgb, float3(1.0, 0.98, 0.94), core * 0.65) * in.color.a;
    float alpha = clamp(across * along, 0.0, 1.0);
    return float4(rgb, alpha);
}

// ============================================================================
// 5. Classic 1988 Shaders (preserved for live `H` toggle & ground shadows)
// ============================================================================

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

    float3 n = normalize(v.normal);
    float ndl = max(dot(n, normalize(u.sunDir.xyz)), 0.0);
    float hemi = mix(0.55, 1.0, clamp(-n.y * 0.5 + 0.5, 0.0, 1.0));
    float shade = mix(1.0, clamp(0.42 * hemi + 0.72 * ndl, 0.28, 1.25), u.fogParams.z);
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

// ============================================================================
// 6. 2D Overlays + GPU Edge-Directed Pixel-Art Extrapolator (Title Screen HD!)
// ============================================================================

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

fragment float4 fragment_2d_tex_linear(Out2D in [[stage_in]],
                                       texture2d<float> tex [[texture(0)]]) {
    constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    return tex.sample(s, in.uv) * in.color;
}

// Real-time GPU Edge-Directed Pixel-Art Vector Extrapolator (ScaleFX / xBR-inspired)
// Turns the original 320x200 Amiga Title Screen into crisp, anti-aliased high-res slopes & curves!
inline float colorDist(float3 a, float3 b) {
    float3 d = a - b;
    return dot(d, d);
}

inline float3 fetchTexel(texture2d<float> tex, int2 base, int2 dims, int dx, int dy) {
    int2 c = clamp(base + int2(dx, dy), int2(0), dims - 1);
    return tex.read(uint2(c)).rgb;
}

fragment float4 fragment_title_hd(Out2D in [[stage_in]],
                                  texture2d<float> tex [[texture(0)]]) {
    int2 idims = int2(tex.get_width(), tex.get_height());
    float2 dims = float2(idims);
    float2 pos = in.uv * dims - 0.5;
    float2 f = fract(pos); // sub-pixel position inside source texel [0..1]
    int2 base = int2(floor(pos));

    // Sample 3x3 neighborhood:
    // A B C
    // D E F
    // G H I
    float3 A = fetchTexel(tex, base, idims, -1, -1), B = fetchTexel(tex, base, idims, 0, -1), C = fetchTexel(tex, base, idims, 1, -1);
    float3 D = fetchTexel(tex, base, idims, -1,  0), E = fetchTexel(tex, base, idims, 0,  0), F = fetchTexel(tex, base, idims, 1,  0);
    float3 G = fetchTexel(tex, base, idims, -1,  1), H = fetchTexel(tex, base, idims, 0,  1), I = fetchTexel(tex, base, idims, 1,  1);
    (void)A; (void)C; (void)G; (void)I;

    float3 outCol = E;
    const float eqThresh = 0.045;

    // Determine which quadrant of pixel E we are in (TL, TR, BL, BR)
    // and smoothly reconstruct crisp 45-degree diagonal edges (EPX/xBR style) with sub-pixel AA!
    if (f.x < 0.5 && f.y < 0.5) {
        // Top-Left corner: check diagonal B <-> D
        if (colorDist(B, D) < eqThresh && colorDist(B, E) > eqThresh && colorDist(D, E) > eqThresh && colorDist(B, F) > eqThresh && colorDist(D, H) > eqThresh) {
            float diag = (0.5 - f.x) + (0.5 - f.y); // >0.5 across diagonal
            float w = smoothstep(0.42, 0.58, diag);
            outCol = mix(E, 0.5 * (B + D), w);
        }
    } else if (f.x >= 0.5 && f.y < 0.5) {
        // Top-Right corner: check diagonal B <-> F
        if (colorDist(B, F) < eqThresh && colorDist(B, E) > eqThresh && colorDist(F, E) > eqThresh && colorDist(B, D) > eqThresh && colorDist(F, H) > eqThresh) {
            float diag = (f.x - 0.5) + (0.5 - f.y);
            float w = smoothstep(0.42, 0.58, diag);
            outCol = mix(E, 0.5 * (B + F), w);
        }
    } else if (f.x < 0.5 && f.y >= 0.5) {
        // Bottom-Left corner: check diagonal H <-> D
        if (colorDist(H, D) < eqThresh && colorDist(H, E) > eqThresh && colorDist(D, E) > eqThresh && colorDist(H, F) > eqThresh && colorDist(D, B) > eqThresh) {
            float diag = (0.5 - f.x) + (f.y - 0.5);
            float w = smoothstep(0.42, 0.58, diag);
            outCol = mix(E, 0.5 * (H + D), w);
        }
    } else {
        // Bottom-Right corner: check diagonal H <-> F
        if (colorDist(H, F) < eqThresh && colorDist(H, E) > eqThresh && colorDist(F, E) > eqThresh && colorDist(H, D) > eqThresh && colorDist(F, B) > eqThresh) {
            float diag = (f.x - 0.5) + (f.y - 0.5);
            float w = smoothstep(0.42, 0.58, diag);
            outCol = mix(E, 0.5 * (H + F), w);
        }
    }

    // Also soften gentle horizontal/vertical gradient transitions slightly while preserving sharp edges
    float3 hNeighbor = (f.x < 0.5) ? D : F;
    float3 vNeighbor = (f.y < 0.5) ? B : H;
    float hx = abs(f.x - 0.5);
    float hy = abs(f.y - 0.5);
    if (colorDist(E, hNeighbor) < 0.14) {
        outCol = mix(outCol, hNeighbor, smoothstep(0.25, 0.5, hx) * 0.35);
    }
    if (colorDist(E, vNeighbor) < 0.14) {
        outCol = mix(outCol, vNeighbor, smoothstep(0.25, 0.5, hy) * 0.35);
    }

    return float4(outCol, 1.0) * in.color;
}

// ============================================================================
// 7. SIGGRAPH 2014 HDR Post-Process: Karis Prefilter + 5-Mip Dual-Kawase Bloom + ACES Filmic
// ============================================================================

struct PostParams {
    float4 texelSize;  // xy = 1/srcSize, z = threshold, w = knee
    float4 tonemap;    // x = bloomStrength, y = exposure, z = vignette, w = time
};

struct OutPost {
    float4 pos [[position]];
    float2 uv;
};

vertex OutPost vertex_post_fs(uint vid [[vertex_id]]) {
    float2 pts[3] = { float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0) };
    OutPost out;
    out.pos = float4(pts[vid], 0.0, 1.0);
    // Metal texture origin is top-left: NDC (-1,+1) -> UV (0,0), NDC (+1,-1) -> UV (1,1)
    out.uv = float2(pts[vid].x * 0.5 + 0.5, 0.5 - pts[vid].y * 0.5);
    return out;
}

inline float lumaHDR(float3 c) {
    return dot(c, float3(0.2126, 0.7152, 0.0722));
}

inline float3 softThreshold(float3 c, float threshold, float knee) {
    float br = max(c.r, max(c.g, c.b));
    float soft = br - threshold + knee;
    soft = clamp(soft, 0.0, 2.0 * knee);
    soft = soft * soft / max(4.0 * knee, 1e-5);
    float contrib = max(soft, br - threshold) / max(br, 1e-5);
    return c * contrib;
}

// Karis-weighted 4-box bright-pass prefilter in linear HDR space (eliminates specular firefly shimmer!)
fragment float4 fragment_bloom_prefilter(OutPost in [[stage_in]],
                                         texture2d<float> hdrTex [[texture(0)]],
                                         constant PostParams& p [[buffer(0)]]) {
    constexpr sampler lin(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    float2 d = p.texelSize.xy;
    float th = p.texelSize.z;
    float kn = p.texelSize.w;

    float3 s0 = softThreshold(pow(max(hdrTex.sample(lin, in.uv + float2(-d.x, -d.y)).rgb, 0.0), float3(2.2)), th, kn);
    float3 s1 = softThreshold(pow(max(hdrTex.sample(lin, in.uv + float2( d.x, -d.y)).rgb, 0.0), float3(2.2)), th, kn);
    float3 s2 = softThreshold(pow(max(hdrTex.sample(lin, in.uv + float2(-d.x,  d.y)).rgb, 0.0), float3(2.2)), th, kn);
    float3 s3 = softThreshold(pow(max(hdrTex.sample(lin, in.uv + float2( d.x,  d.y)).rgb, 0.0), float3(2.2)), th, kn);

    float w0 = 1.0 / (1.0 + lumaHDR(s0));
    float w1 = 1.0 / (1.0 + lumaHDR(s1));
    float w2 = 1.0 / (1.0 + lumaHDR(s2));
    float w3 = 1.0 / (1.0 + lumaHDR(s3));
    float3 col = (s0 * w0 + s1 * w1 + s2 * w2 + s3 * w3) / max(w0 + w1 + w2 + w3, 1e-5);
    return float4(min(col, float3(24.0)), 1.0);
}

// Jimenez SIGGRAPH 2014 13-tap energy-preserving downsample filter
fragment float4 fragment_bloom_down(OutPost in [[stage_in]],
                                    texture2d<float> srcTex [[texture(0)]],
                                    constant PostParams& p [[buffer(0)]]) {
    constexpr sampler lin(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    float2 d = p.texelSize.xy;
    float2 uv = in.uv;

    float3 a = srcTex.sample(lin, uv + float2(-2*d.x,  2*d.y)).rgb;
    float3 b = srcTex.sample(lin, uv + float2(     0,  2*d.y)).rgb;
    float3 c = srcTex.sample(lin, uv + float2( 2*d.x,  2*d.y)).rgb;
    float3 d0 = srcTex.sample(lin, uv + float2(-2*d.x,      0)).rgb;
    float3 e = srcTex.sample(lin, uv).rgb;
    float3 f = srcTex.sample(lin, uv + float2( 2*d.x,      0)).rgb;
    float3 g = srcTex.sample(lin, uv + float2(-2*d.x, -2*d.y)).rgb;
    float3 h = srcTex.sample(lin, uv + float2(     0, -2*d.y)).rgb;
    float3 i = srcTex.sample(lin, uv + float2( 2*d.x, -2*d.y)).rgb;
    float3 j = srcTex.sample(lin, uv + float2(-d.x,  d.y)).rgb;
    float3 k = srcTex.sample(lin, uv + float2( d.x,  d.y)).rgb;
    float3 l = srcTex.sample(lin, uv + float2(-d.x, -d.y)).rgb;
    float3 m = srcTex.sample(lin, uv + float2( d.x, -d.y)).rgb;

    float3 outC = e * 0.125;
    outC += (a + c + g + i) * 0.03125;
    outC += (b + d0 + f + h) * 0.0625;
    outC += (j + k + l + m) * 0.125;
    return float4(max(outC, 0.0), 1.0);
}

// 9-tap tent filter upsample (blended additively into previous mip level)
fragment float4 fragment_bloom_up(OutPost in [[stage_in]],
                                  texture2d<float> srcTex [[texture(0)]],
                                  constant PostParams& p [[buffer(0)]]) {
    constexpr sampler lin(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    float2 d = p.texelSize.xy * 1.15;
    float2 uv = in.uv;

    float3 sum = srcTex.sample(lin, uv + float2(-d.x, -d.y)).rgb * 1.0;
    sum += srcTex.sample(lin, uv + float2( 0.0, -d.y)).rgb * 2.0;
    sum += srcTex.sample(lin, uv + float2( d.x, -d.y)).rgb * 1.0;
    sum += srcTex.sample(lin, uv + float2(-d.x,  0.0)).rgb * 2.0;
    sum += srcTex.sample(lin, uv).rgb * 4.0;
    sum += srcTex.sample(lin, uv + float2( d.x,  0.0)).rgb * 2.0;
    sum += srcTex.sample(lin, uv + float2(-d.x,  d.y)).rgb * 1.0;
    sum += srcTex.sample(lin, uv + float2( 0.0,  d.y)).rgb * 2.0;
    sum += srcTex.sample(lin, uv + float2( d.x,  d.y)).rgb * 1.0;
    return float4(sum * (1.0 / 16.0), 1.0);
}

// Narkowicz ACES Filmic Tone Mapping Curve
inline float3 acesFilmic(float3 x) {
    const float a = 2.51;
    const float b = 0.03;
    const float c = 2.43;
    const float d = 0.59;
    const float e = 0.14;
    return clamp((x * (a * x + b)) / (x * (c * x + d) + e), 0.0, 1.0);
}

// Final Linear HDR + Bloom Composite -> ACES Filmic -> sRGB OETF -> Vignette + Dither
fragment float4 fragment_tonemap(OutPost in [[stage_in]],
                                 texture2d<float> hdrTex [[texture(0)]],
                                 texture2d<float> bloomTex [[texture(1)]],
                                 constant PostParams& p [[buffer(0)]]) {
    constexpr sampler lin(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    // Convert working radiance to linear light before ACES so reds, greens, and ocean blues stay deep & vivid!
    float3 hdrLin = pow(max(hdrTex.sample(lin, in.uv).rgb, 0.0), float3(2.2));
    float3 bloomLin = max(bloomTex.sample(lin, in.uv).rgb, 0.0);

    float3 col = hdrLin * p.tonemap.y + bloomLin * p.tonemap.x;
    col = acesFilmic(col);
    // Convert linear tone-mapped result back to display sRGB
    col = pow(max(col, 0.0), float3(1.0 / 2.2));

    // Subtle cinematic edge vignette (keeps center bright, deepens outer corners slightly)
    float2 vc = in.uv * 2.0 - 1.0;
    float vig = 1.0 - dot(vc, vc) * p.tonemap.z;
    col *= clamp(vig, 0.84, 1.0);

    // 1/255 triangular noise dither eliminates 8-bit twilight sky gradient banding!
    float d1 = hash21(in.pos.xy + float2(p.tonemap.w * 17.0, 0.0));
    float d2 = hash21(in.pos.xy + float2(31.7, p.tonemap.w * 23.0));
    col += (d1 - d2) * (1.0 / 255.0);

    return float4(clamp(col, 0.0, 1.0), 1.0);
}
"""

struct PostParams {
    var texelSize: SIMD4<Float>
    var tonemap: SIMD4<Float>
}

final class MetalRenderer {
    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    let assets: VirusAssets

    // 2026 HD HDR Pipelines (rgba16Float, 4xMSAA)
    let pipelineSkyHD: MTLRenderPipelineState
    let pipelineTerrainHD: MTLRenderPipelineState
    let pipelineModelHD: MTLRenderPipelineState
    let pipelineParticleAddHD: MTLRenderPipelineState
    let pipelineParticleAlphaHD: MTLRenderPipelineState
    let pipelineRibbonHD: MTLRenderPipelineState
    let pipeline3DOpaqueHDR: MTLRenderPipelineState
    let pipeline3DAlphaHDR: MTLRenderPipelineState

    // SIGGRAPH 2014 HDR Post-Process Pipelines (Karis Prefilter + 5-Mip Dual-Kawase Bloom + ACES Filmic)
    let pipelineBloomPrefilter: MTLRenderPipelineState
    let pipelineBloomDown: MTLRenderPipelineState
    let pipelineBloomUp: MTLRenderPipelineState
    let pipelineTonemap: MTLRenderPipelineState

    // SIGGRAPH Directional Sun Shadow Map Pipelines (2048x2048 depth32Float, 1x)
    let pipelineTerrainShadow: MTLRenderPipelineState
    let pipelineModelShadow: MTLRenderPipelineState
    let shadowMapTex: MTLTexture
    let shadowMapSize: Int = 2048

    struct HdDrawItem {
        let modelIdx: Int
        let rot: simd_float3x3?
        let pos: SIMD3<Float>
        let castsShadow: Bool
        let windParams: SIMD4<Float>
    }
    var hdDrawList: [HdDrawItem] = []

    // SIGGRAPH #5: HDR Aerodynamic Ribbon Trail History (world-space ring buffers per entity/wingtip)
    struct TrailPoint {
        var wx: Float
        var wy: Float
        var wz: Float
    }
    var trailHistory: [UInt64: [TrailPoint]] = [:]
    var lastTrailFrame: UInt16 = 0xFFFF
    var hasTrailFrame: Bool = false
    var vertsRibbonsHD: [RibbonVertexHD] = []

    let pipelineTitleHD: MTLRenderPipelineState
    let pipeline2DTexLinear: MTLRenderPipelineState

    // Classic & Shared Pipelines (swapchain pixelFormat)
    let pipeline3DOpaque: MTLRenderPipelineState
    let pipeline3DAlpha: MTLRenderPipelineState
    let pipeline2DSolid: MTLRenderPipelineState
    let pipeline2DTex: MTLRenderPipelineState

    let depthStateOpaque: MTLDepthStencilState
    let depthStateAlpha: MTLDepthStencilState
    let depthStateParticle: MTLDepthStencilState
    let depthState2D: MTLDepthStencilState

    // Offscreen HDR + 5-Mip Bloom Pyramid (reallocated lazily on viewport resize)
    var hdrWidth: Int = 0
    var hdrHeight: Int = 0
    var hdrMsaaTex: MTLTexture?
    var hdrResolveTex: MTLTexture?
    var hdrDepthTex: MTLTexture?
    var bloomMips: [MTLTexture] = []

    // Classic & HD Textures
    let titleTexture: MTLTexture
    let radarTexture: MTLTexture
    let radarTextureHD: MTLTexture
    let fontTexture: MTLTexture
    let retinaFont: RetinaFontAtlas

    // GPU Terrain Data Textures + Static Multi-LOD Mesh
    let terrainHeightTex: MTLTexture     // 256x256 rg32Float (R = clamped height, G = unclamped bathymetry)
    let terrainMetaTex: MTLTexture       // 256x256 rgba8Unorm (G = infected)
    let launchpadTex: MTLTexture         // 16x16 rgba8Unorm (exact "H" tarmac map)
    let hdTerrainBuf: MTLBuffer
    let hdTerrainVertexCount: Int
    var uploadedWorldId: Int = -1
    var terrainMetaBytes = [UInt8](repeating: 0, count: 256 * 256 * 4)
    var smoothSurfaceY = [Float](repeating: 1376.0, count: 256 * 256)

    // Pre-subdivided High-Polygon 3D Models (all 43)
    let hdModels: [HdModelMesh]

    var radarRgba = [UInt32](repeating: 0xFF00_0000, count: 64 * 64)
    var radarRgbaHD = [UInt32](repeating: 0xFF00_0000, count: 256 * 256)

    // Dynamic vertex batches
    var vertsOpaque: [Vertex3D] = []
    var vertsShadow: [Vertex3D] = []
    var vertsParticlesAdd: [ParticleVertexHD] = []
    var vertsParticlesAlpha: [ParticleVertexHD] = []
    var verts2DSolid: [Vertex2D] = []
    var verts2DFont: [Vertex2D] = []
    var verts2DRetinaFont: [Vertex2D] = []

    // Persistent 3D night-sky starfield (Classic mode) & monotonic sky scroll (no 16-bit wrap jump!)
    var stars: [(pos: SIMD3<Float>, size: Float, col: SIMD4<Float>)] = []
    var skyScrollTiles: Float = 0.0
    var lastCamXForSky: Int16 = 0x0400
    var hasLastCamXForSky: Bool = false

    // User-toggleable hardware 3D modes
    var hdMode: Bool = true            // H: 2026 HD High-Poly Metal + PBR + Retina HUD vs 1988 Classic
    var hdrBloom: Bool = true          // B: SIGGRAPH HDR Dual-Kawase Bloom + ACES Filmic Tone Mapping
    var softShadows: Bool = true       // G: 2048x2048 Directional Sun Shadow Map + 16-Tap Poisson PCF
    var extendedHorizon: Bool = true   // V: Extended GPU horizon vs Classic 10x10 carpet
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
        let f2tl = lib.makeFunction(name: "fragment_2d_tex_linear")!
        let fTitleHD = lib.makeFunction(name: "fragment_title_hd")!
        let vSky = lib.makeFunction(name: "vertex_sky_hd")!
        let fSky = lib.makeFunction(name: "fragment_sky_hd")!
        let vTerr = lib.makeFunction(name: "vertex_terrain_hd")!
        let fTerr = lib.makeFunction(name: "fragment_terrain_hd")!
        let vMod = lib.makeFunction(name: "vertex_model_hd")!
        let fMod = lib.makeFunction(name: "fragment_model_hd")!
        let vPart = lib.makeFunction(name: "vertex_particle_hd")!
        let fPart = lib.makeFunction(name: "fragment_particle_hd")!
        let vRib = lib.makeFunction(name: "vertex_ribbon_hd")!
        let fRib = lib.makeFunction(name: "fragment_ribbon_hd")!
        let vPost = lib.makeFunction(name: "vertex_post_fs")!
        let fPre = lib.makeFunction(name: "fragment_bloom_prefilter")!
        let fDown = lib.makeFunction(name: "fragment_bloom_down")!
        let fUp = lib.makeFunction(name: "fragment_bloom_up")!
        let fTone = lib.makeFunction(name: "fragment_tonemap")!
        let vTerrShad = lib.makeFunction(name: "vertex_terrain_shadow")!
        let vModShad = lib.makeFunction(name: "vertex_model_shadow")!

        // Helper for creating MSAA / HDR / Post pipelines
        let msaaCount = 4
        func makePipe(
            _ vf: MTLFunction, _ ff: MTLFunction,
            format: MTLPixelFormat = pixelFormat,
            samples: Int = msaaCount,
            withDepth: Bool = true,
            blend: Bool = false,
            additive: Bool = false,
            pureAdd: Bool = false
        ) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = vf
            d.fragmentFunction = ff
            d.colorAttachments[0].pixelFormat = format
            d.depthAttachmentPixelFormat = withDepth ? .depth32Float : .invalid
            d.rasterSampleCount = samples
            if blend {
                d.colorAttachments[0].isBlendingEnabled = true
                d.colorAttachments[0].sourceRGBBlendFactor = pureAdd ? .one : .sourceAlpha
                d.colorAttachments[0].destinationRGBBlendFactor = (additive || pureAdd) ? .one : .oneMinusSourceAlpha
                d.colorAttachments[0].sourceAlphaBlendFactor = .one
                d.colorAttachments[0].destinationAlphaBlendFactor = pureAdd ? .one : .oneMinusSourceAlpha
            }
            return try device.makeRenderPipelineState(descriptor: d)
        }

        // 2026 HD 3D pipelines render into 4xMSAA rgba16Float HDR buffer
        pipelineSkyHD = try makePipe(vSky, fSky, format: .rgba16Float, blend: false)
        pipelineTerrainHD = try makePipe(vTerr, fTerr, format: .rgba16Float, blend: false)
        pipelineModelHD = try makePipe(vMod, fMod, format: .rgba16Float, blend: false)
        pipelineParticleAddHD = try makePipe(vPart, fPart, format: .rgba16Float, blend: true, additive: true)
        pipelineParticleAlphaHD = try makePipe(vPart, fPart, format: .rgba16Float, blend: true, additive: false)
        pipelineRibbonHD = try makePipe(vRib, fRib, format: .rgba16Float, blend: true, additive: true)
        pipeline3DOpaqueHDR = try makePipe(v3, f3, format: .rgba16Float, blend: false)
        pipeline3DAlphaHDR = try makePipe(v3, f3, format: .rgba16Float, blend: true)

        // Post-process Dual-Kawase Bloom pyramid (1x rgba16Float) + ACES Filmic Composite (4x swapchain)
        pipelineBloomPrefilter = try makePipe(vPost, fPre, format: .rgba16Float, samples: 1, withDepth: false)
        pipelineBloomDown = try makePipe(vPost, fDown, format: .rgba16Float, samples: 1, withDepth: false)
        pipelineBloomUp = try makePipe(vPost, fUp, format: .rgba16Float, samples: 1, withDepth: false, blend: true, pureAdd: true)
        pipelineTonemap = try makePipe(vPost, fTone, format: pixelFormat, samples: msaaCount, withDepth: true)

        // Depth-only directional shadow map pipelines (2048x2048, no fragment shader!)
        do {
            let sdT = MTLRenderPipelineDescriptor()
            sdT.vertexFunction = vTerrShad
            sdT.fragmentFunction = nil
            sdT.colorAttachments[0].pixelFormat = .invalid
            sdT.depthAttachmentPixelFormat = .depth32Float
            sdT.rasterSampleCount = 1
            pipelineTerrainShadow = try device.makeRenderPipelineState(descriptor: sdT)

            let sdM = MTLRenderPipelineDescriptor()
            sdM.vertexFunction = vModShad
            sdM.fragmentFunction = nil
            sdM.colorAttachments[0].pixelFormat = .invalid
            sdM.depthAttachmentPixelFormat = .depth32Float
            sdM.rasterSampleCount = 1
            pipelineModelShadow = try device.makeRenderPipelineState(descriptor: sdM)

            let smDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: 2048, height: 2048, mipmapped: false)
            smDesc.usage = [.renderTarget, .shaderRead]
            smDesc.storageMode = .private
            shadowMapTex = device.makeTexture(descriptor: smDesc)!
        }

        pipelineTitleHD = try makePipe(v2, fTitleHD, blend: true)
        pipeline2DTexLinear = try makePipe(v2, f2tl, blend: true)

        pipeline3DOpaque = try makePipe(v3, f3, blend: false)
        pipeline3DAlpha = try makePipe(v3, f3, blend: true)
        pipeline2DSolid = try makePipe(v2, f2s, blend: true)
        pipeline2DTex = try makePipe(v2, f2t, blend: true)

        let dsOp = MTLDepthStencilDescriptor()
        dsOp.depthCompareFunction = .lessEqual
        dsOp.isDepthWriteEnabled = true
        depthStateOpaque = device.makeDepthStencilState(descriptor: dsOp)!

        let dsAl = MTLDepthStencilDescriptor()
        dsAl.depthCompareFunction = .less
        dsAl.isDepthWriteEnabled = true
        depthStateAlpha = device.makeDepthStencilState(descriptor: dsAl)!

        let dsPart = MTLDepthStencilDescriptor()
        dsPart.depthCompareFunction = .lessEqual
        dsPart.isDepthWriteEnabled = false
        depthStateParticle = device.makeDepthStencilState(descriptor: dsPart)!

        let ds2d = MTLDepthStencilDescriptor()
        ds2d.depthCompareFunction = .always
        ds2d.isDepthWriteEnabled = false
        depthState2D = device.makeDepthStencilState(descriptor: ds2d)!

        // Title Screen texture (320x200 RGBA8)
        let titleDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 320, height: 200, mipmapped: false)
        let tTex = device.makeTexture(descriptor: titleDesc)!
        var titleRgba = [UInt32](repeating: 0xFF00_0000, count: 320 * 200)
        let pal0 = assets.palettesU32[0]
        for i in 0..<(320 * 200) { titleRgba[i] = pal0[Int(assets.titleScreen[i] & 15)] }
        titleRgba.withUnsafeBytes { raw in
            tTex.replace(region: MTLRegionMake2D(0, 0, 320, 200), mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: 320 * 4)
        }
        titleTexture = tTex

        // Classic 64x64 Radar & 2026 HD 256x256 Radar textures
        radarTexture = device.makeTexture(descriptor: MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 64, height: 64, mipmapped: false))!
        radarTextureHD = device.makeTexture(descriptor: MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 256, height: 256, mipmapped: false))!

        // Classic Font Atlas texture (128x72)
        let fTex = device.makeTexture(descriptor: MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 128, height: 72, mipmapped: false))!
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

        // 2026 Virus-Authentic High-DPI Chamfered Font Atlas (reconstructed from original 1988 font.bin!)
        retinaFont = RetinaFontAtlas(device: device, assets: assets)

        // GPU Terrain Textures (256x256 rg32Float height+bathymetry, 256x256 rgba8 meta, 16x16 launchpad colors)
        terrainHeightTex = device.makeTexture(descriptor: MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg32Float, width: 256, height: 256, mipmapped: false))!
        terrainMetaTex = device.makeTexture(descriptor: MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 256, height: 256, mipmapped: false))!

        let padTex = device.makeTexture(descriptor: MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 16, height: 16, mipmapped: false))!
        var padRgba = [UInt32](repeating: 0xFF80_8080, count: 16 * 16)
        for tz in 0..<16 {
            for tx in 0..<16 {
                let idx = min(tz * 8 + tx, assets.launchpadMap.count - 1)
                let colIdx = assets.launchpadMap[idx]
                padRgba[tz * 16 + tx] = pal0[Int(colIdx & 15)]
            }
        }
        padRgba.withUnsafeBytes { raw in
            padTex.replace(region: MTLRegionMake2D(0, 0, 16, 16), mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: 16 * 4)
        }
        launchpadTex = padTex

        // Pre-build static ~52,000-triangle multi-LOD GPU terrain mesh & 43 high-poly subdivided 3D models
        let tGrid = HdGeometryBuilder.buildTerrainGrid(device: device)
        hdTerrainBuf = tGrid.buffer
        hdTerrainVertexCount = tGrid.vertexCount
        hdModels = HdGeometryBuilder.buildHdModels(device: device, assets: assets, paletteIndex: 0)

        vertsOpaque.reserveCapacity(65536)
        vertsShadow.reserveCapacity(16384)
        vertsParticlesAdd.reserveCapacity(4096)
        vertsParticlesAlpha.reserveCapacity(4096)
        vertsRibbonsHD.reserveCapacity(4096)
        verts2DSolid.reserveCapacity(4096)
        verts2DFont.reserveCapacity(8192)
        verts2DRetinaFont.reserveCapacity(8192)

        // Classic starfield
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

    func makeVirusProjection(aspect: Float, near: Float = 96.0, far: Float = 22000.0) -> simd_float4x4 {
        let fy: Float = 2.56
        let fx: Float = fy / aspect
        let cy: Float = 0.14
        let q = far / (far - near)
        return simd_float4x4(columns: (
            SIMD4<Float>(fx, 0, 0, 0),
            SIMD4<Float>(0, -fy, 0, 0),
            SIMD4<Float>(0, cy, q, 1),
            SIMD4<Float>(0, 0, -near * q, 0)
        ))
    }

    /// World-texel-snapped orthographic directional sun ViewProj matrix in camera space (zero shadow edge shimmer!).
    func makeLightViewProj(sunDir: SIMD3<Float>, camX: Float, camY: Float, camZ: Float) -> simd_float4x4 {
        let L = simd_normalize(sunDir) // points from ground UP toward sun (L.y < 0)
        let fwd = -L                   // direction light rays travel (downward into terrain)
        let upRef = SIMD3<Float>(0, 0, 1)
        let right = simd_normalize(simd_cross(upRef, fwd))
        let up = simd_cross(fwd, right)

        let halfSpan: Float = 5400.0
        let texelWorldSize: Float = (2.0 * halfSpan) / Float(shadowMapSize)

        // Snap light frustum origin to world-locked shadow texel grid so shadows never crawl while flying!
        let worldCam = SIMD3<Float>(camX, camY, camZ)
        let wxL = simd_dot(worldCam, right)
        let wyL = simd_dot(worldCam, up)
        let remX = wxL - floor(wxL / texelWorldSize) * texelWorldSize
        let remY = wyL - floor(wyL / texelWorldSize) * texelWorldSize

        let target = SIMD3<Float>(0, 200, 4200) - right * remX - up * remY
        let eye = target + L * 7200.0

        let nearL: Float = 400.0
        let farL: Float = 15200.0
        let invSpan: Float = 1.0 / halfSpan
        let invDepth: Float = 1.0 / (farL - nearL)

        // View * Ortho combined (Metal NDC Z in [0, 1])
        let tx = -simd_dot(eye, right) * invSpan
        let ty = -simd_dot(eye, up) * invSpan
        let tz = (-simd_dot(eye, fwd) - nearL) * invDepth

        return simd_float4x4(columns: (
            SIMD4<Float>(right.x * invSpan, up.x * invSpan, fwd.x * invDepth, 0),
            SIMD4<Float>(right.y * invSpan, up.y * invSpan, fwd.y * invDepth, 0),
            SIMD4<Float>(right.z * invSpan, up.z * invSpan, fwd.z * invDepth, 0),
            SIMD4<Float>(tx, ty, tz, 1)
        ))
    }

    private func syncTerrainTexturesIfNeeded(terrain: VirusTerrain) {
        if uploadedWorldId != terrain.worldId {
            uploadedWorldId = terrain.worldId
            var heightPairs = [SIMD2<Float>](repeating: SIMD2<Float>(1376.0, 1376.0), count: 256 * 256)
            for tz in 0..<256 {
                for tx in 0..<256 {
                    let wx = UInt16(tx << 8), wz = UInt16(tz << 8)
                    let s = terrain.sampleCached(wx, wz)
                    let bathy = terrain.sampleBathymetry(wx, wz)
                    heightPairs[tz * 256 + tx] = SIMD2<Float>(Float(s.height), bathy)
                }
            }
            heightPairs.withUnsafeBytes { raw in
                terrainHeightTex.replace(region: MTLRegionMake2D(0, 0, 256, 256), mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: 256 * 8)
            }
            // Mirror the exact GPU C2 Cubic B-Spline height (weights [1/6, 4/6, 1/6] in X & Z)
            // so every hut, gazebo, tree, and radar sits 100% flush on the rendered terrain!
            let padLim = Int(terrain.padLimit >> 8)
            var rowSmooth = [Float](repeating: 1376.0, count: 256 * 256)
            for tz in 0..<256 {
                let rowOff = tz * 256
                for tx in 0..<256 {
                    let bL = heightPairs[rowOff + ((tx - 1) & 255)].y
                    let bC = heightPairs[rowOff + tx].y
                    let bR = heightPairs[rowOff + ((tx + 1) & 255)].y
                    rowSmooth[rowOff + tx] = (bL + 4.0 * bC + bR) * (1.0 / 6.0)
                }
            }
            for tz in 0..<256 {
                let rD = ((tz - 1) & 255) * 256
                let rC = tz * 256
                let rU = ((tz + 1) & 255) * 256
                for tx in 0..<256 {
                    if tx < padLim && tz < padLim {
                        smoothSurfaceY[rC + tx] = 1056.0
                    } else {
                        let bathy = (rowSmooth[rD + tx] + 4.0 * rowSmooth[rC + tx] + rowSmooth[rU + tx]) * (1.0 / 6.0)
                        smoothSurfaceY[rC + tx] = min(bathy, 1376.0)
                    }
                }
            }
        }

        // Update infection mask in metaTex (fast single pass over 65536 tiles)
        let tm = terrain.tileMap
        for i in 0..<(256 * 256) {
            let inf: UInt8 = (tm[i] & 0x20) != 0 ? 255 : 0
            terrainMetaBytes[i * 4 + 1] = inf
        }
        terrainMetaBytes.withUnsafeBytes { raw in
            terrainMetaTex.replace(region: MTLRegionMake2D(0, 0, 256, 256), mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: 256 * 4)
        }
    }

    private func ensureHDRTargets(width: Int, height: Int) {
        let w = max(64, width)
        let h = max(64, height)
        if hdrWidth == w && hdrHeight == h && hdrMsaaTex != nil && hdrResolveTex != nil && bloomMips.count == 5 {
            return
        }
        hdrWidth = w
        hdrHeight = h

        let msaaDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        msaaDesc.textureType = .type2DMultisample
        msaaDesc.sampleCount = sampleCount
        msaaDesc.usage = .renderTarget
        msaaDesc.storageMode = .private
        hdrMsaaTex = device.makeTexture(descriptor: msaaDesc)

        let resDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        resDesc.usage = [.renderTarget, .shaderRead]
        resDesc.storageMode = .private
        hdrResolveTex = device.makeTexture(descriptor: resDesc)

        let depthDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: w, height: h, mipmapped: false)
        depthDesc.textureType = .type2DMultisample
        depthDesc.sampleCount = sampleCount
        depthDesc.usage = .renderTarget
        depthDesc.storageMode = .private
        hdrDepthTex = device.makeTexture(descriptor: depthDesc)

        // 5-level Dual-Kawase bloom pyramid: w/2, w/4, w/8, w/16, w/32
        bloomMips.removeAll(keepingCapacity: true)
        var bw = max(16, w / 2)
        var bh = max(16, h / 2)
        for _ in 0..<5 {
            let bd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: bw, height: bh, mipmapped: false)
            bd.usage = [.renderTarget, .shaderRead]
            bd.storageMode = .private
            if let tex = device.makeTexture(descriptor: bd) {
                bloomMips.append(tex)
            }
            bw = max(8, bw / 2)
            bh = max(8, bh / 2)
        }
    }

    private func encodeBloomPasses(cmd: MTLCommandBuffer) {
        guard hdrBloom, let hdrTex = hdrResolveTex, bloomMips.count == 5 else { return }

        // Pass 2: Karis-weighted bright-pass prefilter -> bloomMips[0]
        do {
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = bloomMips[0]
            rp.colorAttachments[0].loadAction = .dontCare
            rp.colorAttachments[0].storeAction = .store
            if let enc = cmd.makeRenderCommandEncoder(descriptor: rp) {
                var params = PostParams(
                    texelSize: SIMD4<Float>(1.0 / Float(hdrTex.width), 1.0 / Float(hdrTex.height), 1.25, 0.45),
                    tonemap: .zero
                )
                enc.setRenderPipelineState(pipelineBloomPrefilter)
                enc.setFragmentTexture(hdrTex, index: 0)
                enc.setFragmentBytes(&params, length: MemoryLayout<PostParams>.stride, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                enc.endEncoding()
            }
        }

        // Pass 3: 13-tap Jimenez Downsample Chain (0 -> 1 -> 2 -> 3 -> 4)
        for lvl in 0..<4 {
            let src = bloomMips[lvl]
            let dst = bloomMips[lvl + 1]
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = dst
            rp.colorAttachments[0].loadAction = .dontCare
            rp.colorAttachments[0].storeAction = .store
            if let enc = cmd.makeRenderCommandEncoder(descriptor: rp) {
                var params = PostParams(
                    texelSize: SIMD4<Float>(1.0 / Float(src.width), 1.0 / Float(src.height), 0, 0),
                    tonemap: .zero
                )
                enc.setRenderPipelineState(pipelineBloomDown)
                enc.setFragmentTexture(src, index: 0)
                enc.setFragmentBytes(&params, length: MemoryLayout<PostParams>.stride, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                enc.endEncoding()
            }
        }

        // Pass 4: 9-tap Tent Additive Upsample Chain (4 -> 3 -> 2 -> 1 -> 0)
        for lvl in stride(from: 4, through: 1, by: -1) {
            let src = bloomMips[lvl]
            let dst = bloomMips[lvl - 1]
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = dst
            rp.colorAttachments[0].loadAction = .load
            rp.colorAttachments[0].storeAction = .store
            if let enc = cmd.makeRenderCommandEncoder(descriptor: rp) {
                var params = PostParams(
                    texelSize: SIMD4<Float>(1.0 / Float(src.width), 1.0 / Float(src.height), 0, 0),
                    tonemap: .zero
                )
                enc.setRenderPipelineState(pipelineBloomUp)
                enc.setFragmentTexture(src, index: 0)
                enc.setFragmentBytes(&params, length: MemoryLayout<PostParams>.stride, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                enc.endEncoding()
            }
        }
    }

    private func drawTonemapComposite(enc: MTLRenderCommandEncoder, timeSec: Float) {
        guard let hdrTex = hdrResolveTex, bloomMips.count == 5 else { return }
        var finalParams = PostParams(
            texelSize: SIMD4<Float>(1.0 / Float(hdrTex.width), 1.0 / Float(hdrTex.height), 0, 0),
            tonemap: SIMD4<Float>(hdrBloom ? 0.14 : 0.0, 1.28, 0.07, timeSec)
        )
        enc.setRenderPipelineState(pipelineTonemap)
        enc.setDepthStencilState(depthState2D)
        enc.setFragmentTexture(hdrTex, index: 0)
        enc.setFragmentTexture(bloomMips[0], index: 1)
        enc.setFragmentBytes(&finalParams, length: MemoryLayout<PostParams>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    func draw(game: VirusGameEngine, alpha: Float, passDescriptor: MTLRenderPassDescriptor, viewportSize: CGSize, drawable: CAMetalDrawable?) {
        guard let cmd = commandQueue.makeCommandBuffer() else { return }

        vertsOpaque.removeAll(keepingCapacity: true)
        vertsShadow.removeAll(keepingCapacity: true)
        vertsParticlesAdd.removeAll(keepingCapacity: true)
        vertsParticlesAlpha.removeAll(keepingCapacity: true)
        vertsRibbonsHD.removeAll(keepingCapacity: true)
        verts2DSolid.removeAll(keepingCapacity: true)
        verts2DFont.removeAll(keepingCapacity: true)
        verts2DRetinaFont.removeAll(keepingCapacity: true)

        let aspect = Float(max(viewportSize.width, 1) / max(viewportSize.height, 1))
        let viewProj = makeVirusProjection(aspect: aspect)
        let worldFrozen = game.paused || game.mode == .waveClear || game.mode == .gameOver
        let a: Float = worldFrozen ? 1.0 : alpha
        let timeSec = (Float(game.frame) + a) / 25.0

        let camXf = lerpWrap16(game.prevCamX, game.camX, a)
        let camYf = lerpWrap16(game.prevCamY, game.camY, a)
        let camZf = lerpWrap16(game.prevCamZ, game.camZ, a)
        let centerTx = floor(camXf / 256.0)
        let centerTz = floor(camZf / 256.0)
        let fracX = camXf - centerTx * 256.0
        let fracZ = camZf - centerTz * 256.0

        // Accumulate wrap-safe continuous sky scroll (zero jump across +32767 -> -32768 world seam!)
        if hasLastCamXForSky {
            let stepDelta = Int16(bitPattern: UInt16(bitPattern: game.camX) &- UInt16(bitPattern: lastCamXForSky))
            skyScrollTiles += Float(stepDelta) / 256.0
        }
        lastCamXForSky = game.camX
        hasLastCamXForSky = true
        let subStepDelta = Int16(bitPattern: UInt16(bitPattern: game.camX) &- UInt16(bitPattern: game.prevCamX))
        let skyScrollInterp = skyScrollTiles - Float(subStepDelta) * (1.0 - a) / 256.0

        // Compute dynamic thruster & explosion lights in camera space
        var thrPos = SIMD4<Float>(0, 0, 0, 0)
        if !game.landerDead && (game.landerThrusting || game.mode == .menuLander) {
            let lx = lerpWrap16(game.prevLanderX, game.landerX, a)
            let ly = lerpWrap16(game.prevLanderY, game.landerY, a)
            let lz = lerpWrap16(game.prevLanderZ, game.landerZ, a)
            let rp = worldToCam(wx: lx, wy: ly + 42.0, wz: lz, camX: camXf, camY: camYf, camZ: camZf)
            let flicker = 0.85 + 0.15 * sin(timeSec * 38.0)
            thrPos = SIMD4<Float>(rp.x, rp.y, rp.z, game.landerThrusting ? flicker * 1.15 : 0.0)
        }
        var expPos = SIMD4<Float>(0, 0, 0, 0)
        if game.flashLightIntensity > 0.01 {
            let ep = worldToCam(wx: Float(game.flashLightX), wy: Float(game.flashLightY), wz: Float(game.flashLightZ), camX: camXf, camY: camYf, camZ: camZf)
            expPos = SIMD4<Float>(ep.x, ep.y, ep.z, game.flashLightIntensity * 1.8)
        }

        let isMenuLander = (game.mode == .menuLander)
        let isWorldDim = !(isMenuLander || game.mode == .playing || game.mode == .dying)
        let sunVec = simd_normalize(SIMD3<Float>(0.52, -0.69, -0.50))
        let lightVP = makeLightViewProj(sunDir: sunVec, camX: camXf, camY: camYf, camZ: camZf)
        let doShadowMap = hdMode && softShadows && !isMenuLander

        var uniforms = Uniforms3D(
            viewProj: viewProj,
            lightViewProj: lightVP,
            sunDir: SIMD4<Float>(sunVec.x, sunVec.y, sunVec.z, skyScrollInterp),
            fogColor: hdMode ? SIMD4<Float>(0.075, 0.115, 0.22, 1.0) : SIMD4<Float>(0.015, 0.02, 0.05, 1.0),
            fogParams: SIMD4<Float>(
                isMenuLander ? 28000.0 : (hdMode ? 5200.0 : (extendedHorizon ? 4200.0 : 2800.0)),
                isMenuLander ? 64000.0 : (hdMode ? 11800.0 : (extendedHorizon ? 8400.0 : 4600.0)),
                zarchLighting ? 1.0 : 0.0,
                timeSec
            ),
            thrusterPos: thrPos,
            thrusterCol: SIMD4<Float>(1.0, 0.56, 0.18, 1250.0),
            flashPos: expPos,
            flashCol: SIMD4<Float>(1.0, 0.78, 0.32, 2200.0),
            terrainInfo: SIMD4<Float>(centerTx, centerTz, fracX, fracZ),
            cameraInfo: SIMD4<Float>(camYf, Float(game.terrain.padLimit >> 8), aspect, isWorldDim ? 0.62 : 1.0),
            shadowParams: SIMD4<Float>(doShadowMap ? 1.0 : 0.0, 1.0 / Float(shadowMapSize), 2.8, 0.80)
        )

        let usesHDR3D = hdMode && (game.mode == .menuLander || game.mode == .playing || game.mode == .dying || game.mode == .waveClear || game.mode == .gameOver)

        // Stage 0 & 1: 2048x2048 Directional Sun Shadow Map + Offscreen 4xMSAA rgba16Float HDR 3D Scene + 5-Mip Bloom
        if usesHDR3D {
            ensureHDRTargets(width: Int(viewportSize.width), height: Int(viewportSize.height))
            if game.mode != .menuLander {
                syncTerrainTexturesIfNeeded(terrain: game.terrain)
                collectWorldEntitiesHD(game: game, alpha: a, camXf: camXf, camYf: camYf, camZf: camZf)
                if doShadowMap {
                    encodeShadowPass(cmd: cmd, uniforms: &uniforms)
                }
            }
            if let msaa = hdrMsaaTex, let res = hdrResolveTex, let dep = hdrDepthTex {
                let hdrPass = MTLRenderPassDescriptor()
                hdrPass.colorAttachments[0].texture = msaa
                hdrPass.colorAttachments[0].resolveTexture = res
                hdrPass.colorAttachments[0].loadAction = .clear
                hdrPass.colorAttachments[0].storeAction = .multisampleResolve
                hdrPass.colorAttachments[0].clearColor = MTLClearColor(red: 0.012, green: 0.016, blue: 0.042, alpha: 1.0)
                hdrPass.depthAttachment.texture = dep
                hdrPass.depthAttachment.loadAction = .clear
                hdrPass.depthAttachment.storeAction = .dontCare
                hdrPass.depthAttachment.clearDepth = 1.0

                if let hdrEnc = cmd.makeRenderCommandEncoder(descriptor: hdrPass) {
                    if game.mode == .menuLander {
                        drawSkyDomeHD(enc: hdrEnc, uniforms: &uniforms)
                        let pRad = lerpAngleRad(game.prevMenuPitch, game.menuPitch, a)
                        let yRad = lerpAngleRad(game.prevMenuYaw, game.menuYaw, a)
                        let mz = lerpWrap16(game.prevMenuZ, game.menuZ, a)
                        let rot = Mat3Fixed.fromPitchYawFloat(pRad, yRad)
                        drawHdModel(enc: hdrEnc, uniforms: &uniforms, modelIdx: ModelId.lander.rawValue, rot: rot, pos: SIMD3<Float>(0, 0, mz))
                    } else {
                        drawSkyDomeHD(enc: hdrEnc, uniforms: &uniforms)
                        drawTerrainHD(enc: hdrEnc, uniforms: &uniforms)
                        renderCollectedEntitiesHD(enc: hdrEnc, uniforms: &uniforms, game: game, camXf: camXf, camYf: camYf, camZf: camZf)
                        flushShadowsAndBeams(enc: hdrEnc, uniforms: &uniforms, hdr: true)
                        flushRibbonsHD(enc: hdrEnc, uniforms: &uniforms)
                        flushParticlesHD(enc: hdrEnc, uniforms: &uniforms)
                    }
                    hdrEnc.endEncoding()
                }
                encodeBloomPasses(cmd: cmd)
            }
        }

        // Stage 2: Final Swapchain Pass (ACES Filmic Tonemap Composite + Crisp Unbloomed 2D HUD)
        guard let enc = cmd.makeRenderCommandEncoder(descriptor: passDescriptor) else { return }

        switch game.mode {
        case .titleSplash:
            let fade: Float = game.paletteIndex > 0 ? max(0.05, 1.0 - Float(game.paletteIndex) / 10.0) : 1.0
            let tint = SIMD4<Float>(fade, fade, fade, 1.0)
            drawTexturedFullscreen(enc: enc, texture: titleTexture, tint: tint, aspect: aspect, useTitleHD: hdMode)
            if hdMode {
                // Subtle clean prompt at bottom of remastered title
                addCenteredHudText(y: 186, size: 7.6, color: SIMD4<Float>(1.0, 0.92, 0.45, 0.95), text: "PRESS TO PLAY")
                flush2DOverlay(enc: enc)
            }

        case .menuLander:
            if hdMode {
                drawTonemapComposite(enc: enc, timeSec: timeSec)
            } else {
                buildStarfield(camX: Float(game.frame) * 16.0, camZ: 0)
                let pRad = lerpAngleRad(game.prevMenuPitch, game.menuPitch, a)
                let yRad = lerpAngleRad(game.prevMenuYaw, game.menuYaw, a)
                let mz = lerpWrap16(game.prevMenuZ, game.menuZ, a)
                let rot = Mat3Fixed.fromPitchYawFloat(pRad, yRad)
                emitModel3D(modelIdx: ModelId.lander.rawValue, rot: rot, pos: SIMD3<Float>(0, 0, mz), terrain: nil, camX: 0, camY: 0, camZ: 0, paletteIdx: 0)
                flush3DScene(enc: enc, uniforms: &uniforms)
            }

            addHudBar(game: game, fullWidth: true)
            if !game.menuExiting {
                addCenteredHudText(y: 166, size: 7.8, color: SIMD4<Float>(1, 1, 1, 1), text: "PRESS TO PLAY")
                addCenteredHudText(y: 180, size: 7.0, color: SIMD4<Float>(0.68, 0.86, 1.0, 1), text: "D: DEMO   H: 2026 HD   S: AUDIO")
            }
            flush2DOverlay(enc: enc)

        case .playing, .dying, .waveClear, .gameOver:
            if hdMode {
                drawTonemapComposite(enc: enc, timeSec: timeSec)
            } else {
                buildWorld3DClassic(game: game, alpha: a)
                flush3DScene(enc: enc, uniforms: &uniforms)
            }
            buildWorldHud(game: game, alpha: a, enc: enc)
            flush2DOverlay(enc: enc)

        case .highScores:
            let tint = SIMD4<Float>(0.34, 0.34, 0.40, 1.0)
            drawTexturedFullscreen(enc: enc, texture: titleTexture, tint: tint, aspect: aspect, useTitleHD: hdMode)
            if hdMode {
                addRect(26, 28, 268, 164, color: SIMD4<Float>(0.02, 0.04, 0.09, 0.72))
            }
            addHudText(34, 38, color: SIMD4<Float>(1, 1, 1, 1), text: "Scores which I have deigned to take note of:")
            for (i, e) in game.highScores.enumerated() {
                let y = Float(60 + i * 10)
                addHudText(54, y, color: assets.colorRGBA(7), text: String(format: "%6d", e.score))
                addHudText(130, y, color: SIMD4<Float>(0.92, 0.95, 1.0, 1), text: e.name)
            }
            addCenteredHudText(y: 176, size: 7.0, color: SIMD4<Float>(1, 1, 1, 1), text: "PRESS TO PLAY")
            flush2DOverlay(enc: enc)
        }

        enc.endEncoding()
        if let drawable = drawable {
            cmd.present(drawable)
        }
        cmd.commit()
    }

    // MARK: - 2026 HD 3D Scene Pass

    private func drawSkyDomeHD(enc: MTLRenderCommandEncoder, uniforms: inout Uniforms3D) {
        enc.setRenderPipelineState(pipelineSkyHD)
        enc.setDepthStencilState(depthState2D)
        enc.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms3D>.stride, index: 1)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    private func encodeShadowPass(cmd: MTLCommandBuffer, uniforms: inout Uniforms3D) {
        let sp = MTLRenderPassDescriptor()
        sp.depthAttachment.texture = shadowMapTex
        sp.depthAttachment.loadAction = .clear
        sp.depthAttachment.storeAction = .store
        sp.depthAttachment.clearDepth = 1.0

        guard let enc = cmd.makeRenderCommandEncoder(descriptor: sp) else { return }
        enc.setDepthStencilState(depthStateOpaque)
        enc.setDepthBias(1.8, slopeScale: 2.0, clamp: 0.02)

        // 1. Render high-poly Catmull-Rom terrain into directional shadow map (mountains cast valley shadows!)
        enc.setRenderPipelineState(pipelineTerrainShadow)
        enc.setVertexBuffer(hdTerrainBuf, offset: 0, index: 0)
        enc.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms3D>.stride, index: 1)
        enc.setVertexTexture(terrainHeightTex, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: hdTerrainVertexCount)

        // 2. Render all 3D models (Lander, houses, trees, radar dishes, rockets, enemies) into shadow map
        enc.setRenderPipelineState(pipelineModelShadow)
        enc.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms3D>.stride, index: 1)
        for item in hdDrawList {
            let mesh = hdModels[item.modelIdx]
            guard let vbuf = mesh.vertexBuffer, !mesh.vertices.isEmpty else { continue }
            let useRot = mesh.hasRotation && item.rot != nil
            var modelMat = matrix_identity_float4x4
            if useRot, let r = item.rot {
                modelMat = simd_float4x4(
                    SIMD4<Float>(r.columns.0, 0),
                    SIMD4<Float>(r.columns.1, 0),
                    SIMD4<Float>(r.columns.2, 0),
                    SIMD4<Float>(item.pos, 1)
                )
            } else {
                modelMat.columns.3 = SIMD4<Float>(item.pos, 1)
            }
            var inst = HdModelInstance(modelMatrix: modelMat, normalMatrix: matrix_identity_float4x4, tintAndFlags: SIMD4<Float>(1, 1, 1, 1), windParams: item.windParams)
            enc.setVertexBuffer(vbuf, offset: 0, index: 0)
            enc.setVertexBytes(&inst, length: MemoryLayout<HdModelInstance>.stride, index: 2)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: mesh.vertices.count)
        }
        enc.endEncoding()
    }

    private func drawTerrainHD(enc: MTLRenderCommandEncoder, uniforms: inout Uniforms3D) {
        enc.setRenderPipelineState(pipelineTerrainHD)
        enc.setDepthStencilState(depthStateOpaque)
        enc.setVertexBuffer(hdTerrainBuf, offset: 0, index: 0)
        enc.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms3D>.stride, index: 1)
        enc.setVertexTexture(terrainHeightTex, index: 0)
        enc.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms3D>.stride, index: 1)
        enc.setFragmentTexture(terrainMetaTex, index: 0)
        enc.setFragmentTexture(launchpadTex, index: 1)
        enc.setFragmentTexture(shadowMapTex, index: 2)
        enc.setFragmentTexture(terrainHeightTex, index: 3)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: hdTerrainVertexCount)
    }

    private func drawHdModel(
        enc: MTLRenderCommandEncoder,
        uniforms: inout Uniforms3D,
        modelIdx: Int,
        rot: simd_float3x3?,
        pos: SIMD3<Float>,
        windParams: SIMD4<Float> = .zero,
        terrain: VirusTerrain? = nil,
        camX: Float = 0, camY: Float = 0, camZ: Float = 0
    ) {
        let mesh = hdModels[modelIdx]
        guard let vbuf = mesh.vertexBuffer, !mesh.vertices.isEmpty else { return }

        let useRot = mesh.hasRotation && rot != nil
        var modelMat = matrix_identity_float4x4
        var normMat = matrix_identity_float4x4
        if useRot, let r = rot {
            modelMat = simd_float4x4(
                SIMD4<Float>(r.columns.0, 0),
                SIMD4<Float>(r.columns.1, 0),
                SIMD4<Float>(r.columns.2, 0),
                SIMD4<Float>(pos, 1)
            )
            normMat = simd_float4x4(
                SIMD4<Float>(r.columns.0, 0),
                SIMD4<Float>(r.columns.1, 0),
                SIMD4<Float>(r.columns.2, 0),
                SIMD4<Float>(0, 0, 0, 1)
            )
        } else {
            modelMat.columns.3 = SIMD4<Float>(pos, 1)
        }

        var inst = HdModelInstance(
            modelMatrix: modelMat,
            normalMatrix: normMat,
            tintAndFlags: SIMD4<Float>(1, 1, 1, 0),
            windParams: windParams
        )

        enc.setRenderPipelineState(pipelineModelHD)
        enc.setDepthStencilState(depthStateOpaque)
        enc.setVertexBuffer(vbuf, offset: 0, index: 0)
        enc.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms3D>.stride, index: 1)
        enc.setVertexBytes(&inst, length: MemoryLayout<HdModelInstance>.stride, index: 2)
        enc.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms3D>.stride, index: 1)
        enc.setFragmentTexture(shadowMapTex, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: mesh.vertices.count)

        // Emit classic flat ground-projected shadow ONLY when real-time 2048x2048 soft shadow map is toggled off
        if !softShadows && mesh.castsShadow, let t = terrain {
            var shadVerts = [SIMD3<Float>](repeating: .zero, count: mesh.shadowVertices.count)
            for (vi, lv0) in mesh.shadowVertices.enumerated() {
                var lv = lv0
                if useRot, let r = rot { lv = r * lv }
                let wp = pos + lv
                let gx = UInt16(truncatingIfNeeded: Int32(floor(wp.x + camX)))
                let gz = UInt16(truncatingIfNeeded: Int32(floor(wp.z + camZ - Float(0x0E00))))
                let gy = useRot ? t.sampleExact(gx, gz).height : t.sampleCached(gx, gz).height
                shadVerts[vi] = SIMD3<Float>(wp.x, Float(gy) - camY - 8.0, wp.z)
            }
            let shadCol = SIMD4<Float>(0.01, 0.02, 0.05, 0.56)
            for (v0, v1, v2, fn0) in mesh.shadowFaceIndices {
                var drawShad = true
                if useRot, let r = rot {
                    drawShad = (r * fn0).y >= 0
                }
                if drawShad {
                    vertsShadow.append(Vertex3D(pos: shadVerts[v0], normal: .zero, color: shadCol))
                    vertsShadow.append(Vertex3D(pos: shadVerts[v1], normal: .zero, color: shadCol))
                    vertsShadow.append(Vertex3D(pos: shadVerts[v2], normal: .zero, color: shadCol))
                }
            }
        }
    }

    private func collectWorldEntitiesHD(
        game: VirusGameEngine,
        alpha a: Float,
        camXf: Float, camYf: Float, camZf: Float
    ) {
        hdDrawList.removeAll(keepingCapacity: true)
        let terrain = game.terrain
        let centerTx = Int(floor(camXf / 256.0))
        let centerTz = Int(floor(camZf / 256.0))
        let fracX = camXf - Float(centerTx) * 256.0
        let fracZ = camZf - Float(centerTz) * 256.0
        let radarSpin = Mat3Fixed.fromPitchYawFloat(0, (Float(game.frame) + a) * (1024.0 * Float.pi * 2.0 / 65536.0))

        // Scenery objects across extended HD horizon (also cast shadows into 2048x2048 shadow map!)
        for dz in (-12)..<30 {
            let tz = (centerTz + dz) & 255
            let rz = Float(dz * 256) - fracZ + Float(0x0E00)
            if rz < 260.0 || rz > 8400.0 { continue }

            for dx in (-22)..<22 {
                let tx = (centerTx + dx) & 255
                let tb = terrain.tileMap[tz * 256 + tx]
                let obj = tb & 0x1F
                if obj == 0 { continue }

                let rx = Float(dx * 256) - fracX
                if abs(rx) > rz * 1.15 + 600.0 { continue }

                let groundY = smoothSurfaceY[tz * 256 + tx]
                // Skip non-water land scenery if C2 shoreline smoothing submerged the tile rim
                if obj != 0x0C && groundY >= 1374.5 { continue }
                let basePos = SIMD3<Float>(rx, groundY - camYf, rz)
                if obj == 0x0B {
                    hdDrawList.append(HdDrawItem(modelIdx: ModelId.radarBase.rawValue, rot: nil, pos: basePos, castsShadow: true, windParams: .zero))
                    hdDrawList.append(HdDrawItem(modelIdx: ModelId.radarDish.rawValue, rot: radarSpin, pos: basePos + SIMD3<Float>(0, -336, 0), castsShadow: true, windParams: .zero))
                } else if obj == 0x0C {
                    hdDrawList.append(HdDrawItem(modelIdx: ModelId.waterBeast.rawValue, rot: radarSpin, pos: basePos, castsShadow: true, windParams: .zero))
                } else {
                    let mIdx = assets.sceneryTable[Int(tb & 0x3F)]
                    if mIdx != 0xFF {
                        let mi = Int(mIdx)
                        // Foliage trees, palms, and coastal ferns sway gently in the coastal twilight breeze
                        let windAmp: Float = (mi == 22 || mi == 25 || mi == 38 || mi == 42) ? 24.0
                            : (mi == 23 || mi == 24 || mi == 26 || mi == 39 || mi == 40 || mi == 41) ? 18.0
                            : 0.0
                        let wp = windAmp > 0 ? SIMD4<Float>(Float(tx) * 1.37 + Float(tz) * 2.11, windAmp, 0, 0) : .zero
                        hdDrawList.append(HdDrawItem(modelIdx: mi, rot: nil, pos: basePos, castsShadow: true, windParams: wp))
                    }
                }
            }
        }

        // SIGGRAPH #5: Update per-tick world-space aerodynamic trail histories (Lander, Missiles, Fighters, Bombers)
        updateAndEmitRibbonsHD(game: game, alpha: a, camXf: camXf, camYf: camYf, camZf: camZf)

        // Player Lander
        if !game.landerDead {
            let lx = lerpWrap16(game.prevLanderX, game.landerX, a)
            let ly = lerpWrap16(game.prevLanderY, game.landerY, a)
            let lz = lerpWrap16(game.prevLanderZ, game.landerZ, a)
            let relL = worldToCam(wx: lx, wy: ly, wz: lz, camX: camXf, camY: camYf, camZ: camZf)
            let pRad = lerpAngleRad(game.prevLanderPitch, game.landerPitch, a)
            let yRad = lerpAngleRad(game.prevLanderYaw, game.landerYaw, a)
            let rot = Mat3Fixed.fromPitchYawFloat(pRad, yRad)
            hdDrawList.append(HdDrawItem(modelIdx: ModelId.lander.rawValue, rot: rot, pos: relL, castsShadow: true, windParams: .zero))

            if game.landerThrusting {
                let nozzlePos = relL + rot * SIMD3<Float>(0, 34, 0)
                emitGlowQuad(center: nozzlePos, halfSize: 48.0, color: SIMD4<Float>(1.0, 0.72, 0.25, 0.95), sharpness: 3.2, isSmoke: false, into: &vertsParticlesAdd)
            }
        }

        // Enemies & Homing Missiles
        for e in game.enemies where e.active {
            guard let mid = e.modelId else { continue }
            let ex = lerpWrap16(e.prevX, e.x, a)
            let ey = lerpWrap16(e.prevY, e.y, a)
            let ez = lerpWrap16(e.prevZ, e.z, a)
            let rel = worldToCam(wx: ex, wy: ey, wz: ez, camX: camXf, camY: camYf, camZ: camZf)
            if rel.z > 180.0 && rel.z < 9200.0 && abs(rel.x) < 9200.0 {
                hdDrawList.append(HdDrawItem(modelIdx: mid.rawValue, rot: e.modelMat.toFloat3x3(), pos: rel, castsShadow: true, windParams: .zero))
            }
        }

        // 3D Particle Models & Volumetric Soft Glow Particles
        let tumbleRot = game.matTumble.toFloat3x3()
        let wobbleRot = game.matWobble.toFloat3x3()
        let palIdx = game.mode == .playing || game.mode == .dying ? 0 : 3

        for p in game.particles {
            if p.kind == .scorePopup { continue }
            let px = lerpWrap16(p.prevX, p.x, a)
            let py = lerpWrap16(p.prevY, p.y, a)
            let pz = lerpWrap16(p.prevZ, p.z, a)
            let rel = worldToCam(wx: px, wy: py, wz: pz, camX: camXf, camY: camYf, camZ: camZf)
            if rel.z < 140.0 || rel.z > 8800.0 || abs(rel.x) > 8800.0 { continue }

            switch p.kind {
            case .virusBomb:
                hdDrawList.append(HdDrawItem(modelIdx: ModelId.virusBomb.rawValue, rot: wobbleRot, pos: rel, castsShadow: true, windParams: .zero))
            case .debris3D:
                hdDrawList.append(HdDrawItem(modelIdx: ModelId.debris.rawValue, rot: tumbleRot, pos: rel, castsShadow: true, windParams: .zero))
            case .fishR:
                let mid: ModelId = (game.frame & 1) != 0 ? .fishR0 : .fishR1
                let pitch = atan2(Float(p.vy), max(16.0, abs(Float(p.vx)))) * 0.65
                let fishRot = Mat3Fixed.fromPitchYawFloat(pitch, 0)
                hdDrawList.append(HdDrawItem(modelIdx: mid.rawValue, rot: fishRot, pos: rel, castsShadow: false, windParams: .zero))
            case .fishL:
                let mid: ModelId = (game.frame & 1) != 0 ? .fishL0 : .fishL1
                let pitch = atan2(Float(p.vy), max(16.0, abs(Float(p.vx)))) * 0.65
                let fishRot = Mat3Fixed.fromPitchYawFloat(-pitch, 0)
                hdDrawList.append(HdDrawItem(modelIdx: mid.rawValue, rot: fishRot, pos: rel, castsShadow: false, windParams: .zero))
            case .smoke:
                let sz: Float = 28.0 + Float(16 - min(16, p.life)) * 2.2
                emitGlowQuad(center: rel, halfSize: sz, color: SIMD4<Float>(0.18, 0.20, 0.24, 0.42), sharpness: 2.4, isSmoke: true, into: &vertsParticlesAlpha)
            case .exhaust, .explosionEmber:
                let col = assets.colorRGBA(p.color, paletteIndex: palIdx)
                let sz: Float = (p.kind == .exhaust) ? 26.0 : 34.0
                emitGlowQuad(center: rel, halfSize: sz, color: SIMD4<Float>(col.x, col.y, col.z, 0.92), sharpness: 3.4, isSmoke: false, into: &vertsParticlesAdd)
                if !softShadows, let gy = p.groundY {
                    let sPos = SIMD3<Float>(rel.x, Float(gy) - camYf - 6.0, rel.z)
                    emitBillboardQuad(center: sPos, halfSize: 10.0, color: SIMD4<Float>(0, 0, 0, 0.42), into: &vertsShadow)
                }
            case .playerBullet, .enemyBullet:
                let col = (p.kind == .playerBullet) ? SIMD4<Float>(1.0, 0.94, 0.55, 1.0) : SIMD4<Float>(1.0, 0.28, 0.35, 1.0)
                emitGlowQuad(center: rel, halfSize: 28.0, color: col, sharpness: 4.5, isSmoke: false, into: &vertsParticlesAdd)
            default:
                let col = assets.colorRGBA(p.color, paletteIndex: palIdx)
                emitGlowQuad(center: rel, halfSize: 22.0, color: SIMD4<Float>(col.x, col.y, col.z, 0.88), sharpness: 3.6, isSmoke: false, into: &vertsParticlesAdd)
            }
        }

        // Attractor electric lightning beams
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
                emitBeamSegment(a: pts[k], b: pts[k + 1], halfWidth: 16.0, color: SIMD4<Float>(1.2, 2.6, 3.8, 1.0))
                emitBeamSegment(a: pts[k], b: pts[k + 1], halfWidth: 6.0, color: SIMD4<Float>(3.8, 4.4, 5.2, 1.0))
            }
        }
    }

    private func renderCollectedEntitiesHD(
        enc: MTLRenderCommandEncoder,
        uniforms: inout Uniforms3D,
        game: VirusGameEngine,
        camXf: Float, camYf: Float, camZf: Float
    ) {
        let terrain = game.terrain
        for item in hdDrawList {
            drawHdModel(enc: enc, uniforms: &uniforms, modelIdx: item.modelIdx, rot: item.rot, pos: item.pos,
                        windParams: item.windParams, terrain: terrain, camX: camXf, camY: camYf, camZ: camZf)
        }
    }

    // MARK: - SIGGRAPH #5: HDR Aerodynamic Ribbon Trails

    private func wrapDelta16(_ a: Float, _ b: Float) -> Float {
        var d = (a - b).truncatingRemainder(dividingBy: 65536.0)
        if d > 32768.0 { d -= 65536.0 }
        if d < -32768.0 { d += 65536.0 }
        return d
    }

    private func appendTrailSample(key: UInt64, pt: TrailPoint, maxSamples: Int) {
        var arr = trailHistory[key] ?? []
        if let prev = arr.first {
            // Reset trail cleanly if entity teleported / respawned across the map
            let dx = wrapDelta16(pt.wx, prev.wx)
            let dy = wrapDelta16(pt.wy, prev.wy)
            let dz = wrapDelta16(pt.wz, prev.wz)
            if dx * dx + dy * dy + dz * dz > 1600.0 * 1600.0 {
                arr.removeAll(keepingCapacity: true)
            }
        }
        arr.insert(pt, at: 0)
        if arr.count > maxSamples {
            arr.removeLast(arr.count - maxSamples)
        }
        trailHistory[key] = arr
    }

    private func emitRibbonStrip(
        headCamPos: SIMD3<Float>,
        history: [TrailPoint],
        camXf: Float, camYf: Float, camZf: Float,
        headWidth: Float,
        color: SIMD3<Float>,
        hdrGain: Float
    ) {
        guard !history.isEmpty, hdrGain > 0.05 else { return }
        var pts: [SIMD3<Float>] = []
        pts.reserveCapacity(history.count + 1)
        pts.append(headCamPos)
        for s in history {
            let p = worldToCam(wx: s.wx, wy: s.wy, wz: s.wz, camX: camXf, camY: camYf, camZ: camZf)
            if let prev = pts.last, simd_length_squared(p - prev) > 1800.0 * 1800.0 {
                break
            }
            // Skip near-duplicate points right at head so tangent never degenerates
            if let prev = pts.last, simd_length_squared(p - prev) < 36.0 {
                continue
            }
            pts.append(p)
        }
        guard pts.count >= 2 else { return }

        // One pass of Chaikin corner-cutting smooths tight 25 Hz banking arcs into silky splines
        if pts.count >= 3 {
            var smooth: [SIMD3<Float>] = []
            smooth.reserveCapacity(pts.count * 2)
            smooth.append(pts[0])
            for i in 0..<(pts.count - 1) {
                let a = pts[i], b = pts[i + 1]
                smooth.append(a * 0.75 + b * 0.25)
                smooth.append(a * 0.25 + b * 0.75)
            }
            smooth.append(pts[pts.count - 1])
            pts = smooth
        }

        let col4 = SIMD4<Float>(color.x, color.y, color.z, hdrGain)
        let nSeg = pts.count - 1
        var prevL = SIMD3<Float>.zero
        var prevR = SIMD3<Float>.zero
        var prevU: Float = 0.0

        for i in 0..<pts.count {
            let p = pts[i]
            let u = Float(i) / Float(nSeg)
            let tangent: SIMD3<Float>
            if i == 0 {
                tangent = pts[1] - pts[0]
            } else if i == pts.count - 1 {
                tangent = pts[i] - pts[i - 1]
            } else {
                tangent = pts[i + 1] - pts[i - 1]
            }
            let viewDir = -p
            var side = simd_cross(tangent, viewDir)
            let sl = simd_length(side)
            if sl > 0.001 {
                side /= sl
            } else {
                side = SIMD3<Float>(1, 0, 0)
            }
            let hw = headWidth * (1.0 - 0.85 * u)
            let curL = p - side * hw
            let curR = p + side * hw

            if i > 0 && p.z > 120.0 && pts[i - 1].z > 120.0 {
                vertsRibbonsHD.append(RibbonVertexHD(pos: prevL, uv: SIMD2<Float>(prevU, -1.0), color: col4))
                vertsRibbonsHD.append(RibbonVertexHD(pos: prevR, uv: SIMD2<Float>(prevU,  1.0), color: col4))
                vertsRibbonsHD.append(RibbonVertexHD(pos: curR,  uv: SIMD2<Float>(u,      1.0), color: col4))
                vertsRibbonsHD.append(RibbonVertexHD(pos: prevL, uv: SIMD2<Float>(prevU, -1.0), color: col4))
                vertsRibbonsHD.append(RibbonVertexHD(pos: curR,  uv: SIMD2<Float>(u,      1.0), color: col4))
                vertsRibbonsHD.append(RibbonVertexHD(pos: curL,  uv: SIMD2<Float>(u,     -1.0), color: col4))
            }
            prevL = curL; prevR = curR; prevU = u
        }
    }

    func recordTrailTick(game: VirusGameEngine) {
        if game.mode != .playing && game.mode != .dying {
            trailHistory.removeAll(keepingCapacity: true)
            hasTrailFrame = false
            return
        }

        let tickAdvanced = !hasTrailFrame || (game.frame != lastTrailFrame)
        guard tickAdvanced else { return }
        lastTrailFrame = game.frame
        hasTrailFrame = true

        var liveKeys = Set<UInt64>()

        // Homing Missiles, Fighters & Bombers (Lander uses its bottom thruster flame instead of side contrails)
        for e in game.enemies where e.active && e.modelId != nil {
            let rot = e.modelMat.toFloat3x3()
            let bw = SIMD3<Float>(Float(e.x), Float(e.y), Float(e.z))
            let k0 = (UInt64(e.id) << 2) | 0
            let k1 = (UInt64(e.id) << 2) | 1
            switch e.kind {
            case .missile:
                let tail = rot * SIMD3<Float>(-104, 0, 0)
                appendTrailSample(key: k0, pt: TrailPoint(wx: bw.x + tail.x, wy: bw.y + tail.y, wz: bw.z + tail.z), maxSamples: 18)
                liveKeys.insert(k0)
            case .fighter:
                let wL = rot * SIMD3<Float>(-160, 0, -160)
                let wR = rot * SIMD3<Float>(-160, 0,  160)
                appendTrailSample(key: k0, pt: TrailPoint(wx: bw.x + wL.x, wy: bw.y + wL.y, wz: bw.z + wL.z), maxSamples: 16)
                appendTrailSample(key: k1, pt: TrailPoint(wx: bw.x + wR.x, wy: bw.y + wR.y, wz: bw.z + wR.z), maxSamples: 16)
                liveKeys.insert(k0); liveKeys.insert(k1)
            case .bomber:
                let wL = rot * SIMD3<Float>(0, 0, -336)
                let wR = rot * SIMD3<Float>(0, 0,  336)
                appendTrailSample(key: k0, pt: TrailPoint(wx: bw.x + wL.x, wy: bw.y + wL.y, wz: bw.z + wL.z), maxSamples: 14)
                appendTrailSample(key: k1, pt: TrailPoint(wx: bw.x + wR.x, wy: bw.y + wR.y, wz: bw.z + wR.z), maxSamples: 14)
                liveKeys.insert(k0); liveKeys.insert(k1)
            default:
                break
            }
        }

        // Prune destroyed/landed trails
        for key in trailHistory.keys where !liveKeys.contains(key) {
            trailHistory.removeValue(forKey: key)
        }
    }

    private func updateAndEmitRibbonsHD(
        game: VirusGameEngine,
        alpha a: Float,
        camXf: Float, camYf: Float, camZf: Float
    ) {
        recordTrailTick(game: game)
        guard game.mode == .playing || game.mode == .dying else { return }

        // Emit 120 Hz head-pinned ribbons for Homing Missiles, Fighters & Bombers
        for e in game.enemies where e.active && e.modelId != nil {
            let ex = lerpWrap16(e.prevX, e.x, a)
            let ey = lerpWrap16(e.prevY, e.y, a)
            let ez = lerpWrap16(e.prevZ, e.z, a)
            let rel = worldToCam(wx: ex, wy: ey, wz: ez, camX: camXf, camY: camYf, camZ: camZf)
            guard rel.z > 160.0 && rel.z < 9200.0 && abs(rel.x) < 9200.0 else { continue }
            let rot = e.modelMat.toFloat3x3()
            let k0 = (UInt64(e.id) << 2) | 0
            let k1 = (UInt64(e.id) << 2) | 1

            switch e.kind {
            case .missile:
                if let h0 = trailHistory[k0] {
                    emitRibbonStrip(headCamPos: rel + rot * SIMD3<Float>(-104, 0, 0), history: h0, camXf: camXf, camYf: camYf, camZf: camZf, headWidth: 32.0, color: SIMD3<Float>(1.0, 0.56, 0.16), hdrGain: 3.4)
                }
            case .fighter:
                if let h0 = trailHistory[k0] {
                    emitRibbonStrip(headCamPos: rel + rot * SIMD3<Float>(-160, 0, -160), history: h0, camXf: camXf, camYf: camYf, camZf: camZf, headWidth: 18.0, color: SIMD3<Float>(1.0, 0.18, 0.44), hdrGain: 2.3)
                }
                if let h1 = trailHistory[k1] {
                    emitRibbonStrip(headCamPos: rel + rot * SIMD3<Float>(-160, 0,  160), history: h1, camXf: camXf, camYf: camYf, camZf: camZf, headWidth: 18.0, color: SIMD3<Float>(1.0, 0.18, 0.44), hdrGain: 2.3)
                }
            case .bomber:
                if let h0 = trailHistory[k0] {
                    emitRibbonStrip(headCamPos: rel + rot * SIMD3<Float>(0, 0, -336), history: h0, camXf: camXf, camYf: camYf, camZf: camZf, headWidth: 20.0, color: SIMD3<Float>(0.62, 0.36, 1.0), hdrGain: 1.9)
                }
                if let h1 = trailHistory[k1] {
                    emitRibbonStrip(headCamPos: rel + rot * SIMD3<Float>(0, 0,  336), history: h1, camXf: camXf, camYf: camYf, camZf: camZf, headWidth: 20.0, color: SIMD3<Float>(0.62, 0.36, 1.0), hdrGain: 1.9)
                }
            default:
                break
            }
        }
    }

    private func flushRibbonsHD(enc: MTLRenderCommandEncoder, uniforms: inout Uniforms3D) {
        guard !vertsRibbonsHD.isEmpty else { return }
        enc.setRenderPipelineState(pipelineRibbonHD)
        enc.setDepthStencilState(depthStateParticle)
        enc.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms3D>.stride, index: 1)
        vertsRibbonsHD.withUnsafeBytes { raw in
            if let buf = device.makeBuffer(bytes: raw.baseAddress!, length: raw.count, options: .storageModeShared) {
                enc.setVertexBuffer(buf, offset: 0, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertsRibbonsHD.count)
            }
        }
    }

    private func emitGlowQuad(center: SIMD3<Float>, halfSize: Float, color: SIMD4<Float>, sharpness: Float, isSmoke: Bool, into buf: inout [ParticleVertexHD]) {
        let p0 = center + SIMD3<Float>(-halfSize, -halfSize, 0)
        let p1 = center + SIMD3<Float>(halfSize, -halfSize, 0)
        let p2 = center + SIMD3<Float>(halfSize, halfSize, 0)
        let p3 = center + SIMD3<Float>(-halfSize, halfSize, 0)
        let fl = SIMD2<Float>(sharpness, isSmoke ? 1.0 : 0.0)
        buf.append(ParticleVertexHD(pos: p0, uv: SIMD2<Float>(-1, -1), color: color, flags: fl))
        buf.append(ParticleVertexHD(pos: p1, uv: SIMD2<Float>(1, -1), color: color, flags: fl))
        buf.append(ParticleVertexHD(pos: p2, uv: SIMD2<Float>(1, 1), color: color, flags: fl))
        buf.append(ParticleVertexHD(pos: p0, uv: SIMD2<Float>(-1, -1), color: color, flags: fl))
        buf.append(ParticleVertexHD(pos: p2, uv: SIMD2<Float>(1, 1), color: color, flags: fl))
        buf.append(ParticleVertexHD(pos: p3, uv: SIMD2<Float>(-1, 1), color: color, flags: fl))
    }

    private func flushShadowsAndBeams(enc: MTLRenderCommandEncoder, uniforms: inout Uniforms3D, hdr: Bool = false) {
        if !vertsOpaque.isEmpty {
            enc.setRenderPipelineState(hdr ? pipeline3DOpaqueHDR : pipeline3DOpaque)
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
            enc.setRenderPipelineState(hdr ? pipeline3DAlphaHDR : pipeline3DAlpha)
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

    private func flushParticlesHD(enc: MTLRenderCommandEncoder, uniforms: inout Uniforms3D) {
        if !vertsParticlesAlpha.isEmpty {
            enc.setRenderPipelineState(pipelineParticleAlphaHD)
            enc.setDepthStencilState(depthStateParticle)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms3D>.stride, index: 1)
            vertsParticlesAlpha.withUnsafeBytes { raw in
                if let buf = device.makeBuffer(bytes: raw.baseAddress!, length: raw.count, options: .storageModeShared) {
                    enc.setVertexBuffer(buf, offset: 0, index: 0)
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertsParticlesAlpha.count)
                }
            }
        }
        if !vertsParticlesAdd.isEmpty {
            enc.setRenderPipelineState(pipelineParticleAddHD)
            enc.setDepthStencilState(depthStateParticle)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms3D>.stride, index: 1)
            vertsParticlesAdd.withUnsafeBytes { raw in
                if let buf = device.makeBuffer(bytes: raw.baseAddress!, length: raw.count, options: .storageModeShared) {
                    enc.setVertexBuffer(buf, offset: 0, index: 0)
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertsParticlesAdd.count)
                }
            }
        }
    }

    // MARK: - Classic 1988 3D World Geometry Builder (Toggleable via H)

    private func buildStarfield(camX: Float, camZ: Float) {
        let starNormal = SIMD3<Float>(0, 0, -2)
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

    private func buildWorld3DClassic(game: VirusGameEngine, alpha a: Float) {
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

        for dz in (-nearTiles)..<farTiles {
            let tz0 = (centerTz + dz) & 255
            let tz1 = (centerTz + dz + 1) & 255
            let rz0 = Float(dz * 256) - fracZ + Float(0x0E00)
            let rz1 = rz0 + 256.0
            if rz1 < 120.0 { continue }

            for dx in (-halfTiles)..<halfTiles {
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
                let col = assets.colorRGBA(colIdx, paletteIndex: palIdx)

                let p00 = SIMD3<Float>(rx0, Float(s00.height) - camYf, rz0)
                let p10 = SIMD3<Float>(rx1, Float(s10.height) - camYf, rz0)
                let p01 = SIMD3<Float>(rx0, Float(s01.height) - camYf, rz1)
                let p11 = SIMD3<Float>(rx1, Float(s11.height) - camYf, rz1)

                let nA = simd_normalize(simd_cross(p10 - p00, p01 - p00))
                let nB = simd_normalize(simd_cross(p11 - p10, p01 - p10))

                vertsOpaque.append(Vertex3D(pos: p00, normal: nA, color: col))
                vertsOpaque.append(Vertex3D(pos: p10, normal: nA, color: col))
                vertsOpaque.append(Vertex3D(pos: p01, normal: nA, color: col))
                vertsOpaque.append(Vertex3D(pos: p10, normal: nB, color: col))
                vertsOpaque.append(Vertex3D(pos: p11, normal: nB, color: col))
                vertsOpaque.append(Vertex3D(pos: p01, normal: nB, color: col))

                let obj = tb & 0x1F
                if obj != 0 && rz0 > 300.0 && rz0 < (extendedHorizon ? 6400.0 : 3200.0) {
                    let basePos = p00
                    if obj == 0x0B {
                        emitModel3D(modelIdx: ModelId.radarBase.rawValue, rot: nil, pos: basePos, terrain: terrain, camX: camXf, camY: camYf, camZ: camZf, paletteIdx: palIdx)
                        emitModel3D(modelIdx: ModelId.radarDish.rawValue, rot: radarSpin, pos: basePos + SIMD3<Float>(0, -336, 0), terrain: terrain, camX: camXf, camY: camYf, camZ: camZf, paletteIdx: palIdx)
                    } else if obj == 0x0C {
                        emitModel3D(modelIdx: ModelId.waterBeast.rawValue, rot: radarSpin, pos: basePos, terrain: terrain, camX: camXf, camY: camYf, camZ: camZf, paletteIdx: palIdx)
                    } else {
                        let mIdx = assets.sceneryTable[Int(tb & 0x3F)]
                        if mIdx != 0xFF {
                            emitModel3D(modelIdx: Int(mIdx), rot: nil, pos: basePos, terrain: terrain, camX: camXf, camY: camYf, camZ: camZf, paletteIdx: palIdx)
                        }
                    }
                }
            }
        }

        if !game.landerDead {
            let lx = lerpWrap16(game.prevLanderX, game.landerX, a)
            let ly = lerpWrap16(game.prevLanderY, game.landerY, a)
            let lz = lerpWrap16(game.prevLanderZ, game.landerZ, a)
            let relL = worldToCam(wx: lx, wy: ly, wz: lz, camX: camXf, camY: camYf, camZ: camZf)
            let pRad = lerpAngleRad(game.prevLanderPitch, game.landerPitch, a)
            let yRad = lerpAngleRad(game.prevLanderYaw, game.landerYaw, a)
            let rot = Mat3Fixed.fromPitchYawFloat(pRad, yRad)
            emitModel3D(modelIdx: ModelId.lander.rawValue, rot: rot, pos: relL, terrain: terrain, camX: camXf, camY: camYf, camZ: camZf, paletteIdx: palIdx)
        }

        let maxDrawZ: Float = extendedHorizon ? 6800.0 : 3600.0
        for e in game.enemies where e.active {
            guard let mid = e.modelId else { continue }
            let ex = lerpWrap16(e.prevX, e.x, a)
            let ey = lerpWrap16(e.prevY, e.y, a)
            let ez = lerpWrap16(e.prevZ, e.z, a)
            let rel = worldToCam(wx: ex, wy: ey, wz: ez, camX: camXf, camY: camYf, camZ: camZf)
            if rel.z > 200.0 && rel.z < maxDrawZ && abs(rel.x) < maxDrawZ {
                emitModel3D(modelIdx: mid.rawValue, rot: e.modelMat.toFloat3x3(), pos: rel, terrain: terrain, camX: camXf, camY: camYf, camZ: camZf, paletteIdx: palIdx)
            }
        }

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
            case .virusBomb: emitModel3D(modelIdx: ModelId.virusBomb.rawValue, rot: wobbleRot, pos: rel, terrain: terrain, camX: camXf, camY: camYf, camZ: camZf, paletteIdx: palIdx)
            case .debris3D: emitModel3D(modelIdx: ModelId.debris.rawValue, rot: tumbleRot, pos: rel, terrain: terrain, camX: camXf, camY: camYf, camZ: camZf, paletteIdx: palIdx)
            case .fishR: emitModel3D(modelIdx: ((game.frame & 1) != 0 ? ModelId.fishR0 : ModelId.fishR1).rawValue, rot: tumbleRot, pos: rel, terrain: terrain, camX: camXf, camY: camYf, camZ: camZf, paletteIdx: palIdx)
            case .fishL: emitModel3D(modelIdx: ((game.frame & 1) != 0 ? ModelId.fishL0 : ModelId.fishL1).rawValue, rot: tumbleRot, pos: rel, terrain: terrain, camX: camXf, camY: camYf, camZ: camZf, paletteIdx: palIdx)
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
        modelIdx: Int, rot: simd_float3x3?, pos: SIMD3<Float>,
        terrain: VirusTerrain?, camX: Float, camY: Float, camZ: Float, paletteIdx: Int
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
                shadVerts[vi] = SIMD3<Float>(wp.x, Float(gy) - camY - 6.0, wp.z)
            }
        }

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

        for f in mesh.faces {
            var fn = SIMD3<Float>(Float(f.nx), Float(f.ny), Float(f.nz))
            if useRot, let r = rot {
                fn = r * fn
                if simd_dot(fn, pos) > 0 { continue }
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
        flushShadowsAndBeams(enc: enc, uniforms: &uniforms)
    }

    // MARK: - 2D Overlay, 256x256 HD Tactical Radar & Retina High-DPI Typography

    private func toNdc(_ x: Float, _ y: Float) -> SIMD2<Float> {
        SIMD2<Float>(x / 160.0 - 1.0, 1.0 - y / 100.0)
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

    private func addTri2D(_ x0: Float, _ y0: Float, _ x1: Float, _ y1: Float, _ x2: Float, _ y2: Float, color: SIMD4<Float>) {
        verts2DSolid.append(Vertex2D(pos: toNdc(x0, y0), uv: .zero, color: color))
        verts2DSolid.append(Vertex2D(pos: toNdc(x1, y1), uv: .zero, color: color))
        verts2DSolid.append(Vertex2D(pos: toNdc(x2, y2), uv: .zero, color: color))
    }

    private func addClassicGlyph(_ x: Float, _ y: Float, color: SIMD4<Float>, ch: UInt8) -> Float {
        if ch < 32 { return x }
        var idx = Int(ch) - 32
        if idx >= 108 { idx = 0 }
        let gx = Float((idx % 16) * 8) / 128.0
        let gy = Float((idx / 16) * 9) / 72.0
        let gw: Float = 8.0 / 128.0
        let gh: Float = 9.0 / 72.0
        let p0 = toNdc(x, y), p1 = toNdc(x + 8, y)
        let p2 = toNdc(x + 8, y + 9), p3 = toNdc(x, y + 9)
        verts2DFont.append(Vertex2D(pos: p0, uv: SIMD2<Float>(gx, gy), color: color))
        verts2DFont.append(Vertex2D(pos: p1, uv: SIMD2<Float>(gx + gw, gy), color: color))
        verts2DFont.append(Vertex2D(pos: p2, uv: SIMD2<Float>(gx + gw, gy + gh), color: color))
        verts2DFont.append(Vertex2D(pos: p0, uv: SIMD2<Float>(gx, gy), color: color))
        verts2DFont.append(Vertex2D(pos: p2, uv: SIMD2<Float>(gx + gw, gy + gh), color: color))
        verts2DFont.append(Vertex2D(pos: p3, uv: SIMD2<Float>(gx, gy + gh), color: color))
        let adv = assets.font[idx * 10 + 9]
        return x + Float(adv > 0 ? adv : 5)
    }

    private func addRetinaText(_ x: Float, _ y: Float, size: Float = 9.2, color: SIMD4<Float>, text: String) {
        var cx = x
        let cellW = size * 0.92
        let cellH = size * 1.05
        for ch in text.utf8 {
            if ch < 32 || ch >= 127 { cx += size * 0.45; continue }
            let g = retinaFont.glyphs[Int(ch) - 32]
            let p0 = toNdc(cx, y - 0.8)
            let p1 = toNdc(cx + cellW, y - 0.8)
            let p2 = toNdc(cx + cellW, y - 0.8 + cellH)
            let p3 = toNdc(cx, y - 0.8 + cellH)
            verts2DRetinaFont.append(Vertex2D(pos: p0, uv: SIMD2<Float>(g.u0, g.v0), color: color))
            verts2DRetinaFont.append(Vertex2D(pos: p1, uv: SIMD2<Float>(g.u1, g.v0), color: color))
            verts2DRetinaFont.append(Vertex2D(pos: p2, uv: SIMD2<Float>(g.u1, g.v1), color: color))
            verts2DRetinaFont.append(Vertex2D(pos: p0, uv: SIMD2<Float>(g.u0, g.v0), color: color))
            verts2DRetinaFont.append(Vertex2D(pos: p2, uv: SIMD2<Float>(g.u1, g.v1), color: color))
            verts2DRetinaFont.append(Vertex2D(pos: p3, uv: SIMD2<Float>(g.u0, g.v1), color: color))
            cx += g.advanceNorm * cellW
        }
    }

    private func measureHudTextWidth(_ text: String, size: Float = 8.4) -> Float {
        if hdMode {
            let cellW = size * 0.92
            var w: Float = 0
            for ch in text.utf8 {
                if ch < 32 || ch >= 127 { w += size * 0.45; continue }
                w += retinaFont.glyphs[Int(ch) - 32].advanceNorm * cellW
            }
            return w
        } else {
            var w: Float = 0
            for ch in text.utf8 {
                if ch < 32 { continue }
                let idx = min(Int(ch) - 32, 107)
                let adv = assets.font[idx * 10 + 9]
                w += Float(adv > 0 ? adv : 5)
            }
            return w
        }
    }

    private func addCenteredHudText(centerX: Float = 160.0, y: Float, size: Float = 8.4, color: SIMD4<Float>, text: String) {
        let w = measureHudTextWidth(text, size: size)
        addHudText(centerX - w * 0.5, y, size: size, color: color, text: text)
    }

    private func addHudText(_ x: Float, _ y: Float, size: Float = 8.4, color: SIMD4<Float>, text: String) {
        if hdMode {
            addRetinaText(x, y, size: size, color: color, text: text)
        } else {
            var cx = x
            for ch in text.utf8 { cx = addClassicGlyph(cx, y, color: color, ch: ch) }
        }
    }

    private func addHudBar(game: VirusGameEngine, fullWidth: Bool) {
        let startX: Float = fullWidth ? 0 : 64
        if hdMode {
            // Authentic 1988 Virus beveled Amiga steel-slate tactical HUD bar
            addRect(startX, 0, 320 - startX, 16, color: SIMD4<Float>(0.04, 0.06, 0.10, 0.88))
            addRect(startX, 14.8, 320 - startX, 0.6, color: SIMD4<Float>(0.42, 0.50, 0.62, 0.80))
            addRect(startX, 15.4, 320 - startX, 0.7, color: SIMD4<Float>(0.02, 0.03, 0.06, 0.95))

            let labelCol = SIMD4<Float>(0.62, 0.74, 0.86, 0.95)
            let valCol = SIMD4<Float>(0.98, 0.99, 1.0, 1.0)
            addRetinaText(76, 1.2, size: 5.8, color: labelCol, text: "SCORE")
            addRetinaText(76, 7.6, size: 8.0, color: valCol, text: "\(game.score)")

            addRetinaText(206, 1.2, size: 5.8, color: labelCol, text: "WAVE")
            addRetinaText(212, 7.6, size: 8.0, color: SIMD4<Float>(1.0, 0.90, 0.34, 1.0), text: "\(game.wave + 1)")

            addRetinaText(256, 1.2, size: 5.8, color: labelCol, text: "HI-SCORE")
            addRetinaText(256, 7.6, size: 8.0, color: valCol, text: "\(game.highScore)")

            // Crisp vector green delta-lander life icons & red missiles (or golden CHEAT badge)
            if game.cheatInfiniteLives {
                addRetinaText(128, 1.2, size: 5.8, color: SIMD4<Float>(1.0, 0.86, 0.24, 1.0), text: "CHEAT MODE")
                addRetinaText(126, 7.8, size: 6.8, color: SIMD4<Float>(0.24, 0.96, 0.44, 1.0), text: "INF LIVES/MSL")
            } else {
                for i in 0..<min(game.lives, 8) {
                    let lx = Float(168 - i * 9)
                    addTri2D(lx, 8.0, lx + 6.5, 4.0, lx + 6.5, 12.0, color: SIMD4<Float>(0.18, 0.92, 0.36, 1.0))
                    addTri2D(lx + 1.5, 8.0, lx + 6.5, 5.2, lx + 6.5, 8.0, color: SIMD4<Float>(0.55, 1.0, 0.68, 1.0))
                }
                for i in 0..<min(Int(game.missiles), 8) {
                    let mx = 198.0 - Float(i) * 7.5
                    addTri2D(mx, 9.5, mx + 5.5, 6.2, mx + 5.5, 12.8, color: SIMD4<Float>(1.0, 0.24, 0.28, 1.0))
                    addRect(mx + 4.5, 8.5, 2.0, 2.0, color: SIMD4<Float>(1.0, 0.85, 0.25, 1.0))
                }
            }
        } else {
            addRect(startX, 0, 320 - startX, 15, color: assets.colorRGBA(14))
            addRect(startX, 15, 320 - startX, 1, color: assets.colorRGBA(6))
            addHudText(81, 0, color: assets.colorRGBA(6), text: "score")
            addHudText(205, 0, color: assets.colorRGBA(6), text: "wave")
            addHudText(264, 0, color: assets.colorRGBA(6), text: "hi-score")
            addHudText(104, 6, color: assets.colorRGBA(15), text: "\(game.score)")
            addHudText(218, 6, color: assets.colorRGBA(15), text: "\(game.wave + 1)")
            addHudText(262, 6, color: assets.colorRGBA(15), text: "\(game.highScore)")

            if game.cheatInfiniteLives {
                addHudText(142, 4, color: assets.colorRGBA(7), text: "INF L/M")
            } else {
                for i in 0..<min(game.lives, 8) {
                    if (game.frame & 4) == 0 || i != game.lives - 1 || game.mode != .playing {
                        _ = addClassicGlyph(Float(172 - i * 8), 3, color: assets.colorRGBA(2), ch: 0x7E)
                    }
                }
                for i in 0..<min(Int(game.missiles), 8) {
                    _ = addClassicGlyph(Float(200 - i * 8), 3, color: assets.colorRGBA(3), ch: 0x7F)
                }
            }
        }
    }

    private func updateRadarHD(game: VirusGameEngine) {
        let terrain = game.terrain
        let hm = terrain.heightMap
        let tm = terrain.tileMap
        let padLim = Int(terrain.padLimit >> 8)
        let sweepAngle = Float(game.frame) * 0.09
        let sweepCos = cos(sweepAngle), sweepSin = sin(sweepAngle)

        // Render full 256x256 world heightmap with crisp relief shading & live infection zones!
        // Match Virus's exact radar mapping: rx = (tx + 128) & 255, ry = (- (tz + 128)) & 255
        for ry in 0..<256 {
            let tz = (256 - ry - 128) & 255
            let rowOff = tz * 256
            let prevRowOff = ((tz - 1) & 255) * 256
            let dy = Float(ry - 128)
            for rx in 0..<256 {
                let tx = (rx + 128) & 255
                let idx = rowOff + tx
                let tb = tm[idx]

                // Check radar blackout from destroyed radar towers (same 64x64 cell visibility!)
                if terrain.radarMap[(ry >> 2) * 64 + (rx >> 2)] == 0 {
                    radarRgbaHD[ry * 256 + rx] = 0xEE05_0812
                    continue
                }

                let hVal = Int(hm[idx])
                let hPrev = Int(hm[prevRowOff + tx])
                let slope = Float(hPrev - hVal) * 0.09

                var r: Float, g: Float, b: Float
                if tx < padLim && tz < padLim {
                    // Bright crisp launchpad marker
                    r = 0.86; g = 0.90; b = 0.96
                } else if (tb & 0x20) != 0 {
                    // Pulsing red-magenta infected zone
                    r = 0.96; g = 0.14; b = 0.34
                } else {
                    let h16 = Int16(bitPattern: (UInt16(hVal) &<< 3) &+ 0xFD68)
                    if h16 >= VirusTerrain.seaLevel {
                        r = 0.07; g = 0.17; b = 0.48
                    } else if h16 > VirusTerrain.shoreLevel {
                        r = 0.78; g = 0.72; b = 0.28
                    } else {
                        let elevNorm = min(1.0, max(0.0, Float(VirusTerrain.shoreLevel - h16) / 480.0))
                        r = 0.12 + elevNorm * 0.34 + slope
                        g = 0.44 + elevNorm * 0.34 + slope
                        b = 0.16 + elevNorm * 0.10 + slope * 0.5
                    }
                }

                // Subtle rotating tactical sonar sweep cone
                let dx = Float(rx - 128)
                let dist = sqrt(dx * dx + dy * dy)
                if dist > 2.0 && dist < 126.0 {
                    let dotS = (dx * sweepCos + dy * sweepSin) / dist
                    let crossS = (dx * sweepSin - dy * sweepCos) / dist
                    if dotS > 0.82 && crossS > 0.0 {
                        let glow = (dotS - 0.82) / 0.18 * 0.28
                        g = min(1.0, g + glow)
                        b = min(1.0, b + glow * 0.8)
                    }
                }

                let ri = UInt32(max(0, min(255, Int(r * 255))))
                let gi = UInt32(max(0, min(255, Int(g * 255))))
                let bi = UInt32(max(0, min(255, Int(b * 255))))
                radarRgbaHD[ry * 256 + rx] = 0xE800_0000 | (bi << 16) | (gi << 8) | ri
            }
        }

        // Bold high-contrast tactical radar spots (dark outline + vivid glowing core)
        let pal = assets.palettesU32[0]
        let playerRx = Int((UInt16(bitPattern: game.landerX) &+ 0x8000) >> 8) & 255
        let playerRy = Int((0 &- (UInt16(bitPattern: game.landerZ) &+ 0x8000)) >> 8) & 255

        for b in game.blips {
            let rx = Int((b.wx &+ 0x8000) >> 8) & 255
            let ry = Int((0 &- (b.wz &+ 0x8000)) >> 8) & 255
            if terrain.radarMap[(ry >> 2) * 64 + (rx >> 2)] == 0 { continue }

            let isPlayer = (abs(rx - playerRx) <= 1 && abs(ry - playerRy) <= 1 && b.color == 15)
            // Boost enemy colors to crisp high-visibility tactical markers (bright red/orange/yellow/white)
            let rawCol = pal[Int(b.color & 15)] | 0xFF00_0000
            let coreCol: UInt32 = isPlayer ? 0xFFFF_FFFF : (b.color == 0 ? 0xFF22_33FF : rawCol)
            let ringCol: UInt32 = 0xFF04_060E

            if isPlayer {
                // Crisp 11x11 player diamond + crosshair
                for oy in (-5)...5 {
                    for ox in (-5)...5 {
                        let md = abs(ox) + abs(oy)
                        if md <= 5 {
                            let px = (rx + ox) & 255
                            let py = (ry + oy) & 255
                            radarRgbaHD[py * 256 + px] = (md <= 3) ? coreCol : ringCol
                        }
                    }
                }
            } else {
                // Bold 11x11 circular enemy spot with dark contrast border + bright core
                for oy in (-5)...5 {
                    for ox in (-5)...5 {
                        let d2 = ox * ox + oy * oy
                        if d2 <= 25 {
                            let px = (rx + ox) & 255
                            let py = (ry + oy) & 255
                            if d2 <= 13 {
                                radarRgbaHD[py * 256 + px] = coreCol
                            } else {
                                radarRgbaHD[py * 256 + px] = ringCol
                            }
                        }
                    }
                }
            }
        }

        radarRgbaHD.withUnsafeBytes { raw in
            radarTextureHD.replace(region: MTLRegionMake2D(0, 0, 256, 256), mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: 256 * 4)
        }
    }

    private func buildWorldHud(game: VirusGameEngine, alpha a: Float, enc: MTLRenderCommandEncoder) {
        if hdMode {
            updateRadarHD(game: game)
            drawTexturedRect(enc: enc, texture: radarTextureHD, x: 0, y: 0, w: 64, h: 64, tint: SIMD4<Float>(1, 1, 1, 0.94), linear: true)
            // Crisp beveled Amiga steel radar frame
            addRect(0, 63.0, 64, 0.6, color: SIMD4<Float>(0.42, 0.50, 0.62, 0.85))
            addRect(63.0, 0, 0.6, 64, color: SIMD4<Float>(0.42, 0.50, 0.62, 0.85))
            addRect(0, 63.6, 64, 0.6, color: SIMD4<Float>(0.02, 0.03, 0.06, 0.95))
            addRect(63.6, 0, 0.6, 64, color: SIMD4<Float>(0.02, 0.03, 0.06, 0.95))
        } else {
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
            drawTexturedRect(enc: enc, texture: radarTexture, x: 0, y: 0, w: 64, h: 64, tint: SIMD4<Float>(1, 1, 1, 1), linear: false)
        }

        addHudBar(game: game, fullWidth: false)

        // Fuel bar (amber-orange) & Altitude bar (emerald-cyan)
        var showFuel = game.fuel > 0
        if game.landerAirborne && game.fuel <= 0x02AA {
            showFuel = game.fuel < 0x0155 ? (game.frame & 2) == 0 : (game.frame & 4) == 0
        }
        if hdMode {
            addRect(65, 17.5, 250, 2.5, color: SIMD4<Float>(0.02, 0.04, 0.08, 0.65))
            if showFuel {
                let fw = min(250.0, Float(game.fuel >> 4))
                let fCol = game.fuel <= 0x02AA ? SIMD4<Float>(1.0, 0.25, 0.18, 1.0) : SIMD4<Float>(1.0, 0.64, 0.16, 1.0)
                addRect(65, 17.5, fw, 2.5, color: fCol)
            }
            let altRaw = (Int32(VirusTerrain.seaLevel) - Int32(game.landerY)) >> 7
            addRect(65, 21.0, 250, 2.0, color: SIMD4<Float>(0.02, 0.04, 0.08, 0.55))
            if altRaw >= 0 {
                addRect(65, 21.0, Float(min(altRaw, 250)), 2.0, color: SIMD4<Float>(0.20, 0.94, 0.58, 1.0))
            }
        } else {
            if showFuel {
                addRect(64, 17, Float(game.fuel >> 4), 2, color: assets.colorRGBA(11))
            }
            let altRaw = (Int32(VirusTerrain.seaLevel) - Int32(game.landerY)) >> 7
            if altRaw >= 0 {
                addRect(64, 20, Float(min(altRaw, 250)), 2, color: assets.colorRGBA(2))
            }
        }

        // Floating 3D score popups (hidden while paused so they never overlap the pause card!)
        if !game.paused {
            let camXf = lerpWrap16(game.prevCamX, game.camX, a)
            let camYf = lerpWrap16(game.prevCamY, game.camY, a)
            let camZf = lerpWrap16(game.prevCamZ, game.camZ, a)
            for p in game.particles where p.kind == .scorePopup {
                let rel = worldToCam(wx: Float(p.x), wy: Float(p.y), wz: Float(p.z), camX: camXf, camY: camYf, camZ: camZf)
                if rel.z > 200 && rel.z < 5000 {
                    let sx = (rel.x * 256.0) / rel.z + 160.0
                    let sy = (rel.y * 256.0) / rel.z + 86.0
                    addHudText(sx, sy, size: 8.6, color: SIMD4<Float>(1, 0.96, 0.55, 1), text: "+\(p.value)")
                }
            }
        }

        // Helper: 1988 Virus / Amiga symmetric beveled steel-slate tactical frame
        func addVirusBevelPanel(x bx: Float, y by: Float, w bw: Float, h bh: Float, accent: SIMD4<Float>) {
            addRect(bx, by, bw, bh, color: SIMD4<Float>(0.04, 0.055, 0.095, 0.90))
            let rim = SIMD4<Float>(0.46, 0.54, 0.66, 0.90)
            let hi = SIMD4<Float>(0.62, 0.70, 0.82, 0.92)
            let lo = SIMD4<Float>(0.01, 0.02, 0.04, 0.95)
            addRect(bx, by, bw, 1.0, color: hi)
            addRect(bx, by, 1.0, bh, color: rim)
            addRect(bx + bw - 1.0, by, 1.0, bh, color: rim)
            addRect(bx, by + bh - 1.0, bw, 1.0, color: lo)
            // Exact symmetric top & bottom tactical accent stripes
            addRect(bx + 2.6, by + 2.4, bw - 5.2, 0.9, color: accent)
            addRect(bx + 2.6, by + bh - 3.3, bw - 5.2, 0.9, color: accent)
        }
        func centerTextY(_ centerY: Float, size: Float) -> Float {
            hdMode ? (centerY + 0.8 - 0.443 * size) : (centerY - 4.0)
        }

        // Mode banners
        if game.paused {
            if hdMode {
                // Authentic 1988 Virus beveled tactical pause plate with twin Lander chevrons
                addRect(0, 16, 320, 184, color: SIMD4<Float>(0.01, 0.015, 0.035, 0.34))
                let bx: Float = 72, by: Float = 66, bw: Float = 176, bh: Float = 66
                addVirusBevelPanel(x: bx, y: by, w: bw, h: bh, accent: SIMD4<Float>(0.20, 0.92, 0.40, 0.90))

                // Twin iconic Virus green delta-lander emblems flanking PAUSED
                let emY: Float = by + 15.5
                addTri2D(bx + 20, emY, bx + 30, emY - 4.8, bx + 30, emY + 4.8, color: SIMD4<Float>(0.18, 0.92, 0.36, 1.0))
                addTri2D(bx + 22, emY, bx + 30, emY - 3.2, bx + 30, emY, color: SIMD4<Float>(0.58, 1.0, 0.68, 1.0))
                addTri2D(bx + bw - 20, emY, bx + bw - 30, emY - 4.8, bx + bw - 30, emY + 4.8, color: SIMD4<Float>(0.18, 0.92, 0.36, 1.0))
                addTri2D(bx + bw - 22, emY, bx + bw - 30, emY - 3.2, bx + bw - 30, emY, color: SIMD4<Float>(0.58, 1.0, 0.68, 1.0))

                addCenteredHudText(y: by + 9.2, size: 12.2, color: SIMD4<Float>(0.98, 0.99, 1.0, 1.0), text: "PAUSED")
                addRect(bx + 14, by + 26.5, bw - 28, 0.7, color: SIMD4<Float>(0.42, 0.50, 0.62, 0.45))

                addCenteredHudText(y: by + 31.5, size: 6.2, color: SIMD4<Float>(1.0, 0.88, 0.28, 1.0), text: "P / OPTIONS : RESUME")
                addCenteredHudText(y: by + 43.0, size: 5.4, color: SIMD4<Float>(0.76, 0.86, 0.96, 0.95), text: "H: HD/1988    C: CHEAT")
                addCenteredHudText(y: by + 53.0, size: 5.4, color: SIMD4<Float>(0.62, 0.74, 0.86, 0.90), text: "B: BLOOM   G: SHADOWS   M: MUTE")
            } else {
                addRect(114, 86, 92, 22, color: SIMD4<Float>(0.02, 0.04, 0.10, 0.82))
                addCenteredHudText(y: 93, color: SIMD4<Float>(1, 1, 1, 1), text: "PAUSED")
            }
        } else if game.mode == .waveClear {
            let bx: Float = 56, by: Float = 62, bw: Float = 208, bh: Float = 112
            if hdMode {
                addVirusBevelPanel(x: bx, y: by, w: bw, h: bh, accent: SIMD4<Float>(1.0, 0.76, 0.18, 0.90))
            } else {
                addRect(bx, by, bw, bh, color: SIMD4<Float>(0.02, 0.05, 0.12, 0.86))
            }
            addCenteredHudText(y: by + 10, size: 8.4, color: SIMD4<Float>(1, 1, 1, 1), text: "ATTACK WAVE \(game.wave) COMPLETED")
            addHudText(82, by + 34, size: 7.6, color: SIMD4<Float>(1.0, 0.30, 0.35, 1), text: "INFECTED:   \(game.tallyInfected)")
            addHudText(82, by + 48, size: 7.6, color: SIMD4<Float>(0.25, 0.95, 0.45, 1), text: "UNINFECTED: \(game.tallyUninfected)")
            addHudText(82, by + 68, size: 7.6, color: SIMD4<Float>(1.0, 0.90, 0.32, 1), text: "BONUS:      \(game.tallyBonus)")
            if game.tallyRemaining <= 0 {
                addCenteredHudText(y: by + 94, size: 6.8, color: SIMD4<Float>(0.86, 0.94, 1.0, 1), text: "PRESS TO PLAY")
            }
        } else if game.mode == .gameOver || (!game.cheatInfiniteLives && game.mode == .dying && game.lives <= 1 && game.modeTimer >= 16) {
            let isOver = (game.mode == .gameOver)
            let bx: Float = 80, bw: Float = 160
            let bh: Float = isOver ? 48 : 30
            let by: Float = isOver ? 74 : 83
            if hdMode {
                addVirusBevelPanel(x: bx, y: by, w: bw, h: bh, accent: SIMD4<Float>(1.0, 0.24, 0.24, 0.92))
            } else {
                addRect(bx, by, bw, bh, color: SIMD4<Float>(0.03, 0.04, 0.10, 0.86))
            }
            if isOver {
                addCenteredHudText(y: centerTextY(by + 16.5, size: 11.4), size: 11.4, color: SIMD4<Float>(1.0, 0.28, 0.24, 1.0), text: "GAME OVER")
                addRect(bx + 18, by + 28.5, bw - 36, 0.7, color: SIMD4<Float>(0.46, 0.54, 0.66, 0.45))
                addCenteredHudText(y: centerTextY(by + 37.5, size: 6.8), size: 6.8, color: SIMD4<Float>(0.96, 0.98, 1.0, 1.0), text: "PRESS TO PLAY")
            } else {
                addCenteredHudText(y: centerTextY(by + bh * 0.5, size: 11.4), size: 11.4, color: SIMD4<Float>(1.0, 0.28, 0.24, 1.0), text: "GAME OVER")
            }
        } else if game.demoMode {
            if hdMode {
                addVirusBevelPanel(x: 84, y: 182, w: 152, h: 15, accent: SIMD4<Float>(1.0, 0.84, 0.22, 0.88))
                addCenteredHudText(y: centerTextY(189.5, size: 6.8), size: 6.8, color: SIMD4<Float>(1.0, 0.90, 0.30, 1.0), text: "DEMO - PRESS TO PLAY")
            } else {
                addCenteredHudText(y: 188, color: assets.colorRGBA(7), text: "DEMO - PRESS TO PLAY")
            }
        }
    }

    private func drawTexturedFullscreen(enc: MTLRenderCommandEncoder, texture: MTLTexture, tint: SIMD4<Float>, aspect: Float, useTitleHD: Bool) {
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
        enc.setRenderPipelineState(useTitleHD ? pipelineTitleHD : pipeline2DTex)
        enc.setDepthStencilState(depthState2D)
        enc.setFragmentTexture(texture, index: 0)
        enc.setVertexBytes(quad, length: MemoryLayout<Vertex2D>.stride * quad.count, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
    }

    private func drawTexturedRect(enc: MTLRenderCommandEncoder, texture: MTLTexture, x: Float, y: Float, w: Float, h: Float, tint: SIMD4<Float>, linear: Bool) {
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
        enc.setRenderPipelineState(linear ? pipeline2DTexLinear : pipeline2DTex)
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
        if !verts2DRetinaFont.isEmpty {
            enc.setRenderPipelineState(pipeline2DTexLinear)
            enc.setDepthStencilState(depthState2D)
            enc.setFragmentTexture(retinaFont.texture, index: 0)
            verts2DRetinaFont.withUnsafeBytes { raw in
                if let buf = device.makeBuffer(bytes: raw.baseAddress!, length: raw.count, options: .storageModeShared) {
                    enc.setVertexBuffer(buf, offset: 0, index: 0)
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: verts2DRetinaFont.count)
                }
            }
        }
    }
}
