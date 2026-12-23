// 2026 HD WebGL2 (GLSL 300 es) Renderer for Virus (Zarch)
// Full parity with native macOS Metal 2026 HD:
// - SIGGRAPH #1: RGBA16F 4xMSAA HDR + 5-mip Karis/Dual-Kawase Bloom + ACES Filmic (B toggle)
// - SIGGRAPH #2: 2048x2048 world-texel-snapped Directional Sun Shadow Map + 16-tap IGN Poisson PCF (G toggle)
// - SIGGRAPH #3: Physically-based Rayleigh + Mie twilight sky dome with cirrus wisps + height valley fog
// - SIGGRAPH #4 + GTA VI Water: RG32F unclamped bathymetry, C2 Cubic B-Spline smooth lakes, 7-octave
//   analytical directional waves, Snell seafloor refraction, Beer-Lambert absorption, F2-F1 RGB caustics,
//   backlit emerald wave-crest SSS, bank reflection occlusion, and mirrored twilight sky & clouds
// - Organic checkerboard-free natural terrain & fractured basalt/granite cliffs
// - SIGGRAPH #5: Procedural wind-swaying foliage, twilight-lit cottages, lantern gazebo, rockets,
//   parabolic radar + HDR Chaikin-smoothed ribbon trails for missiles, fighters & bombers
// - Authentic 1988 Virus chamfered HD font & beveled Amiga tactical HUD chrome (live H toggle to Classic 1988)
import { ModelId } from './assets.js';
import { Mat3Fixed, VirusPrng, lerpWrap16, lerpAngleRad, toI16 } from './math.js';
import { VirusTerrain, SEA_LEVEL, SHORE_LEVEL } from './terrain.js';
import { buildTerrainGrid, buildHdModels, buildRetinaFontAtlas } from './hd_geometry.js';

const GLSL_COMMON = `#version 300 es
precision highp float;
precision highp int;

float hash21(vec2 p) {
  p = fract(p * vec2(123.34, 456.21));
  p += dot(p, p + 45.32);
  return fract(p.x * p.y);
}

float interleavedGradientNoise(vec2 pos) {
  vec3 magic = vec3(0.06711056, 0.00583715, 52.9829189);
  return fract(magic.z * fract(dot(pos, magic.xy)));
}

float noise2D(vec2 p) {
  vec2 i = floor(p);
  vec2 f = fract(p);
  f = f * f * (3.0 - 2.0 * f);
  return mix(
    mix(hash21(i), hash21(i + vec2(1.0, 0.0)), f.x),
    mix(hash21(i + vec2(0.0, 1.0)), hash21(i + vec2(1.0, 1.0)), f.x),
    f.y
  );
}

float fbm2(vec2 p) {
  float v = 0.0;
  v += 0.60 * noise2D(p);
  v += 0.30 * noise2D(p * 2.13 + vec2(7.3, 2.9));
  v += 0.10 * noise2D(p * 4.41 + vec2(1.7, 9.2));
  return v;
}

float sampleShadowPCF(
  highp sampler2D shadowMap,
  mat4 lightVP,
  vec3 camPos,
  vec3 N,
  vec3 L,
  vec2 fragXY,
  vec4 shadowParams
) {
  if (shadowParams.x < 0.5) return 1.0;
  float ndl = max(dot(N, L), 0.0);
  float normalBias = mix(34.0, 12.0, ndl);
  vec4 lp = lightVP * vec4(camPos + N * normalBias, 1.0);
  vec3 proj = lp.xyz / max(lp.w, 0.0001);
  vec2 suv = proj.xy * 0.5 + 0.5;
  float curDepth = proj.z * 0.5 + 0.5;
  if (suv.x <= 0.01 || suv.x >= 0.99 || suv.y <= 0.01 || suv.y >= 0.99 || curDepth <= 0.0 || curDepth >= 0.998) {
    return 1.0;
  }

  const vec2 poisson[16] = vec2[16](
    vec2(-0.94201624, -0.39906216), vec2( 0.94558609, -0.76890725),
    vec2(-0.09418410, -0.92938870), vec2( 0.34495938,  0.29387760),
    vec2(-0.91588581,  0.45771432), vec2(-0.81544232, -0.87912464),
    vec2(-0.38277543,  0.27676845), vec2( 0.97484398,  0.75648379),
    vec2( 0.44323325, -0.97511554), vec2( 0.53742981, -0.47373420),
    vec2(-0.26496911, -0.41893023), vec2( 0.79197514,  0.19090188),
    vec2(-0.24188840,  0.99706507), vec2(-0.81409955,  0.91437590),
    vec2( 0.19984126,  0.78641367), vec2( 0.14383161, -0.14100790)
  );

  float angle = interleavedGradientNoise(fragXY) * 6.2831853;
  float ca = cos(angle), sa = sin(angle);
  float radius = shadowParams.y * shadowParams.z;
  float depthBias = 0.0014;
  float lit = 0.0;
  for (int i = 0; i < 16; i++) {
    vec2 p = poisson[i];
    vec2 rot = vec2(p.x * ca - p.y * sa, p.x * sa + p.y * ca);
    float d = texture(shadowMap, suv + rot * radius).r;
    lit += (curDepth - depthBias <= d) ? 1.0 : 0.0;
  }
  lit *= (1.0 / 16.0);
  float edge = max(abs(suv.x - 0.5), abs(suv.y - 0.5));
  float fade = smoothstep(0.42, 0.49, edge);
  return mix(mix(1.0 - shadowParams.w, 1.0, lit), 1.0, fade);
}

vec3 computePointLight(vec3 worldCamPos, vec3 N, vec3 V, vec3 lightPos, vec3 lightCol, float intensity, float radius, float roughness) {
  if (intensity <= 0.001) return vec3(0.0);
  vec3 toL = lightPos - worldCamPos;
  float dist = length(toL);
  if (dist > radius) return vec3(0.0);
  vec3 L = toL / max(dist, 0.001);
  float atten = 1.0 - clamp(dist / radius, 0.0, 1.0);
  atten = atten * atten * intensity;
  float ndl = max(dot(N, L), 0.0);
  vec3 H = normalize(L + V);
  float specPow = mix(10.0, 64.0, 1.0 - roughness);
  float spec = pow(max(dot(N, H), 0.0), specPow) * 0.45;
  return lightCol * (ndl + spec) * atten;
}

float henyeyGreenstein(float cosTheta, float g) {
  float g2 = g * g;
  float denom = max(1.0 + g2 - 2.0 * g * cosTheta, 0.04);
  return (1.0 - g2) / (4.0 * 3.14159265 * pow(denom, 1.5));
}

vec3 evaluateAtmosphere(vec3 rayDir, vec3 sunDir) {
  float below = max(rayDir.y, 0.0);
  float smoothAlt = sqrt(rayDir.y * rayDir.y + 0.0020);
  float airmass = 1.0 / (smoothAlt + 0.085);
  vec3 betaR = vec3(0.038, 0.095, 0.245);
  vec3 zenithDeep = vec3(0.006, 0.011, 0.036);
  vec3 rayleigh = zenithDeep + betaR * (1.0 - exp(-0.15 * airmass));

  vec3 mieSun = normalize(vec3(sunDir.x * 0.95, -0.055, 0.82));
  float cosTheta = dot(rayDir, mieSun);
  float miePhase = henyeyGreenstein(cosTheta, 0.68);
  vec3 mieGlow = vec3(0.95, 0.42, 0.22) * miePhase * exp(-smoothAlt * 5.8) * 0.44;

  float limb = exp(-smoothAlt * 14.0);
  vec3 limbTint = vec3(0.085, 0.058, 0.115) * limb;
  vec3 col = rayleigh + mieGlow + limbTint;
  // Smoothly fade below the planetary horizon into deep midnight space (no horizontal seam on menu screen!)
  return mix(col, zenithDeep * 1.25, smoothstep(0.0, 0.36, below));
}

vec3 applyAerialPerspective(vec3 lit, vec3 camPos, float worldElev, float camY, vec3 sunDir, vec4 fogParams, float dim) {
  float dist = length(camPos);
  vec3 rayDir = camPos / max(dist, 1.0);
  vec3 horizRay = normalize(vec3(rayDir.x, min(rayDir.y, -0.008), rayDir.z));
  vec3 atmosCol = evaluateAtmosphere(horizRay, sunDir) * dim;

  float camElev = max(0.0, 1376.0 - camY);
  float fragElev = max(0.0, worldElev);
  const float hFalloff = 0.0095;
  float heightDensity = 0.5 * (exp(-camElev * hFalloff) + exp(-fragElev * hFalloff));
  float valleyBoost = smoothstep(220.0, 0.0, fragElev);
  float distRamp = smoothstep(2000.0, 8600.0, dist);
  float valleyMist = clamp(heightDensity * (0.40 + 0.60 * valleyBoost) * distRamp * 0.34, 0.0, 0.40);

  float farF = clamp((dist - fogParams.x) / max(fogParams.y - fogParams.x, 1.0), 0.0, 1.0);
  float totalFog = clamp(1.0 - (1.0 - valleyMist) * (1.0 - farF * farF), 0.0, 1.0);

  vec3 mieSun = normalize(vec3(sunDir.x * 0.95, -0.055, 0.82));
  float sunInScatter = pow(max(dot(rayDir, mieSun), 0.0), 6.0);
  vec3 mistCol = atmosCol + vec3(0.14, 0.07, 0.04) * sunInScatter * valleyMist * dim;
  return mix(lit, mistCol, totalFog);
}
`;

// 1. Rayleigh + Mie Sky Dome HD
const VS_SKY = `#version 300 es
precision highp float;
out vec2 vNdc;
void main() {
  vec2 pts[3] = vec2[3](vec2(-1.0, -1.0), vec2(3.0, -1.0), vec2(-1.0, 3.0));
  gl_Position = vec4(pts[gl_VertexID], 0.9999, 1.0);
  vNdc = pts[gl_VertexID];
}
`;

const FS_SKY = GLSL_COMMON + `
in vec2 vNdc;
out vec4 fragColor;
uniform vec4 uSunDir;
uniform vec4 uFogParams;
uniform vec4 uCameraInfo;

void main() {
  float aspect = max(uCameraInfo.z, 0.5);
  float t = uFogParams.w;
  float skyScroll = uSunDir.w;

  float fy = 2.56;
  float fx = fy / aspect;
  vec3 rayDir = normalize(vec3(vNdc.x / fx, -(vNdc.y - 0.14) / fy, 1.0));
  float upness = max(-rayDir.y, 0.0);

  vec3 sky = evaluateAtmosphere(rayDir, uSunDir.xyz);

  if (upness > 0.015) {
    vec2 cloudUV = rayDir.xz / (upness + 0.12) * 0.55;
    cloudUV.x += skyScroll * 0.0045 + t * 0.004;
    cloudUV.y += t * 0.0018;
    float c1 = fbm2(cloudUV * 2.2);
    float c2 = fbm2(cloudUV * 4.7 + vec2(c1 * 1.4, -c1 * 0.9));
    float wisps = smoothstep(0.46, 0.78, c1 * 0.65 + c2 * 0.35);
    float wMask = wisps * smoothstep(0.015, 0.14, upness) * smoothstep(0.55, 0.12, upness);
    vec3 mieSun = normalize(vec3(uSunDir.x * 0.95, -0.055, 0.82));
    float sunEdge = pow(max(dot(rayDir, mieSun), 0.0), 3.0);
    vec3 cloudCol = mix(vec3(0.09, 0.13, 0.26), vec3(0.46, 0.28, 0.22), sunEdge * 0.85);
    sky = mix(sky, sky + cloudCol * 0.55, wMask * 0.65);
  }

  float starVis = smoothstep(0.03, 0.20, upness);
  if (starVis > 0.01) {
    float camScroll = skyScroll * 0.015;
    for (int layer = 0; layer < 2; layer++) {
      float scale = (layer == 0) ? 46.0 : 92.0;
      float speed = (layer == 0) ? 0.35 : 0.18;
      vec2 sc = vec2((vNdc.x * aspect + camScroll * speed) * scale, vNdc.y * scale);
      vec2 cell = floor(sc);
      vec2 f = fract(sc) - 0.5;
      float rnd = hash21(cell + vec2(float(layer) * 31.7, 17.3));
      float thresh = (layer == 0) ? 0.968 : 0.978;
      if (rnd > thresh) {
        vec2 jitter = (vec2(hash21(cell * 1.7 + 3.1), hash21(cell * 2.3 + 9.4)) - 0.5) * 0.65;
        float d = length(f - jitter);
        float twinkle = 0.72 + 0.28 * sin(t * (2.5 + rnd * 5.0) + rnd * 62.8);
        float core = smoothstep((layer == 0) ? 0.11 : 0.08, 0.0, d) * twinkle;
        vec3 starTint = mix(vec3(0.75, 0.88, 1.0), vec3(1.0, 0.92, 0.76), fract(rnd * 37.0));
        sky += starTint * core * starVis * ((layer == 0) ? 1.15 : 0.78);
      }
    }
  }
  sky *= uCameraInfo.w;
  fragColor = vec4(max(sky, vec3(0.0)), 1.0);
}
`;

// Shared B-Spline & 7-Octave Wave GLSL snippet for Terrain VS, Shadow VS, and Terrain FS
const GLSL_TERRAIN_MATH = `
float cubicBSpline(float p0, float p1, float p2, float p3, float t) {
  float t2 = t * t;
  float t3 = t2 * t;
  float omt = 1.0 - t;
  float w0 = (omt * omt * omt) * (1.0 / 6.0);
  float w1 = (3.0 * t3 - 6.0 * t2 + 4.0) * (1.0 / 6.0);
  float w2 = (-3.0 * t3 + 3.0 * t2 + 3.0 * t + 1.0) * (1.0 / 6.0);
  float w3 = t3 * (1.0 / 6.0);
  return p0 * w0 + p1 * w1 + p2 * w2 + p3 * w3;
}

vec2 sampleHeightPairRaw(highp sampler2D hTex, int tx, int tz) {
  return texelFetch(hTex, ivec2(tx & 255, tz & 255), 0).rg;
}

vec2 sampleHeightBicubicPair(highp sampler2D hTex, float tileX, float tileZ, float padLimit) {
  float wxWrap = mod(mod(tileX, 256.0) + 256.0, 256.0);
  float wzWrap = mod(mod(tileZ, 256.0) + 256.0, 256.0);
  float padMax = padLimit - 1.0;
  if (wxWrap >= 0.0 && wxWrap <= padMax && wzWrap >= 0.0 && wzWrap <= padMax) {
    return vec2(1056.0, 1056.0);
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
  return vec2(min(bathy, 1376.0), bathy);
}

vec4 evaluateOceanWaves(vec2 worldXZ, float t, float depthDamp) {
  const vec2 dirs[7] = vec2[7](
    vec2( 0.86,  0.51), vec2(-0.62,  0.78), vec2( 0.24, -0.97),
    vec2(-0.92, -0.39), vec2( 0.71, -0.70), vec2(-0.35,  0.94), vec2( 0.96, -0.28)
  );
  const float freqs[7]  = float[7](0.0115, 0.0175, 0.0290, 0.0480, 0.0820, 0.1420, 0.2450);
  const float amps[7]   = float[7](3.60,   2.40,   1.35,   0.72,   0.38,   0.20,   0.11);
  const float speeds[7] = float[7](2.05,   2.35,   2.80,   3.40,   4.10,   4.95,   5.80);
  const float steep[7]  = float[7](0.036,  0.032,  0.028,  0.026,  0.024,  0.022,  0.018);

  float h = 0.0, gx = 0.0, gz = 0.0, crest = 0.0;
  for (int i = 0; i < 7; i++) {
    float atten = (i < 3) ? depthDamp : mix(0.32, 1.0, depthDamp);
    float ph = dot(worldXZ, dirs[i]) * freqs[i] + t * speeds[i];
    float s = sin(ph), c = cos(ph);
    float sharp = 0.5 + 0.5 * s;
    h += (s + 0.22 * (sharp * sharp - 0.35)) * amps[i] * atten;
    float dPh = (c + 0.22 * sharp * c) * steep[i] * atten;
    gx += dirs[i].x * dPh;
    gz += dirs[i].y * dPh;
    if (i < 4) crest += max(0.0, s) * atten * 0.28;
  }
  return vec4(gx, gz, h, clamp(crest, 0.0, 1.0));
}
`;

// 2. High-Polygon C2 B-Spline GPU Terrain HD
const VS_TERRAIN_HD = `#version 300 es
precision highp float;
precision highp int;

layout(location = 0) in vec2 aTileOffset;
layout(location = 1) in vec2 aLodInfo;

uniform mat4 uViewProj;
uniform vec4 uFogParams;
uniform vec4 uTerrainInfo;
uniform vec4 uCameraInfo;
uniform highp sampler2D uHeightTex;

out vec3 vCamPos;
out vec3 vNormal;
out vec2 vWorldTile;
out float vWorldHeight;
out float vWaterDepth;
out float vPadMask;
` + GLSL_TERRAIN_MATH + `
void main() {
  float centerTx = uTerrainInfo.x, centerTz = uTerrainInfo.y;
  float fracX = uTerrainInfo.z, fracZ = uTerrainInfo.w;
  float camY = uCameraInfo.x, padLimit = uCameraInfo.y, t = uFogParams.w;

  float tileX = centerTx + aTileOffset.x;
  float tileZ = centerTz + aTileOffset.y;
  vec2 hb = sampleHeightBicubicPair(uHeightTex, tileX, tileZ, padLimit);
  float h = hb.x;
  float waterDepth = max(0.0, hb.y - 1376.0);

  float eps = 0.22;
  float bL = sampleHeightBicubicPair(uHeightTex, tileX - eps, tileZ, padLimit).y;
  float bR = sampleHeightBicubicPair(uHeightTex, tileX + eps, tileZ, padLimit).y;
  float bD = sampleHeightBicubicPair(uHeightTex, tileX, tileZ - eps, padLimit).y;
  float bU = sampleHeightBicubicPair(uHeightTex, tileX, tileZ + eps, padLimit).y;
  vec3 N = normalize(vec3(bR - bL, -2.0 * eps * 256.0, bU - bD));

  float wxWrap = mod(mod(tileX, 256.0) + 256.0, 256.0);
  float wzWrap = mod(mod(tileZ, 256.0) + 256.0, 256.0);
  float padMax = padLimit - 1.0;
  float padMask = (wxWrap >= 0.0 && wxWrap <= padMax && wzWrap >= 0.0 && wzWrap <= padMax) ? 1.0 : 0.0;
  if (padMask > 0.5) {
    N = vec3(0.0, -1.0, 0.0);
  } else if (wxWrap >= -0.35 && wxWrap <= padMax + 0.35 && wzWrap >= -0.35 && wzWrap <= padMax + 0.35) {
    N = normalize(mix(N, vec3(0.0, -0.82, -0.57), 0.55));
  }

  float finalH = h;
  if (hb.y > 1376.0 && padMask < 0.5) {
    float depthDamp = smoothstep(0.0, 48.0, waterDepth);
    finalH = 1376.0 + evaluateOceanWaves(vec2(tileX * 256.0, tileZ * 256.0), t, depthDamp).z;
  }

  vec3 camPos = vec3(aTileOffset.x * 256.0 - fracX, finalH - camY, aTileOffset.y * 256.0 - fracZ + 3584.0);
  gl_Position = uViewProj * vec4(camPos, 1.0);
  vCamPos = camPos;
  vNormal = N;
  vWorldTile = vec2(tileX, tileZ);
  vWorldHeight = h;
  vWaterDepth = waterDepth;
  vPadMask = padMask;
}
`;

const VS_TERRAIN_SHADOW = `#version 300 es
precision highp float;
precision highp int;
layout(location = 0) in vec2 aTileOffset;
layout(location = 1) in vec2 aLodInfo;
uniform mat4 uLightViewProj;
uniform vec4 uTerrainInfo;
uniform vec4 uCameraInfo;
uniform highp sampler2D uHeightTex;
` + GLSL_TERRAIN_MATH + `
void main() {
  float tileX = uTerrainInfo.x + aTileOffset.x;
  float tileZ = uTerrainInfo.y + aTileOffset.y;
  float h = sampleHeightBicubicPair(uHeightTex, tileX, tileZ, uCameraInfo.y).x;
  vec3 camPos = vec3(aTileOffset.x * 256.0 - uTerrainInfo.z, h - uCameraInfo.x, aTileOffset.y * 256.0 - uTerrainInfo.w + 3584.0);
  gl_Position = uLightViewProj * vec4(camPos, 1.0);
}
`;

