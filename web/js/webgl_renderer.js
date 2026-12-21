// 2026 HD WebGL2 (GLSL 300 es) Renderer for Virus (Zarch)
// Matches the native macOS Metal 2026 HD renderer with live H toggle to Classic 1988!
import { ModelId } from './assets.js';
import { Mat3Fixed, VirusPrng, lerpWrap16, lerpAngleRad, toI16 } from './math.js';
import { VirusTerrain, SEA_LEVEL, SHORE_LEVEL } from './terrain.js';
import { buildTerrainGrid, buildHdModels, buildRetinaFontAtlas } from './hd_geometry.js';

const GLSL_NOISE_AND_LIGHTS = `#version 300 es
precision highp float;
precision highp int;

float hash21(vec2 p) {
  p = fract(p * vec2(123.34, 456.21));
  p += dot(p, p + 45.32);
  return fract(p.x * p.y);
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
`;

// 1. Sky Dome HD
const VS_SKY = `#version 300 es
precision highp float;
out vec2 vNdc;
void main() {
  vec2 pts[3] = vec2[3](vec2(-1.0, -1.0), vec2(3.0, -1.0), vec2(-1.0, 3.0));
  gl_Position = vec4(pts[gl_VertexID], 0.9999, 1.0);
  vNdc = pts[gl_VertexID];
}
`;

const FS_SKY = GLSL_NOISE_AND_LIGHTS + `
in vec2 vNdc;
out vec4 fragColor;
uniform vec4 uSunDir;
uniform vec4 uFogColor;
uniform vec4 uFogParams;
uniform vec4 uCameraInfo;

void main() {
  float aspect = max(uCameraInfo.z, 0.5);
  float t = uFogParams.w;
  float h = clamp((vNdc.y - 0.10) / 0.90, 0.0, 1.0);
  float below = clamp((0.10 - vNdc.y) * 4.0, 0.0, 1.0);

  vec3 zenith = vec3(0.012, 0.018, 0.055);
  vec3 midSky = vec3(0.032, 0.062, 0.145);
  vec3 horizon = uFogColor.rgb * 1.18 + vec3(0.04, 0.035, 0.05);
  vec3 sky = mix(horizon, midSky, smoothstep(0.0, 0.32, h));
  sky = mix(sky, zenith, smoothstep(0.24, 0.92, h));

  vec2 sunScreen = vec2(0.58, 0.13);
  vec2 pAspect = vec2(vNdc.x * aspect, vNdc.y);
  float sunGlow = exp(-length(pAspect - vec2(sunScreen.x * aspect, sunScreen.y)) * 2.4);
  sky += vec3(0.18, 0.11, 0.07) * sunGlow * (1.0 - below);

  float skyScroll = uSunDir.w;
  float nebCoord = (vNdc.x * 0.7 + vNdc.y * 1.1) * 3.0 + skyScroll * 0.0012;
  float neb = fbm2(vec2(nebCoord, vNdc.y * 2.8 - vNdc.x * 1.4));
  float nebMask = smoothstep(0.15, 0.65, h) * smoothstep(0.42, 0.80, neb);
  sky += vec3(0.04, 0.055, 0.12) * nebMask;

  if (h > 0.02) {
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
        sky += starTint * core * smoothstep(0.02, 0.22, h) * ((layer == 0) ? 1.05 : 0.75);
      }
    }
  }
  sky *= uCameraInfo.w;
  fragColor = vec4(sky, 1.0);
}
`;

