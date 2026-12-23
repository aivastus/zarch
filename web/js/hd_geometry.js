// 2026 HD High-Polygon GPU Geometry Builder for WebGL2:
// - ~68,000-triangle multi-LOD C2 B-Spline terrain grid (6x6 ultra-fine foreground core)
// - Bespoke procedural 2026 foliage (wind-swaying conifers, curved tropical palms, fern rosettes),
//   twilight-lit cottages & lantern gazebo with deep anchored stone foundations, retro-futuristic
//   launchpad rockets & parabolic radar dish + 16x PN-subdivided craft/alien models
// - 64x64 supersampled Virus-authentic chamfered font atlas reconstructed directly from 1988 font.bin
import { ModelId } from './assets.js';

function v3Sub(a, b) { return [a[0] - b[0], a[1] - b[1], a[2] - b[2]]; }
function v3Add(a, b) { return [a[0] + b[0], a[1] + b[1], a[2] + b[2]]; }
function v3Scale(a, s) { return [a[0] * s, a[1] * s, a[2] * s]; }
function v3Mix(a, b, t) { return [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t]; }
function v3Dot(a, b) { return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]; }
function v3Cross(a, b) {
  return [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]];
}
function v3Len(a) { return Math.hypot(a[0], a[1], a[2]); }
function v3Norm(a) {
  const l = v3Len(a);
  return l > 0.0005 ? [a[0] / l, a[1] / l, a[2] / l] : [0, -1, 0];
}
function clamp(v, lo, hi) { return v < lo ? lo : (v > hi ? hi : v); }

export function buildTerrainGrid(gl) {
  const floats = [];
  const emitTri = (x0, z0, x1, z1, x2, z2, step) => {
    floats.push(
      x0, z0, step, 0,
      x1, z1, step, 0,
      x2, z2, step, 0,
    );
  };

  // Strictly nested power-of-2 LOD rings (8 -> 4 -> 2 -> 1) so every interior seam is exactly 2:1
  const lodDiv = (dx, dz) => {
    if (dx < -40 || dx >= 40 || dz < -14 || dz >= 44) return 0;
    if (dx >= -8 && dx < 8 && dz >= -10 && dz < 11) return 8;
    if (dx >= -15 && dx < 15 && dz >= -14 && dz < 18) return 4;
    if (dx >= -26 && dx < 26 && dz >= -14 && dz < 32) return 2;
    return 1;
  };

  for (let dz = -14; dz < 44; dz++) {
    for (let dx = -40; dx < 40; dx++) {
      const div = lodDiv(dx, dz);
      const step = 1.0 / div;
      if (div === 1) {
        emitTri(dx, dz, dx + 1, dz, dx, dz + 1, step);
        emitTri(dx + 1, dz, dx + 1, dz + 1, dx, dz + 1, step);
        continue;
      }
      // 2:1 edge-stitched 2x2 sub-blocks: mathematically watertight with ZERO T-junction cracks!
      const coarseB = lodDiv(dx, dz - 1) > 0 && lodDiv(dx, dz - 1) < div;
      const coarseT = lodDiv(dx, dz + 1) > 0 && lodDiv(dx, dz + 1) < div;
      const coarseL = lodDiv(dx - 1, dz) > 0 && lodDiv(dx - 1, dz) < div;
      const coarseR = lodDiv(dx + 1, dz) > 0 && lodDiv(dx + 1, dz) < div;

      for (let bz = 0; bz < div; bz += 2) {
        for (let bx = 0; bx < div; bx += 2) {
          const x0 = dx + bx * step, x1 = x0 + step, x2 = x0 + 2 * step;
          const z0 = dz + bz * step, z1 = z0 + step, z2 = z0 + 2 * step;
          // Bottom edge (z0)
          if (bz === 0 && coarseB) {
            emitTri(x0, z0, x2, z0, x1, z1, step);
          } else {
            emitTri(x0, z0, x1, z0, x1, z1, step);
            emitTri(x1, z0, x2, z0, x1, z1, step);
          }
          // Right edge (x2)
          if (bx + 2 === div && coarseR) {
            emitTri(x2, z0, x2, z2, x1, z1, step);
          } else {
            emitTri(x2, z0, x2, z1, x1, z1, step);
            emitTri(x2, z1, x2, z2, x1, z1, step);
          }
          // Top edge (z2)
          if (bz + 2 === div && coarseT) {
            emitTri(x2, z2, x0, z2, x1, z1, step);
          } else {
            emitTri(x2, z2, x1, z2, x1, z1, step);
            emitTri(x1, z2, x0, z2, x1, z1, step);
          }
          // Left edge (x0)
          if (bx === 0 && coarseL) {
            emitTri(x0, z2, x0, z0, x1, z1, step);
          } else {
            emitTri(x0, z2, x0, z1, x1, z1, step);
            emitTri(x0, z1, x0, z0, x1, z1, step);
          }
        }
      }
    }
  }

  const data = new Float32Array(floats);
  const vbo = gl.createBuffer();
  gl.bindBuffer(gl.ARRAY_BUFFER, vbo);
  gl.bufferData(gl.ARRAY_BUFFER, data, gl.STATIC_DRAW);
  return { vbo, vertexCount: data.length / 4 };
}

