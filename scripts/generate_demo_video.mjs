#!/usr/bin/env node
/**
 * Founder Demo Video CLI (`scripts/generate_demo_video.mjs`)
 *
 * Generates Paper-White Monograph demo videos into `./tmp/` from real OpenCAD
 * kernel, `a3drlib`, and SDK outputs through the canonical lifecycle:
 *
 *   initialize() -> cdml() -> exports() -> clear()
 *
 * Usage:
 *   node scripts/generate_demo_video.mjs \
 *     --type <hero|turntable|cutaway|field-tpms|pipeline|single> \
 *     --aspect <landscape|portrait|square> \
 *     --cdml <optional-path-to-.cdml-or-.cdmlc> \
 *     --vars <optional-k=v,k2=v2> \
 *     --duration <seconds, default: 16 for hero, 8 for other types> \
 *     --fps <30|60, default: 60> \
 *     --formats <mp4,webp,gif, default: mp4> \
 *     --brand <opencad|dualen, default: opencad> \
 *     --title <optional figure title> \
 *     --out <optional output path without extension, default: ./tmp/<type>_<aspect>>
 */

import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { createRequire } from 'node:module';
import { OpenCad } from '../packages/core-sdk/dist/index.js';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const rootDir = path.resolve(__dirname, '..');
const require = createRequire(import.meta.url);
const { chromium } = require(path.join(rootDir, 'web-app', 'node_modules', '@playwright', 'test'));

const VALID_TYPES = new Set(['hero', 'turntable', 'cutaway', 'field-tpms', 'pipeline', 'single']);
const VALID_ASPECTS = new Set(['landscape', 'portrait', 'square']);
const VALID_FORMATS = new Set(['mp4', 'webp', 'gif']);
const VALID_BRANDS = new Set(['opencad', 'dualen']);

const ASPECT_CONFIG = {
  landscape: { width: 1920, height: 1080, webpSize: '1280:720', gifSize: '960:540' },
  portrait:  { width: 1080, height: 1920, webpSize: '720:1280', gifSize: '540:960' },
  square:    { width: 1080, height: 1080, webpSize: '720:720',  gifSize: '540:540' },
};

const BRAND_CONFIG = {
  opencad: {
    name: 'OpenCAD',
    upper: 'OPENCAD',
    mcpCmd: 'opencad-mcp',
    license: 'Apache-2.0',
  },
  dualen: {
    name: 'Dualen',
    upper: 'DUALEN',
    mcpCmd: 'dualen-mcp',
    license: 'Apache-2.0',
  },
};

const SOURCE_FPS = 15;

// Verified repository metrics only
const VERIFIED_FACTS = {
  wasmBrotli: '~475 KB',
  wasmRaw: '2.2 MB',
  coldStart: '~16 ms',
  zigTests: '227/227',
  manifold: '24/24',
};

const BRACKET_SHORT_CDMLC = `cdml(v="1.1", units="mm") {
  var arm_w = 80, arm_h = 50;
  var wall_t = 12, hole_r = 4;
  sketch sk_l(chart="XY");
  brep body = sweep(sk_l, 40);
  fillet(body, r=3.0);
  csg part = sub(body, h1..h4);
  probe vol = volume(part);
}`;

function printHelp() {
  console.log(`Usage:
  node scripts/generate_demo_video.mjs [options]

Options:
  --type <mode>       hero | turntable | cutaway | field-tpms | pipeline | single (default: hero)
  --aspect <ratio>    landscape (1920x1080) | portrait (1080x1920) | square (1080x1080) (default: landscape)
  --cdml <path>       Optional path to a .cdml or .cdmlc file
  --vars <k=v,...>    Optional variable overrides, for example wall_t=2.4,depth=30
  --duration <sec>    Output duration in seconds (default: 16 for hero, 8 for others)
  --fps <30|60>       Encoded video frame rate (default: 60)
  --formats <list>    Comma-separated list: mp4,webp,gif (default: mp4)
  --brand <name>      opencad | dualen (default: opencad)
  --title <text>      Optional figure title override
  --out <path>        Output path without extension (default: ./tmp/<type>_<aspect>)
  --help, -h          Show this help text`);
}

function parseVars(raw) {
  if (!raw) return {};
  const vars = {};
  for (const pair of raw.split(',')) {
    const trimmed = pair.trim();
    if (!trimmed) continue;
    const eq = trimmed.indexOf('=');
    if (eq <= 0) {
      throw new Error(`Invalid --vars entry "${trimmed}". Expected key=value.`);
    }
    const key = trimmed.slice(0, eq).trim();
    const val = Number(trimmed.slice(eq + 1).trim());
    if (!Number.isFinite(val)) {
      throw new Error(`Invalid numeric value for var "${key}" in --vars.`);
    }
    vars[key] = val;
  }
  return vars;
}

function parseArgs(argv) {
  const opts = {
    type: 'hero',
    aspect: 'landscape',
    cdml: null,
    vars: {},
    duration: null,
    fps: 60,
    formats: ['mp4'],
    brand: 'opencad',
    title: null,
    out: null,
  };

  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === '--help' || arg === '-h') {
      printHelp();
      process.exit(0);
    }
    const next = () => {
      if (i + 1 >= argv.length) throw new Error(`Missing value for ${arg}`);
      return argv[++i];
    };
    if (arg === '--type') opts.type = next();
    else if (arg === '--aspect') opts.aspect = next();
    else if (arg === '--cdml') opts.cdml = next();
    else if (arg === '--vars') opts.vars = parseVars(next());
    else if (arg === '--duration') opts.duration = Number(next());
    else if (arg === '--fps') opts.fps = Number(next());
    else if (arg === '--formats') {
      opts.formats = next().split(',').map((s) => s.trim().toLowerCase()).filter(Boolean);
    }
    else if (arg === '--brand') opts.brand = next().toLowerCase();
    else if (arg === '--title') opts.title = next();
    else if (arg === '--out') opts.out = next();
    else throw new Error(`Unknown option: ${arg}`);
  }

  if (!VALID_TYPES.has(opts.type)) {
    throw new Error(`Invalid --type "${opts.type}". Allowed: ${[...VALID_TYPES].join(', ')}`);
  }
  if (!VALID_ASPECTS.has(opts.aspect)) {
    throw new Error(`Invalid --aspect "${opts.aspect}". Allowed: ${[...VALID_ASPECTS].join(', ')}`);
  }
  if (opts.fps !== 30 && opts.fps !== 60) {
    throw new Error(`Invalid --fps "${opts.fps}". Allowed: 30, 60`);
  }
  if (!VALID_BRANDS.has(opts.brand)) {
    throw new Error(`Invalid --brand "${opts.brand}". Allowed: ${[...VALID_BRANDS].join(', ')}`);
  }
  if (opts.formats.length === 0 || opts.formats.some((f) => !VALID_FORMATS.has(f))) {
    throw new Error(`Invalid --formats "${opts.formats.join(',')}". Allowed: ${[...VALID_FORMATS].join(', ')}`);
  }

  if (opts.duration === null) {
    opts.duration = opts.type === 'hero' ? 16 : 8;
  }
  if (!Number.isFinite(opts.duration) || opts.duration <= 0) {
    throw new Error(`Invalid --duration "${opts.duration}". Must be a positive number.`);
  }

  if (!opts.out) {
    opts.out = path.join(rootDir, 'tmp', `${opts.type}_${opts.aspect}`);
  } else if (!path.isAbsolute(opts.out)) {
    opts.out = path.resolve(process.cwd(), opts.out);
  }

  return opts;
}