// 2. High-Polygon Catmull-Rom GPU Terrain HD
const VS_TERRAIN_HD = `#version 300 es
precision highp float;
precision highp int;

layout(location = 0) in vec2 aTileOffset;
layout(location = 1) in vec2 aLodInfo;

uniform mat4 uViewProj;
uniform vec4 uFogParams;
uniform vec4 uTerrainInfo; // x=centerTx, y=centerTz, z=fracX, w=fracZ
uniform vec4 uCameraInfo;  // x=camY, y=padLimit, z=aspect, w=dim
uniform highp sampler2D uHeightTex;

out vec3 vCamPos;
out vec3 vNormal;
out vec2 vWorldTile;
out float vWorldHeight;
out float vPadMask;

float catmullRom(float p0, float p1, float p2, float p3, float t) {
  float t2 = t * t;
  float t3 = t2 * t;
  return 0.5 * ((2.0 * p1) +
                (-p0 + p2) * t +
                (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3) * t2 +
                (-p0 + 3.0 * p1 - 3.0 * p2 + p3) * t3);
}

float sampleHeightRaw(int tx, int tz) {
  return texelFetch(uHeightTex, ivec2(tx & 255, tz & 255), 0).r;
}

float sampleHeightBicubic(float tileX, float tileZ, float padLimit) {
  float wxWrap = mod(mod(tileX, 256.0) + 256.0, 256.0);
  float wzWrap = mod(mod(tileZ, 256.0) + 256.0, 256.0);
  float padMax = padLimit - 1.0;
  if (wxWrap >= 0.0 && wxWrap <= padMax && wzWrap >= 0.0 && wzWrap <= padMax) {
    return 1056.0;
  }
  int ix = int(floor(tileX));
  int iz = int(floor(tileZ));
  float fx = tileX - float(ix);
  float fz = tileZ - float(iz);

  float rowVals[4];
  for (int j = -1; j <= 2; j++) {
    float c0 = sampleHeightRaw(ix - 1, iz + j);
    float c1 = sampleHeightRaw(ix + 0, iz + j);
    float c2 = sampleHeightRaw(ix + 1, iz + j);
    float c3 = sampleHeightRaw(ix + 2, iz + j);
    rowVals[j + 1] = catmullRom(c0, c1, c2, c3, fx);
  }
  return min(catmullRom(rowVals[0], rowVals[1], rowVals[2], rowVals[3], fz), 1376.0);
}

void main() {
  float centerTx = uTerrainInfo.x;
  float centerTz = uTerrainInfo.y;
  float fracX = uTerrainInfo.z;
  float fracZ = uTerrainInfo.w;
  float camY = uCameraInfo.x;
  float padLimit = uCameraInfo.y;
  float t = uFogParams.w;

  float tileX = centerTx + aTileOffset.x;
  float tileZ = centerTz + aTileOffset.y;
  float h = sampleHeightBicubic(tileX, tileZ, padLimit);

  float eps = 0.22;
  float hL = sampleHeightBicubic(tileX - eps, tileZ, padLimit);
  float hR = sampleHeightBicubic(tileX + eps, tileZ, padLimit);
  float hD = sampleHeightBicubic(tileX, tileZ - eps, padLimit);
  float hU = sampleHeightBicubic(tileX, tileZ + eps, padLimit);
  float span = 2.0 * eps * 256.0;
  vec3 N = normalize(vec3(hR - hL, -span, hU - hD));

  float wxWrap = mod(mod(tileX, 256.0) + 256.0, 256.0);
  float wzWrap = mod(mod(tileZ, 256.0) + 256.0, 256.0);
  float padMax = padLimit - 1.0;
  float padMask = (wxWrap >= -0.02 && wxWrap <= padMax + 0.02 && wzWrap >= -0.02 && wzWrap <= padMax + 0.02) ? 1.0 : 0.0;
  if (padMask > 0.5) {
    N = vec3(0.0, -1.0, 0.0);
  } else if (wxWrap >= -0.35 && wxWrap <= padMax + 0.35 && wzWrap >= -0.35 && wzWrap <= padMax + 0.35) {
    N = normalize(mix(N, vec3(0.0, -0.82, -0.57), 0.55));
  }

  float finalH = h;
  if (h >= 1374.5 && padMask < 0.5) {
    float wx = tileX * 256.0;
    float wz = tileZ * 256.0;
    float wave = sin(wx * 0.011 + t * 2.1) * cos(wz * 0.009 - t * 1.6) * 4.5
               + sin((wx + wz) * 0.017 - t * 2.9) * 2.2;
    finalH += wave;
  }

  float rx = aTileOffset.x * 256.0 - fracX;
  float rz = aTileOffset.y * 256.0 - fracZ + 3584.0;
  vec3 camPos = vec3(rx, finalH - camY, rz);

  gl_Position = uViewProj * vec4(camPos, 1.0);
  vCamPos = camPos;
  vNormal = N;
  vWorldTile = vec2(tileX, tileZ);
  vWorldHeight = h;
  vPadMask = padMask;
}
`;

