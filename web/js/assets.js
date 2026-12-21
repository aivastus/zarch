// Clean-room Virus (Zarch, 1988) Asset Loader for WebGL2 / WebAudio
// Decodes the 13 deterministic .bin files extracted from Virus.adf (from bundled gzip base64 or ./assets/)

export const ModelId = Object.freeze({
  debris: 0, miniDrone: 1, lander: 2, waterBeast: 3, pest: 4,
  mutant: 5, superMutant: 6, seederFly: 7, seederLand: 8, bomber: 9,
  virusBomb: 10, fighter: 11, fighterDmg: 12, radarDish: 13, radarBase: 14,
  attractor: 15, missile: 16, mothership: 17, fishR0: 18, fishR1: 19,
  fishL0: 20, fishL1: 21,
});

const ASSET_FILES = [
  'title_screen.bin', 'palettes.bin', 'sin_lut.bin', 'atan_lut.bin',
  'sqrt_lut.bin', 'font.bin', 'launchpad_map.bin', 'virus_colors.bin',
  'models.bin', 'scenery_table.bin', 'audio_waves.bin', 'audio_sfx.bin',
  'waves.bin',
];

async function gunzipBase64(b64) {
  const binStr = atob(b64);
  const bytes = new Uint8Array(binStr.length);
  for (let i = 0; i < binStr.length; i++) bytes[i] = binStr.charCodeAt(i);
  if (typeof DecompressionStream !== 'undefined') {
    const ds = new DecompressionStream('gzip');
    const stream = new Blob([bytes]).stream().pipeThrough(ds);
    const ab = await new Response(stream).arrayBuffer();
    return new Uint8Array(ab);
  }
  return bytes;
}