const FS_TERRAIN_HD = GLSL_COMMON + GLSL_TERRAIN_MATH + `
in vec3 vCamPos;
in vec3 vNormal;
in vec2 vWorldTile;
in float vWorldHeight;
in float vWaterDepth;
in float vPadMask;
out vec4 fragColor;

uniform mat4 uLightViewProj;
uniform vec4 uSunDir;
uniform vec4 uFogParams;
uniform vec4 uThrusterPos;
uniform vec4 uThrusterCol;
uniform vec4 uFlashPos;
uniform vec4 uFlashCol;
uniform vec4 uCameraInfo;
uniform vec4 uShadowParams;
uniform highp sampler2D uHeightTex;
uniform sampler2D uMetaTex;
uniform sampler2D uPadTex;
uniform highp sampler2D uShadowMap;

float voronoiCaustic(vec2 p, float t) {
  vec2 n = floor(p);
  vec2 f = fract(p);
  float d1 = 8.0, d2 = 8.0;
  for (int j = -1; j <= 1; j++) {
    for (int i = -1; i <= 1; i++) {
      vec2 g = vec2(float(i), float(j));
      float h = hash21(n + g);
      vec2 o = 0.5 + 0.42 * sin(t * 1.35 + 6.2831 * vec2(h, fract(h * 17.3)));
      float d = length(g + o - f);
      if (d < d1) { d2 = d1; d1 = d; }
      else if (d < d2) { d2 = d; }
    }
  }
  return exp(-(d2 - d1) * 12.5);
}

void main() {
  float t = uFogParams.w;
  vec2 uvWorld = vWorldTile / 256.0;
  vec4 metaLin = texture(uMetaTex, uvWorld);

  vec3 N = normalize(vNormal);
  vec3 V = normalize(-vCamPos);
  vec3 L = normalize(uSunDir.xyz);
  vec3 H = normalize(L + V);

  float wx = vWorldTile.x * 256.0;
  float wz = vWorldTile.y * 256.0;

  float padLimit = uCameraInfo.y;
  float wxWrapF = mod(mod(vWorldTile.x, 256.0) + 256.0, 256.0);
  float wzWrapF = mod(mod(vWorldTile.y, 256.0) + 256.0, 256.0);
  float padMaxF = padLimit - 1.0;
  bool isPad = (wxWrapF >= 0.0 && wxWrapF <= padMaxF && wzWrapF >= 0.0 && wzWrapF <= padMaxF);

  vec2 hbFrag = isPad ? vec2(1056.0, 1056.0) : sampleHeightBicubicPair(uHeightTex, vWorldTile.x, vWorldTile.y, padLimit);
  float exactBathy = hbFrag.y;
  float elev = 1376.0 - min(exactBathy, 1376.0);
  float fragDepth = max(0.0, exactBathy - 1376.0);
  float waterMask = isPad ? 0.0 : smoothstep(0.0, 5.0, fragDepth);

  vec3 albedo = vec3(0.25, 0.55, 0.18);
  float roughness = 0.72;
  float metallic = 0.02;
  vec3 emissive = vec3(0.0);
  vec3 sunOnlyEmissive = vec3(0.0);

  if (isPad) {
    vec2 padTile = vec2(wxWrapF, wzWrapF);
    vec4 padCol = texture(uPadTex, (padTile + 0.001) / 16.0);
    float grain = (fbm2(vWorldTile * 14.0) - 0.5) * 0.08;
    vec2 tileFrac = abs(fract(padTile) - 0.5);
    float seam = smoothstep(0.475, 0.50, max(tileFrac.x, tileFrac.y));
    albedo = clamp(padCol.rgb * (1.0 - seam * 0.22) + grain, 0.0, 1.0);
    bool isPaint = (padCol.r > 0.85 && padCol.g > 0.85 && padCol.b > 0.85);
    roughness = isPaint ? 0.38 : 0.62;
    metallic = isPaint ? 0.08 : 0.15;
  } else {
    vec3 landN = N;
    vec3 landAlbedo = albedo;
    float landRough = 0.72;
    float landMet = 0.02;

    if (waterMask < 0.999) {
      // Organic checkerboard-free natural terrain + fractured basalt/granite cliffs
      vec2 tileP = vWorldTile;
      vec2 warp = vec2(fbm2(tileP * 0.44), fbm2(tileP * 0.44 + vec2(7.3, 13.1))) * 0.88;
      float macro = fbm2(tileP * 0.52 + warp);
      float mid = fbm2(tileP * 2.15 + warp * 0.45);
      float fine = fbm2(tileP * 8.2);
      float micro = noise2D(tileP * 24.0);
      float slope = 1.0 - clamp(-landN.y, 0.0, 1.0);

      vec3 beachDry = vec3(0.76, 0.67, 0.36);
      vec3 coastalGrass = vec3(0.36, 0.56, 0.22);
      vec3 meadowDeep = vec3(0.14, 0.46, 0.16);
      vec3 meadowSun = vec3(0.28, 0.62, 0.18);
      vec3 highland = vec3(0.56, 0.44, 0.20);
      vec3 alpineCol = vec3(0.28, 0.38, 0.20);

      vec3 grassBiome = mix(meadowDeep, meadowSun, smoothstep(0.25, 0.78, macro * 0.68 + mid * 0.32));
      grassBiome = mix(grassBiome, coastalGrass, smoothstep(0.58, 0.88, mid) * 0.42);
      float duneRipple = sin((wx * 0.045 + wz * 0.025) + macro * 5.0) * 0.5 + 0.5;
      vec3 sandCol = beachDry * (0.92 + 0.14 * duneRipple) * (0.94 + 0.12 * micro);

      float elevWarped = elev + (macro - 0.5) * 42.0;
      vec3 land = mix(sandCol, grassBiome, smoothstep(8.0, 58.0, elevWarped));
      land = mix(land, highland, smoothstep(135.0, 310.0, elevWarped) * (0.40 + 0.60 * macro));
      land = mix(land, alpineCol, smoothstep(295.0, 480.0, elevWarped));

      float rockBlend = smoothstep(0.14, 0.38, slope);
      float rockWarp = fbm2(vec2(wx, wz) * 0.0055 + vec2(elev * 0.004, -elev * 0.003));
      float fissure = abs(fbm2(vec2(wx * 0.011 + wz * 0.007, elev * 0.016) + rockWarp * 1.4) - 0.5) * 2.0;
      float crackShade = smoothstep(0.05, 0.35, fissure);
      vec3 cliffRock = mix(vec3(0.20, 0.19, 0.21), vec3(0.46, 0.44, 0.40), clamp(rockWarp * 0.75 + fine * 0.35, 0.0, 1.0)) * (0.62 + 0.38 * crackShade);
      float ledgeMoss = smoothstep(0.42, 0.18, slope) * smoothstep(24.0, 80.0, elev) * smoothstep(0.42, 0.72, mid);
      cliffRock = mix(cliffRock, meadowDeep * 0.85, ledgeMoss * 0.65);
      land = mix(land, cliffRock, rockBlend);

      land *= (0.86 + 0.24 * fine + (micro - 0.5) * 0.10);
      float wetWarp = (fbm2(tileP * 2.8) - 0.5) * 4.0;
      float wetShore = smoothstep(11.0, 0.4, elev + wetWarp);
      land *= mix(1.0, 0.66, wetShore);

      float epsB = 0.06;
      float hC = fine * 0.65 + micro * 0.35;
      float hX = fbm2((tileP + vec2(epsB, 0.0)) * 8.2) * 0.65 + noise2D((tileP + vec2(epsB, 0.0)) * 24.0) * 0.35;
      float hZ = fbm2((tileP + vec2(0.0, epsB)) * 8.2) * 0.65 + noise2D((tileP + vec2(0.0, epsB)) * 24.0) * 0.35;
      float bumpAmp = mix(0.22, 0.58, rockBlend) * (1.0 - wetShore * 0.45);
      landN = normalize(landN + vec3((hC - hX) * bumpAmp, 0.0, (hC - hZ) * bumpAmp));

      landAlbedo = clamp(land, 0.0, 1.0);
      landRough = mix(mix(0.84, 0.68, rockBlend), 0.24, wetShore);
    }

    vec3 waterN = vec3(0.0, -1.0, 0.0);
    vec3 waterAlbedo = landAlbedo;
    float waterRough = 0.04;
    float waterMet = 0.03;
    vec3 waterEmis = vec3(0.0);
    vec3 waterSunEmis = vec3(0.0);

    if (waterMask > 0.001) {
      float depth = fragDepth;
      float shoreBlend = smoothstep(0.0, 14.0, depth);
      float depthDamp = smoothstep(0.0, 48.0, depth);
      float distFade = exp(-length(vCamPos) * 0.00014);

      vec4 wv = evaluateOceanWaves(vec2(wx, wz), t, depthDamp);
      vec2 capUV1 = vec2(wx, wz) * 0.068 + vec2(t * 0.42, -t * 0.31);
      vec2 capUV2 = vec2(wx * 0.80 - wz * 0.60, wx * 0.60 + wz * 0.80) * 0.115 + vec2(-t * 0.55, t * 0.48);
      float c1 = noise2D(capUV1);
      float c1x = noise2D(capUV1 + vec2(0.18, 0.0)) - c1;
      float c1z = noise2D(capUV1 + vec2(0.0, 0.18)) - c1;
      float c2 = noise2D(capUV2);
      float c2x = noise2D(capUV2 + vec2(0.18, 0.0)) - c2;
      float c2z = noise2D(capUV2 + vec2(0.0, 0.18)) - c2;
      float capStrength = mix(0.05, 0.14, distFade) * mix(0.35, 1.0, shoreBlend);
      waterN = normalize(vec3(wv.x + (c1x + c2x * 0.75) * capStrength, -1.0, wv.y + (c1z + c2z * 0.75) * capStrength));

      vec3 refrDir = refract(-V, waterN, 1.0 / 1.333);
      float rayLen = depth / max(0.32, abs(refrDir.y));
      vec2 refrXZ = vec2(wx, wz) + refrDir.xz * min(rayLen, 160.0) * 0.42;

      float sandMacro = fbm2(refrXZ * 0.0045);
      float pebbleGrain = noise2D(refrXZ * 0.055);
      vec3 shallowBed = vec3(0.66, 0.57, 0.25) * (0.84 + 0.26 * sandMacro) * (0.90 + 0.18 * pebbleGrain);
      vec3 deepBed = vec3(0.18, 0.26, 0.22) * (0.85 + 0.25 * sandMacro);
      vec3 seafloorCol = mix(shallowBed, deepBed, smoothstep(14.0, 88.0, depth));

      float causticMask = exp(-depth * 0.017) * smoothstep(1.2, 12.0, depth) * (0.45 + 0.55 * distFade);
      vec2 caustUV1 = refrXZ * 0.028 + waterN.xz * 1.35;
      vec2 caustUV2 = vec2(refrXZ.x * 0.82 - refrXZ.y * 0.57, refrXZ.x * 0.57 + refrXZ.y * 0.82) * 0.020 - waterN.xz * 1.05;
      float cR = voronoiCaustic(caustUV1 + vec2(0.042, 0.0), t) * 0.68 + voronoiCaustic(caustUV2 + vec2(0.025, 0.0), -t * 0.85) * 0.48;
      float cG = voronoiCaustic(caustUV1, t) * 0.68 + voronoiCaustic(caustUV2, -t * 0.85) * 0.48;
      float cB = voronoiCaustic(caustUV1 - vec2(0.042, 0.022), t) * 0.68 + voronoiCaustic(caustUV2 - vec2(0.025, 0.012), -t * 0.85) * 0.48;
      vec3 caustics = vec3(cR, cG, cB) * vec3(0.72, 0.98, 1.0) * causticMask * 0.92;

      vec3 sigma = vec3(0.032, 0.0102, 0.0044);
      vec3 transmittance = exp(-rayLen * sigma);
      vec3 volumeCol = mix(vec3(0.012, 0.065, 0.175), vec3(0.04, 0.44, 0.54), exp(-depth * 0.011));
      waterAlbedo = volumeCol * (1.0 - transmittance * 0.88) + seafloorCol * transmittance;
      waterSunEmis += caustics * transmittance;

      float sssDir = pow(clamp(dot(V, normalize(-L + waterN * 0.48)), 0.0, 1.0), 3.0);
      float sssGrazing = pow(1.0 - max(dot(waterN, V), 0.0), 2.2);
      float sssCrest = clamp(wv.w * 0.75 + 0.25 * max(0.0, wv.z * 0.22), 0.0, 1.0);
      waterSunEmis += vec3(0.04, 0.62, 0.56) * (sssDir * 0.55 + sssGrazing * 0.28) * sssCrest * shoreBlend * 0.65;

      float bL = sampleHeightBicubicPair(uHeightTex, vWorldTile.x - 0.18, vWorldTile.y, padLimit).y;
      float bR = sampleHeightBicubicPair(uHeightTex, vWorldTile.x + 0.18, vWorldTile.y, padLimit).y;
      float bD = sampleHeightBicubicPair(uHeightTex, vWorldTile.x, vWorldTile.y - 0.18, padLimit).y;
      float bU = sampleHeightBicubicPair(uHeightTex, vWorldTile.x, vWorldTile.y + 0.18, padLimit).y;
      float bankSlope = length(vec2(bR - bL, bU - bD)) / 92.0;
      float bankReflOcc = 1.0 - smoothstep(0.35, 1.35, bankSlope) * exp(-depth * 0.032) * 0.58;

      float swashPhase = sin(depth * 0.62 - t * 3.0 + c1 * 4.2) * 0.5 + 0.5;
      float beachSwash = smoothstep(0.56, 0.92, c2 * 0.55 + swashPhase * 0.58) * exp(-depth * 0.13) * smoothstep(0.4, 3.2, depth) * 0.62;
      float cliffSplash = smoothstep(0.45, 0.88, c1 * 0.6 + wv.w * 0.55) * smoothstep(0.50, 1.25, bankSlope) * exp(-depth * 0.18) * smoothstep(0.4, 2.5, depth) * 0.52;
      float windStreak = fbm2(vec2(wx * 0.008 + t * 0.18, wz * 0.022 - t * 0.12));
      float crestCap = smoothstep(0.76, 1.05, wv.w * 0.72 + windStreak * 0.48) * depthDamp * 0.16;
      float foam = clamp(beachSwash + cliffSplash + crestCap, 0.0, 0.76);
      waterAlbedo = mix(waterAlbedo, vec3(0.86, 0.94, 1.0), foam);
      waterRough = mix(0.04, 0.52, foam);

      float ndv = max(dot(waterN, V), 0.0);
      float fresnel = 0.02 + 0.98 * pow(1.0 - ndv, 5.0);
      vec3 reflDir = reflect(-V, waterN);
      reflDir.y = min(reflDir.y, -0.012);
      vec3 rNorm = normalize(reflDir);
      vec3 skyRefl = evaluateAtmosphere(rNorm, uSunDir.xyz);
      vec2 rCloudUV = rNorm.xz / max(0.08, -rNorm.y + 0.12) * 0.42 + vec2(t * 0.014, -t * 0.005);
      float rCloud = smoothstep(0.44, 0.78, fbm2(rCloudUV * vec2(1.5, 2.8)));
      vec3 rCloudCol = mix(vec3(0.28, 0.22, 0.46), vec3(0.95, 0.46, 0.42), max(dot(rNorm, L), 0.0));
      skyRefl = mix(skyRefl, rCloudCol * 0.82, rCloud * 0.34 * smoothstep(-0.02, -0.35, rNorm.y));
      waterEmis += skyRefl * fresnel * bankReflOcc * (1.0 - foam * 0.78) * smoothstep(0.0, 10.0, depth) * 1.45;

      float ndh = max(dot(waterN, H), 0.0);
      float broadGlint = pow(ndh, 52.0) * 0.38;
      float diamondSparkle = pow(ndh, 360.0) * 4.10;
      waterSunEmis += vec3(1.0, 0.84, 0.66) * (broadGlint + diamondSparkle) * (1.0 - foam) * shoreBlend;
    }

    N = normalize(mix(landN, waterN, waterMask));
    albedo = mix(landAlbedo, waterAlbedo, waterMask);
    roughness = mix(landRough, waterRough, waterMask);
    metallic = mix(landMet, waterMet, waterMask);
    emissive += waterEmis * waterMask;
    sunOnlyEmissive += waterSunEmis * waterMask;
  }

  float infect = metaLin.g * (1.0 - waterMask);
  if (infect > 0.04) {
    float vein = sin(wx * 0.032 + sin(wz * 0.025 + t) * 2.4 - t * 2.6) * 0.5 + 0.5;
    float pulse = 0.72 + 0.28 * sin(t * 4.2 + (wx + wz) * 0.01);
    vec3 virusBase = vec3(0.68, 0.05, 0.16);
    vec3 virusGlow = vec3(1.0, 0.16, 0.42);
    float infMask = smoothstep(0.08, 0.72, infect);
    albedo = mix(albedo, mix(virusBase, virusGlow, vein * 0.65), infMask);
    emissive += virusGlow * pow(vein, 2.4) * infMask * pulse * 2.35;
    roughness = mix(roughness, 0.28, infMask);
  }

  float shadow = sampleShadowPCF(uShadowMap, uLightViewProj, vCamPos, N, L, gl_FragCoord.xy, uShadowParams);
  float ndl = max(dot(N, L), 0.0);
  float hemi = clamp(-N.y * 0.5 + 0.5, 0.0, 1.0);
  vec3 ambient = mix(vec3(0.11, 0.13, 0.20), vec3(0.29, 0.36, 0.52), hemi);
  vec3 sunLight = vec3(1.10, 1.02, 0.90) * ndl * shadow;
  float specPow = mix(12.0, 88.0, 1.0 - roughness);
  float specAmt = pow(max(dot(N, H), 0.0), specPow) * mix(0.12, 0.65, metallic) * shadow;
  vec3 specCol = mix(vec3(1.0), albedo, metallic) * specAmt;
  emissive += sunOnlyEmissive * shadow;

  vec3 dynLight = computePointLight(vCamPos, N, V, uThrusterPos.xyz, uThrusterCol.rgb, uThrusterPos.w, uThrusterCol.w, roughness);
  dynLight += computePointLight(vCamPos, N, V, uFlashPos.xyz, uFlashCol.rgb, uFlashPos.w, uFlashCol.w, roughness);

  vec3 lit = (albedo * (ambient + sunLight + dynLight) + specCol + emissive) * uCameraInfo.w;
  vec3 finalRgb = applyAerialPerspective(lit, vCamPos, elev, uCameraInfo.x, uSunDir.xyz, uFogParams, uCameraInfo.w);
  fragColor = vec4(max(finalRgb, vec3(0.0)), 1.0);
}
`;

// 3. 2026 HD Models with Synchronized GPU Wind Sway & 16-Tap PCF Soft Shadows
const GLSL_WIND = `
vec3 applyWindSway(vec3 localPos, float swayWeight, vec2 windParams, float timeSec) {
  if (swayWeight <= 0.001 || windParams.y <= 0.001) return localPos;
  float ph = windParams.x + timeSec * 1.95 + localPos.y * 0.006;
  float gust = sin(ph) * 0.68 + sin(ph * 2.13 + 1.4) * 0.32;
  float amp = swayWeight * windParams.y;
  return localPos + vec3(gust * amp, 0.0, cos(ph * 0.85 + 0.7) * amp * 0.55);
}
`;

const VS_MODEL_HD = `#version 300 es
precision highp float;
layout(location = 0) in vec3 aPos;
layout(location = 1) in vec3 aNormal;
layout(location = 2) in vec4 aColor;
layout(location = 3) in vec4 aMatParams;

uniform mat4 uViewProj;
uniform mat3 uRot;
uniform vec3 uPos;
uniform vec2 uWindParams;
uniform float uTimeSec;

out vec3 vCamPos;
out vec3 vNormal;
out vec4 vColor;
out vec4 vMatParams;
` + GLSL_WIND + `
void main() {
  vec3 swayed = applyWindSway(aPos, aMatParams.w, uWindParams, uTimeSec);
  vec3 camP = uRot * swayed + uPos;
  gl_Position = uViewProj * vec4(camP, 1.0);
  vCamPos = camP;
  vNormal = normalize(uRot * aNormal);
  vColor = aColor;
  vMatParams = aMatParams;
}
`;

const VS_MODEL_SHADOW = `#version 300 es
precision highp float;
layout(location = 0) in vec3 aPos;
layout(location = 3) in vec4 aMatParams;
uniform mat4 uLightViewProj;
uniform mat3 uRot;
uniform vec3 uPos;
uniform vec2 uWindParams;
uniform float uTimeSec;
` + GLSL_WIND + `
void main() {
  vec3 swayed = applyWindSway(aPos, aMatParams.w, uWindParams, uTimeSec);
  vec3 camP = uRot * swayed + uPos;
  gl_Position = uLightViewProj * vec4(camP, 1.0);
}
`;

const FS_SHADOW_EMPTY = `#version 300 es
precision highp float;
void main() {}
`;