const FS_TERRAIN_HD = GLSL_NOISE_AND_LIGHTS + `
in vec3 vCamPos;
in vec3 vNormal;
in vec2 vWorldTile;
in float vWorldHeight;
in float vPadMask;
out vec4 fragColor;

uniform vec4 uSunDir;
uniform vec4 uFogColor;
uniform vec4 uFogParams;
uniform vec4 uThrusterPos;
uniform vec4 uThrusterCol;
uniform vec4 uFlashPos;
uniform vec4 uFlashCol;
uniform vec4 uCameraInfo;
uniform sampler2D uMetaTex;
uniform sampler2D uPadTex;

void main() {
  float t = uFogParams.w;
  vec2 uvWorld = vWorldTile / 256.0;
  vec4 metaLin = texture(uMetaTex, uvWorld);

  vec3 N = normalize(vNormal);
  vec3 V = normalize(-vCamPos);
  vec3 L = normalize(uSunDir.xyz);
  vec3 H = normalize(L + V);

  float elev = 1376.0 - vWorldHeight;
  float wx = vWorldTile.x * 256.0;
  float wz = vWorldTile.y * 256.0;

  vec3 albedo = vec3(0.25, 0.55, 0.18);
  float roughness = 0.72;
  float metallic = 0.02;
  vec3 emissive = vec3(0.0);

  bool isPad = (vPadMask > 0.5);
  bool isWater = (!isPad && elev <= 2.5);

  if (isPad) {
    vec2 padTile = mod(mod(vWorldTile, 256.0) + 256.0, 256.0);
    vec4 padCol = texture(uPadTex, (padTile + 0.001) / 16.0);
    float grain = (fbm2(vWorldTile * 14.0) - 0.5) * 0.08;
    vec2 tileFrac = abs(fract(padTile) - 0.5);
    float seam = smoothstep(0.475, 0.50, max(tileFrac.x, tileFrac.y));
    albedo = clamp(padCol.rgb * (1.0 - seam * 0.22) + grain, 0.0, 1.0);
    bool isPaint = (padCol.r > 0.85 && padCol.g > 0.85 && padCol.b > 0.85);
    roughness = isPaint ? 0.38 : 0.62;
    metallic = isPaint ? 0.08 : 0.15;
  } else if (isWater) {
    vec2 wPos = vec2(wx, wz) * 0.015;
    float r1 = noise2D(wPos * 1.4 + vec2(t * 0.65, -t * 0.42));
    float r2 = noise2D(wPos * 3.1 + vec2(-t * 0.95, t * 0.78));
    float r3 = noise2D(wPos * 6.8 + vec2(t * 1.35, t * 1.15));
    N = normalize(vec3((r1 - 0.5) * 0.26 + (r2 - 0.5) * 0.18 + (r3 - 0.5) * 0.09,
                       -1.0,
                       (r2 - 0.5) * 0.26 - (r1 - 0.5) * 0.16 + (r3 - 0.5) * 0.09));
    vec3 deepSea = vec3(0.08, 0.16, 0.56);
    vec3 shallowSea = vec3(0.14, 0.44, 0.68);
    albedo = mix(deepSea, shallowSea, smoothstep(-1.5, 2.2, elev) * 0.65 + r1 * 0.12);
    float foamWave = sin(wx * 0.04 + wz * 0.03 - t * 3.5) * 0.5 + 0.5;
    float foam = smoothstep(0.6, 2.4, elev) * smoothstep(0.25, 0.85, r2 + foamWave * 0.35);
    albedo = mix(albedo, vec3(0.86, 0.93, 1.0), foam * 0.72);
    roughness = 0.12;
    metallic = 0.22;
    float fresnel = pow(1.0 - max(dot(N, V), 0.0), 4.0);
    vec3 skyRefl = mix(uFogColor.rgb * 1.5, vec3(0.32, 0.48, 0.82), 0.55);
    emissive += skyRefl * fresnel * 0.75;
    float waterSpec = pow(max(dot(N, H), 0.0), 110.0);
    emissive += vec3(1.0, 0.94, 0.80) * waterSpec * 0.85;
  } else {
    float macro = fbm2(vWorldTile * 0.65);
    float detail = fbm2(vWorldTile * 4.5);
    float micro = noise2D(vWorldTile * 18.0);
    float slope = 1.0 - clamp(-N.y, 0.0, 1.0);

    vec3 sandCol   = vec3(0.84, 0.76, 0.28);
    vec3 meadowCol = vec3(0.18, 0.64, 0.20);
    vec3 highland  = vec3(0.68, 0.50, 0.16);
    vec3 alpineCol = vec3(0.36, 0.48, 0.22);
    vec3 cliffCol  = vec3(0.34, 0.32, 0.28);

    vec3 land = mix(sandCol, meadowCol, smoothstep(14.0, 88.0, elev));
    float bandWave = sin(elev * 0.032 + macro * 2.5) * 0.5 + 0.5;
    land = mix(land, highland, smoothstep(115.0, 290.0, elev) * (0.35 + 0.65 * bandWave));
    land = mix(land, alpineCol, smoothstep(280.0, 480.0, elev));

    float checker = mod(floor(vWorldTile.x) + floor(vWorldTile.y), 2.0);
    land *= (0.94 + 0.08 * checker);

    float rockBlend = smoothstep(0.16, 0.42, slope);
    float strata = 0.88 + 0.22 * sin(elev * 0.16 + detail * 4.0);
    land = mix(land, cliffCol * strata, rockBlend);
    land *= (0.86 + 0.26 * detail + (micro - 0.5) * 0.09);

    vec3 bump = vec3((detail - 0.5) * 0.16, 0.0, (micro - 0.5) * 0.16);
    N = normalize(N + bump);
    albedo = clamp(land, 0.0, 1.0);
    roughness = mix(0.80, 0.62, rockBlend);
  }

  float infect = metaLin.g;
  if (infect > 0.04 && !isWater) {
    float vein = sin(wx * 0.032 + sin(wz * 0.025 + t) * 2.4 - t * 2.6) * 0.5 + 0.5;
    float pulse = 0.72 + 0.28 * sin(t * 4.2 + (wx + wz) * 0.01);
    vec3 virusBase = vec3(0.68, 0.05, 0.16);
    vec3 virusGlow = vec3(1.0, 0.16, 0.42);
    float infMask = smoothstep(0.08, 0.72, infect);
    albedo = mix(albedo, mix(virusBase, virusGlow, vein * 0.65), infMask);
    emissive += virusGlow * pow(vein, 3.0) * infMask * pulse * 0.55;
    roughness = mix(roughness, 0.28, infMask);
  }

  float ndl = max(dot(N, L), 0.0);
  float hemi = clamp(-N.y * 0.5 + 0.5, 0.0, 1.0);
  vec3 ambient = mix(vec3(0.10, 0.11, 0.16), vec3(0.28, 0.34, 0.48), hemi);
  vec3 sunLight = vec3(1.04, 0.98, 0.88) * ndl;
  float specPow = mix(12.0, 88.0, 1.0 - roughness);
  float specAmt = pow(max(dot(N, H), 0.0), specPow) * mix(0.12, 0.65, metallic);
  vec3 specCol = mix(vec3(1.0), albedo, metallic) * specAmt;

  vec3 dynLight = computePointLight(vCamPos, N, V, uThrusterPos.xyz, uThrusterCol.rgb, uThrusterPos.w, uThrusterCol.w, roughness);
  dynLight += computePointLight(vCamPos, N, V, uFlashPos.xyz, uFlashCol.rgb, uFlashPos.w, uFlashCol.w, roughness);

  vec3 lit = (albedo * (ambient + sunLight + dynLight) + specCol + emissive) * uCameraInfo.w;
  float dist = length(vCamPos);
  float f = clamp((dist - uFogParams.x) / max(uFogParams.y - uFogParams.x, 1.0), 0.0, 1.0);
  vec3 finalRgb = mix(lit, uFogColor.rgb * uCameraInfo.w, f * f);
  fragColor = vec4(clamp(finalRgb, 0.0, 1.0), 1.0);
}
`;

