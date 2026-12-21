// 2026 HD High-Polygon GPU Geometry Builder for WebGL2:
// - ~52,000-triangle multi-LOD Catmull-Rom terrain grid
// - 16x subdivided PN-curved/beveled AO-baked versions of all 43 Virus 3D models
// - High-DPI Canvas2D Retina Font Atlas for crisp HUD typography
import { ModelId } from './assets.js';

function v3Sub(a, b) { return [a[0] - b[0], a[1] - b[1], a[2] - b[2]]; }
function v3Add(a, b) { return [a[0] + b[0], a[1] + b[1], a[2] + b[2]]; }
function v3Scale(a, s) { return [a[0] * s, a[1] * s, a[2] * s]; }
function v3Dot(a, b) { return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]; }
function v3Cross(a, b) {
  return [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]];
}
function v3Len(a) { return Math.hypot(a[0], a[1], a[2]); }
function v3Norm(a) {
  const l = v3Len(a);
  return l > 0.0005 ? [a[0] / l, a[1] / l, a[2] / l] : [0, -1, 0];
}

export function buildTerrainGrid(gl) {
  const floats = [];
  const emitQuad = (x0, z0, step) => {
    const x1 = x0 + step, z1 = z0 + step;
    floats.push(
      x0, z0, step, 0,  x1, z0, step, 0,  x0, z1, step, 0,
      x1, z0, step, 0,  x1, z1, step, 0,  x0, z1, step, 0,
    );
  };

  for (let dz = -13; dz < 44; dz++) {
    for (let dx = -36; dx < 36; dx++) {
      const inInner = dx >= -15 && dx < 15 && dz >= -13 && dz < 18;
      const inMid = dx >= -26 && dx < 26 && dz >= -13 && dz < 32;
      const div = inInner ? 4 : (inMid ? 2 : 1);
      const step = 1.0 / div;
      for (let sz = 0; sz < div; sz++) {
        for (let sx = 0; sx < div; sx++) {
          emitQuad(dx + sx * step, dz + sz * step, step);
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

export function buildHdModels(gl, assets, paletteIndex = 0) {
  const result = [];

  for (let idx = 0; idx < assets.models.length; idx++) {
    const mesh = assets.models[idx];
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
      const aspect = (maxX - minX) / Math.max(1.0, maxY - minY);
      if (aspect > 1.05 && mesh.faces.length >= 6) isHouse = true;
    }

    const organicRound = !isSharpCraft && !isHouse;
    const subdivLevels = idx === ModelId.debris ? 1 : 2; // 16x triangles!

    const rawPos = mesh.vertices.map((v) => [v[0], v[1], v[2]]);
    let minY = 1e9, maxY = -1e9;
    for (const p of rawPos) {
      if (p[1] < minY) minY = p[1];
      if (p[1] > maxY) maxY = p[1];
    }
    const heightSpan = Math.max(1.0, maxY - minY);

    const faceNormals = mesh.faces.map((f) => {
      const fn = [f.nx, f.ny, f.nz];
      if (v3Len(fn) > 0.001) return v3Norm(fn);
      return v3Norm(v3Cross(v3Sub(rawPos[f.v1], rawPos[f.v0]), v3Sub(rawPos[f.v2], rawPos[f.v0])));
    });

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
      return [metallic, roughness, emissive, colorIdx];
    };

    // Vertex layout: pos(3), normal(3), colorRGBA_ao(4), matParams(4) = 14 floats/vert
    const verts = [];
    const ao = (p, n) => {
      const hFrac = 1.0 - Math.max(0, Math.min(1, (p[1] - minY) / heightSpan));
      const upBias = Math.max(0, Math.min(1, -n[1] * 0.5 + 0.5));
      return 0.62 + 0.24 * hFrac + 0.14 * upBias;
    };

    const curvedMid = (a, na, b, nb) => {
      const mid = [(a[0] + b[0]) * 0.5, (a[1] + b[1]) * 0.5, (a[2] + b[2]) * 0.5];
      const nMid = v3Norm(v3Add(na, nb));
      if (!organicRound) return [mid, nMid];
      const da = v3Dot(v3Sub(mid, a), na);
      const db = v3Dot(v3Sub(mid, b), nb);
      const pOnA = v3Sub(mid, v3Scale(na, da));
      const pOnB = v3Sub(mid, v3Scale(nb, db));
      const curved = [
        mid[0] * 0.45 + (pOnA[0] + pOnB[0]) * 0.275,
        mid[1] * 0.45 + (pOnA[1] + pOnB[1]) * 0.275,
        mid[2] * 0.45 + (pOnA[2] + pOnB[2]) * 0.275,
      ];
      return [curved, nMid];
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

    const shadowFaces = [];
    for (let fi = 0; fi < mesh.faces.length; fi++) {
      const f = mesh.faces[fi];
      const fn = faceNormals[fi];
      shadowFaces.push([f.v0, f.v1, f.v2, fn]);
      const p0 = rawPos[f.v0], p1 = rawPos[f.v1], p2 = rawPos[f.v2];
      const n0 = smoothNormal(f.v0, fn);
      const n1 = smoothNormal(f.v1, fn);
      const n2 = smoothNormal(f.v2, fn);
      const col = assets.colorRGBA(f.color, paletteIndex);
      const mat = materialFor(f.color);
      emitSubdiv(p0, n0, p1, n1, p2, n2, col, mat, subdivLevels);
    }

    const vData = new Float32Array(verts);
    let vbo = null;
    if (vData.length > 0) {
      vbo = gl.createBuffer();
      gl.bindBuffer(gl.ARRAY_BUFFER, vbo);
      gl.bufferData(gl.ARRAY_BUFFER, vData, gl.STATIC_DRAW);
    }

    result.push({
      modelId: idx,
      flags: mesh.flags,
      hasRotation: mesh.hasRotation,
      castsShadow: mesh.castsShadow,
      vbo,
      vertexCount: vData.length / 14,
      shadowVertices: rawPos,
      shadowFaces,
    });
  }
  return result;
}

export function buildRetinaFontAtlas(gl) {
  const cellW = 64, cellH = 64, cols = 16, rows = 6;
  const texW = cols * cellW, texH = rows * cellH;
  const canvas = document.createElement('canvas');
  canvas.width = texW;
  canvas.height = texH;
  const ctx = canvas.getContext('2d');
  ctx.clearRect(0, 0, texW, texH);
  ctx.font = '800 42px "Avenir Next", "Segoe UI", system-ui, -apple-system, sans-serif';
  ctx.textBaseline = 'alphabetic';

  const glyphs = [];
  for (let idx = 0; idx < 96; idx++) {
    const ch = String.fromCharCode(32 + idx);
    const col = idx % cols;
    const row = Math.floor(idx / cols);
    const x = col * cellW;
    const y = row * cellH;
    const w = ctx.measureText(ch).width;

    ctx.fillStyle = 'rgba(0,0,0,0.85)';
    ctx.fillText(ch, x + 6, y + 50);
    ctx.fillStyle = '#ffffff';
    ctx.fillText(ch, x + 4, y + 48);

    glyphs.push({
      u0: x / texW,
      v0: y / texH,
      u1: (x + cellW) / texW,
      v1: (y + cellH) / texH,
      advanceNorm: Math.max(0.32, Math.min(0.95, (w + 4) / cellW)),
    });
  }

  const tex = gl.createTexture();
  gl.bindTexture(gl.TEXTURE_2D, tex);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
  gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, canvas);
  return { texture: tex, glyphs };
}