const FS_MODEL_HD = GLSL_COMMON + `
in vec3 vCamPos;
in vec3 vNormal;
in vec4 vColor;
in vec4 vMatParams;
out vec4 fragColor;

uniform mat4 uLightViewProj;
uniform vec4 uSunDir;
uniform vec4 uFogParams;
uniform vec4 uThrusterPos;
uniform vec4 uThrusterCol;
uniform vec4 uFlashPos;
uniform vec4 uFlashCol;
uniform vec4 uCameraInfo;
uniform vec4 uShadowParams;
uniform highp sampler2D uShadowMap;

void main() {
  vec3 N = normalize(vNormal);
  vec3 V = normalize(-vCamPos);
  if (dot(N, V) < 0.0 && vMatParams.x < 0.20) N = -N;
  vec3 L = normalize(uSunDir.xyz);
  vec3 H = normalize(L + V);

  vec3 albedo = vColor.rgb;
  float ao = vColor.a;
  float metallic = vMatParams.x;
  float roughness = vMatParams.y;
  float emissiveAmt = vMatParams.z;

  float shadow = sampleShadowPCF(uShadowMap, uLightViewProj, vCamPos, N, L, gl_FragCoord.xy, uShadowParams);
  float ndl = max(dot(N, L), 0.0);
  float hemi = clamp(-N.y * 0.5 + 0.5, 0.0, 1.0);
  vec3 ambient = mix(vec3(0.15, 0.17, 0.25), vec3(0.38, 0.45, 0.58), hemi) * ao;
  vec3 sunLight = vec3(1.16, 1.08, 0.96) * ndl * shadow;

  float specPow = mix(10.0, 96.0, 1.0 - roughness);
  float spec = pow(max(dot(N, H), 0.0), specPow) * mix(0.18, 1.15, metallic) * shadow;
  vec3 specCol = mix(vec3(1.0), albedo * 1.15 + 0.2, metallic) * spec;

  float rim = pow(1.0 - max(dot(N, V), 0.0), 3.2) * mix(0.15, 0.58, metallic);
  vec3 rimCol = mix(vec3(0.35, 0.62, 1.0), albedo + 0.25, 0.45) * rim;

  vec3 dynLight = computePointLight(vCamPos, N, V, uThrusterPos.xyz, uThrusterCol.rgb, uThrusterPos.w, uThrusterCol.w, roughness);
  dynLight += computePointLight(vCamPos, N, V, uFlashPos.xyz, uFlashCol.rgb, uFlashPos.w, uFlashCol.w, roughness);
  vec3 skyEnv = mix(vec3(0.08, 0.12, 0.24), vec3(0.32, 0.48, 0.72), hemi) * metallic * 0.35 * ao;

  vec3 lit = (albedo * (ambient + sunLight + dynLight) + specCol * 1.25 + rimCol + skyEnv + albedo * (emissiveAmt * 2.1)) * uCameraInfo.w;
  float worldElev = 1376.0 - (vCamPos.y + uCameraInfo.x);
  vec3 finalRgb = applyAerialPerspective(lit, vCamPos, worldElev, uCameraInfo.x, uSunDir.xyz, uFogParams, uCameraInfo.w);
  fragColor = vec4(max(finalRgb, vec3(0.0)), 1.0);
}
`;

// 4. HDR Soft Volumetric Particles & Aerodynamic Ribbon Trails
const VS_PARTICLE_HD = `#version 300 es
precision highp float;
layout(location = 0) in vec3 aPos;
layout(location = 1) in vec2 aUv;
layout(location = 2) in vec4 aColor;
layout(location = 3) in vec2 aFlags;
uniform mat4 uViewProj;
out vec2 vUv;
out vec4 vColor;
out vec2 vFlags;
void main() {
  gl_Position = uViewProj * vec4(aPos, 1.0);
  vUv = aUv; vColor = aColor; vFlags = aFlags;
}
`;

const FS_PARTICLE_HD = `#version 300 es
precision highp float;
in vec2 vUv;
in vec4 vColor;
in vec2 vFlags;
out vec4 fragColor;
void main() {
  float r2 = dot(vUv, vUv);
  if (r2 > 1.0) discard;
  float glow = exp(-r2 * vFlags.x) * (1.0 - r2);
  float isSmoke = vFlags.y;
  float core = exp(-r2 * 10.0) * (1.0 - isSmoke);
  vec3 rgb = mix(vColor.rgb, vec3(1.0, 0.98, 0.90), core * 0.75);
  float hdrGain = mix(mix(2.2, 4.8, core), 1.0, isSmoke);
  fragColor = vec4(rgb * hdrGain, clamp(glow * vColor.a, 0.0, 1.0));
}
`;

const VS_RIBBON_HD = `#version 300 es
precision highp float;
layout(location = 0) in vec3 aPos;
layout(location = 1) in vec2 aUv;
layout(location = 2) in vec4 aColor;
uniform mat4 uViewProj;
out vec2 vUv;
out vec4 vColor;
void main() {
  gl_Position = uViewProj * vec4(aPos, 1.0);
  vUv = aUv; vColor = aColor;
}
`;

const FS_RIBBON_HD = `#version 300 es
precision highp float;
in vec2 vUv;
in vec4 vColor;
out vec4 fragColor;
void main() {
  float ay = vUv.y * vUv.y;
  if (ay >= 1.0) discard;
  float across = exp(-ay * 5.0) * (1.0 - ay);
  float along = pow(clamp(1.0 - vUv.x, 0.0, 1.0), 1.55);
  float core = exp(-ay * 16.0) * along;
  vec3 rgb = mix(vColor.rgb, vec3(1.0, 0.98, 0.94), core * 0.65) * vColor.a;
  fragColor = vec4(rgb, clamp(across * along, 0.0, 1.0));
}
`;

// 5. SIGGRAPH 2014 HDR Post-Processing (Karis Prefilter + 5-Mip Dual-Kawase Bloom + ACES Filmic)
const VS_POST = `#version 300 es
precision highp float;
out vec2 vUv;
void main() {
  vec2 pts[3] = vec2[3](vec2(-1.0, -1.0), vec2(3.0, -1.0), vec2(-1.0, 3.0));
  gl_Position = vec4(pts[gl_VertexID], 0.0, 1.0);
  vUv = pts[gl_VertexID] * 0.5 + 0.5;
}
`;

const FS_BLOOM_PREFILTER = `#version 300 es
precision highp float;
in vec2 vUv;
out vec4 fragColor;
uniform sampler2D uSrcTex;
uniform vec4 uTexelSize; // xy=invSize, z=threshold, w=knee

vec3 toLin(vec3 c) { return pow(max(c, vec3(0.0)), vec3(2.2)); }
float luma(vec3 c) { return dot(c, vec3(0.2126, 0.7152, 0.0722)); }

vec3 karisSample(vec2 uv) {
  vec3 c = toLin(texture(uSrcTex, uv).rgb);
  float br = max(c.r, max(c.g, c.b));
  float knee = uTexelSize.w;
  float soft = clamp(br - uTexelSize.z + knee, 0.0, 2.0 * knee);
  soft = (soft * soft) / max(4.0 * knee, 0.0001);
  float contrib = max(soft, br - uTexelSize.z) / max(br, 0.0001);
  return c * clamp(contrib, 0.0, 4.0);
}

void main() {
  vec2 d = uTexelSize.xy;
  vec3 c0 = karisSample(vUv);
  vec3 c1 = karisSample(vUv + vec2(-d.x, -d.y));
  vec3 c2 = karisSample(vUv + vec2( d.x, -d.y));
  vec3 c3 = karisSample(vUv + vec2(-d.x,  d.y));
  vec3 c4 = karisSample(vUv + vec2( d.x,  d.y));
  float w0 = 1.0 / (1.0 + luma(c0));
  float w1 = 1.0 / (1.0 + luma(c1));
  float w2 = 1.0 / (1.0 + luma(c2));
  float w3 = 1.0 / (1.0 + luma(c3));
  float w4 = 1.0 / (1.0 + luma(c4));
  vec3 col = (c0 * w0 + c1 * w1 + c2 * w2 + c3 * w3 + c4 * w4) / max(w0 + w1 + w2 + w3 + w4, 0.0001);
  fragColor = vec4(col, 1.0);
}
`;

const FS_BLOOM_DOWN = `#version 300 es
precision highp float;
in vec2 vUv;
out vec4 fragColor;
uniform sampler2D uSrcTex;
uniform vec4 uTexelSize;

void main() {
  vec2 d = uTexelSize.xy;
  vec3 a = texture(uSrcTex, vUv + vec2(-2.0*d.x,  2.0*d.y)).rgb;
  vec3 b = texture(uSrcTex, vUv + vec2( 0.0,      2.0*d.y)).rgb;
  vec3 c = texture(uSrcTex, vUv + vec2( 2.0*d.x,  2.0*d.y)).rgb;
  vec3 dd = texture(uSrcTex, vUv + vec2(-2.0*d.x, 0.0)).rgb;
  vec3 e = texture(uSrcTex, vUv).rgb;
  vec3 f = texture(uSrcTex, vUv + vec2( 2.0*d.x,  0.0)).rgb;
  vec3 g = texture(uSrcTex, vUv + vec2(-2.0*d.x, -2.0*d.y)).rgb;
  vec3 h = texture(uSrcTex, vUv + vec2( 0.0,     -2.0*d.y)).rgb;
  vec3 i = texture(uSrcTex, vUv + vec2( 2.0*d.x, -2.0*d.y)).rgb;
  vec3 j = texture(uSrcTex, vUv + vec2(-d.x,  d.y)).rgb;
  vec3 k = texture(uSrcTex, vUv + vec2( d.x,  d.y)).rgb;
  vec3 l = texture(uSrcTex, vUv + vec2(-d.x, -d.y)).rgb;
  vec3 m = texture(uSrcTex, vUv + vec2( d.x, -d.y)).rgb;
  vec3 col = e * 0.125 + (a + c + g + i) * 0.03125 + (b + dd + f + h) * 0.0625 + (j + k + l + m) * 0.125;
  fragColor = vec4(max(col, vec3(0.0)), 1.0);
}
`;

const FS_BLOOM_UP = `#version 300 es
precision highp float;
in vec2 vUv;
out vec4 fragColor;
uniform sampler2D uSrcTex;
uniform vec4 uTexelSize;

void main() {
  vec2 d = uTexelSize.xy * 1.25;
  vec3 col = texture(uSrcTex, vUv + vec2(-d.x,  d.y)).rgb * 1.0
           + texture(uSrcTex, vUv + vec2( 0.0,  d.y)).rgb * 2.0
           + texture(uSrcTex, vUv + vec2( d.x,  d.y)).rgb * 1.0
           + texture(uSrcTex, vUv + vec2(-d.x,  0.0)).rgb * 2.0
           + texture(uSrcTex, vUv).rgb * 4.0
           + texture(uSrcTex, vUv + vec2( d.x,  0.0)).rgb * 2.0
           + texture(uSrcTex, vUv + vec2(-d.x, -d.y)).rgb * 1.0
           + texture(uSrcTex, vUv + vec2( 0.0, -d.y)).rgb * 2.0
           + texture(uSrcTex, vUv + vec2( d.x, -d.y)).rgb * 1.0;
  fragColor = vec4(col * (1.0 / 16.0), 1.0);
}
`;

const FS_TONEMAP = `#version 300 es
precision highp float;
in vec2 vUv;
out vec4 fragColor;
uniform sampler2D uHdrTex;
uniform sampler2D uBloomTex;
uniform vec4 uTonemap; // x=bloomIntensity, y=exposure, z=vignette, w=time

float hash21(vec2 p) {
  p = fract(p * vec2(123.34, 456.21));
  p += dot(p, p + 45.32);
  return fract(p.x * p.y);
}
vec3 acesFilmic(vec3 x) {
  return clamp((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14), 0.0, 1.0);
}

void main() {
  vec3 hdr = pow(max(texture(uHdrTex, vUv).rgb, vec3(0.0)), vec3(2.2));
  vec3 bloom = max(texture(uBloomTex, vUv).rgb, vec3(0.0));
  vec3 col = (hdr + bloom * uTonemap.x) * uTonemap.y;
  col = acesFilmic(col);
  col = pow(max(col, vec3(0.0)), vec3(1.0 / 2.2));

  vec2 centered = vUv * 2.0 - 1.0;
  float vig = 1.0 - dot(centered, centered) * uTonemap.z;
  col *= clamp(vig, 0.72, 1.0);

  float d1 = hash21(gl_FragCoord.xy + vec2(uTonemap.w * 17.0, 0.0));
  float d2 = hash21(gl_FragCoord.xy + vec2(31.7, uTonemap.w * 23.0));
  col += (d1 - d2) * (1.0 / 255.0);
  fragColor = vec4(clamp(col, 0.0, 1.0), 1.0);
}
`;

// 6. Classic 3D & Shadow Shader
const VS_CLASSIC_3D = `#version 300 es
precision highp float;
layout(location = 0) in vec3 aPos;
layout(location = 1) in vec3 aNormal;
layout(location = 2) in vec4 aColor;
uniform mat4 uViewProj;
uniform vec4 uSunDir;
uniform vec4 uFogParams;
out vec4 vColor;
out float vDepth;
void main() {
  gl_Position = uViewProj * vec4(aPos, 1.0);
  bool isStar = (aNormal.z < -1.5);
  bool unlit = isStar || (length(aNormal) < 0.01);
  vDepth = isStar ? 0.0 : aPos.z;
  vec3 n = unlit ? vec3(0.0, -1.0, 0.0) : normalize(aNormal);
  float ndl = max(dot(n, normalize(uSunDir.xyz)), 0.0);
  float hemi = mix(0.55, 1.0, clamp(-n.y * 0.5 + 0.5, 0.0, 1.0));
  float shade = mix(1.0, clamp(0.42 * hemi + 0.72 * ndl, 0.28, 1.25), uFogParams.z);
  vec3 rgb = unlit ? aColor.rgb : clamp(aColor.rgb * shade, 0.0, 1.0);
  vColor = vec4(rgb, aColor.a);
}
`;

const FS_CLASSIC_3D = `#version 300 es
precision highp float;
in vec4 vColor;
in float vDepth;
out vec4 fragColor;
uniform vec4 uFogColor;
uniform vec4 uFogParams;
void main() {
  float f = clamp((vDepth - uFogParams.x) / max(uFogParams.y - uFogParams.x, 1.0), 0.0, 1.0);
  fragColor = vec4(mix(vColor.rgb, uFogColor.rgb, f * f), vColor.a);
}
`;

// 7. 2D Overlay & Edge-Directed Pixel-Art Title Extrapolator
const VS_2D = `#version 300 es
precision highp float;
layout(location = 0) in vec2 aPos;
layout(location = 1) in vec2 aUv;
layout(location = 2) in vec4 aColor;
out vec2 vUv;
out vec4 vColor;
void main() {
  gl_Position = vec4(aPos, 0.0, 1.0);
  vUv = aUv; vColor = aColor;
}
`;

const FS_2D_SOLID = `#version 300 es
precision highp float;
in vec4 vColor;
out vec4 fragColor;
void main() { fragColor = vColor; }
`;

const FS_2D_TEX = `#version 300 es
precision highp float;
in vec2 vUv;
in vec4 vColor;
out vec4 fragColor;
uniform sampler2D uTex;
void main() { fragColor = texture(uTex, vUv) * vColor; }
`;

const FS_TITLE_HD = `#version 300 es
precision highp float;
precision highp int;
in vec2 vUv;
in vec4 vColor;
out vec4 fragColor;
uniform sampler2D uTex;

float colorDist(vec3 a, vec3 b) { vec3 d = a - b; return dot(d, d); }
vec3 fetchTexel(ivec2 base, ivec2 dims, int dx, int dy) {
  return texelFetch(uTex, clamp(base + ivec2(dx, dy), ivec2(0), dims - 1), 0).rgb;
}

void main() {
  ivec2 idims = textureSize(uTex, 0);
  vec2 pos = vUv * vec2(idims) - 0.5;
  vec2 f = fract(pos);
  ivec2 base = ivec2(floor(pos));

  vec3 B = fetchTexel(base, idims, 0, -1);
  vec3 D = fetchTexel(base, idims, -1, 0);
  vec3 E = fetchTexel(base, idims, 0, 0);
  vec3 F = fetchTexel(base, idims, 1, 0);
  vec3 H = fetchTexel(base, idims, 0, 1);

  vec3 outCol = E;
  const float eqT = 0.045;
  if (f.x < 0.5 && f.y < 0.5) {
    if (colorDist(B, D) < eqT && colorDist(B, E) > eqT && colorDist(D, E) > eqT && colorDist(B, F) > eqT && colorDist(D, H) > eqT) {
      outCol = mix(E, 0.5 * (B + D), smoothstep(0.42, 0.58, (0.5 - f.x) + (0.5 - f.y)));
    }
  } else if (f.x >= 0.5 && f.y < 0.5) {
    if (colorDist(B, F) < eqT && colorDist(B, E) > eqT && colorDist(F, E) > eqT && colorDist(B, D) > eqT && colorDist(F, H) > eqT) {
      outCol = mix(E, 0.5 * (B + F), smoothstep(0.42, 0.58, (f.x - 0.5) + (0.5 - f.y)));
    }
  } else if (f.x < 0.5 && f.y >= 0.5) {
    if (colorDist(H, D) < eqT && colorDist(H, E) > eqT && colorDist(D, E) > eqT && colorDist(H, F) > eqT && colorDist(D, B) > eqT) {
      outCol = mix(E, 0.5 * (H + D), smoothstep(0.42, 0.58, (0.5 - f.x) + (f.y - 0.5)));
    }
  } else {
    if (colorDist(H, F) < eqT && colorDist(H, E) > eqT && colorDist(F, E) > eqT && colorDist(H, D) > eqT && colorDist(F, B) > eqT) {
      outCol = mix(E, 0.5 * (H + F), smoothstep(0.42, 0.58, (f.x - 0.5) + (f.y - 0.5)));
    }
  }

  vec3 hN = (f.x < 0.5) ? D : F;
  vec3 vN = (f.y < 0.5) ? B : H;
  if (colorDist(E, hN) < 0.14) outCol = mix(outCol, hN, smoothstep(0.25, 0.5, abs(f.x - 0.5)) * 0.35);
  if (colorDist(E, vN) < 0.14) outCol = mix(outCol, vN, smoothstep(0.25, 0.5, abs(f.y - 0.5)) * 0.35);

  fragColor = vec4(outCol, 1.0) * vColor;
}
`;

function compileShader(gl, type, src) {
  const s = gl.createShader(type);
  gl.shaderSource(s, src);
  gl.compileShader(s);
  if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) {
    throw new Error(`Shader compile error:\n${gl.getShaderInfoLog(s)}`);
  }
  return s;
}

function createProgram(gl, vsSrc, fsSrc) {
  const p = gl.createProgram();
  const vs = compileShader(gl, gl.VERTEX_SHADER, vsSrc);
  const fs = compileShader(gl, gl.FRAGMENT_SHADER, fsSrc);
  gl.attachShader(p, vs);
  gl.attachShader(p, fs);
  gl.linkProgram(p);
  if (!gl.getProgramParameter(p, gl.LINK_STATUS)) {
    throw new Error(`Program link error:\n${gl.getProgramInfoLog(p)}`);
  }
  const u = {};
  const count = gl.getProgramParameter(p, gl.ACTIVE_UNIFORMS);
  for (let i = 0; i < count; i++) {
    const info = gl.getActiveUniform(p, i);
    u[info.name] = gl.getUniformLocation(p, info.name);
  }
  return { program: p, u };
}

function mat3MulVec(m, v) {
  return [
    m[0] * v[0] + m[3] * v[1] + m[6] * v[2],
    m[1] * v[0] + m[4] * v[1] + m[7] * v[2],
    m[2] * v[0] + m[5] * v[1] + m[8] * v[2],
  ];
}

function wrapDelta16(a, b) {
  let d = (a - b) % 65536.0;
  if (d > 32768.0) d -= 65536.0;
  if (d < -32768.0) d += 65536.0;
  return d;
}

const IDENTITY_MAT3 = new Float32Array([1, 0, 0, 0, 1, 0, 0, 0, 1]);