// 3. Subdivided 3D Models HD (PBR)
const VS_MODEL_HD = `#version 300 es
precision highp float;
layout(location = 0) in vec3 aPos;
layout(location = 1) in vec3 aNormal;
layout(location = 2) in vec4 aColor;
layout(location = 3) in vec4 aMatParams;

uniform mat4 uViewProj;
uniform mat3 uRot;
uniform vec3 uPos;

out vec3 vCamPos;
out vec3 vNormal;
out vec4 vColor;
out vec4 vMatParams;

void main() {
  vec3 camP = uRot * aPos + uPos;
  gl_Position = uViewProj * vec4(camP, 1.0);
  vCamPos = camP;
  vNormal = normalize(uRot * aNormal);
  vColor = aColor;
  vMatParams = aMatParams;
}
`;

const FS_MODEL_HD = GLSL_NOISE_AND_LIGHTS + `
in vec3 vCamPos;
in vec3 vNormal;
in vec4 vColor;
in vec4 vMatParams;
out vec4 fragColor;

uniform vec4 uSunDir;
uniform vec4 uFogColor;
uniform vec4 uFogParams;
uniform vec4 uThrusterPos;
uniform vec4 uThrusterCol;
uniform vec4 uFlashPos;
uniform vec4 uFlashCol;
uniform vec4 uCameraInfo;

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

  float ndl = max(dot(N, L), 0.0);
  float hemi = clamp(-N.y * 0.5 + 0.5, 0.0, 1.0);
  vec3 ambient = mix(vec3(0.14, 0.15, 0.22), vec3(0.38, 0.44, 0.56), hemi) * ao;
  vec3 sunLight = vec3(1.12, 1.05, 0.94) * ndl;

  float specPow = mix(10.0, 96.0, 1.0 - roughness);
  float spec = pow(max(dot(N, H), 0.0), specPow) * mix(0.18, 1.15, metallic);
  vec3 specCol = mix(vec3(1.0), albedo * 1.15 + 0.2, metallic) * spec;

  float rim = pow(1.0 - max(dot(N, V), 0.0), 3.2) * mix(0.15, 0.58, metallic);
  vec3 rimCol = mix(vec3(0.35, 0.62, 1.0), albedo + 0.25, 0.45) * rim;

  vec3 dynLight = computePointLight(vCamPos, N, V, uThrusterPos.xyz, uThrusterCol.rgb, uThrusterPos.w, uThrusterCol.w, roughness);
  dynLight += computePointLight(vCamPos, N, V, uFlashPos.xyz, uFlashCol.rgb, uFlashPos.w, uFlashCol.w, roughness);
  vec3 skyEnv = mix(vec3(0.08, 0.12, 0.24), vec3(0.32, 0.48, 0.72), hemi) * metallic * 0.35 * ao;

  vec3 lit = (albedo * (ambient + sunLight + dynLight) + specCol + rimCol + skyEnv + albedo * emissiveAmt) * uCameraInfo.w;
  float dist = length(vCamPos);
  float f = clamp((dist - uFogParams.x) / max(uFogParams.y - uFogParams.x, 1.0), 0.0, 1.0);
  vec3 finalRgb = mix(lit, uFogColor.rgb * uCameraInfo.w, f * f);
  fragColor = vec4(clamp(finalRgb, 0.0, 1.0), 1.0);
}
`;