export class VirusAssets {
  constructor(map) {
    const get = (name) => {
      const b = map[name];
      if (!b) throw new Error(`Missing asset: ${name}`);
      return b;
    };
    const u16 = (d, o) => d[o] | (d[o + 1] << 8);
    const i16 = (d, o) => {
      const v = u16(d, o);
      return v >= 0x8000 ? v - 0x10000 : v;
    };
    const u32 = (d, o) => (d[o] | (d[o + 1] << 8) | (d[o + 2] << 16) | (d[o + 3] << 24)) >>> 0;

    // 1. Title screen (320x200 4bpp)
    this.titleScreen = get('title_screen.bin');

    // 2. Palettes (18 x 16 RGB444 -> float RGBA & packed ABGR U32)
    const palBytes = get('palettes.bin');
    this.palettes = [];
    this.palettesU32 = [];
    for (let p = 0; p < 18; p++) {
      const pf = [];
      const pu = new Uint32Array(16);
      for (let c = 0; c < 16; c++) {
        const rgb = u16(palBytes, (p * 16 + c) * 2);
        const r4 = (rgb >> 8) & 0xF;
        const g4 = (rgb >> 4) & 0xF;
        const b4 = rgb & 0xF;
        const r8 = (r4 << 4) | r4;
        const g8 = (g4 << 4) | g4;
        const b8 = (b4 << 4) | b4;
        pf.push([r8 / 255, g8 / 255, b8 / 255, 1.0]);
        pu[c] = (0xFF000000 | (b8 << 16) | (g8 << 8) | r8) >>> 0;
      }
      this.palettes.push(pf);
      this.palettesU32.push(pu);
    }

    // 3. Trig & Sqrt LUTs
    const sinB = get('sin_lut.bin');
    this.sinLut = new Int16Array(1024);
    for (let i = 0; i < 1024; i++) this.sinLut[i] = i16(sinB, i * 2);

    const atanB = get('atan_lut.bin');
    this.atanLut = new Uint16Array(128);
    for (let i = 0; i < 128; i++) this.atanLut[i] = u16(atanB, i * 2);

    const sqrtB = get('sqrt_lut.bin');
    this.sqrtLut = new Uint16Array(2048);
    for (let i = 0; i < 2048; i++) this.sqrtLut[i] = u16(sqrtB, i * 2);

    // 4. Font, launchpad, virus colors, scenery table
    this.font = get('font.bin');
    this.launchpadMap = get('launchpad_map.bin');
    const vcData = get('virus_colors.bin');
    this.virusColors = new Uint8Array(8);
    for (let i = 0; i < 8; i++) this.virusColors[i] = u16(vcData, i * 2) & 0xFF;
    this.sceneryTable = get('scenery_table.bin');

    // 5. All 43 3D Models
    const mData = get('models.bin');
    const nModels = u16(mData, 0);
    this.models = [];
    for (let m = 0; m < nModels; m++) {
      const off = u32(mData, 4 + m * 4);
      const flags = u16(mData, off);
      const nv = u16(mData, off + 2);
      const nf = u16(mData, off + 4);
      let cursor = off + 8;
      const vertices = [];
      for (let v = 0; v < nv; v++) {
        vertices.push([i16(mData, cursor), i16(mData, cursor + 2), i16(mData, cursor + 4)]);
        cursor += 6;
      }
      const faces = [];
      for (let f = 0; f < nf; f++) {
        faces.push({
          nx: i16(mData, cursor),
          ny: i16(mData, cursor + 2),
          nz: i16(mData, cursor + 4),
          v0: mData[cursor + 6],
          v1: mData[cursor + 7],
          v2: mData[cursor + 8],
          color: mData[cursor + 9],
        });
        cursor += 10;
      }
      this.models.push({
        flags,
        hasRotation: (flags & 0x0100) !== 0,
        castsShadow: (flags & 0x0200) !== 0,
        vertices,
        faces,
      });
    }

    // 6. Paula PCM Audio Waves (9 raw 8-bit signed PCM)
    const awData = get('audio_waves.bin');
    const nWaves = u32(awData, 0);
    const pcmBase = 4 + nWaves * 8;
    this.audioWaves = [];
    for (let w = 0; w < nWaves; w++) {
      const wOff = u32(awData, 4 + w * 8);
      const wLen = u32(awData, 8 + w * 8);
      const pcm = new Int8Array(wLen);
      for (let k = 0; k < wLen; k++) {
        const b = awData[pcmBase + wOff + k];
        pcm[k] = b >= 128 ? b - 256 : b;
      }
      this.audioWaves.push(pcm);
    }

    // 7. 56 SFX Descriptors
    const sfxData = get('audio_sfx.bin');
    this.audioSfx = [];
    for (let s = 0; s < 56; s++) {
      const b = s * 18;
      this.audioSfx.push({
        duration: u16(sfxData, b),
        sfxId: i16(sfxData, b + 2),
        priority: i16(sfxData, b + 4),
        nextSfx: u16(sfxData, b + 6),
        volFixed: i16(sfxData, b + 8),
        volDelta: i16(sfxData, b + 10),
        waveOff: u16(sfxData, b + 12),
        perFixed: u16(sfxData, b + 14),
        perDelta: i16(sfxData, b + 16),
      });
    }

    // 8. 16 Attack Waves
    const wData = get('waves.bin');
    const nAttackWaves = u16(wData, 0);
    this.waves = [];
    for (let wi = 0; wi < nAttackWaves; wi++) {
      const off = u16(wData, 2 + wi * 2);
      const gCount = u16(wData, off);
      const groups = [];
      for (let gi = 0; gi < gCount; gi++) {
        const b = off + 2 + gi * 10;
        groups.push({
          count: u16(wData, b),
          delayStart: i16(wData, b + 2),
          delayStep: i16(wData, b + 4),
          velShift: u16(wData, b + 6),
          enemyKind: u16(wData, b + 8) & 0xFF,
        });
      }
      this.waves.push(groups);
    }
  }

  colorRGBA(index, paletteIndex = 0) {
    const pal = this.palettes[paletteIndex];
    if (index < 16) return pal[index];
    const c0 = pal[index & 7];
    const c1 = pal[(index & 7) | 8];
    return [(c0[0] + c1[0]) * 0.5, (c0[1] + c1[1]) * 0.5, (c0[2] + c1[2]) * 0.5, 1.0];
  }

  static async load() {
    const map = {};
    if (typeof window !== 'undefined' && window.__VIRUS_ASSETS_GZ__) {
      const entries = Object.entries(window.__VIRUS_ASSETS_GZ__);
      const decoded = await Promise.all(entries.map(async ([k, b64]) => [k, await gunzipBase64(b64)]));
      for (const [k, bytes] of decoded) map[k] = bytes;
      return new VirusAssets(map);
    }
    if (typeof window !== 'undefined' && window.__VIRUS_ASSETS__) {
      for (const [k, b64] of Object.entries(window.__VIRUS_ASSETS__)) {
        const binStr = atob(b64);
        const bytes = new Uint8Array(binStr.length);
        for (let i = 0; i < binStr.length; i++) bytes[i] = binStr.charCodeAt(i);
        map[k] = bytes;
      }
      return new VirusAssets(map);
    }
    const base = './assets/';
    await Promise.all(ASSET_FILES.map(async (f) => {
      const res = await fetch(base + f);
      if (!res.ok) throw new Error(`Failed to fetch ${base + f}: ${res.status}`);
      map[f] = new Uint8Array(await res.arrayBuffer());
    }));
    return new VirusAssets(map);
  }
}