function buildProceduralSceneryMesh(modelIdx) {
  const verts = [];

  const pushTri = (p0, n0, ao0, w0, p1, n1, ao1, w1, p2, n2, ao2, w2, col, met, rough, emis) => {
    const nn0 = v3Norm(n0), nn1 = v3Norm(n1), nn2 = v3Norm(n2);
    verts.push(
      p0[0], p0[1], p0[2], nn0[0], nn0[1], nn0[2], col[0], col[1], col[2], ao0, met, rough, emis, w0,
      p1[0], p1[1], p1[2], nn1[0], nn1[1], nn1[2], col[0], col[1], col[2], ao1, met, rough, emis, w1,
      p2[0], p2[1], p2[2], nn2[0], nn2[1], nn2[2], col[0], col[1], col[2], ao2, met, rough, emis, w2,
    );
  };

  const pushFlatTri = (p0, p1, p2, col, ao = 0.90, met = 0.08, rough = 0.72, emis = 0.0, w0 = 0, w1 = 0, w2 = 0, outwardHint = null) => {
    let n = v3Norm(v3Cross(v3Sub(p1, p0), v3Sub(p2, p0)));
    if (outwardHint && v3Dot(n, outwardHint) < 0) n = [-n[0], -n[1], -n[2]];
    pushTri(p0, n, ao, w0, p1, n, ao, w1, p2, n, ao, w2, col, met, rough, emis);
  };

  const pushQuad = (p0, p1, p2, p3, col, ao = 0.90, met = 0.08, rough = 0.72, emis = 0.0, w0 = 0, w1 = 0, w2 = 0, w3 = 0, outwardHint = null) => {
    pushFlatTri(p0, p1, p2, col, ao, met, rough, emis, w0, w1, w2, outwardHint);
    pushFlatTri(p0, p2, p3, col, ao, met, rough, emis, w0, w2, w3, outwardHint);
  };

  const pushFrustum = ({
    yBot, yTop, rBot, rTop, sides,
    centerBot = [0, 0], centerTop = [0, 0],
    colBot, colTop, aoBot = 0.70, aoTop = 0.95,
    wBot = 0, wTop = 0, met = 0.05, rough = 0.78, emis = 0,
    capTop = false, capBot = false,
  }) => {
    const dy = Math.abs(yTop - yBot);
    const dr = rBot - rTop;
    const colMid = v3Mix(colBot, colTop, 0.5);
    for (let i = 0; i < sides; i++) {
      const a0 = (i * 2.0 * Math.PI) / sides;
      const a1 = ((i + 1) * 2.0 * Math.PI) / sides;
      const c0 = Math.cos(a0), s0 = Math.sin(a0);
      const c1 = Math.cos(a1), s1 = Math.sin(a1);
      const b0 = [centerBot[0] + c0 * rBot, yBot, centerBot[1] + s0 * rBot];
      const b1 = [centerBot[0] + c1 * rBot, yBot, centerBot[1] + s1 * rBot];
      const t0 = [centerTop[0] + c0 * rTop, yTop, centerTop[1] + s0 * rTop];
      const t1 = [centerTop[0] + c1 * rTop, yTop, centerTop[1] + s1 * rTop];
      const n0 = v3Norm([c0 * dy, -dr, s0 * dy]);
      const n1 = v3Norm([c1 * dy, -dr, s1 * dy]);
      pushTri(b0, n0, aoBot, wBot, b1, n1, aoBot, wBot, t1, n1, aoTop, wTop, colMid, met, rough, emis);
      pushTri(b0, n0, aoBot, wBot, t1, n1, aoTop, wTop, t0, n0, aoTop, wTop, colMid, met, rough, emis);
      if (capTop && rTop > 0.5) {
        const tc = [centerTop[0], yTop, centerTop[1]];
        pushTri(tc, [0, -1, 0], aoTop, wTop, t0, [0, -1, 0], aoTop, wTop, t1, [0, -1, 0], aoTop, wTop, colTop, met, rough, emis);
      }
      if (capBot && rBot > 0.5) {
        const bc = [centerBot[0], yBot, centerBot[1]];
        pushTri(bc, [0, 1, 0], aoBot, wBot, b1, [0, 1, 0], aoBot, wBot, b0, [0, 1, 0], aoBot, wBot, colBot, met, rough, emis);
      }
    }
  };

  const pushBox = (x0, x1, y0, y1, z0, z1, col, ao = 0.88, met = 0.08, rough = 0.70, emis = 0) => {
    const p000 = [x0, y1, z0], p100 = [x1, y1, z0], p101 = [x1, y1, z1], p001 = [x0, y1, z1];
    const p010 = [x0, y0, z0], p110 = [x1, y0, z0], p111 = [x1, y0, z1], p011 = [x0, y0, z1];
    pushQuad(p000, p100, p110, p010, col, ao, met, rough, emis, 0, 0, 0, 0, [0, 0, -1]);
    pushQuad(p101, p001, p011, p111, col, ao, met, rough, emis, 0, 0, 0, 0, [0, 0, 1]);
    pushQuad(p001, p000, p010, p011, col, ao, met, rough, emis, 0, 0, 0, 0, [-1, 0, 0]);
    pushQuad(p100, p101, p111, p110, col, ao, met, rough, emis, 0, 0, 0, 0, [1, 0, 0]);
    pushQuad(p010, p110, p111, p011, col, Math.min(1.0, ao + 0.08), met, rough, emis, 0, 0, 0, 0, [0, -1, 0]);
  };

  const buildConifer = (height, maxR, baseCol, tipCol, trunkCol, infected) => {
    pushFrustum({
      yBot: 44, yTop: -height * 0.36, rBot: maxR * 0.24, rTop: maxR * 0.11, sides: 8,
      colBot: v3Scale(trunkCol, 0.65), colTop: trunkCol, aoBot: 0.52, aoTop: 0.82,
      wBot: 0, wTop: 0.12, met: 0.02, rough: 0.88,
    });
    const tiers = 5, sides = 10;
    for (let t = 0; t < tiers; t++) {
      const frac = t / tiers, nextFrac = (t + 1) / tiers;
      const yB = -height * (0.20 + frac * 0.68);
      const yT = (t === tiers - 1) ? -height : -height * (0.20 + nextFrac * 0.76);
      const rB = maxR * (1.0 - frac * 0.74);
      const rT = (t === tiers - 1) ? 0.0 : maxR * (1.0 - nextFrac * 0.82) * 0.42;
      const twist = t * 0.62;
      const colTier = v3Mix(baseCol, tipCol, frac);
      const emis = infected ? (0.18 + 0.42 * frac) : 0.0;
      const wB = Math.pow(Math.max(0, -yB / height), 1.65);
      const wT = Math.pow(Math.max(0, -yT / height), 1.65);
      for (let i = 0; i < sides; i++) {
        const a0 = twist + (i * 2.0 * Math.PI) / sides;
        const a1 = twist + ((i + 1) * 2.0 * Math.PI) / sides;
        const aMid = (a0 + a1) * 0.5;
        const sc0 = (i % 2 === 0) ? 1.08 : 0.86;
        const sc1 = ((i + 1) % 2 === 0) ? 1.08 : 0.86;
        const dip0 = (i % 2 === 0) ? 12.0 : 0.0;
        const dip1 = ((i + 1) % 2 === 0) ? 12.0 : 0.0;
        const b0 = [Math.cos(a0) * rB * sc0, yB + dip0, Math.sin(a0) * rB * sc0];
        const b1 = [Math.cos(a1) * rB * sc1, yB + dip1, Math.sin(a1) * rB * sc1];
        const t0 = [Math.cos(a0) * rT, yT, Math.sin(a0) * rT];
        const t1 = [Math.cos(a1) * rT, yT, Math.sin(a1) * rT];
        const outH = [Math.cos(aMid), -0.45, Math.sin(aMid)];
        const aoB = 0.68 + 0.14 * frac, aoT = 0.90 + 0.10 * frac;
        if (t === tiers - 1) {
          pushFlatTri(b0, b1, [0, yT, 0], v3Scale(colTier, 1.08), aoT, 0.03, 0.78, emis, wB, wB, wT, outH);
        } else {
          pushQuad(b0, b1, t1, t0, colTier, (aoB + aoT) * 0.5, 0.03, 0.78, emis, wB, wB, wT, wT, outH);
        }
        pushFlatTri(b1, b0, [0, yB - 8, 0], v3Scale(colTier, 0.48), 0.55, 0.02, 0.88, 0, wB, wB, wB * 0.8, [0, 1, 0]);
      }
    }
  };

  const buildPalm = (height, frondLen, frondCol, tipCol, trunkCol, infected) => {
    pushFrustum({
      yBot: 48, yTop: 0, rBot: 29, rTop: 26, sides: 7,
      colBot: v3Scale(trunkCol, 0.65), colTop: v3Scale(trunkCol, 0.85),
      aoBot: 0.52, aoTop: 0.62, met: 0.02, rough: 0.88,
    });
    const segs = 7, leanX = height * 0.08, leanZ = height * 0.04;
    let crownC = [0, 0];
    for (let s = 0; s < segs; s++) {
      const f0 = s / segs, f1 = (s + 1) / segs;
      const c0 = [Math.sin(f0 * 1.45) * leanX, Math.sin(f0 * 1.1) * leanZ];
      const c1 = [Math.sin(f1 * 1.45) * leanX, Math.sin(f1 * 1.1) * leanZ];
      const rt = (s % 2 === 0) ? 0.90 : 1.04;
      pushFrustum({
        yBot: -f0 * height * 0.94, yTop: -f1 * height * 0.94,
        rBot: 26 * (1 - f0 * 0.45), rTop: 26 * (1 - f1 * 0.45), sides: 7,
        centerBot: c0, centerTop: c1,
        colBot: v3Scale(trunkCol, rt * 0.85), colTop: v3Scale(trunkCol, rt),
        aoBot: 0.60 + 0.25 * f0, aoTop: 0.60 + 0.25 * f1,
        wBot: Math.pow(f0, 1.7) * 0.72, wTop: Math.pow(f1, 1.7) * 0.72,
        met: 0.02, rough: 0.86,
      });
      crownC = c1;
    }
    const crownY = -height * 0.94;
    const crownPos = [crownC[0], crownY, crownC[1]];
    const podCol = infected ? [1.0, 0.24, 0.14] : [0.36, 0.24, 0.10];
    const podEmis = infected ? 1.15 : 0;
    for (let k = 0; k < 4; k++) {
      const a = k * (Math.PI * 0.5) + 0.35;
      const pc = [crownC[0] + Math.cos(a) * 18, crownC[1] + Math.sin(a) * 18];
      pushFrustum({
        yBot: crownY + 26, yTop: crownY + 4, rBot: 8, rTop: 12, sides: 6,
        centerBot: pc, centerTop: pc, colBot: v3Scale(podCol, 0.8), colTop: podCol,
        aoBot: 0.65, aoTop: 0.85, wBot: 0.72, wTop: 0.72, met: 0.05, rough: 0.65, emis: podEmis,
        capTop: true, capBot: true,
      });
    }
    const frondCount = 9, frondSegs = 4;
    for (let i = 0; i < frondCount; i++) {
      const yaw = (i * 2.0 * Math.PI) / frondCount + (i % 2 === 0 ? 0.12 : -0.08);
      const dir = [Math.cos(yaw), 0, Math.sin(yaw)];
      const side = [-Math.sin(yaw), 0, Math.cos(yaw)];
      const tierLift = (i % 2 === 0) ? 0.42 : 0.18;
      const lenScale = (i % 2 === 0) ? 0.94 : 1.06;
      let prevMid = crownPos, prevL = v3Sub(crownPos, v3Scale(side, 8)), prevR = v3Add(crownPos, v3Scale(side, 8));
      let prevW = 0.74;
      for (let s = 1; s <= frondSegs; s++) {
        const u = s / frondSegs;
        const reach = frondLen * lenScale * u;
        const archY = -height * 0.14 * Math.sin(u * Math.PI * 0.85) * tierLift + height * 0.28 * u * u;
        const halfW = frondLen * 0.17 * Math.sin(u * Math.PI * 0.92) + (s === frondSegs ? 0 : 4);
        const droopSide = 12 * u * u;
        const curMid = [crownPos[0] + dir[0] * reach, crownPos[1] + archY, crownPos[2] + dir[2] * reach];
        const curL = [curMid[0] - side[0] * halfW, curMid[1] + droopSide, curMid[2] - side[2] * halfW];
        const curR = [curMid[0] + side[0] * halfW, curMid[1] + droopSide, curMid[2] + side[2] * halfW];
        const colSeg = v3Mix(frondCol, tipCol, u);
        const emis = infected ? (0.15 + 0.55 * u) : 0;
        const curW = 0.74 + 0.42 * u;
        pushQuad(prevMid, prevL, curL, curMid, colSeg, 0.78 + 0.20 * u, 0.03, 0.68, emis, prevW, prevW, curW, curW, v3Norm([-side[0] * 0.35, -1, -side[2] * 0.35]));
        pushQuad(prevMid, curMid, curR, prevR, v3Scale(colSeg, 0.94), 0.78 + 0.20 * u, 0.03, 0.68, emis, prevW, curW, curW, prevW, v3Norm([side[0] * 0.35, -1, side[2] * 0.35]));
        prevMid = curMid; prevL = curL; prevR = curR; prevW = curW;
      }
    }
  };

  const buildShrub = (radius, height, baseCol, tipCol, infected) => {
    const count = 10;
    for (let i = 0; i < count; i++) {
      const yaw = (i * 2.0 * Math.PI) / count + (i % 3) * 0.14;
      const upper = (i % 2 === 0);
      const dir = [Math.cos(yaw), 0, Math.sin(yaw)];
      const side = [-Math.sin(yaw), 0, Math.cos(yaw)];
      const r = radius * (upper ? 0.76 : 1.05);
      const h = height * (upper ? 1.05 : 0.68);
      const p0L = v3Scale(side, -12), p0R = v3Scale(side, 12);
      const p1L = [dir[0] * r * 0.55 - side[0] * r * 0.22, -h * 0.78, dir[2] * r * 0.55 - side[2] * r * 0.22];
      const p1R = [dir[0] * r * 0.55 + side[0] * r * 0.22, -h * 0.78, dir[2] * r * 0.55 + side[2] * r * 0.22];
      const pTip = [dir[0] * r, -h * (upper ? 0.96 : 0.42), dir[2] * r];
      const upH = v3Norm([dir[0] * 0.25, -1, dir[2] * 0.25]);
      const emis = infected ? 0.50 : 0;
      pushQuad(p0L, p0R, p1R, p1L, baseCol, 0.72, 0.03, 0.76, emis * 0.4, 0, 0, 0.55, 0.55, upH);
      pushFlatTri(p1L, p1R, pTip, tipCol, 0.95, 0.03, 0.72, emis, 0.55, 0.55, 0.95, upH);
    }
  };

  const buildHouse = (halfW, halfD, wallH, roofH) => {
    const stoneCol = [0.34, 0.34, 0.38], wallCol = [0.80, 0.78, 0.73], trimCol = [0.36, 0.24, 0.16];
    const roofCol = [0.72, 0.18, 0.14], ridgeCol = [0.48, 0.14, 0.12], winGlow = [1.0, 0.76, 0.32];
    pushBox(-halfW - 10, halfW + 10, -22, 115, -halfD - 10, halfD + 10, stoneCol, 0.68, 0.05, 0.85);
    pushBox(-halfW, halfW, -wallH, -22, -halfD, halfD, wallCol, 0.88, 0.04, 0.74);
    const ridgeY = -wallH - roofH;
    pushFlatTri([-halfW, -wallH, -halfD], [-halfW, -wallH, halfD], [-halfW, ridgeY, 0], v3Scale(wallCol, 0.94), 0.88, 0.04, 0.76, 0, 0, 0, 0, [-1, 0, 0]);
    pushFlatTri([halfW, -wallH, halfD], [halfW, -wallH, -halfD], [halfW, ridgeY, 0], v3Scale(wallCol, 0.94), 0.88, 0.04, 0.76, 0, 0, 0, 0, [1, 0, 0]);
    const ovX = 18, ovZ = 20, eaveDrop = 12;
    const rFL = [-halfW - ovX, -wallH + eaveDrop, -halfD - ovZ];
    const rFR = [halfW + ovX, -wallH + eaveDrop, -halfD - ovZ];
    const rBL = [-halfW - ovX, -wallH + eaveDrop, halfD + ovZ];
    const rBR = [halfW + ovX, -wallH + eaveDrop, halfD + ovZ];
    const rTL = [-halfW - ovX, ridgeY - 4, 0], rTR = [halfW + ovX, ridgeY - 4, 0];
    pushQuad(rFL, rFR, rTR, rTL, roofCol, 0.94, 0.06, 0.62, 0, 0, 0, 0, 0, [0, -0.7, -0.7]);
    pushQuad(rBR, rBL, rTL, rTR, v3Scale(roofCol, 0.92), 0.94, 0.06, 0.62, 0, 0, 0, 0, 0, [0, -0.7, 0.7]);
    pushBox(-halfW - ovX, halfW + ovX, ridgeY - 12, ridgeY + 2, -9, 9, ridgeCol, 0.95, 0.08, 0.68);
    const chX = halfW * 0.48;
    pushBox(chX - 18, chX + 18, ridgeY - 44, -wallH - roofH * 0.35, -halfD * 0.45 - 16, -halfD * 0.45 + 16, [0.52, 0.24, 0.18], 0.86, 0.04, 0.82);
    pushBox(-22, 22, -96, -22, -halfD - 5, -halfD + 2, trimCol, 0.75, 0.06, 0.78);
    const winY0 = -wallH + 22, winY1 = -wallH + 66;
    const winCols = halfW > 160 ? [-halfW * 0.56, halfW * 0.56] : [-halfW * 0.46, halfW * 0.46];
    for (const wx of winCols) {
      const hw = 20;
      pushBox(wx - hw - 4, wx + hw + 4, winY0 - 4, winY1 + 4, -halfD - 4, -halfD + 1, trimCol, 0.80, 0.05, 0.72);
      pushBox(wx - hw, wx + hw, winY0, winY1, -halfD - 6, -halfD - 2, winGlow, 1.0, 0.15, 0.18, 1.38);
      pushBox(wx - hw - 4, wx + hw + 4, winY0 - 4, winY1 + 4, halfD - 1, halfD + 4, trimCol, 0.80, 0.05, 0.72);
      pushBox(wx - hw, wx + hw, winY0, winY1, halfD + 2, halfD + 6, winGlow, 1.0, 0.15, 0.18, 1.38);
    }
    pushBox(-halfW - 6, -halfW - 2, winY0, winY1, -24, 24, winGlow, 1.0, 0.15, 0.18, 1.32);
    pushBox(halfW + 2, halfW + 6, winY0, winY1, -24, 24, winGlow, 1.0, 0.15, 0.18, 1.32);
  };

  const buildGazebo = () => {
    const stoneCol = [0.56, 0.54, 0.52], pillarCol = [0.90, 0.88, 0.82];
    const goldCol = [0.92, 0.76, 0.18], orangeCol = [0.84, 0.30, 0.12];
    pushFrustum({ yBot: 115, yTop: -24, rBot: 132, rTop: 118, sides: 8, colBot: v3Scale(stoneCol, 0.62), colTop: stoneCol, aoBot: 0.54, aoTop: 0.90, met: 0.05, rough: 0.80, capTop: true });
    for (let i = 0; i < 6; i++) {
      const a = (i * 2.0 * Math.PI) / 6;
      const c = [Math.cos(a) * 96, Math.sin(a) * 96];
      pushFrustum({ yBot: -24, yTop: -158, rBot: 9.5, rTop: 7.5, sides: 6, centerBot: c, centerTop: c, colBot: v3Scale(pillarCol, 0.86), colTop: pillarCol, aoBot: 0.74, aoTop: 0.94, met: 0.10, rough: 0.55 });
    }
    const sides = 8, apex = [0, -258, 0];
    for (let i = 0; i < sides; i++) {
      const a0 = (i * 2.0 * Math.PI) / sides, a1 = ((i + 1) * 2.0 * Math.PI) / sides, aM = (a0 + a1) * 0.5;
      const b0 = [Math.cos(a0) * 134, -154, Math.sin(a0) * 134], b1 = [Math.cos(a1) * 134, -154, Math.sin(a1) * 134];
      const m0 = [Math.cos(a0) * 62, -206, Math.sin(a0) * 62], m1 = [Math.cos(a1) * 62, -206, Math.sin(a1) * 62];
      const col = (i % 2 === 0) ? goldCol : orangeCol;
      const outH = [Math.cos(aM), -0.65, Math.sin(aM)];
      pushQuad(b0, b1, m1, m0, col, 0.92, 0.08, 0.58, 0, 0, 0, 0, 0, outH);
      pushFlatTri(m0, m1, apex, v3Scale(col, 1.06), 0.98, 0.08, 0.55, 0, 0, 0, 0, outH);
    }
    pushFrustum({ yBot: -130, yTop: -154, rBot: 11, rTop: 14, sides: 8, colBot: [1.0, 0.80, 0.36], colTop: [1.0, 0.88, 0.50], aoBot: 1, aoTop: 1, met: 0.10, rough: 0.20, emis: 1.55, capBot: true });
  };

  const buildRocket = () => {
    const hullRed = [0.88, 0.16, 0.16], hullCream = [0.92, 0.90, 0.84], finGold = [0.94, 0.84, 0.18];
    const metalDark = [0.22, 0.24, 0.28], beaconCyan = [0.36, 0.92, 1.0];
    pushFrustum({ yBot: -18, yTop: -68, rBot: 44, rTop: 26, sides: 14, colBot: v3Scale(metalDark, 0.7), colTop: metalDark, aoBot: 0.55, aoTop: 0.78, met: 0.85, rough: 0.28 });
    const profile = [
      [-64, 38, hullRed, 0], [-128, 60, hullRed, 0], [-220, 62, hullRed, 0],
      [-294, 51, hullCream, 0], [-308, 48, beaconCyan, 0.52], [-322, 44, hullCream, 0],
      [-408, 18, hullRed, 0], [-454, 2, hullCream, 0],
    ];
    for (let i = 0; i < profile.length - 1; i++) {
      const a = profile[i], b = profile[i + 1];
      const isRing = a[3] > 0.01;
      pushFrustum({
        yBot: a[0], yTop: b[0], rBot: a[1], rTop: b[1], sides: 16,
        colBot: isRing ? beaconCyan : a[2], colTop: isRing ? beaconCyan : b[2],
        aoBot: 0.78 + 0.03 * i, aoTop: 0.82 + 0.03 * i,
        met: 0.68, rough: 0.24, emis: a[3], capTop: i === profile.length - 2,
      });
    }
    for (let k = 0; k < 4; k++) {
      const a = k * (Math.PI * 0.5) + Math.PI * 0.25;
      const dir = [Math.cos(a), 0, Math.sin(a)];
      const side = [-Math.sin(a) * 6.5, 0, Math.cos(a) * 6.5];
      const pBI = [dir[0] * 32, -68, dir[2] * 32], pBO = [dir[0] * 116, 0, dir[2] * 116];
      const pMO = [dir[0] * 108, -96, dir[2] * 108], pTI = [dir[0] * 56, -238, dir[2] * 56];
      pushQuad(v3Add(pBI, side), v3Add(pBO, side), v3Add(pMO, side), v3Add(pTI, side), finGold, 0.90, 0.58, 0.28, 0, 0, 0, 0, 0, side);
      pushQuad(v3Sub(pBO, side), v3Sub(pBI, side), v3Sub(pTI, side), v3Sub(pMO, side), v3Scale(finGold, 0.92), 0.88, 0.58, 0.28, 0, 0, 0, 0, 0, v3Scale(side, -1));
      pushQuad(v3Sub(pBO, side), v3Add(pBO, side), v3Add(pMO, side), v3Sub(pMO, side), v3Scale(finGold, 1.06), 0.95, 0.65, 0.25, 0, 0, 0, 0, 0, dir);
      pushQuad(v3Sub(pMO, side), v3Add(pMO, side), v3Add(pTI, side), v3Sub(pTI, side), v3Scale(finGold, 1.06), 0.96, 0.65, 0.25, 0, 0, 0, 0, 0, v3Norm([dir[0], -0.7, dir[2]]));
    }
  };

  const buildRadarBase = () => {
    const tealDark = [0.02, 0.44, 0.52], tealBright = [0.08, 0.72, 0.80], steel = [0.36, 0.40, 0.46];
    pushFrustum({ yBot: 96, yTop: -28, rBot: 102, rTop: 80, sides: 8, colBot: v3Scale(steel, 0.60), colTop: steel, aoBot: 0.52, aoTop: 0.82, met: 0.72, rough: 0.36, capTop: true });
    pushFrustum({ yBot: -28, yTop: -190, rBot: 72, rTop: 46, sides: 8, colBot: tealDark, colTop: tealBright, aoBot: 0.74, aoTop: 0.90, met: 0.66, rough: 0.28 });
    pushFrustum({ yBot: -186, yTop: -206, rBot: 54, rTop: 54, sides: 8, colBot: steel, colTop: v3Scale(steel, 1.1), aoBot: 0.84, aoTop: 0.92, met: 0.80, rough: 0.26, capTop: true });
    pushFrustum({ yBot: -206, yTop: -358, rBot: 42, rTop: 24, sides: 8, colBot: v3Scale(tealDark, 1.1), colTop: tealBright, aoBot: 0.84, aoTop: 0.96, met: 0.70, rough: 0.26, capTop: true });
  };

  const buildRadarDish = () => {
    const dishCol = [0.84, 0.87, 0.92], backCol = [0.34, 0.38, 0.44], beaconRed = [1.0, 0.16, 0.14];
    const rings = [[0, -48], [68, -36], [146, -6], [222, 42], [274, 96]];
    const sides = 16;
    for (let ri = 0; ri < rings.length - 1; ri++) {
      const [r0, z0] = rings[ri], [r1, z1] = rings[ri + 1];
      for (let i = 0; i < sides; i++) {
        const a0 = (i * 2.0 * Math.PI) / sides, a1 = ((i + 1) * 2.0 * Math.PI) / sides, aM = (a0 + a1) * 0.5;
        const p00 = [Math.cos(a0) * r0, Math.sin(a0) * r0 * 0.34, z0];
        const p10 = [Math.cos(a1) * r0, Math.sin(a1) * r0 * 0.34, z0];
        const p01 = [Math.cos(a0) * r1, Math.sin(a0) * r1 * 0.34, z1];
        const p11 = [Math.cos(a1) * r1, Math.sin(a1) * r1 * 0.34, z1];
        const fH = v3Norm([-Math.cos(aM) * 0.28, -Math.sin(aM) * 0.12, 1.0]);
        const bH = [-fH[0], -fH[1], -fH[2]];
        if (ri === 0) {
          pushFlatTri(p00, p01, p11, dishCol, 0.94, 0.76, 0.24, 0, 0, 0, 0, fH);
          pushFlatTri([p00[0], p00[1], p00[2] - 10], [p11[0], p11[1], p11[2] - 10], [p01[0], p01[1], p01[2] - 10], backCol, 0.72, 0.70, 0.38, 0, 0, 0, 0, bH);
        } else {
          pushQuad(p00, p10, p11, p01, v3Scale(dishCol, 0.94 + 0.06 * ri / 4), 0.92, 0.76, 0.24, 0, 0, 0, 0, 0, fH);
          pushQuad([p10[0], p10[1], p10[2] - 10], [p00[0], p00[1], p00[2] - 10], [p01[0], p01[1], p01[2] - 10], [p11[0], p11[1], p11[2] - 10], backCol, 0.72, 0.70, 0.38, 0, 0, 0, 0, 0, bH);
        }
      }
    }
    pushBox(-14, 14, -14, 14, -48, 145, backCol, 0.85, 0.80, 0.28);
    pushBox(-18, 18, -18, 18, 145, 188, beaconRed, 1.0, 0.20, 0.18, 1.85);
  };

  switch (modelIdx) {
    case 13: buildRadarDish(); break;
    case 14: buildRadarBase(); break;
    case 22: buildPalm(372, 175, [0.10, 0.56, 0.16], [0.34, 0.78, 0.18], [0.42, 0.30, 0.16], false); break;
    case 23: buildShrub(128, 132, [0.04, 0.44, 0.42], [0.18, 0.76, 0.56], false); break;
    case 24: buildConifer(410, 96, [0.04, 0.48, 0.44], [0.14, 0.78, 0.62], [0.38, 0.26, 0.14], false); break;
    case 25: buildPalm(556, 196, [0.08, 0.54, 0.18], [0.30, 0.76, 0.22], [0.40, 0.28, 0.15], false); break;
    case 26: buildConifer(342, 88, [0.08, 0.46, 0.16], [0.24, 0.74, 0.24], [0.38, 0.26, 0.14], false); break;
    case 27: buildHouse(210, 156, 138, 88); break;
    case 28: buildHouse(128, 152, 138, 84); break;
    case 29: buildGazebo(); break;
    case 30: buildRocket(); break;
    case 38: buildPalm(396, 175, [0.58, 0.08, 0.14], [0.96, 0.28, 0.10], [0.28, 0.12, 0.14], true); break;
    case 39: buildShrub(126, 158, [0.56, 0.06, 0.18], [0.98, 0.24, 0.18], true); break;
    case 40: buildConifer(410, 98, [0.54, 0.08, 0.14], [0.98, 0.30, 0.12], [0.28, 0.12, 0.14], true); break;
    case 41: buildConifer(342, 88, [0.48, 0.10, 0.26], [0.96, 0.20, 0.44], [0.28, 0.12, 0.16], true); break;
    case 42: buildPalm(556, 196, [0.56, 0.08, 0.18], [0.98, 0.26, 0.16], [0.26, 0.12, 0.14], true); break;
    default: return null;
  }
  return verts;
}

