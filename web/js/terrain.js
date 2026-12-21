// Exact 8-wave Fourier procedural terrain, scenery, radar towers & virus infection for Virus (Zarch)
import { sin16, toI16, toU16 } from './math.js';

export const SEA_LEVEL = 0x0560;
export const SHORE_LEVEL = 0x0510;
export const LAUNCHPAD_Y = 0x0420;

export class VirusTerrain {
  constructor(assets) {
    this.assets = assets;
    this.worldId = -1;
    this.heightMap = new Uint8Array(256 * 256);
    this.tileMap = new Uint8Array(256 * 256);
    this.radarMap = new Uint8Array(64 * 64);
    this.mutatedTargets = [null, null, null, null];
  }

  get padLimit() {
    return this.worldId === 0 ? 0x0900 : 0x0A00;
  }

  get currentMutatedTarget() {
    return this.mutatedTargets[0];
  }

  launchpadColor(wx, wz) {
    const tx = (wx >>> 8) & 0x0F;
    const tz = (wz >>> 8) & 0x0F;
    const idx = Math.min(tz * 8 + tx, this.assets.launchpadMap.length - 1);
    return this.assets.launchpadMap[idx];
  }

  sampleExact(wx, wz) {
    wx &= 0xFFFF;
    wz &= 0xFFFF;
    const lim = this.padLimit;
    if (wx < lim && wz < lim) {
      return { height: LAUNCHPAD_Y, color: this.launchpadColor(wx, wz) };
    }
    const a = this.assets;
    const x = wx, z = wz;
    const x2 = (x << 1) & 0xFFFF, z2 = (z << 1) & 0xFFFF;
    const x4 = (x2 << 1) & 0xFFFF, z4 = (z2 << 1) & 0xFFFF;
    const x11 = ((x4 << 1) + x + x2) & 0xFFFF;

    let sum = 0;
    sum += sin16(x - z2, a);
    sum += sin16(x2 + z + x, a);
    sum += sin16(z2 - x2 + z, a);
    sum += sin16(x4 - z4 - z, a) >> 1;
    sum += sin16(z2 - x4 - x, a) >> 1;
    sum += sin16(x4 + x2 + z4 + z, a) >> 1;
    sum += sin16(x11 - z4 - z2 - z, a) >> 2;
    sum += sin16((z4 << 1) + x11 + z2 + z, a) >> 2;

    const sum16 = toI16(sum);
    let h;
    if (this.worldId === 0) {
      h = toI16(-(sum16 >> 7) + 0x0520);
    } else if (this.worldId === 1) {
      h = toI16((sum16 >> 6) + 0x0700);
    } else {
      let v = toI16(-(sum16 >> 6));
      if (v >= 0) v = toI16(-v);
      h = toI16(v + 0x0600);
    }

    if (h <= SHORE_LEVEL) return { height: h, color: 9 };
    if (h > SEA_LEVEL) return { height: SEA_LEVEL, color: 8 };
    return { height: h, color: 7 };
  }

  sampleBathymetry(wx, wz) {
    wx &= 0xFFFF;
    wz &= 0xFFFF;
    const lim = this.padLimit;
    if (wx < lim && wz < lim) return LAUNCHPAD_Y;
    const a = this.assets;
    const x = wx, z = wz;
    const x2 = (x << 1) & 0xFFFF, z2 = (z << 1) & 0xFFFF;
    const x4 = (x2 << 1) & 0xFFFF, z4 = (z2 << 1) & 0xFFFF;
    const x11 = ((x4 << 1) + x + x2) & 0xFFFF;

    let sum = 0;
    sum += sin16(x - z2, a);
    sum += sin16(x2 + z + x, a);
    sum += sin16(z2 - x2 + z, a);
    sum += sin16(x4 - z4 - z, a) >> 1;
    sum += sin16(z2 - x4 - x, a) >> 1;
    sum += sin16(x4 + x2 + z4 + z, a) >> 1;
    sum += sin16(x11 - z4 - z2 - z, a) >> 2;
    sum += sin16((z4 << 1) + x11 + z2 + z, a) >> 2;

    const sum16 = toI16(sum);
    if (this.worldId === 0) return toI16(-(sum16 >> 7) + 0x0520);
    if (this.worldId === 1) return toI16((sum16 >> 6) + 0x0700);
    let v = toI16(-(sum16 >> 6));
    if (v >= 0) v = toI16(-v);
    return toI16(v + 0x0600);
  }

  sampleCached(wx, wz) {
    wx &= 0xFFFF;
    wz &= 0xFFFF;
    const lim = this.padLimit;
    if (wx < lim && wz < lim) {
      return { height: LAUNCHPAD_Y, color: this.launchpadColor(wx, wz) };
    }
    const tx = wx >>> 8;
    const tz = wz >>> 8;
    const b = this.heightMap[tz * 256 + tx];
    const h = toI16(((b << 3) + 0xFD68) & 0xFFFF);
    if (h <= SHORE_LEVEL) {
      const band = (((h & 0xFFFF) >>> 3) & 3) + 9;
      return { height: h, color: band };
    }
    if (h >= SEA_LEVEL) return { height: h, color: 8 };
    return { height: h, color: 7 };
  }

  tileIndexAt(wx, wz) {
    const tx = ((wx + 0x80) >>> 8) & 255;
    const tz = ((wz + 0x80) >>> 8) & 255;
    return tz * 256 + tx;
  }

  static worldToRadar(wx, wz) {
    const rx = ((wx + 0x8000) >>> 10) & 63;
    const ry = ((-(wz + 0x8000)) >>> 10) & 63;
    return { x: rx, y: ry };
  }