export class WebGLVirusRenderer {
  constructor(canvas, assets) {
    const gl = canvas.getContext('webgl2', {
      antialias: true, alpha: false, depth: true, powerPreference: 'high-performance',
    });
    if (!gl) throw new Error('WebGL2 is required for Virus 2026 HD.');
    this.gl = gl;
    this.canvas = canvas;
    this.assets = assets;

    this.hasHDRFloat = !!gl.getExtension('EXT_color_buffer_float');
    this.maxSamples = Math.min(4, gl.getParameter(gl.MAX_SAMPLES) || 1);

    this.hdMode = true;
    this.hdrBloom = true;
    this.softShadows = true;
    this.extendedHorizon = true;
    this.zarchLighting = true;

    this.progSky = createProgram(gl, VS_SKY, FS_SKY);
    this.progTerrain = createProgram(gl, VS_TERRAIN_HD, FS_TERRAIN_HD);
    this.progTerrainShadow = createProgram(gl, VS_TERRAIN_SHADOW, FS_SHADOW_EMPTY);
    this.progModel = createProgram(gl, VS_MODEL_HD, FS_MODEL_HD);
    this.progModelShadow = createProgram(gl, VS_MODEL_SHADOW, FS_SHADOW_EMPTY);
    this.progParticle = createProgram(gl, VS_PARTICLE_HD, FS_PARTICLE_HD);
    this.progRibbon = createProgram(gl, VS_RIBBON_HD, FS_RIBBON_HD);
    this.progBloomPrefilter = createProgram(gl, VS_POST, FS_BLOOM_PREFILTER);
    this.progBloomDown = createProgram(gl, VS_POST, FS_BLOOM_DOWN);
    this.progBloomUp = createProgram(gl, VS_POST, FS_BLOOM_UP);
    this.progTonemap = createProgram(gl, VS_POST, FS_TONEMAP);
    this.progClassic = createProgram(gl, VS_CLASSIC_3D, FS_CLASSIC_3D);
    this.prog2DSolid = createProgram(gl, VS_2D, FS_2D_SOLID);
    this.prog2DTex = createProgram(gl, VS_2D, FS_2D_TEX);
    this.progTitleHD = createProgram(gl, VS_2D, FS_TITLE_HD);

    // Pre-build HD GPU terrain mesh, 43 models & Virus-authentic chamfered font atlas
    const grid = buildTerrainGrid(gl);
    this.terrainVbo = grid.vbo;
    this.terrainVertCount = grid.vertexCount;
    this.hdModels = buildHdModels(gl, assets, 0);
    this.retinaFont = buildRetinaFontAtlas(gl, assets);

    // Dynamic streaming VBOs
    this.dynVbo = gl.createBuffer();
    this.dynQuadVbo = gl.createBuffer();

    // 2048x2048 Directional Sun Shadow Map FBO
    this.shadowMapSize = 2048;
    this.shadowTex = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_2D, this.shadowTex);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.DEPTH_COMPONENT24, this.shadowMapSize, this.shadowMapSize, 0, gl.DEPTH_COMPONENT, gl.UNSIGNED_INT, null);
    this.shadowFbo = gl.createFramebuffer();
    gl.bindFramebuffer(gl.FRAMEBUFFER, this.shadowFbo);
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.DEPTH_ATTACHMENT, gl.TEXTURE_2D, this.shadowTex, 0);
    gl.drawBuffers([gl.NONE]);
    gl.readBuffer(gl.NONE);
    gl.depthMask(true);
    gl.clearDepth(1.0);
    gl.clear(gl.DEPTH_BUFFER_BIT);
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);

    // Offscreen HDR + 5-mip Dual-Kawase Bloom targets (lazily sized to canvas)
    this.hdrW = 0;
    this.hdrH = 0;
    this.hdrMsaaFbo = null;
    this.hdrMsaaColorRb = null;
    this.hdrMsaaDepthRb = null;
    this.hdrResolveFbo = null;
    this.hdrResolveTex = null;
    this.bloomMips = [];

    // Textures
    this.titleTexture = this.createRgbaTexture(320, 200, false, false);
    const titleRgba = new Uint32Array(320 * 200);
    const pal0 = assets.palettesU32[0];
    for (let i = 0; i < 320 * 200; i++) titleRgba[i] = pal0[assets.titleScreen[i] & 15];
    gl.bindTexture(gl.TEXTURE_2D, this.titleTexture);
    gl.texSubImage2D(gl.TEXTURE_2D, 0, 0, 0, 320, 200, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array(titleRgba.buffer));

    this.radarTexture = this.createRgbaTexture(64, 64, false, false);
    this.radarTextureHD = this.createRgbaTexture(256, 256, true, false);
    this.radarRgba = new Uint32Array(64 * 64);
    this.radarRgbaHD = new Uint32Array(256 * 256);

    this.fontTexture = this.createRgbaTexture(128, 72, false, false);
    const fontRgba = new Uint32Array(128 * 72);
    for (let g = 0; g < 108; g++) {
      const gx = (g % 16) * 8, gy = Math.floor(g / 16) * 9;
      for (let r = 0; r < 9; r++) {
        const bits = assets.font[g * 10 + r];
        for (let b = 0; b < 8; b++) {
          if ((bits & (0x80 >> b)) !== 0) fontRgba[(gy + r) * 128 + (gx + b)] = 0xFFFFFFFF;
        }
      }
    }
    gl.bindTexture(gl.TEXTURE_2D, this.fontTexture);
    gl.texSubImage2D(gl.TEXTURE_2D, 0, 0, 0, 128, 72, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array(fontRgba.buffer));

    // GPU Terrain RG32F (R=clamped height, G=unclamped bathymetry), meta RGBA8, launchpad 16x16
    this.terrainHeightTex = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_2D, this.terrainHeightTex);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.REPEAT);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.REPEAT);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RG32F, 256, 256, 0, gl.RG, gl.FLOAT, null);

    this.terrainMetaTex = this.createRgbaTexture(256, 256, true, true);
    this.terrainMetaBytes = new Uint8Array(256 * 256 * 4);
    this.smoothSurfaceY = new Float32Array(256 * 256);
    this.smoothSurfaceY.fill(1376.0);
    this.uploadedWorldId = -1;

    this.launchpadTex = this.createRgbaTexture(16, 16, false, true);
    const padRgba = new Uint32Array(16 * 16);
    for (let tz = 0; tz < 16; tz++) {
      for (let tx = 0; tx < 16; tx++) {
        const idx = Math.min(tz * 8 + tx, assets.launchpadMap.length - 1);
        padRgba[tz * 16 + tx] = pal0[assets.launchpadMap[idx] & 15];
      }
    }
    gl.bindTexture(gl.TEXTURE_2D, this.launchpadTex);
    gl.texSubImage2D(gl.TEXTURE_2D, 0, 0, 0, 16, 16, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array(padRgba.buffer));

    // Classic starfield
    this.stars = [];
    const sp = new VirusPrng(0x9E3779B9, 0x85EBCA6B);
    for (let k = 0; k < 180; k++) {
      const sx = sp.nextWord() * 0.34;
      const sy = -Math.abs(sp.nextWord()) * 0.16 - 500.0;
      const sz = (sp.nextU16() & 0x0FFF) + 12000.0;
      const br = 0.50 + (sp.nextU16() & 0xFF) / 512.0;
      const size = (sp.nextU16() & 3) === 0 ? 22.0 : 14.0;
      this.stars.push({ pos: [sx, sy, sz], size, col: [br, br, Math.min(1.0, br * 1.1), 1.0] });
    }

    this.skyScrollTiles = 0;
    this.lastCamXForSky = 0x0400;
    this.hasLastCamX = false;

    // Trail history & per-frame draw lists
    this.hdDrawList = [];
    this.trailHistory = new Map();
    this.lastTrailFrame = -1;
    this.vertsRibbons = [];
    this.vertsOpaque = [];
    this.vertsShadow = [];
    this.vertsPartAdd = [];
    this.vertsPartAlpha = [];
    this.verts2DSolid = [];
    this.verts2DFont = [];
    this.verts2DRetina = [];
  }

  createRgbaTexture(w, h, linear, repeat) {
    const gl = this.gl;
    const t = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_2D, t);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, linear ? gl.LINEAR : gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, linear ? gl.LINEAR : gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, repeat ? gl.REPEAT : gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, repeat ? gl.REPEAT : gl.CLAMP_TO_EDGE);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, w, h, 0, gl.RGBA, gl.UNSIGNED_BYTE, null);
    return t;
  }

  ensureHDRTargets(w, h) {
    if (!this.hasHDRFloat) return;
    w = Math.max(64, w);
    h = Math.max(64, h);
    if (this.hdrW === w && this.hdrH === h && this.hdrMsaaFbo) return;
    const gl = this.gl;

    // Clean old targets
    if (this.hdrMsaaFbo) gl.deleteFramebuffer(this.hdrMsaaFbo);
    if (this.hdrMsaaColorRb) gl.deleteRenderbuffer(this.hdrMsaaColorRb);
    if (this.hdrMsaaDepthRb) gl.deleteRenderbuffer(this.hdrMsaaDepthRb);
    if (this.hdrResolveFbo) gl.deleteFramebuffer(this.hdrResolveFbo);
    if (this.hdrResolveTex) gl.deleteTexture(this.hdrResolveTex);
    for (const m of this.bloomMips) { gl.deleteFramebuffer(m.fbo); gl.deleteTexture(m.tex); }
    this.bloomMips.length = 0;

    this.hdrW = w;
    this.hdrH = h;

    // 4xMSAA RGBA16F HDR FBO
    this.hdrMsaaFbo = gl.createFramebuffer();
    gl.bindFramebuffer(gl.FRAMEBUFFER, this.hdrMsaaFbo);
    this.hdrMsaaColorRb = gl.createRenderbuffer();
    gl.bindRenderbuffer(gl.RENDERBUFFER, this.hdrMsaaColorRb);
    gl.renderbufferStorageMultisample(gl.RENDERBUFFER, this.maxSamples, gl.RGBA16F, w, h);
    gl.framebufferRenderbuffer(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.RENDERBUFFER, this.hdrMsaaColorRb);
    this.hdrMsaaDepthRb = gl.createRenderbuffer();
    gl.bindRenderbuffer(gl.RENDERBUFFER, this.hdrMsaaDepthRb);
    gl.renderbufferStorageMultisample(gl.RENDERBUFFER, this.maxSamples, gl.DEPTH_COMPONENT24, w, h);
    gl.framebufferRenderbuffer(gl.FRAMEBUFFER, gl.DEPTH_ATTACHMENT, gl.RENDERBUFFER, this.hdrMsaaDepthRb);

    // Resolve RGBA16F texture FBO
    this.hdrResolveTex = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_2D, this.hdrResolveTex);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA16F, w, h, 0, gl.RGBA, gl.HALF_FLOAT, null);
    this.hdrResolveFbo = gl.createFramebuffer();
    gl.bindFramebuffer(gl.FRAMEBUFFER, this.hdrResolveFbo);
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, this.hdrResolveTex, 0);

    // 5-level Dual-Kawase bloom pyramid
    let bw = Math.max(16, w >> 1), bh = Math.max(16, h >> 1);
    for (let i = 0; i < 5; i++) {
      const tex = gl.createTexture();
      gl.bindTexture(gl.TEXTURE_2D, tex);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA16F, bw, bh, 0, gl.RGBA, gl.HALF_FLOAT, null);
      const fbo = gl.createFramebuffer();
      gl.bindFramebuffer(gl.FRAMEBUFFER, fbo);
      gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, tex, 0);
      this.bloomMips.push({ fbo, tex, w: bw, h: bh });
      bw = Math.max(8, bw >> 1);
      bh = Math.max(8, bh >> 1);
    }
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
  }

  makeVirusProjection(aspect, near = 96.0, far = 22000.0) {
    const fy = 2.56;
    const fx = fy / aspect;
    const cy = 0.14;
    const A = (far + near) / (far - near);
    const B = (-2.0 * far * near) / (far - near);
    return new Float32Array([
      fx, 0, 0, 0,
      0, -fy, 0, 0,
      0, cy, A, 1,
      0, 0, B, 0,
    ]);
  }

  makeLightViewProj(sunDir, camX, camY, camZ) {
    const sl = Math.hypot(sunDir[0], sunDir[1], sunDir[2]);
    const L = [sunDir[0] / sl, sunDir[1] / sl, sunDir[2] / sl];
    const fwd = [-L[0], -L[1], -L[2]];
    // right = norm(cross((0,0,1), fwd)) = norm((-fwd.y, fwd.x, 0))
    const rl = Math.hypot(-fwd[1], fwd[0]);
    const right = [-fwd[1] / rl, fwd[0] / rl, 0];
    const up = [
      fwd[1] * right[2] - fwd[2] * right[1],
      fwd[2] * right[0] - fwd[0] * right[2],
      fwd[0] * right[1] - fwd[1] * right[0],
    ];
    const halfSpan = 5400.0;
    const texelWorld = (2.0 * halfSpan) / this.shadowMapSize;
    const wxL = camX * right[0] + camY * right[1] + camZ * right[2];
    const wyL = camX * up[0] + camY * up[1] + camZ * up[2];
    const remX = wxL - Math.floor(wxL / texelWorld) * texelWorld;
    const remY = wyL - Math.floor(wyL / texelWorld) * texelWorld;

    const target = [-right[0] * remX - up[0] * remY, 200.0 - right[1] * remX - up[1] * remY, 4200.0 - right[2] * remX - up[2] * remY];
    const eye = [target[0] + L[0] * 7200.0, target[1] + L[1] * 7200.0, target[2] + L[2] * 7200.0];

    const nearL = 400.0, farL = 15200.0;
    const invSpan = 1.0 / halfSpan;
    const invDepth2 = 2.0 / (farL - nearL);
    const tx = -(eye[0] * right[0] + eye[1] * right[1] + eye[2] * right[2]) * invSpan;
    const ty = -(eye[0] * up[0] + eye[1] * up[1] + eye[2] * up[2]) * invSpan;
    const tz = (-(eye[0] * fwd[0] + eye[1] * fwd[1] + eye[2] * fwd[2]) - nearL) * invDepth2 - 1.0;

    return new Float32Array([
      right[0] * invSpan, up[0] * invSpan, fwd[0] * invDepth2, 0,
      right[1] * invSpan, up[1] * invSpan, fwd[1] * invDepth2, 0,
      right[2] * invSpan, up[2] * invSpan, fwd[2] * invDepth2, 0,
      tx, ty, tz, 1,
    ]);
  }

  syncTerrainTextures(terrain) {
    const gl = this.gl;
    if (this.uploadedWorldId !== terrain.worldId) {
      this.uploadedWorldId = terrain.worldId;
      const pairs = new Float32Array(256 * 256 * 2);
      for (let tz = 0; tz < 256; tz++) {
        for (let tx = 0; tx < 256; tx++) {
          const i = (tz * 256 + tx) * 2;
          pairs[i] = terrain.sampleCached(tx << 8, tz << 8).height;
          pairs[i + 1] = terrain.sampleBathymetry(tx << 8, tz << 8);
        }
      }
      gl.bindTexture(gl.TEXTURE_2D, this.terrainHeightTex);
      gl.texSubImage2D(gl.TEXTURE_2D, 0, 0, 0, 256, 256, gl.RG, gl.FLOAT, pairs);

      // Exact CPU C2 Uniform Cubic B-Spline height matching GPU terrain for flush scenery grounding
      const padLim = terrain.padLimit >>> 8;
      const rowSmooth = new Float32Array(256 * 256);
      for (let tz = 0; tz < 256; tz++) {
        const rowOff = tz * 256;
        for (let tx = 0; tx < 256; tx++) {
          const bL = pairs[(rowOff + ((tx - 1) & 255)) * 2 + 1];
          const bC = pairs[(rowOff + tx) * 2 + 1];
          const bR = pairs[(rowOff + ((tx + 1) & 255)) * 2 + 1];
          rowSmooth[rowOff + tx] = (bL + 4.0 * bC + bR) / 6.0;
        }
      }
      for (let tz = 0; tz < 256; tz++) {
        const rD = ((tz - 1) & 255) * 256, rC = tz * 256, rU = ((tz + 1) & 255) * 256;
        for (let tx = 0; tx < 256; tx++) {
          if (tx < padLim && tz < padLim) this.smoothSurfaceY[rC + tx] = 1056.0;
          else {
            const bathy = (rowSmooth[rD + tx] + 4.0 * rowSmooth[rC + tx] + rowSmooth[rU + tx]) / 6.0;
            this.smoothSurfaceY[rC + tx] = Math.min(bathy, 1376.0);
          }
        }
      }
    }

    const tm = terrain.tileMap;
    const mb = this.terrainMetaBytes;
    for (let i = 0; i < 65536; i++) mb[i * 4 + 1] = (tm[i] & 0x20) !== 0 ? 255 : 0;
    gl.bindTexture(gl.TEXTURE_2D, this.terrainMetaTex);
    gl.texSubImage2D(gl.TEXTURE_2D, 0, 0, 0, 256, 256, gl.RGBA, gl.UNSIGNED_BYTE, mb);
  }

  worldToCam(wx, wy, wz, camX, camY, camZ) {
    let dx = (wx - camX) % 65536.0;
    if (dx > 32768.0) dx -= 65536.0; else if (dx < -32768.0) dx += 65536.0;
    let dz = (wz - camZ) % 65536.0;
    if (dz > 32768.0) dz -= 65536.0; else if (dz < -32768.0) dz += 65536.0;
    return [dx, wy - camY, dz + 3584.0];
  }

  encodeShadowPass(U) {
    const gl = this.gl;
    gl.bindFramebuffer(gl.FRAMEBUFFER, this.shadowFbo);
    gl.viewport(0, 0, this.shadowMapSize, this.shadowMapSize);
    gl.colorMask(false, false, false, false);
    gl.enable(gl.DEPTH_TEST);
    gl.depthFunc(gl.LEQUAL);
    gl.depthMask(true);
    gl.clearDepth(1.0);
    gl.clear(gl.DEPTH_BUFFER_BIT);
    gl.enable(gl.POLYGON_OFFSET_FILL);
    gl.polygonOffset(2.0, 2.0);

    // 1. Terrain depth
    {
      const { program, u } = this.progTerrainShadow;
      gl.useProgram(program);
      gl.uniformMatrix4fv(u.uLightViewProj, false, U.lightViewProj);
      gl.uniform4fv(u.uTerrainInfo, U.terrainInfo);
      gl.uniform4fv(u.uCameraInfo, U.cameraInfo);
      gl.activeTexture(gl.TEXTURE0);
      gl.bindTexture(gl.TEXTURE_2D, this.terrainHeightTex);
      gl.uniform1i(u.uHeightTex, 0);
      gl.bindBuffer(gl.ARRAY_BUFFER, this.terrainVbo);
      gl.enableVertexAttribArray(0);
      gl.vertexAttribPointer(0, 2, gl.FLOAT, false, 16, 0);
      gl.enableVertexAttribArray(1);
      gl.vertexAttribPointer(1, 2, gl.FLOAT, false, 16, 8);
      gl.disableVertexAttribArray(2);
      gl.disableVertexAttribArray(3);
      gl.drawArrays(gl.TRIANGLES, 0, this.terrainVertCount);
    }

    // 2. All 3D models depth (with synchronized wind sway!)
    {
      const { program, u } = this.progModelShadow;
      gl.useProgram(program);
      gl.uniformMatrix4fv(u.uLightViewProj, false, U.lightViewProj);
      gl.uniform1f(u.uTimeSec, U.fogParams[3]);
      gl.enableVertexAttribArray(0);
      gl.disableVertexAttribArray(1);
      gl.disableVertexAttribArray(2);
      gl.enableVertexAttribArray(3);
      for (const item of this.hdDrawList) {
        if (item.castsShadow === false) continue;
        const mesh = this.hdModels[item.modelIdx];
        if (!mesh || !mesh.vbo || mesh.vertexCount === 0) continue;
        const useRot = mesh.hasRotation && item.rot !== null;
        gl.uniformMatrix3fv(u.uRot, false, useRot ? item.rot : IDENTITY_MAT3);
        gl.uniform3fv(u.uPos, item.pos);
        gl.uniform2fv(u.uWindParams, item.wind);
        gl.bindBuffer(gl.ARRAY_BUFFER, mesh.vbo);
        gl.vertexAttribPointer(0, 3, gl.FLOAT, false, 56, 0);
        gl.vertexAttribPointer(3, 4, gl.FLOAT, false, 56, 40);
        gl.drawArrays(gl.TRIANGLES, 0, mesh.vertexCount);
      }
    }

    gl.disable(gl.POLYGON_OFFSET_FILL);
    gl.colorMask(true, true, true, true);
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
  }

  encodeBloomPasses() {
    if (!this.hasHDRFloat || !this.hdrBloom || this.bloomMips.length < 5) return;
    const gl = this.gl;
    gl.disable(gl.DEPTH_TEST);
    gl.depthMask(false);

    // 1. Karis bright-pass prefilter -> bloomMips[0]
    {
      const dst = this.bloomMips[0];
      gl.bindFramebuffer(gl.FRAMEBUFFER, dst.fbo);
      gl.viewport(0, 0, dst.w, dst.h);
      gl.disable(gl.BLEND);
      const { program, u } = this.progBloomPrefilter;
      gl.useProgram(program);
      gl.activeTexture(gl.TEXTURE0);
      gl.bindTexture(gl.TEXTURE_2D, this.hdrResolveTex);
      gl.uniform1i(u.uSrcTex, 0);
      gl.uniform4f(u.uTexelSize, 1.0 / this.hdrW, 1.0 / this.hdrH, 1.25, 0.45);
      gl.drawArrays(gl.TRIANGLES, 0, 3);
    }

    // 2. 13-tap Downsample chain (0 -> 1 -> 2 -> 3 -> 4)
    {
      const { program, u } = this.progBloomDown;
      gl.useProgram(program);
      gl.disable(gl.BLEND);
      for (let lvl = 0; lvl < 4; lvl++) {
        const src = this.bloomMips[lvl], dst = this.bloomMips[lvl + 1];
        gl.bindFramebuffer(gl.FRAMEBUFFER, dst.fbo);
        gl.viewport(0, 0, dst.w, dst.h);
        gl.activeTexture(gl.TEXTURE0);
        gl.bindTexture(gl.TEXTURE_2D, src.tex);
        gl.uniform1i(u.uSrcTex, 0);
        gl.uniform4f(u.uTexelSize, 1.0 / src.w, 1.0 / src.h, 0, 0);
        gl.drawArrays(gl.TRIANGLES, 0, 3);
      }
    }

    // 3. 9-tap Tent Additive Upsample chain (4 -> 3 -> 2 -> 1 -> 0)
    {
      const { program, u } = this.progBloomUp;
      gl.useProgram(program);
      gl.enable(gl.BLEND);
      gl.blendFunc(gl.ONE, gl.ONE);
      for (let lvl = 4; lvl >= 1; lvl--) {
        const src = this.bloomMips[lvl], dst = this.bloomMips[lvl - 1];
        gl.bindFramebuffer(gl.FRAMEBUFFER, dst.fbo);
        gl.viewport(0, 0, dst.w, dst.h);
        gl.activeTexture(gl.TEXTURE0);
        gl.bindTexture(gl.TEXTURE_2D, src.tex);
        gl.uniform1i(u.uSrcTex, 0);
        gl.uniform4f(u.uTexelSize, 1.0 / src.w, 1.0 / src.h, 0, 0);
        gl.drawArrays(gl.TRIANGLES, 0, 3);
      }
    }

    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
  }

  drawTonemapComposite(timeSec) {
    if (!this.hasHDRFloat || !this.hdrResolveTex || this.bloomMips.length < 5) return;
    const gl = this.gl;
    gl.disable(gl.DEPTH_TEST);
    gl.depthMask(false);
    gl.disable(gl.BLEND);
    const { program, u } = this.progTonemap;
    gl.useProgram(program);
    gl.activeTexture(gl.TEXTURE0); gl.bindTexture(gl.TEXTURE_2D, this.hdrResolveTex); gl.uniform1i(u.uHdrTex, 0);
    gl.activeTexture(gl.TEXTURE1); gl.bindTexture(gl.TEXTURE_2D, this.bloomMips[0].tex); gl.uniform1i(u.uBloomTex, 1);
    gl.uniform4f(u.uTonemap, this.hdrBloom ? 0.14 : 0.0, 1.28, 0.07, timeSec);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
  }

  draw(game, alpha) {
    const gl = this.gl;
    const w = this.canvas.width, h = this.canvas.height;

    this.vertsOpaque.length = 0;
    this.vertsShadow.length = 0;
    this.vertsPartAdd.length = 0;
    this.vertsPartAlpha.length = 0;
    this.vertsRibbons.length = 0;
    this.verts2DSolid.length = 0;
    this.verts2DFont.length = 0;
    this.verts2DRetina.length = 0;

    const aspect = Math.max(w, 1) / Math.max(h, 1);
    const viewProj = this.makeVirusProjection(aspect);
    const worldFrozen = game.paused || game.mode === 4 || game.mode === 5;
    const a = worldFrozen ? 1.0 : alpha;
    const timeSec = (game.frame + a) / 25.0;

    const camXf = lerpWrap16(game.prevCamX, game.camX, a);
    const camYf = lerpWrap16(game.prevCamY, game.camY, a);
    const camZf = lerpWrap16(game.prevCamZ, game.camZ, a);
    const centerTx = Math.floor(camXf / 256.0);
    const centerTz = Math.floor(camZf / 256.0);
    const fracX = camXf - centerTx * 256.0;
    const fracZ = camZf - centerTz * 256.0;

    if (this.hasLastCamX) {
      const stepDelta = toI16((game.camX & 0xFFFF) - (this.lastCamXForSky & 0xFFFF));
      this.skyScrollTiles += stepDelta / 256.0;
    }
    this.lastCamXForSky = game.camX;
    this.hasLastCamX = true;
    const subStep = toI16((game.camX & 0xFFFF) - (game.prevCamX & 0xFFFF));
    const skyScrollInterp = this.skyScrollTiles - subStep * (1.0 - a) / 256.0;

    let thrPos = [0, 0, 0, 0];
    if (!game.landerDead && game.landerThrusting) {
      const lx = lerpWrap16(game.prevLanderX, game.landerX, a);
      const ly = lerpWrap16(game.prevLanderY, game.landerY, a);
      const lz = lerpWrap16(game.prevLanderZ, game.landerZ, a);
      const rp = this.worldToCam(lx, ly + 42.0, lz, camXf, camYf, camZf);
      const flicker = 0.85 + 0.15 * Math.sin(timeSec * 38.0);
      thrPos = [rp[0], rp[1], rp[2], flicker * 1.15];
    }
    let expPos = [0, 0, 0, 0];
    if (game.flashLightIntensity > 0.01) {
      const ep = this.worldToCam(game.flashLightX, game.flashLightY, game.flashLightZ, camXf, camYf, camZf);
      expPos = [ep[0], ep[1], ep[2], game.flashLightIntensity * 1.8];
    }

    const isWorldDim = !(game.mode === 1 || game.mode === 2 || game.mode === 3);
    const isMenuLander = (game.mode === 1);
    const sunRaw = [0.52, -0.69, -0.50];
    const sunLen = Math.hypot(sunRaw[0], sunRaw[1], sunRaw[2]);
    const sunVec = [sunRaw[0] / sunLen, sunRaw[1] / sunLen, sunRaw[2] / sunLen];
    const lightViewProj = this.makeLightViewProj(sunVec, camXf, camYf, camZf);
    const doShadowMap = this.hdMode && this.softShadows && !isMenuLander;

    const U = {
      viewProj,
      lightViewProj,
      sunDir: [sunVec[0], sunVec[1], sunVec[2], skyScrollInterp],
      fogColor: this.hdMode ? [0.075, 0.115, 0.22, 1.0] : [0.015, 0.02, 0.05, 1.0],
      fogParams: [
        isMenuLander ? 28000.0 : (this.hdMode ? 5200.0 : (this.extendedHorizon ? 4200.0 : 2800.0)),
        isMenuLander ? 64000.0 : (this.hdMode ? 11800.0 : (this.extendedHorizon ? 8400.0 : 4600.0)),
        this.zarchLighting ? 1.0 : 0.0,
        timeSec,
      ],
      thrusterPos: thrPos,
      thrusterCol: [1.0, 0.56, 0.18, 1250.0],
      flashPos: expPos,
      flashCol: [1.0, 0.78, 0.32, 2200.0],
      terrainInfo: [centerTx, centerTz, fracX, fracZ],
      cameraInfo: [camYf, game.terrain.padLimit >>> 8, aspect, isWorldDim ? 0.62 : 1.0],
      shadowParams: [doShadowMap ? 1.0 : 0.0, 1.0 / this.shadowMapSize, 2.8, 0.80],
    };

    const usesHDR3D = this.hdMode && (game.mode === 1 || game.mode === 2 || game.mode === 3 || game.mode === 4 || game.mode === 5);

    if (usesHDR3D) {
      if (game.mode !== 1) {
        this.syncTerrainTextures(game.terrain);
        this.collectWorldEntitiesHD(game, a, camXf, camYf, camZf, aspect);
        if (doShadowMap) this.encodeShadowPass(U);
      }

      if (this.hasHDRFloat) {
        this.ensureHDRTargets(w, h);
        gl.bindFramebuffer(gl.FRAMEBUFFER, this.hdrMsaaFbo);
      } else {
        gl.bindFramebuffer(gl.FRAMEBUFFER, null);
      }
      gl.viewport(0, 0, w, h);
      gl.colorMask(true, true, true, true);
      gl.depthMask(true);
      gl.clearColor(0.012, 0.016, 0.042, 1.0);
      gl.clearDepth(1.0);
      gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);

      if (game.mode === 1) {
        this.drawSkyDomeHD(U);
        const pRad = lerpAngleRad(game.prevMenuPitch, game.menuPitch, a);
        const yRad = lerpAngleRad(game.prevMenuYaw, game.menuYaw, a);
        const mz = lerpWrap16(game.prevMenuZ, game.menuZ, a);
        this.drawHdModel(U, ModelId.lander, Mat3Fixed.fromPitchYawFloat(pRad, yRad), [0, 0, mz], [0, 0]);
      } else {
        this.drawSkyDomeHD(U);
        this.drawTerrainHD(U);
        this.renderCollectedEntitiesHD(U, game, camXf, camYf, camZf);
        this.flushShadowsAndBeams(U);
        this.flushRibbonsHD(U);
        this.flushParticlesHD(U);
      }

      if (this.hasHDRFloat) {
        gl.bindFramebuffer(gl.READ_FRAMEBUFFER, this.hdrMsaaFbo);
        gl.bindFramebuffer(gl.DRAW_FRAMEBUFFER, this.hdrResolveFbo);
        gl.blitFramebuffer(0, 0, w, h, 0, 0, w, h, gl.COLOR_BUFFER_BIT, gl.NEAREST);
        gl.bindFramebuffer(gl.FRAMEBUFFER, null);
        this.encodeBloomPasses();
      }
    }

    // Final Swapchain Pass
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    gl.viewport(0, 0, w, h);
    if (!usesHDR3D || this.hasHDRFloat) {
      gl.colorMask(true, true, true, true);
      gl.depthMask(true);
      gl.clearColor(0.012, 0.016, 0.042, 1.0);
      gl.clearDepth(1.0);
      gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);
    }

    if (game.mode === 0) {
      const fade = game.paletteIndex > 0 ? Math.max(0.05, 1.0 - game.paletteIndex / 10.0) : 1.0;
      this.drawTexturedFullscreen(this.titleTexture, [fade, fade, fade, 1.0], aspect, this.hdMode);
      if (this.hdMode) {
        this.addCenteredHudText(160, 186, 7.6, [1.0, 0.92, 0.45, 0.95], 'PRESS TO PLAY');
        this.flush2DOverlay();
      }
    } else if (game.mode === 1) {
      if (this.hdMode) {
        if (this.hasHDRFloat) this.drawTonemapComposite(timeSec);
      } else {
        this.buildStarfield(game.frame * 16.0);
        const pRad = lerpAngleRad(game.prevMenuPitch, game.menuPitch, a);
        const yRad = lerpAngleRad(game.prevMenuYaw, game.menuYaw, a);
        const mz = lerpWrap16(game.prevMenuZ, game.menuZ, a);
        this.emitModelClassic(ModelId.lander, Mat3Fixed.fromPitchYawFloat(pRad, yRad), [0, 0, mz], null, 0, 0, 0, 0);
        this.flushShadowsAndBeams(U);
      }
      this.addHudBar(game, true);
      if (!game.menuExiting) {
        this.addCenteredHudText(160, 166, 7.8, [1, 1, 1, 1], 'PRESS TO PLAY');
        this.addCenteredHudText(160, 180, 7.0, [0.68, 0.86, 1.0, 1], 'D: DEMO   H: 2026 HD   S: AUDIO');
      }
      this.flush2DOverlay();
    } else if (game.mode === 2 || game.mode === 3 || game.mode === 4 || game.mode === 5) {
      if (this.hdMode) {
        if (this.hasHDRFloat) this.drawTonemapComposite(timeSec);
      } else {
        this.buildWorldClassic(game, a, camXf, camYf, camZf);
        this.flushShadowsAndBeams(U);
      }
      this.buildWorldHud(game, a, camXf, camYf, camZf);
      this.flush2DOverlay();
    } else {
      this.drawTexturedFullscreen(this.titleTexture, [0.34, 0.34, 0.40, 1.0], aspect, this.hdMode);
      if (this.hdMode) this.addVirusBevelPanel(22, 26, 276, 166, [0.42, 0.56, 0.72, 0.85]);
      this.addCenteredHudText(160, 36, 7.0, [1, 1, 1, 1], 'HIGH SCORES');
      for (let i = 0; i < game.highScores.length; i++) {
        const e = game.highScores[i];
        const y = 56 + i * 10.5;
        this.addHudText(50, y, 7.2, this.assets.colorRGBA(7), String(e.score).padStart(6, ' '));
        this.addHudText(124, y, 7.2, [0.92, 0.95, 1.0, 1], e.name);
      }
      this.addCenteredHudText(160, 176, 7.0, [1, 1, 1, 1], 'PRESS TO PLAY');
      this.flush2DOverlay();
    }
  }

  drawSkyDomeHD(U) {
    const gl = this.gl;
    gl.disable(gl.DEPTH_TEST);
    gl.depthMask(false);
    gl.disable(gl.BLEND);
    const { program, u } = this.progSky;
    gl.useProgram(program);
    gl.uniform4fv(u.uSunDir, U.sunDir);
    gl.uniform4fv(u.uFogParams, U.fogParams);
    gl.uniform4fv(u.uCameraInfo, U.cameraInfo);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
  }

  drawTerrainHD(U) {
    const gl = this.gl;
    gl.enable(gl.DEPTH_TEST);
    gl.depthFunc(gl.LEQUAL);
    gl.depthMask(true);
    gl.disable(gl.BLEND);
    const { program, u } = this.progTerrain;
    gl.useProgram(program);
    gl.uniformMatrix4fv(u.uViewProj, false, U.viewProj);
    gl.uniformMatrix4fv(u.uLightViewProj, false, U.lightViewProj);
    gl.uniform4fv(u.uSunDir, U.sunDir);
    gl.uniform4fv(u.uFogParams, U.fogParams);
    gl.uniform4fv(u.uThrusterPos, U.thrusterPos);
    gl.uniform4fv(u.uThrusterCol, U.thrusterCol);
    gl.uniform4fv(u.uFlashPos, U.flashPos);
    gl.uniform4fv(u.uFlashCol, U.flashCol);
    gl.uniform4fv(u.uTerrainInfo, U.terrainInfo);
    gl.uniform4fv(u.uCameraInfo, U.cameraInfo);
    gl.uniform4fv(u.uShadowParams, U.shadowParams);

    gl.activeTexture(gl.TEXTURE0); gl.bindTexture(gl.TEXTURE_2D, this.terrainHeightTex); gl.uniform1i(u.uHeightTex, 0);
    gl.activeTexture(gl.TEXTURE1); gl.bindTexture(gl.TEXTURE_2D, this.terrainMetaTex); gl.uniform1i(u.uMetaTex, 1);
    gl.activeTexture(gl.TEXTURE2); gl.bindTexture(gl.TEXTURE_2D, this.launchpadTex); gl.uniform1i(u.uPadTex, 2);
    gl.activeTexture(gl.TEXTURE3); gl.bindTexture(gl.TEXTURE_2D, this.shadowTex); gl.uniform1i(u.uShadowMap, 3);

    gl.bindBuffer(gl.ARRAY_BUFFER, this.terrainVbo);
    gl.enableVertexAttribArray(0);
    gl.vertexAttribPointer(0, 2, gl.FLOAT, false, 16, 0);
    gl.enableVertexAttribArray(1);
    gl.vertexAttribPointer(1, 2, gl.FLOAT, false, 16, 8);
    gl.disableVertexAttribArray(2);
    gl.disableVertexAttribArray(3);
    gl.drawArrays(gl.TRIANGLES, 0, this.terrainVertCount);
  }

  beginHdModelsPass(U) {
    const gl = this.gl;
    gl.enable(gl.DEPTH_TEST);
    gl.depthFunc(gl.LEQUAL);
    gl.depthMask(true);
    gl.disable(gl.BLEND);
    const { program, u } = this.progModel;
    gl.useProgram(program);
    gl.uniformMatrix4fv(u.uViewProj, false, U.viewProj);
    gl.uniformMatrix4fv(u.uLightViewProj, false, U.lightViewProj);
    gl.uniform4fv(u.uSunDir, U.sunDir);
    gl.uniform4fv(u.uFogParams, U.fogParams);
    gl.uniform4fv(u.uThrusterPos, U.thrusterPos);
    gl.uniform4fv(u.uThrusterCol, U.thrusterCol);
    gl.uniform4fv(u.uFlashPos, U.flashPos);
    gl.uniform4fv(u.uFlashCol, U.flashCol);
    gl.uniform4fv(u.uCameraInfo, U.cameraInfo);
    gl.uniform4fv(u.uShadowParams, U.shadowParams);
    gl.uniform1f(u.uTimeSec, U.fogParams[3]);
    gl.activeTexture(gl.TEXTURE0); gl.bindTexture(gl.TEXTURE_2D, this.shadowTex); gl.uniform1i(u.uShadowMap, 0);
    gl.enableVertexAttribArray(0);
    gl.enableVertexAttribArray(1);
    gl.enableVertexAttribArray(2);
    gl.enableVertexAttribArray(3);
  }

  drawHdModel(U, modelIdx, rot, pos, wind = [0, 0], terrain = null, camX = 0, camY = 0, camZ = 0, passBound = false) {
    const mesh = this.hdModels[modelIdx];
    if (!mesh || !mesh.vbo || mesh.vertexCount === 0) return;
    if (!passBound) this.beginHdModelsPass(U);
    const gl = this.gl;
    const { u } = this.progModel;
    const useRot = mesh.hasRotation && rot !== null;

    gl.uniformMatrix3fv(u.uRot, false, useRot ? rot : IDENTITY_MAT3);
    gl.uniform3fv(u.uPos, pos);
    gl.uniform2fv(u.uWindParams, wind);
    gl.bindBuffer(gl.ARRAY_BUFFER, mesh.vbo);
    gl.vertexAttribPointer(0, 3, gl.FLOAT, false, 56, 0);
    gl.vertexAttribPointer(1, 3, gl.FLOAT, false, 56, 12);
    gl.vertexAttribPointer(2, 4, gl.FLOAT, false, 56, 24);
    gl.vertexAttribPointer(3, 4, gl.FLOAT, false, 56, 40);
    gl.drawArrays(gl.TRIANGLES, 0, mesh.vertexCount);

    // Classic ground-projected shadow fallback ONLY when 2048x2048 soft shadow map is toggled off
    if (!this.softShadows && mesh.castsShadow && terrain) {
      const sv = mesh.shadowVertices;
      const shadVerts = new Array(sv.length);
      for (let vi = 0; vi < sv.length; vi++) {
        const lv = useRot ? mat3MulVec(rot, sv[vi]) : sv[vi];
        const wx = pos[0] + lv[0], wz = pos[2] + lv[2];
        const gx = Math.floor(wx + camX) & 0xFFFF;
        const gz = Math.floor(wz + camZ - 3584.0) & 0xFFFF;
        const gy = useRot ? terrain.sampleExact(gx, gz).height : terrain.sampleCached(gx, gz).height;
        shadVerts[vi] = [wx, gy - camY - 8.0, wz];
      }
      const sh = this.vertsShadow;
      for (const [v0, v1, v2, fn0] of mesh.shadowFaces) {
        if (useRot && mat3MulVec(rot, fn0)[1] < 0) continue;
        const a = shadVerts[v0], b = shadVerts[v1], c = shadVerts[v2];
        sh.push(
          a[0], a[1], a[2], 0, 0, 0, 0.01, 0.02, 0.05, 0.56,
          b[0], b[1], b[2], 0, 0, 0, 0.01, 0.02, 0.05, 0.56,
          c[0], c[1], c[2], 0, 0, 0, 0.01, 0.02, 0.05, 0.56,
        );
      }
    }
  }

  collectWorldEntitiesHD(game, a, camXf, camYf, camZf, aspect = 1.6) {
    this.hdDrawList.length = 0;
    const terrain = game.terrain;
    const centerTx = Math.floor(camXf / 256.0);
    const centerTz = Math.floor(camZf / 256.0);
    const fracX = camXf - centerTx * 256.0;
    const fracZ = camZf - centerTz * 256.0;
    const halfSlope = Math.max(aspect, 1.0) / 2.56;
    const radarSpin = Mat3Fixed.fromPitchYawFloat(0, (game.frame + a) * (1024.0 * Math.PI * 2.0 / 65536.0));

    // Full off-screen frustum coverage: near plane (rz=48) to past 100% horizon fog (rz=12200),
    // with dynamic aspect-aware left/right margins so scenery slides smoothly on/off screen with zero pop-in!
    for (let dz = -14; dz < 36; dz++) {
      const tz = (centerTz + dz) & 255;
      const rz = dz * 256.0 - fracZ + 3584.0;
      if (rz < 48.0 || rz > 12200.0) continue;
      const maxRx = Math.max(rz, 256.0) * halfSlope + 920.0;
      const dxHalf = Math.min(40, Math.ceil((maxRx + Math.abs(fracX)) / 256.0) + 1);
      const inShadow = rz < 9600.0;
      for (let dx = -dxHalf; dx <= dxHalf; dx++) {
        const tx = (centerTx + dx) & 255;
        const tb = terrain.tileMap[tz * 256 + tx];
        const obj = tb & 0x1F;
        if (obj === 0) continue;
        const rx = dx * 256.0 - fracX;
        if (Math.abs(rx) > maxRx) continue;

        const groundY = this.smoothSurfaceY[tz * 256 + tx];
        if (obj !== 0x0C && groundY >= 1374.5) continue;
        const basePos = [rx, groundY - camYf, rz];
        if (obj === 0x0B) {
          this.hdDrawList.push({ modelIdx: ModelId.radarBase, rot: null, pos: basePos, wind: [0, 0], castsShadow: inShadow });
          this.hdDrawList.push({ modelIdx: ModelId.radarDish, rot: radarSpin, pos: [rx, basePos[1] - 336, rz], wind: [0, 0], castsShadow: inShadow });
        } else if (obj === 0x0C) {
          this.hdDrawList.push({ modelIdx: ModelId.waterBeast, rot: radarSpin, pos: basePos, wind: [0, 0], castsShadow: inShadow });
        } else {
          const mi = this.assets.sceneryTable[tb & 0x3F];
          if (mi !== 0xFF) {
            const windAmp = (mi === 22 || mi === 25 || mi === 38 || mi === 42) ? 24.0
              : (mi === 23 || mi === 24 || mi === 26 || mi === 39 || mi === 40 || mi === 41) ? 18.0 : 0.0;
            const wind = windAmp > 0 ? [tx * 1.37 + tz * 2.11, windAmp] : [0, 0];
            this.hdDrawList.push({ modelIdx: mi, rot: null, pos: basePos, wind, castsShadow: inShadow });
          }
        }
      }
    }

    // HDR Chaikin-smoothed aerodynamic ribbons for homing missiles, fighters & bombers
    this.updateAndEmitRibbonsHD(game, a, camXf, camYf, camZf, halfSlope);

    if (!game.landerDead) {
      const lx = lerpWrap16(game.prevLanderX, game.landerX, a);
      const ly = lerpWrap16(game.prevLanderY, game.landerY, a);
      const lz = lerpWrap16(game.prevLanderZ, game.landerZ, a);
      const relL = this.worldToCam(lx, ly, lz, camXf, camYf, camZf);
      const pRad = lerpAngleRad(game.prevLanderPitch, game.landerPitch, a);
      const yRad = lerpAngleRad(game.prevLanderYaw, game.landerYaw, a);
      const rot = Mat3Fixed.fromPitchYawFloat(pRad, yRad);
      this.hdDrawList.push({ modelIdx: ModelId.lander, rot, pos: relL, wind: [0, 0], castsShadow: true });
      if (game.landerThrusting) {
        const noz = mat3MulVec(rot, [0, 34, 0]);
        this.emitGlowQuad([relL[0] + noz[0], relL[1] + noz[1], relL[2] + noz[2]], 48.0, [1.0, 0.72, 0.25, 0.95], 3.2, 0.0, this.vertsPartAdd);
      }
    }

    for (const e of game.enemies) {
      if (!e.active || e.modelId === null) continue;
      const ex = lerpWrap16(e.prevX, e.x, a);
      const ey = lerpWrap16(e.prevY, e.y, a);
      const ez = lerpWrap16(e.prevZ, e.z, a);
      const rel = this.worldToCam(ex, ey, ez, camXf, camYf, camZf);
      const maxEx = Math.max(rel[2], 256.0) * halfSlope + 1050.0;
      if (rel[2] > 48.0 && rel[2] < 12200.0 && Math.abs(rel[0]) < maxEx) {
        this.hdDrawList.push({ modelIdx: e.modelId, rot: e.modelMat.toFloat3x3(), pos: rel, wind: [0, 0], castsShadow: rel[2] < 9600.0 });
      }
    }

    const tumbleRot = game.matTumble.toFloat3x3();
    const wobbleRot = game.matWobble.toFloat3x3();
    const palIdx = (game.mode === 2 || game.mode === 3) ? 0 : 3;

    for (const p of game.particles) {
      if (p.kind === 'scorePopup') continue;
      const px = lerpWrap16(p.prevX, p.x, a);
      const py = lerpWrap16(p.prevY, p.y, a);
      const pz = lerpWrap16(p.prevZ, p.z, a);
      const rel = this.worldToCam(px, py, pz, camXf, camYf, camZf);
      const maxPx = Math.max(rel[2], 256.0) * halfSlope + 950.0;
      if (rel[2] < 48.0 || rel[2] > 12200.0 || Math.abs(rel[0]) > maxPx) continue;

      if (p.kind === 'virusBomb') {
        this.hdDrawList.push({ modelIdx: ModelId.virusBomb, rot: wobbleRot, pos: rel, wind: [0, 0] });
      } else if (p.kind === 'debris3D') {
        this.hdDrawList.push({ modelIdx: ModelId.debris, rot: tumbleRot, pos: rel, wind: [0, 0] });
      } else if (p.kind === 'fishR' || p.kind === 'fishL') {
        const pitch = Math.atan2(p.vy, Math.max(16.0, Math.abs(p.vx))) * 0.65;
        const rot = Mat3Fixed.fromPitchYawFloat(p.kind === 'fishR' ? pitch : -pitch, 0);
        const mid = p.kind === 'fishR' ? ((game.frame & 1) ? ModelId.fishR0 : ModelId.fishR1) : ((game.frame & 1) ? ModelId.fishL0 : ModelId.fishL1);
        this.hdDrawList.push({ modelIdx: mid, rot, pos: rel, wind: [0, 0] });
      } else if (p.kind === 'smoke') {
        const sz = 28.0 + (16 - Math.min(16, p.life)) * 2.2;
        this.emitGlowQuad(rel, sz, [0.18, 0.20, 0.24, 0.42], 2.4, 1.0, this.vertsPartAlpha);
      } else if (p.kind === 'exhaust' || p.kind === 'explosionEmber') {
        const col = this.assets.colorRGBA(p.color, palIdx);
        const sz = p.kind === 'exhaust' ? 26.0 : 34.0;
        this.emitGlowQuad(rel, sz, [col[0], col[1], col[2], 0.92], 3.4, 0.0, this.vertsPartAdd);
        if (!this.softShadows && p.groundY !== null) {
          this.emitBillboard([rel[0], p.groundY - camYf - 6.0, rel[2]], 10.0, [0, 0, 0, 0.42], this.vertsShadow);
        }
      } else if (p.kind === 'playerBullet' || p.kind === 'enemyBullet') {
        const col = p.kind === 'playerBullet' ? [1.0, 0.94, 0.55, 1.0] : [1.0, 0.28, 0.35, 1.0];
        this.emitGlowQuad(rel, 28.0, col, 4.5, 0.0, this.vertsPartAdd);
      } else {
        const col = this.assets.colorRGBA(p.color, palIdx);
        this.emitGlowQuad(rel, 22.0, [col[0], col[1], col[2], 0.88], 3.6, 0.0, this.vertsPartAdd);
      }
    }

    const bPrng = new VirusPrng((Math.imul(game.frame, 2654435761) + 1) >>> 0, 0x1337BEEF);
    for (const b of game.beams) {
      const p0 = this.worldToCam(b.x0, b.y0, b.z0, camXf, camYf, camZf);
      const p4 = this.worldToCam(b.x1, b.y1, b.z1, camXf, camYf, camZf);
      const pts = [p0, p0, p0, p0, p4];
      for (let k = 1; k <= 3; k++) {
        const t = k * 0.25;
        pts[k] = [
          p0[0] + (p4[0] - p0[0]) * t + (bPrng.nextWord() >> 8),
          p0[1] + (p4[1] - p0[1]) * t + (bPrng.nextWord() >> 8),
          p0[2] + (p4[2] - p0[2]) * t + (bPrng.nextWord() >> 8),
        ];
      }
      for (let k = 0; k < 4; k++) {
        this.emitBeam(pts[k], pts[k + 1], 16.0, [1.2, 2.6, 3.8, 1.0]);
        this.emitBeam(pts[k], pts[k + 1], 6.0, [3.8, 4.4, 5.2, 1.0]);
      }
    }
  }

  renderCollectedEntitiesHD(U, game, camXf, camYf, camZf) {
    this.beginHdModelsPass(U);
    const terrain = game.terrain;
    for (const item of this.hdDrawList) {
      this.drawHdModel(U, item.modelIdx, item.rot, item.pos, item.wind, terrain, camXf, camYf, camZf, true);
    }
  }

  appendTrailSample(key, pt, maxSamples) {
    let arr = this.trailHistory.get(key);
    if (!arr) { arr = []; this.trailHistory.set(key, arr); }
    if (arr.length > 0) {
      const prev = arr[0];
      const dx = wrapDelta16(pt[0], prev[0]);
      const dy = wrapDelta16(pt[1], prev[1]);
      const dz = wrapDelta16(pt[2], prev[2]);
      if (dx * dx + dy * dy + dz * dz > 1600 * 1600) arr.length = 0;
    }
    arr.unshift(pt);
    if (arr.length > maxSamples) arr.length = maxSamples;
  }

  emitRibbonStrip(headCamPos, history, camXf, camYf, camZf, headWidth, color, hdrGain) {
    if (!history || history.length === 0 || hdrGain <= 0.05) return;
    let pts = [headCamPos];
    for (const s of history) {
      const p = this.worldToCam(s[0], s[1], s[2], camXf, camYf, camZf);
      const prev = pts[pts.length - 1];
      const d2 = (p[0] - prev[0]) ** 2 + (p[1] - prev[1]) ** 2 + (p[2] - prev[2]) ** 2;
      if (d2 > 1800 * 1800) break;
      if (d2 < 36) continue;
      pts.push(p);
    }
    if (pts.length < 2) return;
    if (pts.length >= 3) {
      const smooth = [pts[0]];
      for (let i = 0; i < pts.length - 1; i++) {
        const a = pts[i], b = pts[i + 1];
        smooth.push([a[0] * 0.75 + b[0] * 0.25, a[1] * 0.75 + b[1] * 0.25, a[2] * 0.75 + b[2] * 0.25]);
        smooth.push([a[0] * 0.25 + b[0] * 0.75, a[1] * 0.25 + b[1] * 0.75, a[2] * 0.25 + b[2] * 0.75]);
      }
      smooth.push(pts[pts.length - 1]);
      pts = smooth;
    }
    const nSeg = pts.length - 1;
    const out = this.vertsRibbons;
    let prevL = null, prevR = null, prevU = 0;
    for (let i = 0; i < pts.length; i++) {
      const p = pts[i], u = i / nSeg;
      const a = pts[i === 0 ? 0 : i - 1], b = pts[i === nSeg ? nSeg : i + 1];
      const tx = b[0] - a[0], ty = b[1] - a[1], tz = b[2] - a[2];
      // cross(tangent, -p)
      let sx = ty * (-p[2]) - tz * (-p[1]);
      let sy = tz * (-p[0]) - tx * (-p[2]);
      let sz = tx * (-p[1]) - ty * (-p[0]);
      const sl = Math.hypot(sx, sy, sz);
      if (sl > 0.001) { sx /= sl; sy /= sl; sz /= sl; } else { sx = 1; sy = 0; sz = 0; }
      const hw = headWidth * (1.0 - 0.85 * u);
      const curL = [p[0] - sx * hw, p[1] - sy * hw, p[2] - sz * hw];
      const curR = [p[0] + sx * hw, p[1] + sy * hw, p[2] + sz * hw];
      if (i > 0 && p[2] > 120 && pts[i - 1][2] > 120) {
        out.push(
          prevL[0], prevL[1], prevL[2], prevU, -1, color[0], color[1], color[2], hdrGain,
          prevR[0], prevR[1], prevR[2], prevU,  1, color[0], color[1], color[2], hdrGain,
          curR[0],  curR[1],  curR[2],  u,      1, color[0], color[1], color[2], hdrGain,
          prevL[0], prevL[1], prevL[2], prevU, -1, color[0], color[1], color[2], hdrGain,
          curR[0],  curR[1],  curR[2],  u,      1, color[0], color[1], color[2], hdrGain,
          curL[0],  curL[1],  curL[2],  u,     -1, color[0], color[1], color[2], hdrGain,
        );
      }
      prevL = curL; prevR = curR; prevU = u;
    }
  }

  updateAndEmitRibbonsHD(game, a, camXf, camYf, camZf, halfSlope = 0.75) {
    if (game.mode !== 2 && game.mode !== 3) {
      this.trailHistory.clear();
      this.lastTrailFrame = -1;
      return;
    }
    if (this.lastTrailFrame !== game.frame) {
      this.lastTrailFrame = game.frame;
      const live = new Set();
      for (const e of game.enemies) {
        if (!e.active || e.modelId === null) continue;
        const rot = e.modelMat.toFloat3x3();
        const k0 = e.id * 4, k1 = e.id * 4 + 1;
        if (e.kind === 8) { // missile
          const tail = mat3MulVec(rot, [-104, 0, 0]);
          this.appendTrailSample(k0, [e.x + tail[0], e.y + tail[1], e.z + tail[2]], 18);
          live.add(k0);
        } else if (e.kind === 3) { // fighter
          const wL = mat3MulVec(rot, [-160, 0, -160]), wR = mat3MulVec(rot, [-160, 0, 160]);
          this.appendTrailSample(k0, [e.x + wL[0], e.y + wL[1], e.z + wL[2]], 16);
          this.appendTrailSample(k1, [e.x + wR[0], e.y + wR[1], e.z + wR[2]], 16);
          live.add(k0); live.add(k1);
        } else if (e.kind === 4) { // bomber
          const wL = mat3MulVec(rot, [0, 0, -336]), wR = mat3MulVec(rot, [0, 0, 336]);
          this.appendTrailSample(k0, [e.x + wL[0], e.y + wL[1], e.z + wL[2]], 14);
          this.appendTrailSample(k1, [e.x + wR[0], e.y + wR[1], e.z + wR[2]], 14);
          live.add(k0); live.add(k1);
        }
      }
      for (const k of this.trailHistory.keys()) if (!live.has(k)) this.trailHistory.delete(k);
    }

    for (const e of game.enemies) {
      if (!e.active || e.modelId === null) continue;
      if (e.kind !== 8 && e.kind !== 3 && e.kind !== 4) continue;
      const rel = this.worldToCam(lerpWrap16(e.prevX, e.x, a), lerpWrap16(e.prevY, e.y, a), lerpWrap16(e.prevZ, e.z, a), camXf, camYf, camZf);
      if (rel[2] <= 48 || rel[2] >= 12200 || Math.abs(rel[0]) >= Math.max(rel[2], 256) * halfSlope + 1050) continue;
      const rot = e.modelMat.toFloat3x3();
      const k0 = e.id * 4, k1 = e.id * 4 + 1;
      if (e.kind === 8) {
        const tail = mat3MulVec(rot, [-104, 0, 0]);
        this.emitRibbonStrip([rel[0] + tail[0], rel[1] + tail[1], rel[2] + tail[2]], this.trailHistory.get(k0), camXf, camYf, camZf, 32, [1.0, 0.56, 0.16], 3.4);
      } else if (e.kind === 3) {
        const wL = mat3MulVec(rot, [-160, 0, -160]), wR = mat3MulVec(rot, [-160, 0, 160]);
        this.emitRibbonStrip([rel[0] + wL[0], rel[1] + wL[1], rel[2] + wL[2]], this.trailHistory.get(k0), camXf, camYf, camZf, 18, [1.0, 0.18, 0.44], 2.3);
        this.emitRibbonStrip([rel[0] + wR[0], rel[1] + wR[1], rel[2] + wR[2]], this.trailHistory.get(k1), camXf, camYf, camZf, 18, [1.0, 0.18, 0.44], 2.3);
      } else if (e.kind === 4) {
        const wL = mat3MulVec(rot, [0, 0, -336]), wR = mat3MulVec(rot, [0, 0, 336]);
        this.emitRibbonStrip([rel[0] + wL[0], rel[1] + wL[1], rel[2] + wL[2]], this.trailHistory.get(k0), camXf, camYf, camZf, 20, [0.62, 0.36, 1.0], 1.9);
        this.emitRibbonStrip([rel[0] + wR[0], rel[1] + wR[1], rel[2] + wR[2]], this.trailHistory.get(k1), camXf, camYf, camZf, 20, [0.62, 0.36, 1.0], 1.9);
      }
    }
  }

  flushRibbonsHD(U) {
    if (this.vertsRibbons.length === 0) return;
    const gl = this.gl;
    const { program, u } = this.progRibbon;
    gl.useProgram(program);
    gl.uniformMatrix4fv(u.uViewProj, false, U.viewProj);
    gl.enable(gl.DEPTH_TEST);
    gl.depthFunc(gl.LEQUAL);
    gl.depthMask(false);
    gl.enable(gl.BLEND);
    gl.blendFunc(gl.SRC_ALPHA, gl.ONE);
    const data = new Float32Array(this.vertsRibbons);
    gl.bindBuffer(gl.ARRAY_BUFFER, this.dynVbo);
    gl.bufferData(gl.ARRAY_BUFFER, data, gl.STREAM_DRAW);
    gl.enableVertexAttribArray(0); gl.vertexAttribPointer(0, 3, gl.FLOAT, false, 36, 0);
    gl.enableVertexAttribArray(1); gl.vertexAttribPointer(1, 2, gl.FLOAT, false, 36, 12);
    gl.enableVertexAttribArray(2); gl.vertexAttribPointer(2, 4, gl.FLOAT, false, 36, 20);
    gl.disableVertexAttribArray(3);
    gl.drawArrays(gl.TRIANGLES, 0, data.length / 9);
  }

  emitGlowQuad(c, hs, col, sharp, isSmoke, buf) {
    buf.push(
      c[0] - hs, c[1] - hs, c[2], -1, -1, col[0], col[1], col[2], col[3], sharp, isSmoke,
      c[0] + hs, c[1] - hs, c[2],  1, -1, col[0], col[1], col[2], col[3], sharp, isSmoke,
      c[0] + hs, c[1] + hs, c[2],  1,  1, col[0], col[1], col[2], col[3], sharp, isSmoke,
      c[0] - hs, c[1] - hs, c[2], -1, -1, col[0], col[1], col[2], col[3], sharp, isSmoke,
      c[0] + hs, c[1] + hs, c[2],  1,  1, col[0], col[1], col[2], col[3], sharp, isSmoke,
      c[0] - hs, c[1] + hs, c[2], -1,  1, col[0], col[1], col[2], col[3], sharp, isSmoke,
    );
  }

  emitBillboard(c, hs, col, buf) {
    buf.push(
      c[0] - hs, c[1] - hs, c[2], 0, 0, 0, col[0], col[1], col[2], col[3],
      c[0] + hs, c[1] - hs, c[2], 0, 0, 0, col[0], col[1], col[2], col[3],
      c[0] + hs, c[1] + hs, c[2], 0, 0, 0, col[0], col[1], col[2], col[3],
      c[0] - hs, c[1] - hs, c[2], 0, 0, 0, col[0], col[1], col[2], col[3],
      c[0] + hs, c[1] + hs, c[2], 0, 0, 0, col[0], col[1], col[2], col[3],
      c[0] - hs, c[1] + hs, c[2], 0, 0, 0, col[0], col[1], col[2], col[3],
    );
  }

  emitBeam(a, b, hw, col) {
    const dx = b[0] - a[0], dy = b[1] - a[1];
    const l = Math.hypot(dx, dy);
    const px = l > 0.001 ? (-dy / l) * hw : hw;
    const py = l > 0.001 ? (dx / l) * hw : 0;
    const buf = this.vertsOpaque;
    buf.push(
      a[0] - px, a[1] - py, a[2], 0, 0, 0, col[0], col[1], col[2], col[3],
      a[0] + px, a[1] + py, a[2], 0, 0, 0, col[0], col[1], col[2], col[3],
      b[0] + px, b[1] + py, b[2], 0, 0, 0, col[0], col[1], col[2], col[3],
      a[0] - px, a[1] - py, a[2], 0, 0, 0, col[0], col[1], col[2], col[3],
      b[0] + px, b[1] + py, b[2], 0, 0, 0, col[0], col[1], col[2], col[3],
      b[0] - px, b[1] - py, b[2], 0, 0, 0, col[0], col[1], col[2], col[3],
    );
  }

  flushShadowsAndBeams(U) {
    const gl = this.gl;
    if (this.vertsOpaque.length === 0 && this.vertsShadow.length === 0) return;
    const { program, u } = this.progClassic;
    gl.useProgram(program);
    gl.uniformMatrix4fv(u.uViewProj, false, U.viewProj);
    gl.uniform4fv(u.uSunDir, U.sunDir);
    gl.uniform4fv(u.uFogColor, U.fogColor);
    gl.uniform4fv(u.uFogParams, U.fogParams);
    gl.enable(gl.DEPTH_TEST);
    gl.enableVertexAttribArray(0);
    gl.enableVertexAttribArray(1);
    gl.enableVertexAttribArray(2);
    gl.disableVertexAttribArray(3);

    if (this.vertsOpaque.length > 0) {
      gl.depthFunc(gl.LEQUAL);
      gl.depthMask(true);
      gl.disable(gl.BLEND);
      const data = new Float32Array(this.vertsOpaque);
      gl.bindBuffer(gl.ARRAY_BUFFER, this.dynVbo);
      gl.bufferData(gl.ARRAY_BUFFER, data, gl.STREAM_DRAW);
      gl.vertexAttribPointer(0, 3, gl.FLOAT, false, 40, 0);
      gl.vertexAttribPointer(1, 3, gl.FLOAT, false, 40, 12);
      gl.vertexAttribPointer(2, 4, gl.FLOAT, false, 40, 24);
      gl.drawArrays(gl.TRIANGLES, 0, data.length / 10);
    }
    if (this.vertsShadow.length > 0) {
      gl.depthFunc(gl.LESS);
      gl.depthMask(true);
      gl.enable(gl.BLEND);
      gl.blendFunc(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA);
      const data = new Float32Array(this.vertsShadow);
      gl.bindBuffer(gl.ARRAY_BUFFER, this.dynVbo);
      gl.bufferData(gl.ARRAY_BUFFER, data, gl.STREAM_DRAW);
      gl.vertexAttribPointer(0, 3, gl.FLOAT, false, 40, 0);
      gl.vertexAttribPointer(1, 3, gl.FLOAT, false, 40, 12);
      gl.vertexAttribPointer(2, 4, gl.FLOAT, false, 40, 24);
      gl.drawArrays(gl.TRIANGLES, 0, data.length / 10);
    }
  }

  flushParticlesHD(U) {
    const gl = this.gl;
    if (this.vertsPartAlpha.length === 0 && this.vertsPartAdd.length === 0) return;
    const { program, u } = this.progParticle;
    gl.useProgram(program);
    gl.uniformMatrix4fv(u.uViewProj, false, U.viewProj);
    gl.enable(gl.DEPTH_TEST);
    gl.depthFunc(gl.LEQUAL);
    gl.depthMask(false);
    gl.enable(gl.BLEND);
    gl.enableVertexAttribArray(0);
    gl.enableVertexAttribArray(1);
    gl.enableVertexAttribArray(2);
    gl.enableVertexAttribArray(3);

    const drawBatch = (arr, additive) => {
      if (arr.length === 0) return;
      gl.blendFunc(gl.SRC_ALPHA, additive ? gl.ONE : gl.ONE_MINUS_SRC_ALPHA);
      const data = new Float32Array(arr);
      gl.bindBuffer(gl.ARRAY_BUFFER, this.dynVbo);
      gl.bufferData(gl.ARRAY_BUFFER, data, gl.STREAM_DRAW);
      gl.vertexAttribPointer(0, 3, gl.FLOAT, false, 44, 0);
      gl.vertexAttribPointer(1, 2, gl.FLOAT, false, 44, 12);
      gl.vertexAttribPointer(2, 4, gl.FLOAT, false, 44, 20);
      gl.vertexAttribPointer(3, 2, gl.FLOAT, false, 44, 36);
      gl.drawArrays(gl.TRIANGLES, 0, data.length / 11);
    };
    drawBatch(this.vertsPartAlpha, false);
    drawBatch(this.vertsPartAdd, true);
  }

  // Classic 1988 Builder (Live toggle via H)
  buildStarfield(camX) {
    const buf = this.vertsOpaque;
    for (const s of this.stars) {
      let px = s.pos[0] - ((camX * 0.04) % 9000);
      if (px < -9000) px += 18000; else if (px > 9000) px -= 18000;
      const hs = s.size, py = s.pos[1], pz = s.pos[2], c = s.col;
      buf.push(
        px - hs, py - hs, pz, 0, 0, -2, c[0], c[1], c[2], c[3],
        px + hs, py - hs, pz, 0, 0, -2, c[0], c[1], c[2], c[3],
        px + hs, py + hs, pz, 0, 0, -2, c[0], c[1], c[2], c[3],
        px - hs, py - hs, pz, 0, 0, -2, c[0], c[1], c[2], c[3],
        px + hs, py + hs, pz, 0, 0, -2, c[0], c[1], c[2], c[3],
        px - hs, py + hs, pz, 0, 0, -2, c[0], c[1], c[2], c[3],
      );
    }
  }

  emitModelClassic(modelIdx, rot, pos, terrain, camX, camY, camZ, palIdx) {
    const mesh = this.assets.models[modelIdx];
    const useRot = mesh.hasRotation && rot !== null;
    const doShadow = mesh.castsShadow && terrain !== null;
    const wv = new Array(mesh.vertices.length);
    const sv = doShadow ? new Array(mesh.vertices.length) : null;
    for (let vi = 0; vi < mesh.vertices.length; vi++) {
      const lv = useRot ? mat3MulVec(rot, mesh.vertices[vi]) : mesh.vertices[vi];
      const wp = [pos[0] + lv[0], pos[1] + lv[1], pos[2] + lv[2]];
      wv[vi] = wp;
      if (doShadow) {
        const gx = Math.floor(wp[0] + camX) & 0xFFFF;
        const gz = Math.floor(wp[2] + camZ - 3584.0) & 0xFFFF;
        const gy = useRot ? terrain.sampleExact(gx, gz).height : terrain.sampleCached(gx, gz).height;
        sv[vi] = [wp[0], gy - camY - 6.0, wp[2]];
      }
    }
    if (doShadow) {
      const sh = this.vertsShadow;
      for (const f of mesh.faces) {
        if (useRot && mat3MulVec(rot, [f.nx, f.ny, f.nz])[1] < 0) continue;
        const a = sv[f.v0], b = sv[f.v1], c = sv[f.v2];
        sh.push(
          a[0], a[1], a[2], 0, 0, 0, 0, 0, 0, 0.72,
          b[0], b[1], b[2], 0, 0, 0, 0, 0, 0, 0.72,
          c[0], c[1], c[2], 0, 0, 0, 0, 0, 0, 0.72,
        );
      }
    }
    const op = this.vertsOpaque;
    for (const f of mesh.faces) {
      let fn = [f.nx, f.ny, f.nz];
      if (useRot) {
        fn = mat3MulVec(rot, fn);
        if (fn[0] * pos[0] + fn[1] * pos[1] + fn[2] * pos[2] > 0) continue;
      }
      const l = Math.hypot(fn[0], fn[1], fn[2]);
      const n = l > 0.001 ? [fn[0] / l, fn[1] / l, fn[2] / l] : [0, -1, 0];
      const col = this.assets.colorRGBA(f.color, palIdx);
      const a = wv[f.v0], b = wv[f.v1], c = wv[f.v2];
      op.push(
        a[0], a[1], a[2], n[0], n[1], n[2], col[0], col[1], col[2], 1,
        b[0], b[1], b[2], n[0], n[1], n[2], col[0], col[1], col[2], 1,
        c[0], c[1], c[2], n[0], n[1], n[2], col[0], col[1], col[2], 1,
      );
    }
  }

  buildWorldClassic(game, a, camXf, camYf, camZf) {
    this.buildStarfield(camXf);
    const terrain = game.terrain;
    const palIdx = (game.mode === 2 || game.mode === 3) ? 0 : 3;
    const halfTiles = this.extendedHorizon ? 18 : 5;
    const nearTiles = this.extendedHorizon ? 13 : 4;
    const farTiles = this.extendedHorizon ? 26 : 6;
    const centerTx = Math.floor(camXf / 256.0), centerTz = Math.floor(camZf / 256.0);
    const fracX = camXf - centerTx * 256.0, fracZ = camZf - centerTz * 256.0;
    const radarSpin = Mat3Fixed.fromPitchYawFloat(0, (game.frame + a) * (1024.0 * Math.PI * 2.0 / 65536.0));
    const op = this.vertsOpaque;

    for (let dz = -nearTiles; dz < farTiles; dz++) {
      const tz0 = (centerTz + dz) & 255, tz1 = (centerTz + dz + 1) & 255;
      const rz0 = dz * 256.0 - fracZ + 3584.0, rz1 = rz0 + 256.0;
      if (rz1 < 120.0) continue;
      for (let dx = -halfTiles; dx < halfTiles; dx++) {
        const tx0 = (centerTx + dx) & 255, tx1 = (centerTx + dx + 1) & 255;
        const rx0 = dx * 256.0 - fracX, rx1 = rx0 + 256.0;
        const s00 = terrain.sampleCached(tx0 << 8, tz0 << 8);
        const s10 = terrain.sampleCached(tx1 << 8, tz0 << 8);
        const s01 = terrain.sampleCached(tx0 << 8, tz1 << 8);
        const s11 = terrain.sampleCached(tx1 << 8, tz1 << 8);
        const tb = terrain.tileMap[tz0 * 256 + tx0];
        let colIdx = s00.color;
        if ((tb & 0x20) !== 0) colIdx = this.assets.virusColors[((s00.height & 0xFFFF) >>> 3) & 7];
        const c = this.assets.colorRGBA(colIdx, palIdx);

        const y00 = s00.height - camYf, y10 = s10.height - camYf, y01 = s01.height - camYf, y11 = s11.height - camYf;
        const nA = [256 * (y10 - y00), -65536, 256 * (y01 - y00)];
        const lA = Math.hypot(nA[0], nA[1], nA[2]);
        nA[0] /= lA; nA[1] /= lA; nA[2] /= lA;
        const nB = [256 * (y11 - y01), -65536, 256 * (y11 - y10)];
        const lB = Math.hypot(nB[0], nB[1], nB[2]);
        nB[0] /= lB; nB[1] /= lB; nB[2] /= lB;

        op.push(
          rx0, y00, rz0, nA[0], nA[1], nA[2], c[0], c[1], c[2], 1,
          rx1, y10, rz0, nA[0], nA[1], nA[2], c[0], c[1], c[2], 1,
          rx0, y01, rz1, nA[0], nA[1], nA[2], c[0], c[1], c[2], 1,
          rx1, y10, rz0, nB[0], nB[1], nB[2], c[0], c[1], c[2], 1,
          rx1, y11, rz1, nB[0], nB[1], nB[2], c[0], c[1], c[2], 1,
          rx0, y01, rz1, nB[0], nB[1], nB[2], c[0], c[1], c[2], 1,
        );

        const obj = tb & 0x1F;
        if (obj !== 0 && rz0 > 300.0 && rz0 < (this.extendedHorizon ? 6400.0 : 3200.0)) {
          const bp = [rx0, y00, rz0];
          if (obj === 0x0B) {
            this.emitModelClassic(ModelId.radarBase, null, bp, terrain, camXf, camYf, camZf, palIdx);
            this.emitModelClassic(ModelId.radarDish, radarSpin, [rx0, y00 - 336, rz0], terrain, camXf, camYf, camZf, palIdx);
          } else if (obj === 0x0C) {
            this.emitModelClassic(ModelId.waterBeast, radarSpin, bp, terrain, camXf, camYf, camZf, palIdx);
          } else {
            const mIdx = this.assets.sceneryTable[tb & 0x3F];
            if (mIdx !== 0xFF) this.emitModelClassic(mIdx, null, bp, terrain, camXf, camYf, camZf, palIdx);
          }
        }
      }
    }

    if (!game.landerDead) {
      const relL = this.worldToCam(lerpWrap16(game.prevLanderX, game.landerX, a), lerpWrap16(game.prevLanderY, game.landerY, a), lerpWrap16(game.prevLanderZ, game.landerZ, a), camXf, camYf, camZf);
      const rot = Mat3Fixed.fromPitchYawFloat(lerpAngleRad(game.prevLanderPitch, game.landerPitch, a), lerpAngleRad(game.prevLanderYaw, game.landerYaw, a));
      this.emitModelClassic(ModelId.lander, rot, relL, terrain, camXf, camYf, camZf, palIdx);
    }

    const maxDrawZ = this.extendedHorizon ? 6800.0 : 3600.0;
    for (const e of game.enemies) {
      if (!e.active || e.modelId === null) continue;
      const rel = this.worldToCam(lerpWrap16(e.prevX, e.x, a), lerpWrap16(e.prevY, e.y, a), lerpWrap16(e.prevZ, e.z, a), camXf, camYf, camZf);
      if (rel[2] > 200 && rel[2] < maxDrawZ && Math.abs(rel[0]) < maxDrawZ) {
        this.emitModelClassic(e.modelId, e.modelMat.toFloat3x3(), rel, terrain, camXf, camYf, camZf, palIdx);
      }
    }

    const tumbleRot = game.matTumble.toFloat3x3();
    const wobbleRot = game.matWobble.toFloat3x3();
    for (const p of game.particles) {
      if (p.kind === 'scorePopup') continue;
      const rel = this.worldToCam(lerpWrap16(p.prevX, p.x, a), lerpWrap16(p.prevY, p.y, a), lerpWrap16(p.prevZ, p.z, a), camXf, camYf, camZf);
      if (rel[2] < 140 || rel[2] > maxDrawZ || Math.abs(rel[0]) > maxDrawZ) continue;
      if (p.kind === 'virusBomb') this.emitModelClassic(ModelId.virusBomb, wobbleRot, rel, terrain, camXf, camYf, camZf, palIdx);
      else if (p.kind === 'debris3D') this.emitModelClassic(ModelId.debris, tumbleRot, rel, terrain, camXf, camYf, camZf, palIdx);
      else if (p.kind === 'fishR') this.emitModelClassic((game.frame & 1) ? ModelId.fishR0 : ModelId.fishR1, tumbleRot, rel, terrain, camXf, camYf, camZf, palIdx);
      else if (p.kind === 'fishL') this.emitModelClassic((game.frame & 1) ? ModelId.fishL0 : ModelId.fishL1, tumbleRot, rel, terrain, camXf, camYf, camZf, palIdx);
      else {
        const sz = (p.kind === 'playerBullet' || p.kind === 'enemyBullet') ? 14.0 : 12.0;
        this.emitBillboard(rel, sz, this.assets.colorRGBA(p.color, palIdx), this.vertsOpaque);
        if (p.groundY !== null) this.emitBillboard([rel[0], p.groundY - camYf - 4.0, rel[2]], sz * 0.85, [0, 0, 0, 0.72], this.vertsShadow);
      }
    }
  }

  // 2D Virus-Authentic Beveled Tactical HUD, 256x256 Relief Radar & Chamfered Typography
  toNdcX(x) { return x / 160.0 - 1.0; }
  toNdcY(y) { return 1.0 - y / 100.0; }

  addRect(x, y, w, h, c) {
    const x0 = this.toNdcX(x), y0 = this.toNdcY(y), x1 = this.toNdcX(x + w), y1 = this.toNdcY(y + h);
    this.verts2DSolid.push(
      x0, y0, 0, 0, c[0], c[1], c[2], c[3],
      x1, y0, 0, 0, c[0], c[1], c[2], c[3],
      x1, y1, 0, 0, c[0], c[1], c[2], c[3],
      x0, y0, 0, 0, c[0], c[1], c[2], c[3],
      x1, y1, 0, 0, c[0], c[1], c[2], c[3],
      x0, y1, 0, 0, c[0], c[1], c[2], c[3],
    );
  }

  addTri2D(x0, y0, x1, y1, x2, y2, c) {
    this.verts2DSolid.push(
      this.toNdcX(x0), this.toNdcY(y0), 0, 0, c[0], c[1], c[2], c[3],
      this.toNdcX(x1), this.toNdcY(y1), 0, 0, c[0], c[1], c[2], c[3],
      this.toNdcX(x2), this.toNdcY(y2), 0, 0, c[0], c[1], c[2], c[3],
    );
  }

  addVirusBevelPanel(bx, by, bw, bh, accent) {
    this.addRect(bx, by, bw, bh, [0.04, 0.055, 0.095, 0.90]);
    // Symmetric metallic outer rim + inner bevel highlights
    const rim = [0.46, 0.54, 0.66, 0.90], hi = [0.62, 0.70, 0.82, 0.92], lo = [0.01, 0.02, 0.04, 0.95];
    this.addRect(bx, by, bw, 1.0, hi);
    this.addRect(bx, by, 1.0, bh, rim);
    this.addRect(bx + bw - 1.0, by, 1.0, bh, rim);
    this.addRect(bx, by + bh - 1.0, bw, 1.0, lo);
    // Exact symmetric top & bottom tactical accent stripes
    this.addRect(bx + 2.6, by + 2.4, bw - 5.2, 0.9, accent);
    this.addRect(bx + 2.6, by + bh - 3.3, bw - 5.2, 0.9, accent);
  }

  centerTextY(centerY, size) {
    // Visual ink center of our 64x64 chamfered font cell sits at y - 0.8 + 0.443 * size
    return this.hdMode ? (centerY + 0.8 - 0.443 * size) : (centerY - 4.0);
  }

  addClassicGlyph(x, y, c, ch) {
    if (ch < 32) return x;
    let idx = ch - 32;
    if (idx >= 108) idx = 0;
    const gx = ((idx % 16) * 8) / 128.0, gy = (Math.floor(idx / 16) * 9) / 72.0;
    const gw = 8.0 / 128.0, gh = 9.0 / 72.0;
    const x0 = this.toNdcX(x), y0 = this.toNdcY(y), x1 = this.toNdcX(x + 8), y1 = this.toNdcY(y + 9);
    this.verts2DFont.push(
      x0, y0, gx, gy, c[0], c[1], c[2], c[3],
      x1, y0, gx + gw, gy, c[0], c[1], c[2], c[3],
      x1, y1, gx + gw, gy + gh, c[0], c[1], c[2], c[3],
      x0, y0, gx, gy, c[0], c[1], c[2], c[3],
      x1, y1, gx + gw, gy + gh, c[0], c[1], c[2], c[3],
      x0, y1, gx, gy + gh, c[0], c[1], c[2], c[3],
    );
    const adv = this.assets.font[idx * 10 + 9];
    return x + (adv > 0 ? adv : 5);
  }

  addRetinaText(x, y, size, c, text) {
    let cx = x;
    const cellW = size * 0.92, cellH = size * 1.05;
    for (let k = 0; k < text.length; k++) {
      const ch = text.charCodeAt(k);
      if (ch < 32 || ch >= 127) { cx += size * 0.45; continue; }
      const g = this.retinaFont.glyphs[ch - 32];
      const x0 = this.toNdcX(cx), y0 = this.toNdcY(y - 0.8);
      const x1 = this.toNdcX(cx + cellW), y1 = this.toNdcY(y - 0.8 + cellH);
      this.verts2DRetina.push(
        x0, y0, g.u0, g.v0, c[0], c[1], c[2], c[3],
        x1, y0, g.u1, g.v0, c[0], c[1], c[2], c[3],
        x1, y1, g.u1, g.v1, c[0], c[1], c[2], c[3],
        x0, y0, g.u0, g.v0, c[0], c[1], c[2], c[3],
        x1, y1, g.u1, g.v1, c[0], c[1], c[2], c[3],
        x0, y1, g.u0, g.v1, c[0], c[1], c[2], c[3],
      );
      cx += g.advanceNorm * cellW;
    }
  }

  measureHudTextWidth(text, size = 8.4) {
    let w = 0;
    if (this.hdMode) {
      const cellW = size * 0.92;
      for (let k = 0; k < text.length; k++) {
        const ch = text.charCodeAt(k);
        if (ch < 32 || ch >= 127) { w += size * 0.45; continue; }
        w += this.retinaFont.glyphs[ch - 32].advanceNorm * cellW;
      }
    } else {
      for (let k = 0; k < text.length; k++) {
        const ch = text.charCodeAt(k);
        if (ch < 32) continue;
        const adv = this.assets.font[Math.min(ch - 32, 107) * 10 + 9];
        w += adv > 0 ? adv : 5;
      }
    }
    return w;
  }

  addCenteredHudText(centerX, y, size, c, text) {
    this.addHudText(centerX - this.measureHudTextWidth(text, size) * 0.5, y, size, c, text);
  }

  addHudText(x, y, size, c, text) {
    if (this.hdMode) this.addRetinaText(x, y, size, c, text);
    else {
      let cx = x;
      for (let k = 0; k < text.length; k++) cx = this.addClassicGlyph(cx, y, c, text.charCodeAt(k));
    }
  }

  addHudBar(game, fullWidth) {
    const startX = fullWidth ? 0 : 64;
    if (this.hdMode) {
      this.addRect(startX, 0, 320 - startX, 16, [0.04, 0.06, 0.10, 0.88]);
      this.addRect(startX, 14.8, 320 - startX, 0.6, [0.42, 0.50, 0.62, 0.80]);
      this.addRect(startX, 15.4, 320 - startX, 0.7, [0.02, 0.03, 0.06, 0.95]);
      const lc = [0.62, 0.74, 0.86, 0.95], vc = [0.98, 0.99, 1.0, 1.0];
      this.addRetinaText(76, 1.2, 5.8, lc, 'SCORE');
      this.addRetinaText(76, 7.6, 8.0, vc, String(game.score));
      this.addRetinaText(206, 1.2, 5.8, lc, 'WAVE');
      this.addRetinaText(212, 7.6, 8.0, [1.0, 0.90, 0.34, 1.0], String(game.wave + 1));
      this.addRetinaText(256, 1.2, 5.8, lc, 'HI-SCORE');
      this.addRetinaText(256, 7.6, 8.0, vc, String(game.highScore));
      if (game.cheatInfiniteLives) {
        this.addRetinaText(128, 1.2, 5.8, [1.0, 0.86, 0.24, 1.0], 'CHEAT MODE');
        this.addRetinaText(126, 7.8, 6.8, [0.24, 0.96, 0.44, 1.0], 'INF LIVES/MSL');
      } else {
        for (let i = 0; i < Math.min(game.lives, 8); i++) {
          const lx = 168 - i * 9;
          this.addTri2D(lx, 8.0, lx + 6.5, 4.0, lx + 6.5, 12.0, [0.18, 0.92, 0.36, 1.0]);
          this.addTri2D(lx + 1.5, 8.0, lx + 6.5, 5.2, lx + 6.5, 8.0, [0.55, 1.0, 0.68, 1.0]);
        }
        for (let i = 0; i < Math.min(game.missiles, 8); i++) {
          const mx = 198.0 - i * 7.5;
          this.addTri2D(mx, 9.5, mx + 5.5, 6.2, mx + 5.5, 12.8, [1.0, 0.24, 0.28, 1.0]);
          this.addRect(mx + 4.5, 8.5, 2.0, 2.0, [1.0, 0.85, 0.25, 1.0]);
        }
      }
    } else {
      this.addRect(startX, 0, 320 - startX, 15, this.assets.colorRGBA(14));
      this.addRect(startX, 15, 320 - startX, 1, this.assets.colorRGBA(6));
      this.addHudText(81, 0, 8, this.assets.colorRGBA(6), 'score');
      this.addHudText(205, 0, 8, this.assets.colorRGBA(6), 'wave');
      this.addHudText(264, 0, 8, this.assets.colorRGBA(6), 'hi-score');
      this.addHudText(104, 6, 8, this.assets.colorRGBA(15), String(game.score));
      this.addHudText(218, 6, 8, this.assets.colorRGBA(15), String(game.wave + 1));
      this.addHudText(262, 6, 8, this.assets.colorRGBA(15), String(game.highScore));
      if (game.cheatInfiniteLives) {
        this.addHudText(142, 4, 8, this.assets.colorRGBA(7), 'INF L/M');
      } else {
        for (let i = 0; i < Math.min(game.lives, 8); i++) {
          if ((game.frame & 4) === 0 || i !== game.lives - 1 || game.mode !== 2) {
            this.addClassicGlyph(172 - i * 8, 3, this.assets.colorRGBA(2), 0x7E);
          }
        }
        for (let i = 0; i < Math.min(game.missiles, 8); i++) {
          this.addClassicGlyph(200 - i * 8, 3, this.assets.colorRGBA(3), 0x7F);
        }
      }
    }
  }

  updateRadarHD(game) {
    const terrain = game.terrain;
    const hm = terrain.heightMap, tm = terrain.tileMap, rm = terrain.radarMap;
    const padLim = terrain.padLimit >>> 8;
    const sweep = game.frame * 0.09;
    const sc = Math.cos(sweep), ss = Math.sin(sweep);
    const out = this.radarRgbaHD;

    for (let ry = 0; ry < 256; ry++) {
      const tz = (256 - ry - 128) & 255;
      const rowOff = tz * 256, prevRowOff = ((tz - 1) & 255) * 256;
      const rmRow = (ry >>> 2) * 64;
      const dy = ry - 128;
      for (let rx = 0; rx < 256; rx++) {
        if (rm[rmRow + (rx >>> 2)] === 0) { out[ry * 256 + rx] = 0xEE050812; continue; }
        const tx = (rx + 128) & 255;
        const idx = rowOff + tx;
        const tb = tm[idx];
        const hVal = hm[idx], hPrev = hm[prevRowOff + tx];
        const slope = (hPrev - hVal) * 0.09;
        let r, g, b;
        if (tx < padLim && tz < padLim) { r = 0.86; g = 0.90; b = 0.96; }
        else if ((tb & 0x20) !== 0) { r = 0.96; g = 0.14; b = 0.34; }
        else {
          const h16 = toI16(((hVal << 3) + 0xFD68) & 0xFFFF);
          if (h16 >= SEA_LEVEL) { r = 0.07; g = 0.17; b = 0.48; }
          else if (h16 > SHORE_LEVEL) { r = 0.78; g = 0.72; b = 0.28; }
          else {
            const en = Math.min(1, Math.max(0, (SHORE_LEVEL - h16) / 480.0));
            r = 0.12 + en * 0.34 + slope;
            g = 0.44 + en * 0.34 + slope;
            b = 0.16 + en * 0.10 + slope * 0.5;
          }
        }
        const dx = rx - 128;
        const dist = Math.hypot(dx, dy);
        if (dist > 2 && dist < 126) {
          const dotS = (dx * sc + dy * ss) / dist;
          const crossS = (dx * ss - dy * sc) / dist;
          if (dotS > 0.82 && crossS > 0) {
            const glow = ((dotS - 0.82) / 0.18) * 0.28;
            g = Math.min(1, g + glow);
            b = Math.min(1, b + glow * 0.8);
          }
        }
        const ri = Math.max(0, Math.min(255, (r * 255) | 0));
        const gi = Math.max(0, Math.min(255, (g * 255) | 0));
        const bi = Math.max(0, Math.min(255, (b * 255) | 0));
        out[ry * 256 + rx] = (0xE8000000 | (bi << 16) | (gi << 8) | ri) >>> 0;
      }
    }

    const pal = this.assets.palettesU32[0];
    const playerRx = (((game.landerX & 0xFFFF) + 0x8000) >>> 8) & 255;
    const playerRy = ((-((game.landerZ & 0xFFFF) + 0x8000)) >>> 8) & 255;
    for (const b of game.blips) {
      const rx = ((b.wx + 0x8000) >>> 8) & 255;
      const ry = ((-(b.wz + 0x8000)) >>> 8) & 255;
      if (rm[(ry >>> 2) * 64 + (rx >>> 2)] === 0) continue;
      const isPlayer = Math.abs(rx - playerRx) <= 1 && Math.abs(ry - playerRy) <= 1 && b.color === 15;
      const rawCol = (pal[b.color & 15] | 0xFF000000) >>> 0;
      const coreCol = isPlayer ? 0xFFFFFFFF : (b.color === 0 ? 0xFF2233FF : rawCol);
      const ringCol = 0xFF04060E;
      if (isPlayer) {
        for (let oy = -5; oy <= 5; oy++) for (let ox = -5; ox <= 5; ox++) {
          const md = Math.abs(ox) + Math.abs(oy);
          if (md <= 5) out[((ry + oy) & 255) * 256 + ((rx + ox) & 255)] = md <= 3 ? coreCol : ringCol;
        }
      } else {
        for (let oy = -5; oy <= 5; oy++) for (let ox = -5; ox <= 5; ox++) {
          const d2 = ox * ox + oy * oy;
          if (d2 <= 25) out[((ry + oy) & 255) * 256 + ((rx + ox) & 255)] = d2 <= 13 ? coreCol : ringCol;
        }
      }
    }

    const gl = this.gl;
    gl.bindTexture(gl.TEXTURE_2D, this.radarTextureHD);
    gl.texSubImage2D(gl.TEXTURE_2D, 0, 0, 0, 256, 256, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array(out.buffer));
  }

  buildWorldHud(game, a, camXf, camYf, camZf) {
    if (this.hdMode) {
      this.updateRadarHD(game);
      this.drawTexturedRect(this.radarTextureHD, 0, 0, 64, 64, [1, 1, 1, 0.94]);
      this.addRect(0, 63.0, 64, 0.6, [0.42, 0.50, 0.62, 0.85]);
      this.addRect(63.0, 0, 0.6, 64, [0.42, 0.50, 0.62, 0.85]);
      this.addRect(0, 63.6, 64, 0.6, [0.02, 0.03, 0.06, 0.95]);
      this.addRect(63.6, 0, 0.6, 64, [0.02, 0.03, 0.06, 0.95]);
    } else {
      const pal = this.assets.palettesU32[game.paletteIndex === 0 ? 0 : 3];
      for (let i = 0; i < 4096; i++) this.radarRgba[i] = pal[game.terrain.radarMap[i] & 15];
      for (const b of game.blips) {
        const rc = VirusTerrain.worldToRadar(b.wx, b.wz);
        if (game.terrain.radarMap[rc.y * 64 + rc.x] !== 0) {
          const c = pal[b.color & 15];
          this.radarRgba[rc.y * 64 + rc.x] = c;
          if (rc.x + 1 < 64) this.radarRgba[rc.y * 64 + rc.x + 1] = c;
        }
      }
      const gl = this.gl;
      gl.bindTexture(gl.TEXTURE_2D, this.radarTexture);
      gl.texSubImage2D(gl.TEXTURE_2D, 0, 0, 0, 64, 64, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array(this.radarRgba.buffer));
      this.drawTexturedRect(this.radarTexture, 0, 0, 64, 64, [1, 1, 1, 1]);
    }

    this.addHudBar(game, false);

    let showFuel = game.fuel > 0;
    if (game.landerAirborne && game.fuel <= 0x02AA) {
      showFuel = game.fuel < 0x0155 ? (game.frame & 2) === 0 : (game.frame & 4) === 0;
    }
    const altRaw = (SEA_LEVEL - game.landerY) >> 7;
    if (this.hdMode) {
      this.addRect(65, 17.5, 250, 2.5, [0.02, 0.04, 0.08, 0.65]);
      if (showFuel) {
        const fw = Math.min(250, game.fuel >>> 4);
        const fCol = game.fuel <= 0x02AA ? [1.0, 0.25, 0.18, 1.0] : [1.0, 0.64, 0.16, 1.0];
        this.addRect(65, 17.5, fw, 2.5, fCol);
      }
      this.addRect(65, 21.0, 250, 2.0, [0.02, 0.04, 0.08, 0.55]);
      if (altRaw >= 0) this.addRect(65, 21.0, Math.min(altRaw, 250), 2.0, [0.20, 0.94, 0.58, 1.0]);
    } else {
      if (showFuel) this.addRect(64, 17, game.fuel >>> 4, 2, this.assets.colorRGBA(11));
      if (altRaw >= 0) this.addRect(64, 20, Math.min(altRaw, 250), 2, this.assets.colorRGBA(2));
    }

    if (!game.paused) {
      for (const p of game.particles) {
        if (p.kind !== 'scorePopup') continue;
        const rel = this.worldToCam(p.x, p.y, p.z, camXf, camYf, camZf);
        if (rel[2] > 200 && rel[2] < 5000) {
          const sx = (rel[0] * 256.0) / rel[2] + 160.0;
          const sy = (rel[1] * 256.0) / rel[2] + 86.0;
          this.addHudText(sx, sy, 8.2, [1, 0.96, 0.55, 1], `+${p.value}`);
        }
      }
    }

    if (game.paused) {
      if (this.hdMode) {
        this.addRect(0, 16, 320, 184, [0.01, 0.015, 0.035, 0.34]);
        const bx = 72, by = 66, bw = 176, bh = 66;
        this.addVirusBevelPanel(bx, by, bw, bh, [0.20, 0.92, 0.40, 0.90]);
        const emY = by + 15.5;
        this.addTri2D(bx + 20, emY, bx + 30, emY - 4.8, bx + 30, emY + 4.8, [0.18, 0.92, 0.36, 1.0]);
        this.addTri2D(bx + 22, emY, bx + 30, emY - 3.2, bx + 30, emY, [0.58, 1.0, 0.68, 1.0]);
        this.addTri2D(bx + bw - 20, emY, bx + bw - 30, emY - 4.8, bx + bw - 30, emY + 4.8, [0.18, 0.92, 0.36, 1.0]);
        this.addTri2D(bx + bw - 22, emY, bx + bw - 30, emY - 3.2, bx + bw - 30, emY, [0.58, 1.0, 0.68, 1.0]);
        this.addCenteredHudText(160, by + 9.2, 12.2, [0.98, 0.99, 1.0, 1.0], 'PAUSED');
        this.addRect(bx + 14, by + 26.5, bw - 28, 0.7, [0.42, 0.50, 0.62, 0.45]);
        this.addCenteredHudText(160, by + 31.5, 6.2, [1.0, 0.88, 0.28, 1.0], 'P / OPTIONS : RESUME');
        this.addCenteredHudText(160, by + 43.0, 5.4, [0.76, 0.86, 0.96, 0.95], 'H: HD/1988    C: CHEAT');
        this.addCenteredHudText(160, by + 53.0, 5.4, [0.62, 0.74, 0.86, 0.90], 'B: BLOOM   G: SHADOWS   S: AUDIO');
      } else {
        this.addRect(114, 86, 92, 22, [0.02, 0.04, 0.10, 0.82]);
        this.addCenteredHudText(160, 93, 8.4, [1, 1, 1, 1], 'PAUSED');
      }
    } else if (game.mode === 4) {
      const bx = 56, by = 62, bw = 208, bh = 112;
      if (this.hdMode) this.addVirusBevelPanel(bx, by, bw, bh, [1.0, 0.76, 0.18, 0.90]);
      else this.addRect(bx, by, bw, bh, [0.02, 0.05, 0.12, 0.86]);
      this.addCenteredHudText(160, by + 10, 8.4, [1, 1, 1, 1], `ATTACK WAVE ${game.wave} COMPLETED`);
      this.addHudText(82, by + 34, 7.6, [1.0, 0.30, 0.35, 1], `INFECTED:   ${game.tallyInfected}`);
      this.addHudText(82, by + 48, 7.6, [0.25, 0.95, 0.45, 1], `UNINFECTED: ${game.tallyUninfected}`);
      this.addHudText(82, by + 68, 7.6, [1.0, 0.90, 0.32, 1], `BONUS:      ${game.tallyBonus}`);
      if (game.tallyRemaining <= 0) this.addCenteredHudText(160, by + 94, 6.8, [0.86, 0.94, 1.0, 1], 'PRESS TO PLAY');
    } else if (game.mode === 5 || (!game.cheatInfiniteLives && game.mode === 3 && game.lives <= 1 && game.modeTimer >= 16)) {
      const isOver = (game.mode === 5);
      const bx = 80, bw = 160;
      const bh = isOver ? 48 : 30;
      const by = isOver ? 74 : 83;
      if (this.hdMode) this.addVirusBevelPanel(bx, by, bw, bh, [1.0, 0.24, 0.24, 0.92]);
      else this.addRect(bx, by, bw, bh, [0.03, 0.04, 0.10, 0.86]);
      if (isOver) {
        this.addCenteredHudText(160, this.centerTextY(by + 16.5, 11.4), 11.4, [1.0, 0.28, 0.24, 1.0], 'GAME OVER');
        this.addRect(bx + 18, by + 28.5, bw - 36, 0.7, [0.46, 0.54, 0.66, 0.45]);
        this.addCenteredHudText(160, this.centerTextY(by + 37.5, 6.8), 6.8, [0.96, 0.98, 1.0, 1.0], 'PRESS TO PLAY');
      } else {
        this.addCenteredHudText(160, this.centerTextY(by + bh * 0.5, 11.4), 11.4, [1.0, 0.28, 0.24, 1.0], 'GAME OVER');
      }
    } else if (game.demoMode) {
      if (this.hdMode) {
        this.addVirusBevelPanel(84, 182, 152, 15, [1.0, 0.84, 0.22, 0.88]);
        this.addCenteredHudText(160, this.centerTextY(189.5, 6.8), 6.8, [1.0, 0.90, 0.30, 1.0], 'DEMO - PRESS TO PLAY');
      } else {
        this.addCenteredHudText(160, 188, 8.0, this.assets.colorRGBA(7), 'DEMO - PRESS TO PLAY');
      }
    }
  }

  drawTexturedFullscreen(tex, tint, aspect, useTitleHD) {
    const targetAspect = 4.0 / 3.0;
    let sx = 1.0, sy = 1.0;
    if (aspect > targetAspect) sx = targetAspect / aspect; else sy = aspect / targetAspect;
    const quad = new Float32Array([
      -sx,  sy, 0, 0, tint[0], tint[1], tint[2], tint[3],
       sx,  sy, 1, 0, tint[0], tint[1], tint[2], tint[3],
       sx, -sy, 1, 1, tint[0], tint[1], tint[2], tint[3],
      -sx,  sy, 0, 0, tint[0], tint[1], tint[2], tint[3],
       sx, -sy, 1, 1, tint[0], tint[1], tint[2], tint[3],
      -sx, -sy, 0, 1, tint[0], tint[1], tint[2], tint[3],
    ]);
    this.draw2DQuad(useTitleHD ? this.progTitleHD : this.prog2DTex, tex, quad);
  }

  drawTexturedRect(tex, x, y, w, h, tint) {
    const x0 = this.toNdcX(x), y0 = this.toNdcY(y), x1 = this.toNdcX(x + w), y1 = this.toNdcY(y + h);
    const quad = new Float32Array([
      x0, y0, 0, 0, tint[0], tint[1], tint[2], tint[3],
      x1, y0, 1, 0, tint[0], tint[1], tint[2], tint[3],
      x1, y1, 1, 1, tint[0], tint[1], tint[2], tint[3],
      x0, y0, 0, 0, tint[0], tint[1], tint[2], tint[3],
      x1, y1, 1, 1, tint[0], tint[1], tint[2], tint[3],
      x0, y1, 0, 1, tint[0], tint[1], tint[2], tint[3],
    ]);
    this.draw2DQuad(this.prog2DTex, tex, quad);
  }

  draw2DQuad(progObj, tex, quad) {
    const gl = this.gl;
    gl.disable(gl.DEPTH_TEST);
    gl.depthMask(false);
    gl.enable(gl.BLEND);
    gl.blendFunc(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA);
    gl.useProgram(progObj.program);
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, tex);
    gl.uniform1i(progObj.u.uTex, 0);
    gl.bindBuffer(gl.ARRAY_BUFFER, this.dynQuadVbo);
    gl.bufferData(gl.ARRAY_BUFFER, quad, gl.STREAM_DRAW);
    gl.enableVertexAttribArray(0); gl.vertexAttribPointer(0, 2, gl.FLOAT, false, 32, 0);
    gl.enableVertexAttribArray(1); gl.vertexAttribPointer(1, 2, gl.FLOAT, false, 32, 8);
    gl.enableVertexAttribArray(2); gl.vertexAttribPointer(2, 4, gl.FLOAT, false, 32, 16);
    gl.disableVertexAttribArray(3);
    gl.drawArrays(gl.TRIANGLES, 0, 6);
  }

  flush2DOverlay() {
    const gl = this.gl;
    gl.disable(gl.DEPTH_TEST);
    gl.depthMask(false);
    gl.enable(gl.BLEND);
    gl.blendFunc(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA);
    gl.enableVertexAttribArray(0);
    gl.enableVertexAttribArray(1);
    gl.enableVertexAttribArray(2);
    gl.disableVertexAttribArray(3);

    const drawBatch = (progObj, tex, arr) => {
      if (arr.length === 0) return;
      gl.useProgram(progObj.program);
      if (tex) {
        gl.activeTexture(gl.TEXTURE0);
        gl.bindTexture(gl.TEXTURE_2D, tex);
        gl.uniform1i(progObj.u.uTex, 0);
      }
      const data = new Float32Array(arr);
      gl.bindBuffer(gl.ARRAY_BUFFER, this.dynVbo);
      gl.bufferData(gl.ARRAY_BUFFER, data, gl.STREAM_DRAW);
      gl.vertexAttribPointer(0, 2, gl.FLOAT, false, 32, 0);
      gl.vertexAttribPointer(1, 2, gl.FLOAT, false, 32, 8);
      gl.vertexAttribPointer(2, 4, gl.FLOAT, false, 32, 16);
      gl.drawArrays(gl.TRIANGLES, 0, data.length / 8);
    };
    drawBatch(this.prog2DSolid, null, this.verts2DSolid);
    drawBatch(this.prog2DTex, this.fontTexture, this.verts2DFont);
    drawBatch(this.prog2DTex, this.retinaFont.texture, this.verts2DRetina);
  }
}