export function buildHdModels(gl, assets, paletteIndex = 0) {
  const result = [];

  for (let idx = 0; idx < assets.models.length; idx++) {
    const mesh = assets.models[idx];
    const rawPos = mesh.vertices.map((v) => [v[0], v[1], v[2]]);
    const faceNormals = mesh.faces.map((f) => {
      const fn = [f.nx, f.ny, f.nz];
      if (v3Len(fn) > 0.001) return v3Norm(fn);
      return v3Norm(v3Cross(v3Sub(rawPos[f.v1], rawPos[f.v0]), v3Sub(rawPos[f.v2], rawPos[f.v0])));
    });
    const shadowFaces = mesh.faces.map((f, fi) => [f.v0, f.v1, f.v2, faceNormals[fi]]);

    const procVerts = buildProceduralSceneryMesh(idx);
    if (procVerts !== null) {
      const vData = new Float32Array(procVerts);
      let vbo = null;
      if (vData.length > 0) {
        vbo = gl.createBuffer();
        gl.bindBuffer(gl.ARRAY_BUFFER, vbo);
        gl.bufferData(gl.ARRAY_BUFFER, vData, gl.STATIC_DRAW);
      }
      result.push({
        modelId: idx, flags: mesh.flags, hasRotation: mesh.hasRotation, castsShadow: mesh.castsShadow,
        vbo, vertexCount: vData.length / 14, shadowVertices: rawPos, shadowFaces,
      });
      continue;
    }

    const isSharpCraft = (
      idx === ModelId.lander || idx === ModelId.fighter ||
      idx === ModelId.fighterDmg || idx === ModelId.debris || idx === ModelId.missile
    );

    let isHouse = false;
    if (idx >= 22) {
      let minX = 1e9, maxX = -1e9, minY = 1e9, maxY = -1e9;
      for (const v of mesh.vertices) {
        if (v[0] < minX) minX = v[0]; if (v[0] > maxX) maxX = v[0];
        if (v[1] < minY) minY = v[1]; if (v[1] > maxY) maxY = v[1];
      }
      if ((maxX - minX) / Math.max(1.0, maxY - minY) > 1.05 && mesh.faces.length >= 6) isHouse = true;
    }

    const organicRound = !isSharpCraft && !isHouse;
    const subdivLevels = idx === ModelId.debris ? 1 : 2;
    let minY = 1e9, maxY = -1e9;
    for (const p of rawPos) { if (p[1] < minY) minY = p[1]; if (p[1] > maxY) maxY = p[1]; }
    const heightSpan = Math.max(1.0, maxY - minY);

    const smoothNormal = (vi, fn) => {
      if (!organicRound) return fn;
      const p = rawPos[vi];
      let acc = [fn[0], fn[1], fn[2]];
      for (let ofi = 0; ofi < mesh.faces.length; ofi++) {
        const of = mesh.faces[ofi];
        const a = rawPos[of.v0], b = rawPos[of.v1], c = rawPos[of.v2];
        const near = of.v0 === vi || of.v1 === vi || of.v2 === vi ||
          v3Dot(v3Sub(a, p), v3Sub(a, p)) < 4 ||
          v3Dot(v3Sub(b, p), v3Sub(b, p)) < 4 ||
          v3Dot(v3Sub(c, p), v3Sub(c, p)) < 4;
        if (near) {
          const ofn = faceNormals[ofi];
          if (v3Dot(fn, ofn) > 0.36) acc = v3Add(acc, ofn);
        }
      }
      return v3Norm(acc);
    };

    const materialFor = (colorIdx) => {
      let metallic = 0.25, roughness = 0.45, emissive = 0.0;
      if (idx === ModelId.lander || idx === ModelId.fighter || idx === ModelId.fighterDmg) {
        metallic = 0.78; roughness = 0.22;
        if (colorIdx === 7 || colorIdx === 15 || colorIdx === 11) emissive = 0.55;
      } else if (idx === ModelId.radarDish || idx === ModelId.radarBase || idx === ModelId.missile) {
        metallic = 0.72; roughness = 0.28;
        if (colorIdx === 3 || colorIdx === 7) emissive = 0.25;
      } else if (idx >= ModelId.pest && idx <= ModelId.mothership) {
        metallic = 0.65; roughness = 0.25;
        if (colorIdx === 3 || colorIdx === 11 || colorIdx === 7 || colorIdx === 15) emissive = 0.42;
      } else if (idx >= 22) {
        if (isHouse) {
          metallic = 0.10; roughness = 0.65;
          if (colorIdx === 7 || colorIdx === 15) emissive = 0.18;
        } else if (colorIdx === 3 || colorIdx === 7 || colorIdx === 11) {
          metallic = 0.62; roughness = 0.30; emissive = 0.12;
        } else {
          metallic = 0.04; roughness = 0.78; emissive = 0.0;
        }
      }
      return [metallic, roughness, emissive, 0.0];
    };

    const verts = [];
    const ao = (p, n) => {
      const hFrac = 1.0 - clamp((p[1] - minY) / heightSpan, 0, 1);
      const upBias = clamp(-n[1] * 0.5 + 0.5, 0, 1);
      return 0.62 + 0.24 * hFrac + 0.14 * upBias;
    };

    const curvedMid = (a, na, b, nb) => {
      const mid = [(a[0] + b[0]) * 0.5, (a[1] + b[1]) * 0.5, (a[2] + b[2]) * 0.5];
      const nMid = v3Norm(v3Add(na, nb));
      if (!organicRound) return [mid, nMid];
      const da = v3Dot(v3Sub(mid, a), na), db = v3Dot(v3Sub(mid, b), nb);
      const pOnA = v3Sub(mid, v3Scale(na, da)), pOnB = v3Sub(mid, v3Scale(nb, db));
      return [[
        mid[0] * 0.45 + (pOnA[0] + pOnB[0]) * 0.275,
        mid[1] * 0.45 + (pOnA[1] + pOnB[1]) * 0.275,
        mid[2] * 0.45 + (pOnA[2] + pOnB[2]) * 0.275,
      ], nMid];
    };

    const emitSubdiv = (p0, n0, p1, n1, p2, n2, col, mat, depth) => {
      if (depth <= 0) {
        verts.push(
          p0[0], p0[1], p0[2], n0[0], n0[1], n0[2], col[0], col[1], col[2], ao(p0, n0), mat[0], mat[1], mat[2], mat[3],
          p1[0], p1[1], p1[2], n1[0], n1[1], n1[2], col[0], col[1], col[2], ao(p1, n1), mat[0], mat[1], mat[2], mat[3],
          p2[0], p2[1], p2[2], n2[0], n2[1], n2[2], col[0], col[1], col[2], ao(p2, n2), mat[0], mat[1], mat[2], mat[3],
        );
        return;
      }
      const [p01, n01] = curvedMid(p0, n0, p1, n1);
      const [p12, n12] = curvedMid(p1, n1, p2, n2);
      const [p20, n20] = curvedMid(p2, n2, p0, n0);
      emitSubdiv(p0, n0, p01, n01, p20, n20, col, mat, depth - 1);
      emitSubdiv(p01, n01, p1, n1, p12, n12, col, mat, depth - 1);
      emitSubdiv(p20, n20, p12, n12, p2, n2, col, mat, depth - 1);
      emitSubdiv(p01, n01, p12, n12, p20, n20, col, mat, depth - 1);
    };

    for (let fi = 0; fi < mesh.faces.length; fi++) {
      const f = mesh.faces[fi];
      const fn = faceNormals[fi];
      const p0 = rawPos[f.v0], p1 = rawPos[f.v1], p2 = rawPos[f.v2];
      emitSubdiv(p0, smoothNormal(f.v0, fn), p1, smoothNormal(f.v1, fn), p2, smoothNormal(f.v2, fn), assets.colorRGBA(f.color, paletteIndex), materialFor(f.color), subdivLevels);
    }

    const vData = new Float32Array(verts);
    let vbo = null;
    if (vData.length > 0) {
      vbo = gl.createBuffer();
      gl.bindBuffer(gl.ARRAY_BUFFER, vbo);
      gl.bufferData(gl.ARRAY_BUFFER, vData, gl.STATIC_DRAW);
    }
    result.push({
      modelId: idx, flags: mesh.flags, hasRotation: mesh.hasRotation, castsShadow: mesh.castsShadow,
      vbo, vertexCount: vData.length / 14, shadowVertices: rawPos, shadowFaces,
    });
  }
  return result;
}

