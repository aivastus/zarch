// Exact 16-bit Q15 fixed-point math, PRNG, and 120Hz interpolation helpers for Virus (Zarch)

export function toI16(v) {
  return (v << 16) >> 16;
}

export function toU16(v) {
  return v & 0xFFFF;
}

export function toI8(v) {
  return (v << 24) >> 24;
}

export function mulQ15(a, b) {
  const prod = Math.imul(toI16(a), toI16(b));
  const hi = toI16(prod >> 16);
  return toI16(hi + hi);
}

export function sin16(angle, assets) {
  return assets.sinLut[(angle & 0xFFFF) >>> 6];
}

export function cos16(angle, assets) {
  return sin16((angle + 0x4000) & 0xFFFF, assets);
}

export class Mat3Fixed {
  constructor(m = [32767, 0, 0, 0, 32767, 0, 0, 0, 32767]) {
    this.m = m;
  }

  static fromPitchYaw(pitch, yaw, assets) {
    const sp = sin16(pitch, assets);
    const cp = cos16(pitch, assets);
    const sy = sin16(yaw, assets);
    const cy = cos16(yaw, assets);
    return new Mat3Fixed([
      mulQ15(cp, cy), toI16(-mulQ15(sp, cy)), sy,
      sp, cp, 0,
      toI16(-mulQ15(cp, sy)), mulQ15(sp, sy), cy,
    ]);
  }

  col0High() {
    return { x: toI8(this.m[0] >> 8), y: toI8(this.m[3] >> 8), z: toI8(this.m[6] >> 8) };
  }

  col1High() {
    return { x: toI8(this.m[1] >> 8), y: toI8(this.m[4] >> 8), z: toI8(this.m[7] >> 8) };
  }

  // Column-major 3x3 float array (matching WebGL / GLSL mat3)
  toFloat3x3() {
    const s = 1.0 / 32768.0;
    const m = this.m;
    return [
      m[0] * s, m[3] * s, m[6] * s,
      m[1] * s, m[4] * s, m[7] * s,
      m[2] * s, m[5] * s, m[8] * s,
    ];
  }

  static fromPitchYawFloat(pitchRad, yawRad) {
    const sp = Math.sin(pitchRad), cp = Math.cos(pitchRad);
    const sy = Math.sin(yawRad), cy = Math.cos(yawRad);
    return [
      cp * cy, sp, -cp * sy,
      -sp * cy, cp, sp * sy,
      sy, 0, cy,
    ];
  }
}

export class VirusPrng {
  constructor(s0 = 0x1234ABDF, s1 = 0x5678E7F2) {
    this.s0 = s0 >>> 0;
    this.s1 = s1 >>> 0;
  }

  reset() {
    this.s0 = 0x1234ABDF;
    this.s1 = 0x5678E7F2;
  }

  nextWord() {
    const d0 = this.s0;
    const d1 = this.s1;
    this.s0 = (d0 + d1) >>> 0;
    const swapped = ((d0 >>> 16) | ((d0 << 16) >>> 0)) >>> 0;
    this.s1 = swapped;
    return toI16(swapped & 0xFFFF);
  }

  nextU16() {
    return this.nextWord() & 0xFFFF;
  }
}

export function mouseToPitchYaw(mx, my, assets) {
  let d0 = toI16((mx - 128) << 8);
  let d1 = toI16((my - 128) << 8);
  let d2 = 0;
  if (d0 < 0) { d2 ^= 0x6000; d0 = toI16(-d0); }
  if (d1 < 0) { d2 ^= 0xE000; d1 = toI16(-d1); }

  const ax = d0 & 0xFFFF;
  const ay = d1 & 0xFFFF;
  let angle = 0;
  if (ax === ay) {
    angle = 0x2000;
  } else {
    let maj = ax, minv = ay;
    if (maj < minv) {
      d2 ^= 0x2000;
      const tmp = maj; maj = minv; minv = tmp;
    }
    if (maj !== 0) {
      const ratio = Math.min(0xFFFF, Math.floor((minv * 65536) / maj));
      const idx = (ratio >>> 9) & 0x7F;
      angle = assets.atanLut[idx];
    }
  }
  if ((d2 & 0x2000) !== 0) {
    d2 = (d2 + 0x2000) & 0xFFFF;
    angle = (-angle) & 0xFFFF;
  }
  const yaw = (angle + d2) & 0xFFFF;
  const r2 = ax * ax + ay * ay;
  const sqrtIdx = (Math.floor(r2 / 65536) >>> 5) & 0x7FF;
  let pitch = assets.sqrtLut[sqrtIdx];
  if (pitch >= 0x4000) pitch = 0x3FFF;
  pitch = (pitch << 1) & 0xFFFF;
  return { pitch, yaw };
}

export function manhattanDist(x0, y0, z0, x1, y1, z1) {
  const dx = Math.abs(toI16(x0 - x1));
  const dy = Math.abs(toI16(y0 - y1));
  const dz = Math.abs(toI16(z0 - z1));
  const s = dx + dy + dz;
  return s >= 0x7FFF ? 0x7FFF : s;
}

export function lerpWrap16(a, b, t) {
  const diff = toI16((b & 0xFFFF) - (a & 0xFFFF));
  return a + diff * t;
}

export function lerpAngleRad(a, b, t) {
  const diff = toI16((b & 0xFFFF) - (a & 0xFFFF));
  return (a + diff * t) * ((Math.PI * 2.0) / 65536.0);
}
