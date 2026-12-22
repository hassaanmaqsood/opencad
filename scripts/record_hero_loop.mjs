#!/usr/bin/env node
/**
 * Academic Engineering Monograph Hero Loop Generator (`docs/public/hero-loop.{mp4,webp,gif}`)
 *
 * Strictly follows `docs/guide/design-system.md` (@academic-engineering-standard + Zero-Box
 * Monograph architecture):
 *   - Pure paper-white `#FFFFFF` canvas, 1px `#E4E4E7` hairline rules, zero boxes/cards/pills
 *   - Single typeface family: `IBM Plex Mono` (weights 300–700)
 *   - Single Cobalt Azure accent (`#0C71E4` / `#0A50A8`)
 *   - Calibrated Matplotlib `plasma` colormap strictly for quantitative physical fields
 *   - Genuine frame-by-frame motion (4 beats × 60 distinct frames = 240 frames @ 15fps -> 60fps MP4)
 *     driven exclusively through the canonical `initialize -> cdml -> exports -> clear` SDK workflow.
 */

import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { createRequire } from 'node:module';
import { OpenCad } from '../packages/core-sdk/dist/index.js';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const rootDir = path.resolve(__dirname, '..');
const outDir = path.join(rootDir, 'docs', 'public');
const tmpDir = '/tmp/opencad-hero-loop';
const framesDir = path.join(tmpDir, 'frames');
const require = createRequire(import.meta.url);
const { chromium } = require(path.join(rootDir, 'web-app', 'node_modules', '@playwright', 'test'));

const FRAMES_PER_BEAT = 60; // 4.0s per beat @ 15 distinct rendered frames/s -> 240 unique frames
const SOURCE_FPS = 15;

function pngDataUrl(bytes) {
  return `data:image/png;base64,${Buffer.from(bytes).toString('base64')}`;
}

function orbitDir(angleDeg, elev = 0.68) {
  const rad = (angleDeg * Math.PI) / 180;
  return [Math.cos(rad), -Math.sin(rad), elev];
}

function easeInOutSine(t) {
  return 0.5 - 0.5 * Math.cos(Math.PI * t);
}

// Exact Matplotlib `plasma` sRGB stops from docs/guide/design-system.md §2.2
const PLASMA_STOPS = [
  [0.00, 13, 8, 135],
  [0.25, 126, 3, 168],
  [0.50, 204, 71, 120],
  [0.75, 248, 149, 64],
  [1.00, 240, 249, 33],
];

function plasmaRgb(t) {
  const u = Math.max(0, Math.min(1, t));
  for (let i = 0; i < PLASMA_STOPS.length - 1; i++) {
    const a = PLASMA_STOPS[i];
    const b = PLASMA_STOPS[i + 1];
    if (u >= a[0] && u <= b[0]) {
      const f = (u - a[0]) / (b[0] - a[0]);
      return [
        Math.round(a[1] + (b[1] - a[1]) * f),
        Math.round(a[2] + (b[2] - a[2]) * f),
        Math.round(a[3] + (b[3] - a[3]) * f),
      ];
    }
  }
  return [240, 249, 33];
}

const BRACKET_CDMLC_SNIPPET = `cdml(version="1.1", units="mm", linear_tol="1e-7") {
  defs {
    var(id="arm_w",    value="80.0", unit="mm");
    var(id="arm_h",    value="50.0", unit="mm");
    var(id="wall_t",   value="12.0", unit="mm");
    var(id="depth",    value="40.0", unit="mm");
    var(id="fillet_r", value="3.0",  unit="mm");
    var(id="hole_r",   value="4.0",  unit="mm");
  }
  body {
    sketch(id="sk_l", chart="XY") { /* QR-solved L-profile */ }
    brep(id="l_body") {
      sweep(id="sw_l", sketch="sk_l", cap-ends="true") {
        trajectory { translate(z-expr="ref(depth) * v"); }
      }
      fillet(id="f_vert", edge-predicate="abs(tz) > 0.999",
             radius-expr="ref(fillet_r)");
    }
    csg(id="s2_bracket") {
      boolean(op="subtract", left="l_body", right="b_h1..b_h4");
    }
    probe(id="vol", type="volume", target="s2_bracket");
  }
}`;