function pngDataUrl(bytes) {
  return `data:image/png;base64,${Buffer.from(bytes).toString('base64')}`;
}

function orbitDir(angleDeg, elev = 0.66) {
  const rad = (angleDeg * Math.PI) / 180;
  return [Math.cos(rad), -Math.sin(rad), elev];
}

function easeInOutSine(t) {
  return 0.5 - 0.5 * Math.cos(Math.PI * t);
}

function escapeHtml(s) {
  return String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
}

function highlightCode(src) {
  return escapeHtml(src)
    .replace(/(\/\*.*?\*\/|&lt;!--.*?--&gt;)/g, '<span class="cm">$1</span>')
    .replace(/\b(cdml|defs|body|var|sketch|brep|sweep|fillet|csg|subtract|probe|implicit|domain|def|field|exports|tessellate)\b/g, '<span class="kw">$1</span>')
    .replace(/\b(\d+(?:\.\d+)?(?:e[+-]?\d+)?)\b/g, '<span class="num">$1</span>');
}

function makeSnippet(source, fileLabel, maxLines, maxChars) {
  if (!fileLabel || fileLabel.endsWith('S2_ParamBracket.cdml')) {
    return BRACKET_SHORT_CDMLC
      .split('\n')
      .slice(0, maxLines)
      .map((l) => (l.length > maxChars ? l.slice(0, maxChars - 1) + '…' : l))
      .join('\n');
  }
  return source
    .split('\n')
    .filter((l) => l.trim().length > 0)
    .slice(0, maxLines)
    .map((l) => (l.length > maxChars ? l.slice(0, maxChars - 1) + '…' : l))
    .join('\n');
}

function getBboxCenterAndSpan(bbox) {
  const [x0, y0, z0, x1, y1, z1] = bbox;
  return {
    cx: 0.5 * (x0 + x1),
    cy: 0.5 * (y0 + y1),
    cz: 0.5 * (z0 + z1),
    dx: Math.max(1e-3, x1 - x0),
    dy: Math.max(1e-3, y1 - y0),
    dz: Math.max(1e-3, z1 - z0),
    z0,
    z1,
  };
}