// 4. Soft Volumetric Glow Particles HD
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
  float core = exp(-r2 * 10.0) * (1.0 - vFlags.y);
  vec3 rgb = mix(vColor.rgb, vec3(1.0, 0.98, 0.90), core * 0.72);
  fragColor = vec4(rgb, clamp(glow * vColor.a, 0.0, 1.0));
}
`;

// 5. Classic 3D & Shadow Shader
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

// 6. 2D Overlay & Edge-Directed Pixel-Art Title Extrapolator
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

    this.hdMode = true;
    this.extendedHorizon = true;
    this.zarchLighting = true;

    this.progSky = createProgram(gl, VS_SKY, FS_SKY);
    this.progTerrain = createProgram(gl, VS_TERRAIN_HD, FS_TERRAIN_HD);
    this.progModel = createProgram(gl, VS_MODEL_HD, FS_MODEL_HD);
    this.progParticle = createProgram(gl, VS_PARTICLE_HD, FS_PARTICLE_HD);
    this.progClassic = createProgram(gl, VS_CLASSIC_3D, FS_CLASSIC_3D);
    this.prog2DSolid = createProgram(gl, VS_2D, FS_2D_SOLID);
    this.prog2DTex = createProgram(gl, VS_2D, FS_2D_TEX);
    this.progTitleHD = createProgram(gl, VS_2D, FS_TITLE_HD);

    // Pre-build HD GPU terrain mesh & 43 high-poly subdivided models
    const grid = buildTerrainGrid(gl);
    this.terrainVbo = grid.vbo;
    this.terrainVertCount = grid.vertexCount;
    this.hdModels = buildHdModels(gl, assets, 0);
    this.retinaFont = buildRetinaFontAtlas(gl);

    // Dynamic streaming VBOs
    this.dynVbo = gl.createBuffer();
    this.dynQuadVbo = gl.createBuffer();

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

    // Classic 8x9 Font Atlas (128x72)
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

    // GPU Terrain height R32F, meta RGBA8 (wrap linear), launchpad 16x16 RGBA8 (wrap nearest)
    this.terrainHeightTex = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_2D, this.terrainHeightTex);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.REPEAT);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.REPEAT);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.R32F, 256, 256, 0, gl.RED, gl.FLOAT, null);

    this.terrainMetaTex = this.createRgbaTexture(256, 256, true, true);
    this.terrainMetaBytes = new Uint8Array(256 * 256 * 4);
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

    // Reusable dynamic batches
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

  syncTerrainTextures(terrain) {
    const gl = this.gl;
    if (this.uploadedWorldId !== terrain.worldId) {
      this.uploadedWorldId = terrain.worldId;
      const heights = new Float32Array(256 * 256);
      for (let tz = 0; tz < 256; tz++) {
        for (let tx = 0; tx < 256; tx++) {
          heights[tz * 256 + tx] = terrain.sampleCached(tx << 8, tz << 8).height;
        }
      }
      gl.bindTexture(gl.TEXTURE_2D, this.terrainHeightTex);
      gl.texSubImage2D(gl.TEXTURE_2D, 0, 0, 0, 256, 256, gl.RED, gl.FLOAT, heights);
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

  draw(game, alpha) {
    const gl = this.gl;
    const w = this.canvas.width, h = this.canvas.height;
    gl.viewport(0, 0, w, h);
    gl.clearColor(0.012, 0.016, 0.042, 1.0);
    gl.clearDepth(1.0);
    gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);

    this.vertsOpaque.length = 0;
    this.vertsShadow.length = 0;
    this.vertsPartAdd.length = 0;
    this.vertsPartAlpha.length = 0;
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

    const isWorldDim = !(game.mode === 2 || game.mode === 3);
    const U = {
      viewProj,
      sunDir: [0.42, -0.78, -0.46, skyScrollInterp],
      fogColor: this.hdMode ? [0.075, 0.115, 0.22, 1.0] : [0.015, 0.02, 0.05, 1.0],
      fogParams: [
        this.hdMode ? 5200.0 : (this.extendedHorizon ? 4200.0 : 2800.0),
        this.hdMode ? 11800.0 : (this.extendedHorizon ? 8400.0 : 4600.0),
        this.zarchLighting ? 1.0 : 0.0,
        timeSec,
      ],
      thrusterPos: thrPos,
      thrusterCol: [1.0, 0.56, 0.18, 1250.0],
      flashPos: expPos,
      flashCol: [1.0, 0.78, 0.32, 2200.0],
      terrainInfo: [centerTx, centerTz, fracX, fracZ],
      cameraInfo: [camYf, game.terrain.padLimit >>> 8, aspect, isWorldDim ? 0.62 : 1.0],
    };

    if (game.mode === 0) { // titleSplash
      const fade = game.paletteIndex > 0 ? Math.max(0.05, 1.0 - game.paletteIndex / 10.0) : 1.0;
      this.drawTexturedFullscreen(this.titleTexture, [fade, fade, fade, 1.0], aspect, this.hdMode);
      if (this.hdMode) {
        this.addHudText(104, 188, 8.4, [1.0, 0.92, 0.45, 0.92], 'PRESS SPACE OR CLICK');
        this.flush2DOverlay();
      }
    } else if (game.mode === 1) { // menuLander
      if (this.hdMode) {
        this.drawSkyDomeHD(U);
        const pRad = lerpAngleRad(game.prevMenuPitch, game.menuPitch, a);
        const yRad = lerpAngleRad(game.prevMenuYaw, game.menuYaw, a);
        const mz = lerpWrap16(game.prevMenuZ, game.menuZ, a);
        this.drawHdModel(U, ModelId.lander, Mat3Fixed.fromPitchYawFloat(pRad, yRad), [0, 0, mz]);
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
        this.addHudText(72, 166, 8.4, [1, 1, 1, 1], 'CLICK OR SPACE TO PLAY');
        this.addHudText(52, 180, 8.4, [0.62, 0.86, 1.0, 1], 'D: DEMO   H: 2026 HD   S: AUDIO');
      }
      this.flush2DOverlay();
    } else if (game.mode === 2 || game.mode === 3 || game.mode === 4 || game.mode === 5) {
      if (this.hdMode) {
        this.syncTerrainTextures(game.terrain);
        this.drawSkyDomeHD(U);
        this.drawTerrainHD(U);
        this.drawWorldEntitiesHD(U, game, a, camXf, camYf, camZf);
        this.flushShadowsAndBeams(U);
        this.flushParticlesHD(U);
      } else {
        this.buildWorldClassic(game, a, camXf, camYf, camZf);
        this.flushShadowsAndBeams(U);
      }
      this.buildWorldHud(game, a, camXf, camYf, camZf);
      this.flush2DOverlay();
    } else { // highScores
      this.drawTexturedFullscreen(this.titleTexture, [0.34, 0.34, 0.40, 1.0], aspect, this.hdMode);
      if (this.hdMode) this.addRect(26, 28, 268, 164, [0.02, 0.04, 0.09, 0.72]);
      this.addHudText(34, 38, 8.0, [1, 1, 1, 1], 'Scores which I have deigned to take note of:');
      for (let i = 0; i < game.highScores.length; i++) {
        const e = game.highScores[i];
        const y = 60 + i * 10;
        this.addHudText(54, y, 8.0, this.assets.colorRGBA(7), String(e.score).padStart(6, ' '));
        this.addHudText(130, y, 8.0, [0.92, 0.95, 1.0, 1], e.name);
      }
      this.addHudText(76, 178, 8.0, [1, 1, 1, 1], '<Press SPACE or CLICK>');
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
    gl.uniform4fv(u.uFogColor, U.fogColor);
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
    gl.uniform4fv(u.uSunDir, U.sunDir);
    gl.uniform4fv(u.uFogColor, U.fogColor);
    gl.uniform4fv(u.uFogParams, U.fogParams);
    gl.uniform4fv(u.uThrusterPos, U.thrusterPos);
    gl.uniform4fv(u.uThrusterCol, U.thrusterCol);
    gl.uniform4fv(u.uFlashPos, U.flashPos);
    gl.uniform4fv(u.uFlashCol, U.flashCol);
    gl.uniform4fv(u.uTerrainInfo, U.terrainInfo);
    gl.uniform4fv(u.uCameraInfo, U.cameraInfo);

    gl.activeTexture(gl.TEXTURE0); gl.bindTexture(gl.TEXTURE_2D, this.terrainHeightTex); gl.uniform1i(u.uHeightTex, 0);
    gl.activeTexture(gl.TEXTURE1); gl.bindTexture(gl.TEXTURE_2D, this.terrainMetaTex); gl.uniform1i(u.uMetaTex, 1);
    gl.activeTexture(gl.TEXTURE2); gl.bindTexture(gl.TEXTURE_2D, this.launchpadTex); gl.uniform1i(u.uPadTex, 2);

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
    gl.uniform4fv(u.uSunDir, U.sunDir);
    gl.uniform4fv(u.uFogColor, U.fogColor);
    gl.uniform4fv(u.uFogParams, U.fogParams);
    gl.uniform4fv(u.uThrusterPos, U.thrusterPos);
    gl.uniform4fv(u.uThrusterCol, U.thrusterCol);
    gl.uniform4fv(u.uFlashPos, U.flashPos);
    gl.uniform4fv(u.uFlashCol, U.flashCol);
    gl.uniform4fv(u.uCameraInfo, U.cameraInfo);
    gl.enableVertexAttribArray(0);
    gl.enableVertexAttribArray(1);
    gl.enableVertexAttribArray(2);
    gl.enableVertexAttribArray(3);
  }

  drawHdModel(U, modelIdx, rot, pos, terrain = null, camX = 0, camY = 0, camZ = 0, passBound = false) {
    const mesh = this.hdModels[modelIdx];
    if (!mesh || !mesh.vbo || mesh.vertexCount === 0) return;
    if (!passBound) this.beginHdModelsPass(U);
    const gl = this.gl;
    const { u } = this.progModel;
    const useRot = mesh.hasRotation && rot !== null;

    gl.uniformMatrix3fv(u.uRot, false, useRot ? rot : IDENTITY_MAT3);
    gl.uniform3fv(u.uPos, pos);
    gl.bindBuffer(gl.ARRAY_BUFFER, mesh.vbo);
    gl.vertexAttribPointer(0, 3, gl.FLOAT, false, 56, 0);
    gl.vertexAttribPointer(1, 3, gl.FLOAT, false, 56, 12);
    gl.vertexAttribPointer(2, 4, gl.FLOAT, false, 56, 24);
    gl.vertexAttribPointer(3, 4, gl.FLOAT, false, 56, 40);
    gl.drawArrays(gl.TRIANGLES, 0, mesh.vertexCount);

    if (mesh.castsShadow && terrain) {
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
        if (useRot) {
          const fn = mat3MulVec(rot, fn0);
          if (fn[1] < 0) continue;
        }
        const a = shadVerts[v0], b = shadVerts[v1], c = shadVerts[v2];
        sh.push(
          a[0], a[1], a[2], 0, 0, 0, 0.01, 0.02, 0.05, 0.56,
          b[0], b[1], b[2], 0, 0, 0, 0.01, 0.02, 0.05, 0.56,
          c[0], c[1], c[2], 0, 0, 0, 0.01, 0.02, 0.05, 0.56,
        );
      }
    }
  }

  drawWorldEntitiesHD(U, game, a, camXf, camYf, camZf) {
    this.beginHdModelsPass(U);
    const terrain = game.terrain;
    const centerTx = Math.floor(camXf / 256.0);
    const centerTz = Math.floor(camZf / 256.0);
    const fracX = camXf - centerTx * 256.0;
    const fracZ = camZf - centerTz * 256.0;
    const radarSpin = Mat3Fixed.fromPitchYawFloat(0, (game.frame + a) * (1024.0 * Math.PI * 2.0 / 65536.0));

    for (let dz = -12; dz < 30; dz++) {
      const tz = (centerTz + dz) & 255;
      const rz = dz * 256.0 - fracZ + 3584.0;
      if (rz < 260.0 || rz > 8400.0) continue;
      for (let dx = -22; dx < 22; dx++) {
        const tx = (centerTx + dx) & 255;
        const tb = terrain.tileMap[tz * 256 + tx];
        const obj = tb & 0x1F;
        if (obj === 0) continue;
        const rx = dx * 256.0 - fracX;
        if (Math.abs(rx) > rz * 1.15 + 600.0) continue;
        const s = terrain.sampleCached(tx << 8, tz << 8);
        const basePos = [rx, s.height - camYf, rz];
        if (obj === 0x0B) {
          this.drawHdModel(U, ModelId.radarBase, null, basePos, terrain, camXf, camYf, camZf, true);
          this.drawHdModel(U, ModelId.radarDish, radarSpin, [rx, basePos[1] - 336, rz], terrain, camXf, camYf, camZf, true);
        } else if (obj === 0x0C) {
          this.drawHdModel(U, ModelId.waterBeast, radarSpin, basePos, terrain, camXf, camYf, camZf, true);
        } else {
          const mIdx = this.assets.sceneryTable[tb & 0x3F];
          if (mIdx !== 0xFF) this.drawHdModel(U, mIdx, null, basePos, terrain, camXf, camYf, camZf, true);
        }
      }
    }

    if (!game.landerDead) {
      const lx = lerpWrap16(game.prevLanderX, game.landerX, a);
      const ly = lerpWrap16(game.prevLanderY, game.landerY, a);
      const lz = lerpWrap16(game.prevLanderZ, game.landerZ, a);
      const relL = this.worldToCam(lx, ly, lz, camXf, camYf, camZf);
      const pRad = lerpAngleRad(game.prevLanderPitch, game.landerPitch, a);
      const yRad = lerpAngleRad(game.prevLanderYaw, game.landerYaw, a);
      const rot = Mat3Fixed.fromPitchYawFloat(pRad, yRad);
      this.drawHdModel(U, ModelId.lander, rot, relL, terrain, camXf, camYf, camZf, true);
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
      if (rel[2] > 180.0 && rel[2] < 9200.0 && Math.abs(rel[0]) < 9200.0) {
        this.drawHdModel(U, e.modelId, e.modelMat.toFloat3x3(), rel, terrain, camXf, camYf, camZf, true);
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
      if (rel[2] < 140.0 || rel[2] > 8800.0 || Math.abs(rel[0]) > 8800.0) continue;

      if (p.kind === 'virusBomb') {
        this.drawHdModel(U, ModelId.virusBomb, wobbleRot, rel, terrain, camXf, camYf, camZf, true);
      } else if (p.kind === 'debris3D') {
        this.drawHdModel(U, ModelId.debris, tumbleRot, rel, terrain, camXf, camYf, camZf, true);
      } else if (p.kind === 'fishR') {
        this.drawHdModel(U, (game.frame & 1) ? ModelId.fishR0 : ModelId.fishR1, tumbleRot, rel, terrain, camXf, camYf, camZf, true);
      } else if (p.kind === 'fishL') {
        this.drawHdModel(U, (game.frame & 1) ? ModelId.fishL0 : ModelId.fishL1, tumbleRot, rel, terrain, camXf, camYf, camZf, true);
      } else if (p.kind === 'smoke') {
        const sz = 28.0 + (16 - Math.min(16, p.life)) * 2.2;
        this.emitGlowQuad(rel, sz, [0.18, 0.20, 0.24, 0.42], 2.4, 1.0, this.vertsPartAlpha);
      } else if (p.kind === 'exhaust' || p.kind === 'explosionEmber') {
        const col = this.assets.colorRGBA(p.color, palIdx);
        const sz = p.kind === 'exhaust' ? 26.0 : 34.0;
        this.emitGlowQuad(rel, sz, [col[0], col[1], col[2], 0.92], 3.4, 0.0, this.vertsPartAdd);
        if (p.groundY !== null) {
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
        this.emitBeam(pts[k], pts[k + 1], 16.0, [0.45, 0.85, 1.0, 1.0]);
        this.emitBeam(pts[k], pts[k + 1], 6.0, [1.0, 1.0, 1.0, 1.0]);
      }
    }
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

  // 2D HUD, 256x256 HD Radar & Retina Typography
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
      this.addRect(startX, 0, 320 - startX, 16, [0.03, 0.05, 0.11, 0.76]);
      this.addRect(startX, 15.3, 320 - startX, 0.7, [0.22, 0.74, 0.98, 0.55]);
      const lc = [0.55, 0.78, 0.98, 0.95], vc = [0.98, 0.99, 1.0, 1.0];
      this.addRetinaText(78, 1.0, 6.2, lc, 'SCORE');
      this.addRetinaText(78, 7.2, 8.6, vc, String(game.score));
      this.addRetinaText(208, 1.0, 6.2, lc, 'WAVE');
      this.addRetinaText(214, 7.2, 8.6, [1.0, 0.92, 0.45, 1.0], String(game.wave + 1));
      this.addRetinaText(260, 1.0, 6.2, lc, 'HI-SCORE');
      this.addRetinaText(260, 7.2, 8.6, vc, String(game.highScore));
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
    } else {
      this.addRect(startX, 0, 320 - startX, 15, this.assets.colorRGBA(14));
      this.addRect(startX, 15, 320 - startX, 1, this.assets.colorRGBA(6));
      this.addHudText(81, 0, 8, this.assets.colorRGBA(6), 'score');
      this.addHudText(205, 0, 8, this.assets.colorRGBA(6), 'wave');
      this.addHudText(264, 0, 8, this.assets.colorRGBA(6), 'hi-score');
      this.addHudText(104, 6, 8, this.assets.colorRGBA(15), String(game.score));
      this.addHudText(218, 6, 8, this.assets.colorRGBA(15), String(game.wave + 1));
      this.addHudText(262, 6, 8, this.assets.colorRGBA(15), String(game.highScore));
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
      this.addRect(0, 63.3, 64, 0.7, [0.22, 0.74, 0.98, 0.65]);
      this.addRect(63.3, 0, 0.7, 64, [0.22, 0.74, 0.98, 0.65]);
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

    for (const p of game.particles) {
      if (p.kind !== 'scorePopup') continue;
      const rel = this.worldToCam(p.x, p.y, p.z, camXf, camYf, camZf);
      if (rel[2] > 200 && rel[2] < 5000) {
        const sx = (rel[0] * 256.0) / rel[2] + 160.0;
        const sy = (rel[1] * 256.0) / rel[2] + 86.0;
        this.addHudText(sx, sy, 8.6, [1, 0.96, 0.55, 1], `+${p.value}`);
      }
    }

    if (game.paused) {
      this.addRect(114, 86, 92, 22, [0.02, 0.04, 0.10, 0.80]);
      this.addHudText(134, 92, 8.4, [1, 1, 1, 1], 'PAUSED');
    } else if (game.mode === 4) {
      this.addRect(66, 66, 188, 110, [0.02, 0.04, 0.10, 0.84]);
      this.addHudText(82, 74, 8.2, [1, 1, 1, 1], `Attack Wave ${game.wave} Completed`);
      this.addHudText(88, 98, 8.2, [1.0, 0.30, 0.35, 1], `Infected:   ${game.tallyInfected}`);
      this.addHudText(88, 112, 8.2, [0.25, 0.95, 0.45, 1], `Uninfected: ${game.tallyUninfected}`);
      this.addHudText(88, 132, 8.2, [1.0, 0.90, 0.32, 1], `Bonus:      ${game.tallyBonus}`);
      if (game.tallyRemaining <= 0) this.addHudText(76, 158, 8.2, [1, 1, 1, 1], '<Press SPACE or CLICK>');
    } else if (game.mode === 5 || (game.mode === 3 && game.lives <= 1 && game.modeTimer >= 16)) {
      this.addRect(108, 88, 104, 24, [0.02, 0.04, 0.10, 0.82]);
      this.addHudText(128, 96, 8.4, [1, 0.30, 0.25, 1], 'GAME OVER');
      if (game.mode === 5) this.addHudText(76, 174, 8.2, [1, 1, 1, 1], '<Press SPACE or CLICK>');
    } else if (game.demoMode) {
      if (this.hdMode) {
        this.addRect(94, 184, 132, 13, [0.02, 0.04, 0.10, 0.68]);
        this.addRetinaText(110, 186.5, 7.8, [1.0, 0.92, 0.32, 1.0], 'DEMO - CLICK TO PLAY');
      } else {
        this.addHudText(114, 188, 8.0, this.assets.colorRGBA(7), 'DEMO - CLICK TO PLAY');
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
    gl.enableVertexAttribArray(0);
    gl.vertexAttribPointer(0, 2, gl.FLOAT, false, 32, 0);
    gl.enableVertexAttribArray(1);
    gl.vertexAttribPointer(1, 2, gl.FLOAT, false, 32, 8);
    gl.enableVertexAttribArray(2);
    gl.vertexAttribPointer(2, 4, gl.FLOAT, false, 32, 16);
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