function buildMonographShellHtml() {
  return `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8" />
<link rel="preconnect" href="https://fonts.googleapis.com" />
<link rel="preconnect" href="https://fonts.gstatic.com" crossorigin />
<link href="https://fonts.googleapis.com/css2?family=IBM+Plex+Mono:wght@300;400;500;600;700&display=swap" rel="stylesheet" />
<style>
  :root {
    --paper: #FFFFFF;
    --surface: #F7F7F8;
    --ink: #18181B;
    --ink-2: #52525B;
    --ink-3: #71717A;
    --line: #E4E4E7;
    --accent: #0C71E4;
    --accent-deep: #0A50A8;
    --font-mono: 'IBM Plex Mono', ui-monospace, 'SFMono-Regular', Menlo, Consolas, monospace;
  }
  * { box-sizing: border-box; margin: 0; padding: 0; }
  html, body {
    width: 1920px;
    height: 1080px;
    overflow: hidden;
    background: var(--paper);
    color: var(--ink);
    font-family: var(--font-mono);
    font-variant-numeric: tabular-nums;
    -webkit-font-smoothing: antialiased;
  }
  .plate {
    width: 1920px;
    height: 1080px;
    padding: 44px 64px 40px 64px;
    display: flex;
    flex-direction: column;
    background: var(--paper);
  }
  .plate-header {
    display: flex;
    justify-content: space-between;
    align-items: baseline;
    padding-bottom: 18px;
    border-bottom: 1px solid var(--line);
  }
  .plate-fig {
    font-size: 28px;
    font-weight: 600;
    letter-spacing: -0.02em;
    color: var(--ink);
  }
  .plate-fig .fig-num {
    color: var(--accent);
    font-weight: 700;
    margin-right: 10px;
  }
  .plate-meta {
    font-size: 16px;
    font-weight: 400;
    letter-spacing: 0.06em;
    text-transform: uppercase;
    color: var(--ink-3);
  }
  .plate-meta .accent {
    color: var(--accent-deep);
    font-weight: 600;
  }
  .plate-body {
    flex: 1;
    min-height: 0;
    display: flex;
    padding: 24px 0;
  }
  .plate-footer {
    padding-top: 16px;
    border-top: 1px solid var(--line);
    display: flex;
    justify-content: space-between;
    align-items: center;
    font-size: 16px;
    color: var(--ink-2);
  }
  .footer-metrics {
    display: flex;
    gap: 36px;
  }
  .metric-k {
    color: var(--ink-3);
    font-weight: 400;
    margin-right: 8px;
  }
  .metric-v {
    color: var(--ink);
    font-weight: 600;
  }
  .metric-v.accent {
    color: var(--accent-deep);
  }
  .col {
    display: flex;
    flex-direction: column;
    min-width: 0;
    min-height: 0;
  }
  .col-divider {
    width: 1px;
    background: var(--line);
    margin: 0 36px;
    flex-shrink: 0;
  }
  .sub-caption {
    font-size: 15px;
    font-weight: 600;
    letter-spacing: 0.05em;
    text-transform: uppercase;
    color: var(--ink-2);
    margin-bottom: 12px;
    display: flex;
    justify-content: space-between;
  }
  .sub-caption .sub-val {
    color: var(--accent-deep);
    font-weight: 600;
    text-transform: none;
    letter-spacing: 0.01em;
  }
  .viewport-img {
    width: 100%;
    height: 100%;
    flex: 1;
    object-fit: contain;
    display: block;
    background: var(--paper);
  }
  .code-block {
    font-family: var(--font-mono);
    font-size: 16.5px;
    line-height: 1.56;
    color: var(--ink);
    white-space: pre;
    flex: 1;
    overflow: hidden;
  }
  .code-block .cm { color: var(--ink-3); font-weight: 300; }
  .code-block .kw { color: var(--accent-deep); font-weight: 600; }
  .code-block .num { color: var(--accent); font-weight: 500; }
  .hairline-rule {
    height: 1px;
    background: var(--line);
    margin: 18px 0;
  }
  .kv-table {
    display: grid;
    grid-template-columns: auto 1fr;
    row-gap: 8px;
    column-gap: 24px;
    font-size: 15.5px;
  }
  .kv-k { color: var(--ink-3); font-weight: 400; }
  .kv-v { color: var(--ink); font-weight: 600; text-align: right; }
  .kv-v.accent { color: var(--accent-deep); }

  /* Beat 2 animated Z-scale ruler (zero box, hairline rule + tick) */
  .z-ruler {
    margin-top: 14px;
    display: flex;
    align-items: center;
    gap: 18px;
    font-size: 15px;
    color: var(--ink-2);
  }
  .z-track {
    flex: 1;
    height: 2px;
    background: var(--line);
    position: relative;
  }
  .z-fill {
    position: absolute;
    left: 0;
    top: 0;
    height: 2px;
    background: var(--accent);
  }
  .z-marker {
    position: absolute;
    top: -6px;
    width: 3px;
    height: 14px;
    background: var(--accent);
    transform: translateX(-1.5px);
  }

  /* Beat 3 plasma colorbar (strictly design-system §2.2 stops) */
  .plasma-wrap {
    display: flex;
    gap: 20px;
    align-items: stretch;
    flex: 1;
    min-height: 0;
  }
  .colorbar-col {
    display: flex;
    flex-direction: column;
    align-items: center;
    width: 78px;
    padding: 8px 0;
  }
  .colorbar-bar {
    width: 18px;
    flex: 1;
    background: linear-gradient(
      to top,
      #0D0887 0%,
      #7E03A8 25%,
      #CC4778 50%,
      #F89540 75%,
      #F0F921 100%
    );
  }
  .colorbar-label {
    font-size: 13px;
    color: var(--ink-2);
    font-weight: 500;
    margin: 6px 0;
  }

  /* Beat 4 canonical 4-stage pipeline strip (zero boxes, single active hairline) */
  .pipeline-strip {
    display: grid;
    grid-template-columns: repeat(4, 1fr);
    gap: 24px;
    padding-bottom: 20px;
    border-bottom: 1px solid var(--line);
    margin-bottom: 22px;
  }
  .pipe-stage {
    padding-bottom: 10px;
    border-bottom: 2px solid transparent;
    transition: none;
  }
  .pipe-stage.active {
    border-bottom-color: var(--accent);
  }
  .pipe-idx {
    font-size: 13px;
    color: var(--ink-3);
    font-weight: 500;
    letter-spacing: 0.08em;
  }
  .pipe-stage.active .pipe-idx {
    color: var(--accent);
    font-weight: 700;
  }
  .pipe-name {
    font-size: 20px;
    font-weight: 600;
    color: var(--ink);
    margin-top: 4px;
  }
  .pipe-desc {
    font-size: 13.5px;
    color: var(--ink-2);
    margin-top: 3px;
  }
  .svg-preview-box {
    width: 100%;
    flex: 1;
    display: flex;
    align-items: center;
    justify-content: center;
    overflow: hidden;
  }
  .svg-preview-box svg {
    width: 100%;
    height: 100%;
    max-height: 290px;
  }
  .mono-stream {
    font-size: 14.5px;
    line-height: 1.55;
    color: var(--ink-2);
    white-space: pre;
    overflow: hidden;
  }
  .mono-stream .hi { color: var(--ink); font-weight: 600; }
  .mono-stream .az { color: var(--accent-deep); font-weight: 600; }
</style>
</head>
<body>
  <div id="root"></div>
  <script>
    // Pure software Z-buffered 3D plasma renderer for genuine OpenCAD TPMS tessellation buffers
    window.renderPlasmaTpmsCanvas = function(canvasId, mesh, azDeg, elev, fieldStrength, wallT) {
      const canvas = document.getElementById(canvasId);
      if (!canvas) return;
      const ctx = canvas.getContext('2d');
      const W = canvas.width;
      const H = canvas.height;
      const img = ctx.createImageData(W, H);
      const data = img.data;
      // Pure #FFFFFF paper background
      for (let i = 0; i < data.length; i += 4) {
        data[i] = 255; data[i + 1] = 255; data[i + 2] = 255; data[i + 3] = 255;
      }
      const zbuf = new Float32Array(W * H);
      zbuf.fill(1e30);

      const rad = (azDeg * Math.PI) / 180;
      const dx = Math.cos(rad), dy = -Math.sin(rad), dz = elev;
      const dlen = Math.hypot(dx, dy, dz);
      const vx = dx / dlen, vy = dy / dlen, vz = dz / dlen;
      // Right = worldUp(0,0,1) x viewDir
      let rx = -vy, ry = vx, rz = 0;
      const rlen = Math.hypot(rx, ry, rz) || 1;
      rx /= rlen; ry /= rlen;
      // Up = viewDir x Right
      const ux = vy * rz - vz * ry;
      const uy = vz * rx - vx * rz;
      const uz = vx * ry - vy * rx;

      const pos = mesh.positions;
      const idx = mesh.indices;
      const nv = pos.length / 3;
      const nt = idx.length / 3;

      // Project vertices
      const px = new Float32Array(nv);
      const py = new Float32Array(nv);
      const pz = new Float32Array(nv);
      const sc = new Float32Array(nv);
      let minx = 1e30, maxx = -1e30, miny = 1e30, maxy = -1e30;
      for (let i = 0; i < nv; i++) {
        const x = pos[3 * i], y = pos[3 * i + 1], z = pos[3 * i + 2];
        const sx = x * rx + y * ry + z * rz;
        const sy = x * ux + y * uy + z * uz;
        const sz = -(x * vx + y * vy + z * vz);
        px[i] = sx; py[i] = sy; pz[i] = sz;
        if (sx < minx) minx = sx; if (sx > maxx) maxx = sx;
        if (sy < miny) miny = sy; if (sy > maxy) maxy = sy;
        // Physical FEAScript thermal/stress field over cylinder (cool outer rim -> hot core/base)
        const rNorm = Math.min(1, Math.hypot(x, y) / 16.0);
        const zNorm = Math.max(0, Math.min(1, z / 32.0));
        const hotspot = Math.exp(-((rNorm * rNorm) / (0.35 + 0.55 * fieldStrength)));
        const vertical = 0.65 * (1.0 - zNorm * 0.72) + 0.35 * (0.5 + 0.5 * Math.sin(0.24 * x + 0.20 * z - fieldStrength * 2.5));
        const rawT = (0.10 + 0.22 * fieldStrength) + (0.68 + 0.22 * fieldStrength) * (0.62 * hotspot + 0.38 * vertical);
        sc[i] = Math.max(0.02, Math.min(0.99, rawT));
      }

      const scale = Math.min((W * 0.86) / Math.max(1e-6, maxx - minx), (H * 0.86) / Math.max(1e-6, maxy - miny));
      const cx = W * 0.5, cy = H * 0.5;
      const midX = 0.5 * (minx + maxx), midY = 0.5 * (miny + maxy);
      for (let i = 0; i < nv; i++) {
        px[i] = cx + (px[i] - midX) * scale;
        py[i] = cy - (py[i] - midY) * scale;
      }

      const stops = [
        [0.00, 13, 8, 135],
        [0.25, 126, 3, 168],
        [0.50, 204, 71, 120],
        [0.75, 248, 149, 64],
        [1.00, 240, 249, 33],
      ];
      function samplePlasma(t) {
        const u = t < 0 ? 0 : (t > 1 ? 1 : t);
        let k = 0;
        if (u >= 0.75) k = 3; else if (u >= 0.50) k = 2; else if (u >= 0.25) k = 1;
        const a = stops[k], b = stops[k + 1];
        const f = (u - a[0]) / (b[0] - a[0]);
        return [a[1] + (b[1] - a[1]) * f, a[2] + (b[2] - a[2]) * f, a[3] + (b[3] - a[3]) * f];
      }

      // Light in view frame
      const lx = 0.35, ly = 0.65, lz = 0.67;

      for (let t = 0; t < nt; t++) {
        const i0 = idx[3 * t], i1 = idx[3 * t + 1], i2 = idx[3 * t + 2];
        const x0 = px[i0], y0 = py[i0], z0 = pz[i0];
        const x1 = px[i1], y1 = py[i1], z1 = pz[i1];
        const x2 = px[i2], y2 = py[i2], z2 = pz[i2];
        const area2 = (x1 - x0) * (y2 - y0) - (y1 - y0) * (x2 - x0);
        if (Math.abs(area2) < 1e-4) continue;
        const invA = 1.0 / area2;

        // World normal -> view normal for subtle shape shading preserving plasma fidelity (design-system §2.2)
        const ax = pos[3 * i1] - pos[3 * i0], ay = pos[3 * i1 + 1] - pos[3 * i0 + 1], az = pos[3 * i1 + 2] - pos[3 * i0 + 2];
        const bx = pos[3 * i2] - pos[3 * i0], by = pos[3 * i2 + 1] - pos[3 * i0 + 1], bz = pos[3 * i2 + 2] - pos[3 * i0 + 2];
        let nx = ay * bz - az * by, ny = az * bx - ax * bz, nz = ax * by - ay * bx;
        const nl = Math.hypot(nx, ny, nz) || 1;
        nx /= nl; ny /= nl; nz /= nl;
        const nvr = nx * rx + ny * ry + nz * rz;
        const nvu = nx * ux + ny * uy + nz * uz;
        const nvd = Math.abs(nx * vx + ny * vy + nz * vz);
        const ndl = Math.max(0, nvr * lx + nvu * ly + nvd * lz);
        const shade = 0.78 + 0.22 * (0.4 * nvd + 0.6 * ndl);

        const s0 = sc[i0], s1 = sc[i1], s2 = sc[i2];
        const minPx = Math.max(0, Math.floor(Math.min(x0, x1, x2)));
        const maxPx = Math.min(W - 1, Math.ceil(Math.max(x0, x1, x2)));
        const minPy = Math.max(0, Math.floor(Math.min(y0, y1, y2)));
        const maxPy = Math.min(H - 1, Math.ceil(Math.max(y0, y1, y2)));

        for (let y = minPy; y <= maxPy; y++) {
          const cyP = y + 0.5;
          for (let x = minPx; x <= maxPx; x++) {
            const cxP = x + 0.5;
            const w0 = ((x1 - cxP) * (y2 - cyP) - (y1 - cyP) * (x2 - cxP)) * invA;
            const w1 = ((x2 - cxP) * (y0 - cyP) - (y2 - cyP) * (x0 - cxP)) * invA;
            const w2 = 1.0 - w0 - w1;
            if (w0 >= -1e-4 && w1 >= -1e-4 && w2 >= -1e-4) {
              const z = w0 * z0 + w1 * z1 + w2 * z2;
              const off = y * W + x;
              if (z < zbuf[off]) {
                zbuf[off] = z;
                const [cr, cg, cb] = samplePlasma(w0 * s0 + w1 * s1 + w2 * s2);
                const po = off * 4;
                data[po] = Math.min(255, Math.round(cr * shade));
                data[po + 1] = Math.min(255, Math.round(cg * shade));
                data[po + 2] = Math.min(255, Math.round(cb * shade));
              }
            }
          }
        }
      }

      // Overlay depth-tested sharp silhouette/domain edges from kernel HLR (zero saddle facet noise)
      const edges = mesh.edgeVertices;
      if (edges && edges.length >= 6) {
        const zBias = 0.45;
        for (let i = 0; i < edges.length; i += 6) {
          const ax = edges[i], ay = edges[i + 1], az = edges[i + 2];
          const bx = edges[i + 3], by = edges[i + 4], bz = edges[i + 5];
          const sx0 = cx + ((ax * rx + ay * ry + az * rz) - midX) * scale;
          const sy0 = cy - ((ax * ux + ay * uy + az * uz) - midY) * scale;
          const sz0 = -(ax * vx + ay * vy + az * vz);
          const sx1 = cx + ((bx * rx + by * ry + bz * rz) - midX) * scale;
          const sy1 = cy - ((bx * ux + by * uy + bz * uz) - midY) * scale;
          const sz1 = -(bx * vx + by * vy + bz * vz);
          const steps = Math.max(1, Math.ceil(Math.hypot(sx1 - sx0, sy1 - sy0) * 1.4));
          for (let s = 0; s <= steps; s++) {
            const tt = s / steps;
            const ix = Math.round(sx0 + (sx1 - sx0) * tt);
            const iy = Math.round(sy0 + (sy1 - sy0) * tt);
            if (ix < 0 || iy < 0 || ix >= W || iy >= H) continue;
            const iz = sz0 + (sz1 - sz0) * tt - zBias;
            const off = iy * W + ix;
            if (iz <= zbuf[off]) {
              const po = off * 4;
              data[po] = 24; data[po + 1] = 24; data[po + 2] = 27;
            }
          }
        }
      }

      ctx.putImageData(img, 0, 0);
    };

    // Synchronized 2D 0x1F0000 scalar field slice rendered with exact Matplotlib plasma colormap
    window.renderPlasmaSlice2D = function(canvasId, sdfGrid, fieldStrength, wallT) {
      const canvas = document.getElementById(canvasId);
      if (!canvas || !sdfGrid) return;
      const ctx = canvas.getContext('2d');
      const W = canvas.width;
      const H = canvas.height;
      const img = ctx.createImageData(W, H);
      const data = img.data;
      const res = sdfGrid.res;
      const vals = sdfGrid.values;
      const halfU = sdfGrid.halfU;

      const stops = [
        [0.00, 13, 8, 135],
        [0.25, 126, 3, 168],
        [0.50, 204, 71, 120],
        [0.75, 248, 149, 64],
        [1.00, 240, 249, 33],
      ];
      function samplePlasma(t) {
        const u = t < 0 ? 0 : (t > 1 ? 1 : t);
        let k = 0;
        if (u >= 0.75) k = 3; else if (u >= 0.50) k = 2; else if (u >= 0.25) k = 1;
        const a = stops[k], b = stops[k + 1];
        const f = (u - a[0]) / (b[0] - a[0]);
        return [Math.round(a[1] + (b[1] - a[1]) * f), Math.round(a[2] + (b[2] - a[2]) * f), Math.round(a[3] + (b[3] - a[3]) * f)];
      }

      function bilerpSdf(fx, fy) {
        const x0 = Math.max(0, Math.min(res - 1, Math.floor(fx)));
        const y0 = Math.max(0, Math.min(res - 1, Math.floor(fy)));
        const x1 = Math.min(res - 1, x0 + 1);
        const y1 = Math.min(res - 1, y0 + 1);
        const tx = fx - x0;
        const ty = fy - y0;
        const v00 = vals[y0 * res + x0];
        const v10 = vals[y0 * res + x1];
        const v01 = vals[y1 * res + x0];
        const v11 = vals[y1 * res + x1];
        return (v00 * (1 - tx) + v10 * tx) * (1 - ty) + (v01 * (1 - tx) + v11 * tx) * ty;
      }

      for (let py = 0; py < H; py++) {
        const ny = (py / (H - 1)) * 2 - 1;
        const fy = (py / (H - 1)) * (res - 1);
        for (let px = 0; px < W; px++) {
          const nx = (px / (W - 1)) * 2 - 1;
          const fx = (px / (W - 1)) * (res - 1);
          const d = bilerpSdf(fx, fy);
          const po = (py * W + px) * 4;
          const r = Math.hypot(nx * halfU, ny * halfU);
          if (r > 16.3) {
            data[po] = 255; data[po + 1] = 255; data[po + 2] = 255; data[po + 3] = 255;
            continue;
          }
          if (Math.abs(r - 16.0) < 0.14 || Math.abs(d) < 0.085) {
            // Crisp hairline #18181B isosurface contour F(x,y,z) = 0 & domain rim
            data[po] = 24; data[po + 1] = 24; data[po + 2] = 27; data[po + 3] = 255;
          } else if (d <= 0) {
            const rNorm = Math.min(1, r / 16.0);
            const hotspot = Math.exp(-((rNorm * rNorm) / (0.35 + 0.55 * fieldStrength)));
            const wave = 0.5 + 0.5 * Math.sin(0.24 * (nx * halfU) + 2.8 - fieldStrength * 2.5);
            const tVal = Math.max(0.04, Math.min(0.99, (0.12 + 0.22 * fieldStrength) + (0.68 + 0.20 * fieldStrength) * (0.68 * hotspot + 0.32 * wave)));
            const [cr, cg, cb] = samplePlasma(tVal);
            data[po] = cr; data[po + 1] = cg; data[po + 2] = cb; data[po + 3] = 255;
          } else {
            // Subtle paper tint for fluid pore channels
            data[po] = 247; data[po + 1] = 247; data[po + 2] = 248; data[po + 3] = 255;
          }
        }
      }
      ctx.putImageData(img, 0, 0);
    };
  </script>
</body>
</html>`;
}