// Reconstructs a 64x64 supersampled Virus-authentic chamfered HD font atlas directly from 1988 font.bin
export function buildRetinaFontAtlas(gl, assets) {
  const cw = 64, ch = 64, cCols = 16, cRows = 6;
  const texW = cCols * cw, texH = cRows * ch;
  const pixels = new Uint8Array(texW * texH * 4);
  const font = assets.font;

  const bit = (glyphIdx, x, y) => {
    if (x < 0 || x >= 8 || y < 0 || y >= 9) return false;
    return (font[glyphIdx * 10 + y] & (0x80 >> x)) !== 0;
  };

  const sampleGlyphCoverage = (glyphIdx, gx, gy) => {
    const ix = Math.floor(gx), iy = Math.floor(gy);
    const fx = gx - ix, fy = gy - iy;
    const c = bit(glyphIdx, ix, iy);
    const n = bit(glyphIdx, ix, iy - 1), s = bit(glyphIdx, ix, iy + 1);
    const w = bit(glyphIdx, ix - 1, iy), e = bit(glyphIdx, ix + 1, iy);
    const nw = bit(glyphIdx, ix - 1, iy - 1), ne = bit(glyphIdx, ix + 1, iy - 1);
    const sw = bit(glyphIdx, ix - 1, iy + 1), se = bit(glyphIdx, ix + 1, iy + 1);

    if (c) {
      const chSize = 0.22;
      let cov = 1.0;
      if (!n && !w && !nw) cov = Math.min(cov, clamp((fx + fy - chSize) * 4.5, 0, 1));
      if (!n && !e && !ne) cov = Math.min(cov, clamp(((1 - fx) + fy - chSize) * 4.5, 0, 1));
      if (!s && !w && !sw) cov = Math.min(cov, clamp((fx + (1 - fy) - chSize) * 4.5, 0, 1));
      if (!s && !e && !se) cov = Math.min(cov, clamp(((1 - fx) + (1 - fy) - chSize) * 4.5, 0, 1));
      return cov;
    } else {
      let cov = 0.0;
      if (n && w && (!se || (nw && !e && !s))) cov = Math.max(cov, clamp((0.56 - (fx + fy)) * 5.0, 0, 1));
      if (n && e && (!sw || (ne && !w && !s))) cov = Math.max(cov, clamp((0.56 - ((1 - fx) + fy)) * 5.0, 0, 1));
      if (s && w && (!ne || (sw && !e && !n))) cov = Math.max(cov, clamp((0.56 - (fx + (1 - fy))) * 5.0, 0, 1));
      if (s && e && (!nw || (se && !w && !n))) cov = Math.max(cov, clamp((0.56 - ((1 - fx) + (1 - fy))) * 5.0, 0, 1));
      return cov;
    }
  };

  const ssOffsets = [
    [-0.33, -0.33], [0, -0.33], [0.33, -0.33],
    [-0.33,  0.00], [0,  0.00], [0.33,  0.00],
    [-0.33,  0.33], [0,  0.33], [0.33,  0.33],
  ];

  const glyphs = [];
  const scaleX = 6.2, scaleY = 6.0, padX = 3.0, padY = 6.0;
  for (let idx = 0; idx < 96; idx++) {
    const col = idx % cCols, row = Math.floor(idx / cCols);
    const baseX = col * cw, baseY = row * ch;
    const rawAdv = font[idx * 10 + 9];
    const advPx = idx === 0 ? 4.4 : (rawAdv > 0 ? rawAdv : 6);

    for (let py = 0; py < ch; py++) {
      const yNorm = clamp((py - padY) / (7.0 * scaleY), 0, 1);
      const bevelShade = 1.0 - 0.16 * yNorm;
      for (let px = 0; px < cw; px++) {
        let fgAcc = 0, shAcc = 0;
        for (let s = 0; s < 9; s++) {
          const ox = ssOffsets[s][0], oy = ssOffsets[s][1];
          fgAcc += sampleGlyphCoverage(idx, (px + ox - padX) / scaleX, (py + oy - padY) / scaleY);
          shAcc += sampleGlyphCoverage(idx, (px + ox - padX - 2.6) / scaleX, (py + oy - padY - 2.8) / scaleY);
        }
        const fg = fgAcc / 9.0;
        const sh = (shAcc / 9.0) * 0.85;
        const outAlpha = clamp(fg + sh * (1.0 - fg), 0, 1);
        const outLum = outAlpha > 0.001 ? clamp((fg * bevelShade) / outAlpha, 0, 1) : 0;
        const pIdx = ((baseY + py) * texW + (baseX + px)) * 4;
        const cByte = (outLum * 255) | 0;
        pixels[pIdx] = cByte;
        pixels[pIdx + 1] = cByte;
        pixels[pIdx + 2] = cByte;
        pixels[pIdx + 3] = (outAlpha * 255) | 0;
      }
    }

    glyphs.push({
      u0: baseX / texW, v0: baseY / texH,
      u1: (baseX + cw) / texW, v1: (baseY + ch) / texH,
      advanceNorm: clamp((advPx * scaleX + 3.5) / cw, 0.34, 0.96),
    });
  }

  const tex = gl.createTexture();
  gl.bindTexture(gl.TEXTURE_2D, tex);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
  gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, texW, texH, 0, gl.RGBA, gl.UNSIGNED_BYTE, pixels);
  return { texture: tex, glyphs };
}