  generate(newWorld, prng) {
    const changed = this.worldId !== newWorld;
    this.worldId = newWorld;
    if (changed) {
      for (let tz = 0; tz < 256; tz++) {
        for (let tx = 0; tx < 256; tx++) {
          const s = this.sampleExact(tx << 8, tz << 8);
          const q = (toU16(s.height - 0xFD61)) >>> 3;
          this.heightMap[tz * 256 + tx] = q & 0xFF;
        }
      }
    }

    this.tileMap.fill(0);
    this.mutatedTargets = [null, null, null, null];

    const placements = [
      [0x120, 4], [0x080, 1], [0x100, 5], [0x300, 6], [0x180, 3],
      [0x100, 2], [0x070, 7], [0x060, 8], [0x050, 9],
    ];
    for (const [cnt, kind] of placements) {
      for (let k = 0; k <= cnt; k++) {
        const r = prng.nextU16();
        const tx = r & 0xFF;
        const tz = r >>> 8;
        const s = this.sampleCached(tx << 8, tz << 8);
        if (s.height <= SHORE_LEVEL && s.height !== LAUNCHPAD_Y) {
          const idx = tz * 256 + tx;
          this.tileMap[idx] = (this.tileMap[idx] & 0xE0) | kind;
        }
      }
    }

    // Optional water beast
    const wr = prng.nextU16();
    const wtx = wr & 0xFF;
    const wtz = wr >>> 8;
    if (this.sampleExact(wtx << 8, wtz << 8).color === 8) {
      this.tileMap[wtz * 256 + wtx] = 0x0C;
    }

    // Launchpad beacons
    this.tileMap[0x0107] = 0x0A;
    this.tileMap[0x0307] = 0x0A;
    this.tileMap[0x0507] = 0x0A;

    // 8x8 grid of 64 radar towers
    for (let rz = 0x06; rz < 256; rz += 0x20) {
      for (let rx = 0x06; rx < 256; rx += 0x20) {
        this.tileMap[rz * 256 + rx] = 0x0B;
      }
    }

    // 64x64 relief-shaded radar map
    let prevH = 0;
    for (let wz = 0; wz < 0x10000; wz += 0x0400) {
      for (let wx = 0; wx < 0x10000; wx += 0x0400) {
        const s = this.sampleCached(wx, wz);
        const rc = VirusTerrain.worldToRadar(wx, wz);
        let col = 6;
        if (s.color === 8) col = 8;
        else if (s.color === 7 || (s.color >= 9 && s.color <= 12)) {
          col = s.height < prevH ? 10 : 9;
        }
        this.radarMap[rc.y * 64 + rc.x] = col;
        prevH = s.height;
      }
    }
  }

  infectAt(wx, wz) {
    wx &= 0xFFFF;
    wz &= 0xFFFF;
    const gx = ((wx & 0xFF00) + 0x0100) & 0xFFFF;
    const gz = ((wz & 0xFF00) + 0x0100) & 0xFFFF;
    const s = this.sampleCached(gx, gz);
    if (s.height > SHORE_LEVEL || s.height === LAUNCHPAD_Y) return;

    const rc = VirusTerrain.worldToRadar(wx, wz);
    if (this.radarMap[rc.y * 64 + rc.x] !== 0) {
      this.radarMap[rc.y * 64 + rc.x] = 12;
    }

    const idx = this.tileIndexAt(wx, wz);
    this.tileMap[idx] |= 0x20;
    const obj = this.tileMap[idx] & 0x1F;
    if (obj >= 1 && obj < 4) {
      const pos = [toI16(wx), toI16(s.height - 0x00B8), toI16(wz)];
      const empty = this.mutatedTargets.indexOf(null);
      if (empty !== -1) this.mutatedTargets[empty] = pos;
      else this.mutatedTargets[3] = pos;
    }
  }

  blackoutRadarSector(wx, wz) {
    let bx = (((wx + 0x1000) & 0xE000) - 0x1000) & 0xFFFF;
    let bz = (((wz + 0x1000) & 0xE000) - 0x0A00) & 0xFFFF;
    for (let j = 0; j < 8; j++) {
      for (let i = 0; i < 8; i++) {
        const rc = VirusTerrain.worldToRadar(bx, bz);
        this.radarMap[rc.y * 64 + rc.x] = 0;
        bx = (bx + 0x0400) & 0xFFFF;
      }
      bx = (bx - 0x2000) & 0xFFFF;
      bz = (bz + 0x0400) & 0xFFFF;
    }
  }

  updateMutatedQueue() {
    const t0 = this.mutatedTargets[0];
    if (!t0) {
      if (this.mutatedTargets[1] || this.mutatedTargets[2] || this.mutatedTargets[3]) {
        this.mutatedTargets[0] = this.mutatedTargets[1];
        this.mutatedTargets[1] = this.mutatedTargets[2];
        this.mutatedTargets[2] = this.mutatedTargets[3];
        this.mutatedTargets[3] = null;
      }
      return;
    }
    const tb = this.tileMap[this.tileIndexAt(t0[0] & 0xFFFF, t0[2] & 0xFFFF)];
    const obj = tb & 0x1F;
    if (obj === 0 || (obj & 0x10) !== 0) {
      this.mutatedTargets[0] = this.mutatedTargets[1];
      this.mutatedTargets[1] = this.mutatedTargets[2];
      this.mutatedTargets[2] = this.mutatedTargets[3];
      this.mutatedTargets[3] = null;
    }
  }

  countInfectedTiles() {
    let c = 0;
    const tm = this.tileMap;
    for (let i = 0; i < tm.length; i++) if ((tm[i] & 0x20) !== 0) c++;
    return c;
  }

  get totalLandEstimate() {
    if (this.worldId === 0) return 0x9000;
    if (this.worldId === 1) return 0x64BA;
    return 0xCB89;
  }
}