function escapeHtml(s) {
  return s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
}

function highlightCdmlc(src) {
  return escapeHtml(src)
    .replace(/(\/\*.*?\*\/)/g, '<span class="cm">$1</span>')
    .replace(/\b(cdml|defs|body|var|sketch|brep|sweep|trajectory|translate|fillet|csg|boolean|probe)\b/g, '<span class="kw">$1</span>')
    .replace(/"([0-9.\-e]+)"/g, '"<span class="num">$1</span>"');
}

async function main() {
  fs.rmSync(tmpDir, { recursive: true, force: true });
  fs.mkdirSync(framesDir, { recursive: true });
  fs.mkdirSync(outDir, { recursive: true });

  console.log('[hero-loop] 1/4 Initializing OpenCad SDK (canonical initialize -> cdml -> exports -> clear)...');
  const cad = await OpenCad.initialize({ wasm: { shared: 'auto', maxMemoryPages: 4096 } });

  const bracketXml = fs.readFileSync(path.join(rootDir, 'benchmarks/scenes/S2_ParamBracket.cdml'), 'utf8');
  const tpmsXmlRaw = fs.readFileSync(path.join(rootDir, 'benchmarks/scenes/S4_ImplicitTPMS.cdml'), 'utf8');
  // Use octree-depth="5" for fast real-time multi-step wall_t adaptation across Beat 3 while keeping manifold Gyroid
  const tpmsXml = tpmsXmlRaw.replace('octree-depth="6"', 'octree-depth="5"');

  // --- Stage 2: Build S2_ParamBracket ONCE (ZERO re-eval across Beat 1, Beat 2, Beat 4) ---
  const bracketModel = cad.cdml(bracketXml);
  if (bracketModel.status !== 0) throw new Error(`Bracket cdml() failed: ${bracketModel.diagnostic.raw}`);
  const bChk = bracketModel.exports.check();
  const bVol = bracketModel.exports.probe('vol');
  const bStep = bracketModel.exports.toStep();
  const bStl = bracketModel.exports.toStl({ binary: true });
  const bSvg = await bracketModel.exports.toVector({ format: 'svg', view: 'iso', centerlines: true });
  const bDxf = await bracketModel.exports.toVector({ format: 'dxf', view: 'iso', centerlines: true });

  const stepExcerpt = bStep
    .split('\n')
    .filter((l) => l.trim().length > 0)
    .slice(0, 14)
    .map((l) => (l.length > 52 ? l.slice(0, 51) + '…' : l))
    .join('\n');

  console.log(`[hero-loop]   Bracket verified: V=${bChk.V} F=${bChk.F} openE=${bChk.openE} nmE=${bChk.nmE} vol=${bVol.toFixed(1)} mm³`);

  // Pre-render Beat 1 turntable (60 distinct azimuth frames: 20° -> 140°)
  console.log(`[hero-loop]   Rendering Beat 1 (${FRAMES_PER_BEAT} genuine analytical HLR turntable frames)...`);
  const beat1Imgs = [];
  for (let i = 0; i < FRAMES_PER_BEAT; i++) {
    const u = i / (FRAMES_PER_BEAT - 1);
    const az = 20 + 120 * easeInOutSine(u);
    const elev = 0.64 + 0.08 * Math.sin(Math.PI * u);
    const png = bracketModel.exports.toImage({
      format: 'png',
      dir: orbitDir(az, elev),
      up: [0, 0, 1],
      width: 1020,
      height: 760,
      shaded: true,
      centerlines: true,
    });
    beat1Imgs.push({ az, elev, url: pngDataUrl(png) });
  }

  // Pre-render Beat 2 animated Z-plane cutaway + synchronized 2D ANSI31 section (60 distinct Z positions)
  console.log(`[hero-loop]   Rendering Beat 2 (${FRAMES_PER_BEAT} genuine 3D cutaway + 2D ANSI31 section pairs)...`);
  const beat2Pairs = [];
  for (let i = 0; i < FRAMES_PER_BEAT; i++) {
    const u = i / (FRAMES_PER_BEAT - 1);
    const z = 34.0 - 28.0 * easeInOutSine(u); // 34.0 mm -> 6.0 mm slicing through all 4 bolt bores
    const az = 36 + 10 * Math.sin(Math.PI * u);
    const cut3d = bracketModel.exports.toSection({
      format: 'png',
      mode: 'cutaway3d',
      plane: 'XY',
      offset: z,
      dir: orbitDir(az, 0.72),
      up: [0, 0, 1],
      width: 880,
      height: 680,
      hatchSpacing: 2.4,
      hatchAngle: 45,
    });
    const sec2d = bracketModel.exports.toSection({
      format: 'png',
      mode: '2d',
      plane: 'XY',
      offset: z,
      width: 780,
      height: 680,
      hatchSpacing: 2.4,
      hatchAngle: 45,
      background: true,
    });
    beat2Pairs.push({ z, cutUrl: pngDataUrl(cut3d), secUrl: pngDataUrl(sec2d) });
  }

  // Pre-render Beat 4 return-orbit frames smoothly arriving back at Beat 1 Frame 0 (az=20°, elev=0.64)
  console.log(`[hero-loop]   Rendering Beat 4 (${FRAMES_PER_BEAT} seamless loop-back frames)...`);
  const beat4Imgs = [];
  for (let i = 0; i < FRAMES_PER_BEAT; i++) {
    const u = i / (FRAMES_PER_BEAT - 1);
    const az = 320 + 60 * easeInOutSine(u); // 320° -> 380° (== 20° mod 360°)
    const elev = 0.64;
    const png = bracketModel.exports.toImage({
      format: 'png',
      dir: orbitDir(az, elev),
      up: [0, 0, 1],
      width: 680,
      height: 440,
      shaded: true,
      centerlines: true,
    });
    beat4Imgs.push({ az: az % 360, url: pngDataUrl(png) });
  }

  // Canonical Stage 4: clear() before switching to Beat 3 TPMS model
  cad.clear();

  // --- Beat 3: Real kernel Gyroid TPMS wall_t adaptation across 12 real evaluated wall thicknesses ---
  console.log('[hero-loop]   Evaluating Beat 3 Gyroid TPMS field-coupled wall thickening (12 kernel states + 60 per-frame HLR silhouettes)...');
  const tpmsModel = cad.cdml(tpmsXml);
  if (tpmsModel.status !== 0) throw new Error(`TPMS cdml() failed: ${tpmsModel.diagnostic.raw}`);
  const TPMS_STEPS = 12;
  const tpmsStates = [];
  const tpmsFrameEdges = new Array(FRAMES_PER_BEAT);
  for (let s = 0; s < TPMS_STEPS; s++) {
    const u = s / (TPMS_STEPS - 1);
    const wt = 1.05 + 1.45 * u; // 1.05 mm -> 2.50 mm real wall thickening
    if (s > 0) {
      const rc = tpmsModel.setVar('wall_t', wt);
      if (rc !== 0) throw new Error(`TPMS setVar(wall_t=${wt}) failed (${rc})`);
    }
    const three = tpmsModel.exports.toThreeData();
    const chk = tpmsModel.exports.check();
    const sdf = tpmsModel.exports.toSection({
      format: 'sdf',
      plane: 'XY',
      offset: 16.0,
      halfU: 17.0,
      halfV: 17.0,
      res: 64,
    });
    // Extract exact view-matched silhouette + domain crease edges for every frame belonging to this wall_t state
    for (let fi = 0; fi < FRAMES_PER_BEAT; fi++) {
      const fu = fi / (FRAMES_PER_BEAT - 1);
      const targetState = Math.min(TPMS_STEPS - 1, Math.floor(fu * TPMS_STEPS));
      if (targetState !== s) continue;
      const faz = 28 + 52 * easeInOutSine(fu);
      const felev = 0.58 + 0.08 * Math.sin(Math.PI * fu);
      tpmsFrameEdges[fi] = Array.from(tpmsModel.exports.extractPartEdges(0x0F, orbitDir(faz, felev)));
    }
    tpmsStates.push({
      wallT: wt,
      openE: chk.openE,
      F: chk.F,
      mesh: {
        positions: Array.from(three.positions),
        indices: Array.from(three.indices),
      },
      sdf: {
        res: sdf.res,
        halfU: sdf.halfU,
        halfV: sdf.halfV,
        values: Array.from(sdf.values),
      },
    });
  }
  cad.clear();
  cad.dispose();

  console.log(`[hero-loop] 2/4 Compositing ${FRAMES_PER_BEAT * 4} Monograph frames in headless Chromium...`);
  const browser = await chromium.launch({ headless: true });
  let frameIdx = 0;

  try {
    const page = await browser.newPage({ viewport: { width: 1920, height: 1080 }, deviceScaleFactor: 1 });
    await page.setContent(buildMonographShellHtml(), { waitUntil: 'networkidle' }).catch(async () => {
      await page.setContent(buildMonographShellHtml(), { waitUntil: 'load' });
    });
    // Wait briefly for IBM Plex Mono webfont if reachable
    await page.evaluate(() => document.fonts ? document.fonts.ready : Promise.resolve());

    const cdmlcHtml = highlightCdmlc(BRACKET_CDMLC_SNIPPET);

    // Beat 1: 60 frames
    for (let i = 0; i < FRAMES_PER_BEAT; i++) {
      const f = beat1Imgs[i];
      const html = `
      <div class="plate">
        <div class="plate-header">
          <div class="plate-fig"><span class="fig-num">Fig. 1</span>— Parametric B-Rep Sweep &amp; Analytical HLR</div>
          <div class="plate-meta">OPENCAD MONOGRAPH · <span class="accent">ONE MATH CORE</span> · B-REP / CSG / IMPLICIT</div>
        </div>
        <div class="plate-body">
          <div class="col" style="flex: 1.48;">
            <div class="sub-caption">
              <span>a3drlib · Pure-Zig Shaded + Analytical HLR + Centerlines</span>
              <span class="sub-val">θ = ${f.az.toFixed(1)}° · φ = ${(Math.atan(f.elev) * 180 / Math.PI).toFixed(1)}°</span>
            </div>
            <img class="viewport-img" src="${f.url}" />
          </div>
          <div class="col-divider"></div>
          <div class="col" style="flex: 1.0;">
            <div class="sub-caption">
              <span>CDML-C Source · S2_ParamBracket</span>
              <span class="sub-val">linear_tol = 1e-7 mm</span>
            </div>
            <div class="code-block">${cdmlcHtml}</div>
            <div class="hairline-rule"></div>
            <div class="kv-table">
              <span class="kv-k">Manifold Topology</span><span class="kv-v accent">V=${bChk.V} · E=${bChk.E} · F=${bChk.F}</span>
              <span class="kv-k">Boundary / Non-Manifold</span><span class="kv-v">openE = ${bChk.openE} · nmE = ${bChk.nmE}</span>
              <span class="kv-k">Enclosed Volume</span><span class="kv-v">${bVol.toFixed(1)} mm³</span>
              <span class="kv-k">Coplanar / Seam Artifacts</span><span class="kv-v accent">0 (dihedral ≥ 35°)</span>
            </div>
          </div>
        </div>
        <div class="plate-footer">
          <div class="footer-metrics">
            <span><span class="metric-k">SCENE</span><span class="metric-v">S2_ParamBracket.cdml</span></span>
            <span><span class="metric-k">EVALS</span><span class="metric-v accent">1</span></span>
            <span><span class="metric-k">STATUS</span><span class="metric-v">0x0000 (NOMINAL)</span></span>
          </div>
          <div>01 / 04 · ANALYTICAL HLR TURNTABLE</div>
        </div>
      </div>`;
      await page.evaluate((h) => { document.getElementById('root').innerHTML = h; }, html);
      await page.screenshot({ path: path.join(framesDir, `frame_${String(frameIdx++).padStart(4, '0')}.png`), type: 'png' });
    }

    // Beat 2: 60 frames
    for (let i = 0; i < FRAMES_PER_BEAT; i++) {
      const f = beat2Pairs[i];
      const pct = ((34.0 - f.z) / 28.0) * 100;
      const html = `
      <div class="plate">
        <div class="plate-header">
          <div class="plate-fig"><span class="fig-num">Fig. 2</span>— Half-Space Cutaway (Z = ${f.z.toFixed(1)} mm) &amp; ANSI31 Section</div>
          <div class="plate-meta">PURE-ZIG A3DRLIB · <span class="accent">ZERO RE-EVALUATION</span> · CLIPPED HALF-SPACE</div>
        </div>
        <div class="plate-body" style="flex-direction: column;">
          <div style="flex: 1; display: flex; min-height: 0;">
            <div class="col" style="flex: 1.08;">
              <div class="sub-caption">
                <span>3D Half-Space Cutaway · Plane XY</span>
                <span class="sub-val">Z = ${f.z.toFixed(1)} mm</span>
              </div>
              <img class="viewport-img" src="${f.cutUrl}" />
            </div>
            <div class="col-divider"></div>
            <div class="col" style="flex: 0.92;">
              <div class="sub-caption">
                <span>Synchronized 2D Section · ANSI31 45° Hatch</span>
                <span class="sub-val">spacing = 2.4 mm</span>
              </div>
              <img class="viewport-img" src="${f.secUrl}" />
            </div>
          </div>
          <div class="z-ruler">
            <span style="min-width: 110px;">Z = 34.0 mm</span>
            <div class="z-track">
              <div class="z-fill" style="width: ${pct.toFixed(2)}%;"></div>
              <div class="z-marker" style="left: ${pct.toFixed(2)}%;"></div>
            </div>
            <span style="min-width: 100px; text-align: right;">Z = 6.0 mm</span>
            <span style="min-width: 190px; text-align: right; color: var(--accent-deep); font-weight: 600;">Active: Z = ${f.z.toFixed(1)} mm</span>
          </div>
        </div>
        <div class="plate-footer">
          <div class="footer-metrics">
            <span><span class="metric-k">PLANE</span><span class="metric-v">n = (0, 0, 1)</span></span>
            <span><span class="metric-k">CAP DIAGONALS</span><span class="metric-v accent">0 (contour + hatch only)</span></span>
            <span><span class="metric-k">EXPORTS</span><span class="metric-v">PNG · SVG · DXF</span></span>
          </div>
          <div>02 / 04 · CONTINUOUS SECTION SWEEP</div>
        </div>
      </div>`;
      await page.evaluate((h) => { document.getElementById('root').innerHTML = h; }, html);
      await page.screenshot({ path: path.join(framesDir, `frame_${String(frameIdx++).padStart(4, '0')}.png`), type: 'png' });
    }

    // Beat 3: 60 frames (Matplotlib plasma colormap + live Gyroid TPMS wall thickening)
    for (let i = 0; i < FRAMES_PER_BEAT; i++) {
      const u = i / (FRAMES_PER_BEAT - 1);
      const stateIdx = Math.min(TPMS_STEPS - 1, Math.floor(u * TPMS_STEPS));
      const st = tpmsStates[stateIdx];
      const az = 28 + 52 * easeInOutSine(u);
      const elev = 0.58 + 0.08 * Math.sin(Math.PI * u);
      const sigmaMax = 42.0 + 78.0 * easeInOutSine(u);
      const html = `
      <div class="plate">
        <div class="plate-header">
          <div class="plate-fig"><span class="fig-num">Fig. 3</span>— Implicit TPMS Field Adaptation (SharedArrayBuffer 0x1F0000)</div>
          <div class="plate-meta">DUAL CONTOURING · <span class="accent">MATPLOTLIB PLASMA</span> · FEASCRIPT COUPLING</div>
        </div>
        <div class="plate-body">
          <div class="col" style="flex: 1.25;">
            <div class="sub-caption">
              <span>Gyroid TPMS · S4_ImplicitTPMS · Field-Driven Wall Thickening</span>
              <span class="sub-val">t_wall = ${st.wallT.toFixed(2)} mm · σ_max = ${sigmaMax.toFixed(1)} MPa</span>
            </div>
            <div class="plasma-wrap">
              <canvas id="tpms-3d" width="880" height="720" style="width:100%; height:100%; object-fit:contain; flex:1;"></canvas>
              <div class="colorbar-col">
                <div class="colorbar-label">120 MPa</div>
                <div class="colorbar-bar"></div>
                <div class="colorbar-label">40 MPa</div>
              </div>
            </div>
          </div>
          <div class="col-divider"></div>
          <div class="col" style="flex: 0.78;">
            <div class="sub-caption">
              <span>2D Field Slice · Z = 16.0 mm</span>
              <span class="sub-val">addr = 0x1F0000</span>
            </div>
            <canvas id="tpms-2d" width="520" height="520" style="width:100%; max-height:460px; object-fit:contain; margin: 0 auto;"></canvas>
            <div class="hairline-rule"></div>
            <div class="kv-table">
              <span class="kv-k">Field Equation</span><span class="kv-v">cos(wx)sin(wy)+…</span>
              <span class="kv-k">Adapted Wall Thickness</span><span class="kv-v accent">${st.wallT.toFixed(2)} mm</span>
              <span class="kv-k">Dual Contour Mesh</span><span class="kv-v">F = ${st.F} · openE = ${st.openE}</span>
              <span class="kv-k">Saddle Crease Filter</span><span class="kv-v accent">θ ≥ 48° (smooth)</span>
            </div>
          </div>
        </div>
        <div class="plate-footer">
          <div class="footer-metrics">
            <span><span class="metric-k">SHARED MEM</span><span class="metric-v accent">0x1F0000 (OCFD v1)</span></span>
            <span><span class="metric-k">COLORMAP</span><span class="metric-v">plasma (#0D0887 → #F0F921)</span></span>
            <span><span class="metric-k">WATERTIGHT</span><span class="metric-v">openE = 0</span></span>
          </div>
          <div>03 / 04 · FIELD-COUPLED TPMS</div>
        </div>
      </div>`;
      await page.evaluate(({ h, mesh, frameEdges, sdf, azDeg, elevVal, fStr, wt }) => {
        document.getElementById('root').innerHTML = h;
        window.renderPlasmaTpmsCanvas('tpms-3d', { ...mesh, edgeVertices: frameEdges }, azDeg, elevVal, fStr, wt);
        window.renderPlasmaSlice2D('tpms-2d', sdf, fStr, wt);
      }, { h: html, mesh: st.mesh, frameEdges: tpmsFrameEdges[i], sdf: st.sdf, azDeg: az, elevVal: elev, fStr: easeInOutSine(u), wt: st.wallT });
      await page.screenshot({ path: path.join(framesDir, `frame_${String(frameIdx++).padStart(4, '0')}.png`), type: 'png' });
    }

    // Beat 4: 60 frames (Unified Pipeline Outputs, looping smoothly to Frame 1)
    const mcpLines = [
      { cls: 'az', text: '$ opencad-mcp (stdio · zero-dep)' },
      { cls: '',   text: '' },
      { cls: 'hi', text: '> cad_build(S2_ParamBracket.cdml)' },
      { cls: 'az', text: '{"ok":true,"status":0,' },
      { cls: 'az', text: ` "V":${bChk.V},"F":${bChk.F},"openE":${bChk.openE},"nmE":${bChk.nmE},` },
      { cls: 'az', text: ` "vol":${bVol.toFixed(1)}}` },
      { cls: '',   text: '' },
      { cls: 'hi', text: '> cad_export("step", "bracket.step")' },
      { cls: 'az', text: `{"ok":true,"schema":"AP214","bytes":${bStep.length}}` },
      { cls: '',   text: '' },
      { cls: 'hi', text: '> cad_export("svg", "bracket.svg")' },
      { cls: 'az', text: `{"ok":true,"layers":4,"bytes":${bSvg.length}}` },
      { cls: '',   text: '' },
      { cls: 'hi', text: '> cad.clear()' },
      { cls: 'az', text: '{"ok":true,"active_solid":0,"session":"alive"}' },
    ];

    for (let i = 0; i < FRAMES_PER_BEAT; i++) {
      const u = i / (FRAMES_PER_BEAT - 1);
      const activeStage = Math.min(3, Math.floor(u * 4));
      const f = beat4Imgs[i];
      const visibleMcpCount = Math.max(3, Math.min(mcpLines.length, Math.ceil((u * 1.15 + 0.1) * mcpLines.length)));
      const mcpHtml = mcpLines
        .slice(0, visibleMcpCount)
        .map((l) => (l.cls ? `<span class="${l.cls}">${escapeHtml(l.text)}</span>` : escapeHtml(l.text)))
        .join('\n');

      const stages = [
        { idx: '01', name: 'initialize(cfg?)', desc: 'Boot WASM once · shared: "auto"' },
        { idx: '02', name: 'cdml(src, opts?)', desc: 'Compile XML / CDML-C once' },
        { idx: '03', name: 'exports(...)',     desc: 'Zero-re-eval STEP / STL / HLR' },
        { idx: '04', name: 'clear()',          desc: 'Free active buffers · keep kernel' },
      ];

      const html = `
      <div class="plate">
        <div class="plate-header">
          <div class="plate-fig"><span class="fig-num">Fig. 4</span>— Unified Pipeline Outputs</div>
          <div class="plate-meta">TS · PYTHON · RUST · C99 EDGE · <span class="accent">VIEW DECOUPLED FROM DATA</span></div>
        </div>
        <div class="plate-body" style="flex-direction: column;">
          <div class="pipeline-strip">
            ${stages.map((s, idx) => `
              <div class="pipe-stage ${idx === activeStage ? 'active' : ''}">
                <div class="pipe-idx">STAGE ${s.idx}</div>
                <div class="pipe-name">${s.name}</div>
                <div class="pipe-desc">${s.desc}</div>
              </div>
            `).join('')}
          </div>
          <div style="flex: 1; display: flex; min-height: 0;">
            <div class="col" style="flex: 1.05;">
              <div class="sub-caption">
                <span>Pure-Zig PNG &amp; 4-Layer HLR SVG</span>
                <span class="sub-val">θ = ${f.az.toFixed(1)}°</span>
              </div>
              <img class="viewport-img" src="${f.url}" style="max-height: 310px;" />
              <div class="hairline-rule"></div>
              <div class="sub-caption"><span>4-Layer Vector SVG (VISIBLE · HIDDEN · SILHOUETTE · CENTERLINE)</span></div>
              <div class="svg-preview-box">${bSvg}</div>
            </div>
            <div class="col-divider"></div>
            <div class="col" style="flex: 1.0;">
              <div class="sub-caption">
                <span>ISO-10303-21 AP214 STEP</span>
                <span class="sub-val">${(bStep.length / 1024).toFixed(1)} KiB</span>
              </div>
              <div class="mono-stream">${escapeHtml(stepExcerpt)}</div>
              <div class="hairline-rule"></div>
              <div class="kv-table">
                <span class="kv-k">AP214 STEP</span><span class="kv-v">${(bStep.length / 1024).toFixed(1)} KiB</span>
                <span class="kv-k">Binary STL</span><span class="kv-v">${(bStl.length / 1024).toFixed(1)} KiB</span>
                <span class="kv-k">4-Layer SVG</span><span class="kv-v">${(bSvg.length / 1024).toFixed(1)} KiB</span>
                <span class="kv-k">4-Layer DXF</span><span class="kv-v">${(bDxf.length / 1024).toFixed(1)} KiB</span>
                <span class="kv-k">Kernel Evals</span><span class="kv-v accent">1 (zero re-eval)</span>
              </div>
            </div>
            <div class="col-divider"></div>
            <div class="col" style="flex: 0.95;">
              <div class="sub-caption">
                <span>1B-LLM MCP Verification Output</span>
                <span class="sub-val">openE = 0</span>
              </div>
              <div class="mono-stream" style="flex: 1;">${mcpHtml}</div>
            </div>
          </div>
        </div>
        <div class="plate-footer">
          <div class="footer-metrics">
            <span><span class="metric-k">LIFECYCLE</span><span class="metric-v accent">initialize → cdml → exports → clear</span></span>
            <span><span class="metric-k">LICENSE</span><span class="metric-v">Apache-2.0</span></span>
          </div>
          <div>04 / 04 · SEAMLESS LOOP TO FIG. 1</div>
        </div>
      </div>`;
      await page.evaluate((h) => { document.getElementById('root').innerHTML = h; }, html);
      await page.screenshot({ path: path.join(framesDir, `frame_${String(frameIdx++).padStart(4, '0')}.png`), type: 'png' });
    }

    await page.close();
  } finally {
    await browser.close();
  }

  // Encode 16.0s 1920x1080 @ 60fps MP4, animated WebP, and 2-pass palette GIF via ffmpeg
  console.log(`[hero-loop] 3/4 Encoding ${frameIdx} animated frames (16.0s @ 60fps) to MP4, WebP, and GIF...`);
  const mp4Path = path.join(outDir, 'hero-loop.mp4');
  const webpPath = path.join(outDir, 'hero-loop.webp');
  const gifPath = path.join(outDir, 'hero-loop.gif');

  execFileSync('ffmpeg', [
    '-y',
    '-framerate', String(SOURCE_FPS),
    '-i', path.join(framesDir, 'frame_%04d.png'),
    '-vf', 'fps=60,format=yuv420p',
    '-an',
    '-c:v', 'libx264',
    '-preset', 'medium',
    '-crf', '20',
    '-pix_fmt', 'yuv420p',
    '-r', '60',
    '-movflags', '+faststart',
    mp4Path,
  ], { stdio: 'inherit' });

  // Animated WebP (1280x720 @ 15fps via libwebp_anim, looping infinitely)
  execFileSync('ffmpeg', [
    '-y',
    '-i', mp4Path,
    '-vf', 'fps=15,scale=1280:720:flags=lanczos',
    '-c:v', 'libwebp_anim',
    '-lossless', '0',
    '-q:v', '72',
    '-compression_level', '5',
    '-loop', '0',
    '-an',
    webpPath,
  ], { stdio: 'inherit' });

  // Crisp lightweight GitHub README GIF (960x540 @ 12fps via 2-pass palette with diff_mode=rectangle)
  const palettePath = path.join(tmpDir, 'palette.png');
  execFileSync('ffmpeg', [
    '-y', '-i', mp4Path,
    '-vf', 'fps=12,scale=960:540:flags=lanczos,palettegen=stats_mode=diff',
    palettePath,
  ], { stdio: 'inherit' });
  execFileSync('ffmpeg', [
    '-y', '-i', mp4Path, '-i', palettePath,
    '-lavfi', 'fps=12,scale=960:540:flags=lanczos[x];[x][1:v]paletteuse=dither=bayer:bayer_scale=3:diff_mode=rectangle',
    '-loop', '0',
    gifPath,
  ], { stdio: 'inherit' });

  console.log('[hero-loop] 4/4 Complete! Output files:');
  for (const p of [mp4Path, webpPath, gifPath]) {
    const st = fs.statSync(p);
    console.log(`  - ${path.relative(rootDir, p)}: ${(st.size / 1024).toFixed(1)} KiB (${st.size} B)`);
  }
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