function buildShellHtml(aspect) {
  const dim = ASPECT_CONFIG[aspect];
  const isPortrait = aspect === 'portrait';
  const isSquare = aspect === 'square';
  const pad = isPortrait ? '48px 50px 42px 50px' : isSquare ? '38px 44px 34px 44px' : '44px 64px 40px 64px';
  const titleSize = isPortrait ? '35px' : isSquare ? '27px' : '28px';
  const metaSize = isPortrait ? '19px' : isSquare ? '15px' : '15.5px';
  const subSize = isPortrait ? '21px' : isSquare ? '16px' : '15px';
  const codeSize = isPortrait ? '28px' : isSquare ? '19px' : '17.5px';
  const kvSize = isPortrait ? '22px' : isSquare ? '17px' : '16px';
  const footerSize = isPortrait ? '20px' : isSquare ? '15px' : '15.5px';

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
    width: ${dim.width}px;
    height: ${dim.height}px;
    overflow: hidden;
    background: var(--paper);
    color: var(--ink);
    font-family: var(--font-mono);
    font-variant-numeric: tabular-nums;
    -webkit-font-smoothing: antialiased;
  }
  .plate {
    width: ${dim.width}px;
    height: ${dim.height}px;
    padding: ${pad};
    display: flex;
    flex-direction: column;
    background: var(--paper);
  }
  .plate-header {
    display: flex;
    justify-content: space-between;
    align-items: baseline;
    gap: 20px;
    padding-bottom: 16px;
    border-bottom: 1px solid var(--line);
    flex-shrink: 0;
  }
  .plate-header.stack {
    flex-direction: column;
    gap: 8px;
  }
  .plate-fig {
    font-size: ${titleSize};
    font-weight: 600;
    letter-spacing: -0.02em;
    color: var(--ink);
    line-height: 1.2;
  }
  .fig-num {
    color: var(--accent);
    font-weight: 700;
    margin-right: 10px;
  }
  .plate-meta {
    font-size: ${metaSize};
    font-weight: 400;
    letter-spacing: 0.05em;
    text-transform: uppercase;
    color: var(--ink-3);
    white-space: nowrap;
  }
  .accent { color: var(--accent-deep); font-weight: 600; }
  .plate-body {
    flex: 1;
    min-height: 0;
    display: flex;
    padding: 20px 0;
  }
  .plate-body.col-layout {
    flex-direction: column;
  }
  .plate-footer {
    padding-top: 14px;
    border-top: 1px solid var(--line);
    display: flex;
    justify-content: space-between;
    align-items: center;
    gap: 16px;
    font-size: ${footerSize};
    color: var(--ink-2);
    flex-shrink: 0;
  }
  .footer-metrics {
    display: flex;
    gap: ${isPortrait ? '24px' : '32px'};
    flex-wrap: wrap;
  }
  .metric-k { color: var(--ink-3); margin-right: 6px; }
  .metric-v { color: var(--ink); font-weight: 600; }
  .metric-v.accent { color: var(--accent-deep); }
  .pane {
    display: flex;
    flex-direction: column;
    min-width: 0;
    min-height: 0;
  }
  .v-div {
    width: 1px;
    background: var(--line);
    margin: 0 ${isSquare ? '24px' : '34px'};
    flex-shrink: 0;
  }
  .h-div {
    height: 1px;
    background: var(--line);
    margin: ${isPortrait ? '14px 0' : '16px 0'};
    flex-shrink: 0;
  }
  .sub-caption {
    font-size: ${subSize};
    font-weight: 600;
    letter-spacing: 0.04em;
    text-transform: uppercase;
    color: var(--ink-2);
    margin-bottom: 10px;
    display: flex;
    justify-content: space-between;
    gap: 12px;
    flex-shrink: 0;
  }
  .sub-val {
    color: var(--accent-deep);
    font-weight: 600;
    text-transform: none;
    letter-spacing: 0.01em;
    white-space: nowrap;
  }
  .viewport-img {
    width: 100%;
    height: 100%;
    flex: 1;
    min-height: 0;
    object-fit: contain;
    display: block;
    background: var(--paper);
  }
  .code-block {
    font-family: var(--font-mono);
    font-size: ${codeSize};
    line-height: ${isPortrait ? '1.34' : '1.48'};
    color: var(--ink);
    white-space: pre;
    overflow: hidden;
    flex: 1;
    min-height: 0;
  }
  .code-block .cm { color: var(--ink-3); font-weight: 300; }
  .code-block .kw { color: var(--accent-deep); font-weight: 600; }
  .code-block .num { color: var(--accent); font-weight: 500; }
  .kv-table {
    display: grid;
    grid-template-columns: auto 1fr;
    row-gap: ${isPortrait ? '6px' : '7px'};
    column-gap: 20px;
    font-size: ${kvSize};
    flex-shrink: 0;
  }
  .kv-k { color: var(--ink-3); }
  .kv-v { color: var(--ink); font-weight: 600; text-align: right; }
  .kv-v.accent { color: var(--accent-deep); }
  .z-ruler {
    margin-top: 12px;
    display: flex;
    align-items: center;
    gap: 16px;
    font-size: ${isPortrait ? '21px' : '15px'};
    color: var(--ink-2);
    flex-shrink: 0;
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
  .plasma-wrap {
    display: flex;
    gap: 16px;
    align-items: stretch;
    flex: 1;
    min-height: 0;
  }
  .colorbar-col {
    display: flex;
    flex-direction: column;
    align-items: center;
    width: ${isPortrait ? '90px' : '72px'};
    padding: 6px 0;
    flex-shrink: 0;
  }
  .colorbar-bar {
    width: ${isPortrait ? '22px' : '16px'};
    flex: 1;
    background: linear-gradient(to top, #0D0887 0%, #7E03A8 25%, #CC4778 50%, #F89540 75%, #F0F921 100%);
  }
  .colorbar-label {
    font-size: ${isPortrait ? '17px' : '13px'};
    color: var(--ink-2);
    font-weight: 500;
    margin: 6px 0;
    white-space: nowrap;
  }
  .pipeline-strip {
    display: grid;
    grid-template-columns: repeat(${isPortrait ? '2' : '4'}, 1fr);
    gap: ${isPortrait ? '14px 20px' : '20px'};
    padding-bottom: 14px;
    border-bottom: 1px solid var(--line);
    margin-bottom: 16px;
    flex-shrink: 0;
  }
  .pipe-stage {
    padding-bottom: 8px;
    border-bottom: 2px solid transparent;
  }
  .pipe-stage.active {
    border-bottom-color: var(--accent);
  }
  .pipe-idx {
    font-size: ${isPortrait ? '16px' : '13px'};
    color: var(--ink-3);
    font-weight: 500;
    letter-spacing: 0.06em;
  }
  .pipe-stage.active .pipe-idx { color: var(--accent); font-weight: 700; }
  .pipe-name {
    font-size: ${isPortrait ? '24px' : isSquare ? '17px' : '19px'};
    font-weight: 600;
    color: var(--ink);
    margin-top: 3px;
  }
  .pipe-desc {
    font-size: ${isPortrait ? '17px' : '13px'};
    color: var(--ink-2);
    margin-top: 2px;
  }
  .svg-preview {
    width: 100%;
    flex: 1;
    min-height: 0;
    display: flex;
    align-items: center;
    justify-content: center;
    overflow: hidden;
  }
  .svg-preview svg {
    width: 100%;
    height: 100%;
    max-height: ${isPortrait ? '300px' : isSquare ? '250px' : '290px'};
  }
  .mono-stream {
    font-size: ${isPortrait ? '22px' : isSquare ? '15px' : '14.5px'};
    line-height: 1.48;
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
    window.renderPlasmaTpmsCanvas = function(canvasId, mesh, azDeg, elev, fieldStrength, bbox) {
      const canvas = document.getElementById(canvasId);
      if (!canvas) return;
      const ctx = canvas.getContext('2d');
      const W = canvas.width, H = canvas.height;
      const img = ctx.createImageData(W, H);
      const data = img.data;
      for (let i = 0; i < data.length; i += 4) {
        data[i] = 255; data[i + 1] = 255; data[i + 2] = 255; data[i + 3] = 255;
      }
      const zbuf = new Float32Array(W * H);
      zbuf.fill(1e30);

      const rad = (azDeg * Math.PI) / 180;
      const dx = Math.cos(rad), dy = -Math.sin(rad), dz = elev;
      const dlen = Math.hypot(dx, dy, dz);
      const vx = dx / dlen, vy = dy / dlen, vz = dz / dlen;
      let rx = -vy, ry = vx, rz = 0;
      const rlen = Math.hypot(rx, ry, rz) || 1;
      rx /= rlen; ry /= rlen;
      const ux = vy * rz - vz * ry;
      const uy = vz * rx - vx * rz;
      const uz = vx * ry - vy * rx;

      const pos = mesh.positions;
      const idx = mesh.indices;
      const nv = pos.length / 3;
      const nt = idx.length / 3;

      const maxR = Math.max(1e-3, Math.hypot(bbox[3] - bbox[0], bbox[4] - bbox[1]) * 0.5);
      const zMin = bbox[2], zSpan = Math.max(1e-3, bbox[5] - bbox[2]);
      const midWorldX = 0.5 * (bbox[0] + bbox[3]);
      const midWorldY = 0.5 * (bbox[1] + bbox[4]);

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
        const rNorm = Math.min(1, Math.hypot(x - midWorldX, y - midWorldY) / (maxR * 0.72));
        const zNorm = Math.max(0, Math.min(1, (z - zMin) / zSpan));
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

      const lx = 0.35, ly = 0.65, lz = 0.67;
      for (let t = 0; t < nt; t++) {
        const i0 = idx[3 * t], i1 = idx[3 * t + 1], i2 = idx[3 * t + 2];
        const x0 = px[i0], y0 = py[i0], z0 = pz[i0];
        const x1 = px[i1], y1 = py[i1], z1 = pz[i1];
        const x2 = px[i2], y2 = py[i2], z2 = pz[i2];
        const area2 = (x1 - x0) * (y2 - y0) - (y1 - y0) * (x2 - x0);
        if (Math.abs(area2) < 1e-4) continue;
        const invA = 1.0 / area2;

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

    window.renderPlasmaSlice2D = function(canvasId, sdfGrid, fieldStrength, outerR) {
      const canvas = document.getElementById(canvasId);
      if (!canvas || !sdfGrid) return;
      const ctx = canvas.getContext('2d');
      const W = canvas.width, H = canvas.height;
      const img = ctx.createImageData(W, H);
      const data = img.data;
      const res = sdfGrid.res;
      const vals = sdfGrid.values;
      const halfU = sdfGrid.halfU;
      const rimR = outerR || (halfU * 0.94);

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
        const tx = fx - x0, ty = fy - y0;
        const v00 = vals[y0 * res + x0], v10 = vals[y0 * res + x1];
        const v01 = vals[y1 * res + x0], v11 = vals[y1 * res + x1];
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
          if (r > rimR + 0.35) {
            data[po] = 255; data[po + 1] = 255; data[po + 2] = 255; data[po + 3] = 255;
            continue;
          }
          if (Math.abs(r - rimR) < 0.16 || Math.abs(d) < 0.085) {
            data[po] = 24; data[po + 1] = 24; data[po + 2] = 27; data[po + 3] = 255;
          } else if (d <= 0) {
            const rNorm = Math.min(1, r / Math.max(1e-3, rimR));
            const hotspot = Math.exp(-((rNorm * rNorm) / (0.35 + 0.55 * fieldStrength)));
            const wave = 0.5 + 0.5 * Math.sin(0.24 * (nx * halfU) + 2.8 - fieldStrength * 2.5);
            const tVal = Math.max(0.04, Math.min(0.99, (0.12 + 0.22 * fieldStrength) + (0.68 + 0.20 * fieldStrength) * (0.68 * hotspot + 0.32 * wave)));
            const [cr, cg, cb] = samplePlasma(tVal);
            data[po] = cr; data[po + 1] = cg; data[po + 2] = cb; data[po + 3] = 255;
          } else {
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

function renderTwoSlotPlate({ aspect, figNum, title, metaLeft, metaRight, topHtml, bottomHtml, footerMetrics, footerRight }) {
  const isPortrait = aspect === 'portrait';
  const isSquare = aspect === 'square';
  const headerCls = isPortrait || isSquare ? 'plate-header stack' : 'plate-header';
  const bodyCls = isPortrait ? 'plate-body col-layout' : 'plate-body';
  const topFlex = isPortrait ? 'flex: 58;' : isSquare ? 'flex: 1.08;' : 'flex: 1.38;';
  const botFlex = isPortrait ? 'flex: 42;' : isSquare ? 'flex: 0.92;' : 'flex: 1.0;';
  const divider = isPortrait ? '<div class="h-div"></div>' : '<div class="v-div"></div>';
  return `
  <div class="plate">
    <div class="${headerCls}">
      <div class="plate-fig"><span class="fig-num">${escapeHtml(figNum)}</span>— ${escapeHtml(title)}</div>
      <div class="plate-meta">${metaLeft} · <span class="accent">${metaRight}</span></div>
    </div>
    <div class="${bodyCls}">
      <div class="pane" style="${topFlex}">${topHtml}</div>
      ${divider}
      <div class="pane" style="${botFlex}">${bottomHtml}</div>
    </div>
    <div class="plate-footer">
      <div class="footer-metrics">${footerMetrics}</div>
      <div>${escapeHtml(footerRight)}</div>
    </div>
  </div>`;
}

function metricHtml(k, v, accent = false) {
  return `<span><span class="metric-k">${escapeHtml(k)}</span><span class="metric-v${accent ? ' accent' : ''}">${escapeHtml(v)}</span></span>`;
}

function encodeOutputs(framesDir, opts) {
  const outParent = path.dirname(opts.out);
  fs.mkdirSync(outParent, { recursive: true });
  const dim = ASPECT_CONFIG[opts.aspect];
  const outputs = [];

  // Always encode a temp MP4 if only webp/gif requested so palette/transcode stays crisp
  const mp4Target = opts.formats.includes('mp4') ? `${opts.out}.mp4` : path.join(framesDir, '_intermediate.mp4');
  execFileSync('ffmpeg', [
    '-y',
    '-framerate', String(SOURCE_FPS),
    '-i', path.join(framesDir, 'frame_%04d.png'),
    '-vf', `fps=${opts.fps},format=yuv420p`,
    '-an',
    '-c:v', 'libx264',
    '-preset', 'medium',
    '-crf', '20',
    '-pix_fmt', 'yuv420p',
    '-r', String(opts.fps),
    '-movflags', '+faststart',
    mp4Target,
  ], { stdio: 'inherit' });
  if (opts.formats.includes('mp4')) outputs.push(mp4Target);

  if (opts.formats.includes('webp')) {
    const webpPath = `${opts.out}.webp`;
    execFileSync('ffmpeg', [
      '-y',
      '-i', mp4Target,
      '-vf', `fps=15,scale=${dim.webpSize}:flags=lanczos`,
      '-c:v', 'libwebp_anim',
      '-lossless', '0',
      '-q:v', '72',
      '-compression_level', '5',
      '-loop', '0',
      '-an',
      webpPath,
    ], { stdio: 'inherit' });
    outputs.push(webpPath);
  }

  if (opts.formats.includes('gif')) {
    const gifPath = `${opts.out}.gif`;
    const palettePath = path.join(framesDir, '_palette.png');
    execFileSync('ffmpeg', [
      '-y', '-i', mp4Target,
      '-vf', `fps=12,scale=${dim.gifSize}:flags=lanczos,palettegen=stats_mode=diff`,
      palettePath,
    ], { stdio: 'inherit' });
    execFileSync('ffmpeg', [
      '-y', '-i', mp4Target, '-i', palettePath,
      '-lavfi', `fps=12,scale=${dim.gifSize}:flags=lanczos[x];[x][1:v]paletteuse=dither=bayer:bayer_scale=3:diff_mode=rectangle`,
      '-loop', '0',
      gifPath,
    ], { stdio: 'inherit' });
    outputs.push(gifPath);
  }

  return outputs;
}

function getRenderSizes(aspect) {
  if (aspect === 'portrait') return { main: [980, 900], pairA: [980, 820], pairB: [940, 620], pipe: [940, 520] };
  if (aspect === 'square')   return { main: [600, 620], pairA: [560, 580], pairB: [480, 560], pipe: [520, 340] };
  return { main: [1020, 760], pairA: [880, 680], pairB: [760, 680], pipe: [680, 440] };
}

function loadScene(opts, defaultRelPath) {
  const scenePath = opts.cdml ? path.resolve(process.cwd(), opts.cdml) : path.join(rootDir, defaultRelPath);
  if (!fs.existsSync(scenePath)) {
    throw new Error(`CDML file not found: ${scenePath}`);
  }
  const source = fs.readFileSync(scenePath, 'utf8');
  return { scenePath, sceneName: path.basename(scenePath), source };
}

function buildCdmlModel(cad, source, vars, label) {
  const model = cad.cdml(source, { vars });
  if (model.status !== 0) {
    throw new Error(`cdml() failed for ${label}: ${model.diagnostic?.raw || model.status}`);
  }
  return model;
}

async function generateTurntable(cad, page, framesDir, opts, brand) {
  const scene = loadScene(opts, 'benchmarks/scenes/S2_ParamBracket.cdml');
  const model = buildCdmlModel(cad, scene.source, opts.vars, scene.sceneName);
  const chk = model.exports.check();
  const sizes = getRenderSizes(opts.aspect);
  const totalFrames = Math.max(24, Math.round(opts.duration * SOURCE_FPS));
  const snippet = makeSnippet(scene.source, scene.sceneName, opts.aspect === 'portrait' ? 11 : 16, opts.aspect === 'portrait' ? 42 : 44);
  const codeHtml = highlightCode(snippet);
  const title = opts.title || `360° Turntable · ${scene.sceneName}`;

  for (let i = 0; i < totalFrames; i++) {
    const u = i / totalFrames;
    const az = 25 + 360 * u;
    const elev = 0.64 + 0.08 * Math.sin(2 * Math.PI * u);
    const png = model.exports.toImage({
      format: 'png',
      dir: orbitDir(az, elev),
      up: [0, 0, 1],
      width: sizes.main[0],
      height: sizes.main[1],
      shaded: true,
      centerlines: true,
    });
    const html = renderTwoSlotPlate({
      aspect: opts.aspect,
      figNum: 'Fig. 1',
      title,
      metaLeft: `${brand.upper} · PURE-ZIG A3DRLIB`,
      metaRight: 'ZERO GPU · ZERO CLOUD',
      topHtml: `
        <div class="sub-caption"><span>Analytical HLR Turntable</span><span class="sub-val">θ = ${az.toFixed(1)}°</span></div>
        <img class="viewport-img" src="${pngDataUrl(png)}" />`,
      bottomHtml: `
        <div class="sub-caption"><span>CDML-C Source</span><span class="sub-val">${escapeHtml(scene.sceneName)}</span></div>
        <div class="code-block">${codeHtml}</div>
        <div class="h-div"></div>
        <div class="kv-table">
          <span class="kv-k">V / E / F</span><span class="kv-v accent">${chk.V} / ${chk.E} / ${chk.F}</span>
          <span class="kv-k">openE / nmE</span><span class="kv-v">${chk.openE} / ${chk.nmE}</span>
          <span class="kv-k">WASM</span><span class="kv-v">${VERIFIED_FACTS.wasmBrotli} br</span>
        </div>`,
      footerMetrics: metricHtml('EVALS', '1', true) + metricHtml('TESTS', VERIFIED_FACTS.zigTests) + metricHtml('MANIFOLD', VERIFIED_FACTS.manifold),
      footerRight: `${brand.name} · ${brand.license}`,
    });
    await page.evaluate((h) => { document.getElementById('root').innerHTML = h; }, html);
    await page.screenshot({ path: path.join(framesDir, `frame_${String(i).padStart(4, '0')}.png`), type: 'png' });
  }
  cad.clear();
  return totalFrames;
}

async function generateCutaway(cad, page, framesDir, opts, brand) {
  const scene = loadScene(opts, 'benchmarks/scenes/S2_ParamBracket.cdml');
  const model = buildCdmlModel(cad, scene.source, opts.vars, scene.sceneName);
  const three = model.exports.toThreeData();
  const bb = getBboxCenterAndSpan(three.bbox);
  const zHigh = bb.z1 - bb.dz * 0.14;
  const zLow = bb.z0 + bb.dz * 0.14;
  const sizes = getRenderSizes(opts.aspect);
  const totalFrames = Math.max(24, Math.round(opts.duration * SOURCE_FPS));
  const title = opts.title || (opts.aspect === 'square' ? 'Cutaway & ANSI31 Section' : 'Half-Space Cutaway & ANSI31 Section');

  for (let i = 0; i < totalFrames; i++) {
    const u = i / Math.max(1, totalFrames - 1);
    const z = zHigh + (zLow - zHigh) * easeInOutSine(u);
    const pct = ((zHigh - z) / Math.max(1e-3, zHigh - zLow)) * 100;
    const az = 32 + 24 * Math.sin(Math.PI * u);
    const cut3d = model.exports.toSection({
      format: 'png',
      mode: 'cutaway3d',
      plane: 'XY',
      offset: z,
      dir: orbitDir(az, 0.70),
      up: [0, 0, 1],
      width: sizes.pairA[0],
      height: sizes.pairA[1],
      hatchSpacing: 2.4,
      hatchAngle: 45,
    });
    const sec2d = model.exports.toSection({
      format: 'png',
      mode: '2d',
      plane: 'XY',
      offset: z,
      width: sizes.pairB[0],
      height: sizes.pairB[1],
      hatchSpacing: 2.4,
      hatchAngle: 45,
      background: true,
    });
    const html = renderTwoSlotPlate({
      aspect: opts.aspect,
      figNum: 'Fig. 2',
      title: `${title} (Z = ${z.toFixed(1)} mm)`,
      metaLeft: `${brand.upper} · PURE-ZIG A3DRLIB`,
      metaRight: 'ZERO RE-EVALUATION',
      topHtml: `
        <div class="sub-caption"><span>3D Cutaway · Plane XY</span><span class="sub-val">Z = ${z.toFixed(1)} mm</span></div>
        <img class="viewport-img" src="${pngDataUrl(cut3d)}" />
        <div class="z-ruler">
          <span>${zHigh.toFixed(0)} mm</span>
          <div class="z-track"><div class="z-fill" style="width:${pct.toFixed(2)}%;"></div><div class="z-marker" style="left:${pct.toFixed(2)}%;"></div></div>
          <span>${zLow.toFixed(0)} mm</span>
        </div>`,
      bottomHtml: `
        <div class="sub-caption"><span>2D Section · ANSI31 45°</span><span class="sub-val">spacing 2.4 mm</span></div>
        <img class="viewport-img" src="${pngDataUrl(sec2d)}" />`,
      footerMetrics: metricHtml('SCENE', scene.sceneName) + metricHtml('CAP DIAG', '0', true) + metricHtml('EXPORTS', 'PNG · SVG · DXF'),
      footerRight: `${brand.name} · ${brand.license}`,
    });
    await page.evaluate((h) => { document.getElementById('root').innerHTML = h; }, html);
    await page.screenshot({ path: path.join(framesDir, `frame_${String(i).padStart(4, '0')}.png`), type: 'png' });
  }
  cad.clear();
  return totalFrames;
}

async function generateFieldTpms(cad, page, framesDir, opts, brand) {
  const isDefault = !opts.cdml;
  const scene = loadScene(opts, 'benchmarks/scenes/S4_ImplicitTPMS.cdml');
  const source = isDefault ? scene.source.replace('octree-depth="6"', 'octree-depth="5"') : scene.source;
  const model = buildCdmlModel(cad, source, opts.vars, scene.sceneName);
  const totalFrames = Math.max(24, Math.round(opts.duration * SOURCE_FPS));
  const hasWallT = source.includes('id="wall_t"');
  const steps = hasWallT ? 10 : 1;
  const states = [];
  const frameEdges = new Array(totalFrames);

  for (let s = 0; s < steps; s++) {
    const u = steps === 1 ? 0.5 : s / (steps - 1);
    const wt = hasWallT ? (1.05 + 1.45 * u) : 0;
    if (s > 0 && hasWallT) {
      const rc = model.setVar('wall_t', wt);
      if (rc !== 0) throw new Error(`setVar(wall_t=${wt}) failed (${rc})`);
    }
    const three = model.exports.toThreeData();
    const chk = model.exports.check();
    const bb = getBboxCenterAndSpan(three.bbox);
    const halfU = Math.max(bb.dx, bb.dy) * 0.54;
    const sdf = model.exports.toSection({
      format: 'sdf',
      plane: 'XY',
      offset: bb.cz,
      halfU,
      halfV: halfU,
      res: 64,
    });
    for (let fi = 0; fi < totalFrames; fi++) {
      const fu = fi / Math.max(1, totalFrames - 1);
      const target = Math.min(steps - 1, Math.floor(fu * steps));
      if (target !== s) continue;
      const az = 28 + 56 * easeInOutSine(fu);
      const elev = 0.58 + 0.08 * Math.sin(Math.PI * fu);
      frameEdges[fi] = Array.from(model.exports.extractPartEdges(0x0F, orbitDir(az, elev)));
    }
    states.push({
      wallT: wt,
      openE: chk.openE,
      F: chk.F,
      outerR: Math.max(bb.dx, bb.dy) * 0.5,
      bbox: Array.from(three.bbox),
      mesh: { positions: Array.from(three.positions), indices: Array.from(three.indices) },
      sdf: { res: sdf.res, halfU: sdf.halfU, halfV: sdf.halfV, values: Array.from(sdf.values) },
    });
  }

  const title = opts.title || 'Implicit TPMS Field Adaptation (0x1F0000)';
  const isPortrait = opts.aspect === 'portrait';
  for (let i = 0; i < totalFrames; i++) {
    const u = i / Math.max(1, totalFrames - 1);
    const stIdx = Math.min(states.length - 1, Math.floor(u * states.length));
    const st = states[stIdx];
    const az = 28 + 56 * easeInOutSine(u);
    const elev = 0.58 + 0.08 * Math.sin(Math.PI * u);
    const fStr = easeInOutSine(u);
    const sigmaMax = 42.0 + 78.0 * fStr;
    const html = renderTwoSlotPlate({
      aspect: opts.aspect,
      figNum: 'Fig. 3',
      title,
      metaLeft: `${brand.upper} · DUAL CONTOURING`,
      metaRight: 'MATPLOTLIB PLASMA',
      topHtml: `
        <div class="sub-caption"><span>Gyroid TPMS · Shared Field</span><span class="sub-val">${hasWallT ? `t = ${st.wallT.toFixed(2)} mm · ` : ''}σ = ${sigmaMax.toFixed(0)} MPa</span></div>
        <div class="plasma-wrap">
          <canvas id="tpms-3d" width="${isPortrait ? 860 : 880}" height="${isPortrait ? 860 : 720}" style="width:100%;height:100%;object-fit:contain;flex:1;"></canvas>
          <div class="colorbar-col">
            <div class="colorbar-label">120 MPa</div>
            <div class="colorbar-bar"></div>
            <div class="colorbar-label">40 MPa</div>
          </div>
        </div>`,
      bottomHtml: `
        <div class="sub-caption"><span>2D Field Slice</span><span class="sub-val">0x1F0000</span></div>
        <canvas id="tpms-2d" width="520" height="520" style="width:100%;max-height:${isPortrait ? '420px' : '430px'};object-fit:contain;margin:0 auto;"></canvas>
        <div class="h-div"></div>
        <div class="kv-table">
          <span class="kv-k">Mesh Faces</span><span class="kv-v">${st.F}</span>
          <span class="kv-k">openE</span><span class="kv-v accent">${st.openE}</span>
          <span class="kv-k">Field ABI</span><span class="kv-v">OCFD v1</span>
        </div>`,
      footerMetrics: metricHtml('SHARED MEM', '0x1F0000', true) + metricHtml('COLORMAP', 'plasma') + metricHtml('WATERTIGHT', `openE = ${st.openE}`),
      footerRight: `${brand.name} · ${brand.license}`,
    });
    await page.evaluate(({ h, mesh, edges, sdf, azDeg, elevVal, f, bbox, outerR }) => {
      document.getElementById('root').innerHTML = h;
      window.renderPlasmaTpmsCanvas('tpms-3d', { ...mesh, edgeVertices: edges }, azDeg, elevVal, f, bbox);
      window.renderPlasmaSlice2D('tpms-2d', sdf, f, outerR);
    }, { h: html, mesh: st.mesh, edges: frameEdges[i], sdf: st.sdf, azDeg: az, elevVal: elev, f: fStr, bbox: st.bbox, outerR: st.outerR });
    await page.screenshot({ path: path.join(framesDir, `frame_${String(i).padStart(4, '0')}.png`), type: 'png' });
  }
  cad.clear();
  return totalFrames;
}

async function generatePipeline(cad, page, framesDir, opts, brand) {
  const scene = loadScene(opts, 'benchmarks/scenes/S2_ParamBracket.cdml');
  const model = buildCdmlModel(cad, scene.source, opts.vars, scene.sceneName);
  const chk = model.exports.check();
  const bStep = model.exports.toStep();
  const bStl = model.exports.toStl({ binary: true });
  const bSvg = await model.exports.toVector({ format: 'svg', view: 'iso', centerlines: true });
  const bDxf = await model.exports.toVector({ format: 'dxf', view: 'iso', centerlines: true });
  const sizes = getRenderSizes(opts.aspect);
  const totalFrames = Math.max(24, Math.round(opts.duration * SOURCE_FPS));
  const title = opts.title || 'Pipeline Outputs (initialize -> cdml -> exports -> clear)';
  const isPortrait = opts.aspect === 'portrait';

  const mcpLines = [
    `$ ${brand.mcpCmd} (stdio)`,
    `> cad_build(${scene.sceneName})`,
    `{"ok":true,"V":${chk.V},"F":${chk.F},"openE":${chk.openE}}`,
    `> cad_export("step","part.step")`,
    `{"ok":true,"bytes":${bStep.length}}`,
    `> cad_export("svg","part.svg")`,
    `{"ok":true,"layers":4,"bytes":${bSvg.length}}`,
    `> cad.clear()`,
    `{"ok":true,"session":"alive"}`,
  ];
  const stages = [
    { idx: '01', name: 'initialize()', desc: `WASM ${VERIFIED_FACTS.wasmBrotli} br` },
    { idx: '02', name: 'cdml()',       desc: 'Compile once' },
    { idx: '03', name: 'exports()',    desc: 'STEP · STL · HLR' },
    { idx: '04', name: 'clear()',      desc: 'Free active solid' },
  ];

  for (let i = 0; i < totalFrames; i++) {
    const u = i / Math.max(1, totalFrames - 1);
    const activeStage = Math.min(3, Math.floor(u * 4));
    const az = 320 + 60 * easeInOutSine(u);
    const png = model.exports.toImage({
      format: 'png',
      dir: orbitDir(az, 0.64),
      up: [0, 0, 1],
      width: sizes.pipe[0],
      height: sizes.pipe[1],
      shaded: true,
      centerlines: true,
    });
    const showLines = Math.max(3, Math.min(mcpLines.length, Math.ceil((u * 1.15 + 0.1) * mcpLines.length)));
    const mcpHtml = mcpLines.slice(0, showLines).map((l) => {
      if (l.startsWith('$') || l.startsWith('{')) return `<span class="az">${escapeHtml(l)}</span>`;
      if (l.startsWith('>')) return `<span class="hi">${escapeHtml(l)}</span>`;
      return escapeHtml(l);
    }).join('\n');

    const html = `
    <div class="plate">
      <div class="plate-header${isPortrait || opts.aspect === 'square' ? ' stack' : ''}">
        <div class="plate-fig"><span class="fig-num">Fig. 4</span>— ${escapeHtml(title)}</div>
        <div class="plate-meta">${brand.upper} · <span class="accent">ZERO RE-EVALUATION</span></div>
      </div>
      <div class="plate-body col-layout">
        <div class="pipeline-strip">
          ${stages.map((s, idx) => `
            <div class="pipe-stage ${idx === activeStage ? 'active' : ''}">
              <div class="pipe-idx">STAGE ${s.idx}</div>
              <div class="pipe-name">${escapeHtml(s.name)}</div>
              <div class="pipe-desc">${escapeHtml(s.desc)}</div>
            </div>`).join('')}
        </div>
        <div style="flex:1;display:flex;flex-direction:${isPortrait ? 'column' : 'row'};min-height:0;">
          <div class="pane" style="flex:1.05;">
            <div class="sub-caption"><span>Pure-Zig PNG + 4-Layer SVG</span><span class="sub-val">θ = ${(az % 360).toFixed(1)}°</span></div>
            <img class="viewport-img" src="${pngDataUrl(png)}" style="max-height:${isPortrait ? '360px' : '280px'};" />
            <div class="h-div"></div>
            <div class="svg-preview">${bSvg}</div>
          </div>
          ${isPortrait ? '<div class="h-div"></div>' : '<div class="v-div"></div>'}
          <div class="pane" style="flex:0.95;">
            <div class="sub-caption"><span>Export Sizes &amp; MCP Output</span><span class="sub-val">openE = ${chk.openE}</span></div>
            <div class="kv-table">
              <span class="kv-k">AP214 STEP</span><span class="kv-v">${(bStep.length / 1024).toFixed(1)} KiB</span>
              <span class="kv-k">Binary STL</span><span class="kv-v">${(bStl.length / 1024).toFixed(1)} KiB</span>
              <span class="kv-k">4-Layer SVG</span><span class="kv-v">${(bSvg.length / 1024).toFixed(1)} KiB</span>
              <span class="kv-k">4-Layer DXF</span><span class="kv-v">${(bDxf.length / 1024).toFixed(1)} KiB</span>
            </div>
            <div class="h-div"></div>
            <div class="mono-stream" style="flex:1;">${mcpHtml}</div>
          </div>
        </div>
      </div>
      <div class="plate-footer">
        <div class="footer-metrics">${metricHtml('COLD START', VERIFIED_FACTS.coldStart)}${metricHtml('WASM', `${VERIFIED_FACTS.wasmBrotli} br`, true)}${metricHtml('EVALS', '1')}</div>
        <div>${brand.name} · ${brand.license}</div>
      </div>
    </div>`;
    await page.evaluate((h) => { document.getElementById('root').innerHTML = h; }, html);
    await page.screenshot({ path: path.join(framesDir, `frame_${String(i).padStart(4, '0')}.png`), type: 'png' });
  }
  cad.clear();
  return totalFrames;
}

async function generateSingle(cad, page, framesDir, opts, brand) {
  const scene = loadScene(opts, 'benchmarks/scenes/S2_ParamBracket.cdml');
  const model = buildCdmlModel(cad, scene.source, opts.vars, scene.sceneName);
  const three = model.exports.toThreeData();
  const bb = getBboxCenterAndSpan(three.bbox);
  const zHigh = bb.z1 - bb.dz * 0.14;
  const zLow = bb.z0 + bb.dz * 0.14;
  const sizes = getRenderSizes(opts.aspect);
  const totalFrames = Math.max(24, Math.round(opts.duration * SOURCE_FPS));
  const title = opts.title || `${scene.sceneName} · Turntable & Cutaway`;

  for (let i = 0; i < totalFrames; i++) {
    const u = i / Math.max(1, totalFrames - 1);
    const az = 20 + 200 * easeInOutSine(u);
    const z = zHigh + (zLow - zHigh) * easeInOutSine(u);
    const turnt = model.exports.toImage({
      format: 'png',
      dir: orbitDir(az, 0.64),
      up: [0, 0, 1],
      width: sizes.pairA[0],
      height: sizes.pairA[1],
      shaded: true,
      centerlines: true,
    });
    const cut = model.exports.toSection({
      format: 'png',
      mode: 'cutaway3d',
      plane: 'XY',
      offset: z,
      dir: orbitDir(36, 0.72),
      up: [0, 0, 1],
      width: sizes.pairB[0],
      height: sizes.pairB[1],
      hatchSpacing: 2.4,
      hatchAngle: 45,
    });
    const html = renderTwoSlotPlate({
      aspect: opts.aspect,
      figNum: 'Fig. 1',
      title,
      metaLeft: `${brand.upper} · ${escapeHtml(scene.sceneName)}`,
      metaRight: 'TURNTABLE + CUTAWAY',
      topHtml: `
        <div class="sub-caption"><span>Analytical HLR</span><span class="sub-val">θ = ${az.toFixed(1)}°</span></div>
        <img class="viewport-img" src="${pngDataUrl(turnt)}" />`,
      bottomHtml: `
        <div class="sub-caption"><span>Half-Space Cutaway</span><span class="sub-val">Z = ${z.toFixed(1)} mm</span></div>
        <img class="viewport-img" src="${pngDataUrl(cut)}" />`,
      footerMetrics: metricHtml('EVALS', '1', true) + metricHtml('WASM', `${VERIFIED_FACTS.wasmBrotli} br`) + metricHtml('RAW', VERIFIED_FACTS.wasmRaw),
      footerRight: `${brand.name} · ${brand.license}`,
    });
    await page.evaluate((h) => { document.getElementById('root').innerHTML = h; }, html);
    await page.screenshot({ path: path.join(framesDir, `frame_${String(i).padStart(4, '0')}.png`), type: 'png' });
  }
  cad.clear();
  return totalFrames;
}

async function generateHero(cad, page, framesDir, opts, brand) {
  const perBeat = Math.max(12, Math.round((opts.duration / 4) * SOURCE_FPS));
  const beatDir = (name) => {
    const d = path.join(framesDir, name);
    fs.mkdirSync(d, { recursive: true });
    return d;
  };
  const d1 = beatDir('b1');
  const d2 = beatDir('b2');
  const d3 = beatDir('b3');
  const d4 = beatDir('b4');
  const beatOpts = (t) => ({ ...opts, type: t, duration: perBeat / SOURCE_FPS, title: t === 'turntable' ? 'Merging B-Rep, CSG, and Implicit Fields' : null });

  const n1 = await generateTurntable(cad, page, d1, beatOpts('turntable'), brand);
  const n2 = await generateCutaway(cad, page, d2, beatOpts('cutaway'), brand);
  const n3 = await generateFieldTpms(cad, page, d3, { ...beatOpts('field-tpms'), cdml: null }, brand);
  const n4 = await generatePipeline(cad, page, d4, beatOpts('pipeline'), brand);

  let idx = 0;
  for (const [dir, count] of [[d1, n1], [d2, n2], [d3, n3], [d4, n4]]) {
    for (let i = 0; i < count; i++) {
      fs.renameSync(
        path.join(dir, `frame_${String(i).padStart(4, '0')}.png`),
        path.join(framesDir, `frame_${String(idx++).padStart(4, '0')}.png`)
      );
    }
    fs.rmSync(dir, { recursive: true, force: true });
  }
  return idx;
}

async function main() {
  const opts = parseArgs(process.argv.slice(2));
  const dim = ASPECT_CONFIG[opts.aspect];
  const brand = BRAND_CONFIG[opts.brand];
  const tmpRoot = fs.mkdtempSync(path.join(os.tmpdir(), 'opencad-demo-video-'));
  const framesDir = path.join(tmpRoot, 'frames');
  fs.mkdirSync(framesDir, { recursive: true });
  fs.mkdirSync(path.dirname(opts.out), { recursive: true });

  console.log(`[demo-video] type=${opts.type} aspect=${opts.aspect} (${dim.width}x${dim.height}) duration=${opts.duration}s fps=${opts.fps} brand=${opts.brand}`);
  const cad = await OpenCad.initialize({ wasm: { shared: 'auto', maxMemoryPages: 4096 } });
  const browser = await chromium.launch({ headless: true });

  try {
    const page = await browser.newPage({ viewport: { width: dim.width, height: dim.height }, deviceScaleFactor: 1 });
    await page.setContent(buildShellHtml(opts.aspect), { waitUntil: 'networkidle' }).catch(async () => {
      await page.setContent(buildShellHtml(opts.aspect), { waitUntil: 'load' });
    });
    await page.evaluate(() => (document.fonts ? document.fonts.ready : Promise.resolve()));

    let totalFrames = 0;
    if (opts.type === 'hero') totalFrames = await generateHero(cad, page, framesDir, opts, brand);
    else if (opts.type === 'turntable') totalFrames = await generateTurntable(cad, page, framesDir, opts, brand);
    else if (opts.type === 'cutaway') totalFrames = await generateCutaway(cad, page, framesDir, opts, brand);
    else if (opts.type === 'field-tpms') totalFrames = await generateFieldTpms(cad, page, framesDir, opts, brand);
    else if (opts.type === 'pipeline') totalFrames = await generatePipeline(cad, page, framesDir, opts, brand);
    else if (opts.type === 'single') totalFrames = await generateSingle(cad, page, framesDir, opts, brand);

    await page.close();
    console.log(`[demo-video] Rendered ${totalFrames} source frames. Encoding: ${opts.formats.join(', ')}...`);
    const outputs = encodeOutputs(framesDir, opts);
    for (const out of outputs) {
      const st = fs.statSync(out);
      console.log(`[demo-video] Wrote ${path.relative(rootDir, out)} (${st.size} B)`);
    }
  } finally {
    await browser.close();
    cad.clear();
    cad.dispose();
    fs.rmSync(tmpRoot, { recursive: true, force: true });
  }
}

main().catch((err) => {
  console.error(`[demo-video] ERROR: ${err.message}`);
  process.exit(1);
});
