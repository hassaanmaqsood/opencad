/**
 * @file build_dist_publish.js
 * Assembles and packages the zero-account GitHub distribution bundle (dist-publish/).
 * Stages:
 * 1. CDN ESM Bundle (opencad.mjs, opencad.d.ts, cad_core.wasm)
 * 2. Web Component Bundle (opencad-element.mjs)
 * 3. Pure-WASM Python distribution package (dist-publish/python/)
 * 4. Pure-WASM Rust distribution crate (dist-publish/rust/)
 * 5. Single-File Offline Portable HTML (dist-publish/opencad-portable.html)
 * 6. Root package.json for `npm install github:hassaanmaqsood/opencad#dist`
 */

import fs from 'node:fs';
import path from 'node:path';
import { execSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const rootDir = path.resolve(__dirname, '..');
const distPublishDir = path.resolve(rootDir, 'dist-publish');
const rootEsbuild = path.resolve(rootDir, 'node_modules/.bin/esbuild');
const webAppEsbuild = path.resolve(rootDir, 'web-app/node_modules/.bin/esbuild');
const esbuildBin = fs.existsSync(rootEsbuild) ? rootEsbuild : webAppEsbuild;

console.log('[dist-publish] Starting OpenCAD GitHub-only distribution assembly...');

// 1. Clean & recreate staging directory
if (fs.existsSync(distPublishDir)) {
  fs.rmSync(distPublishDir, { recursive: true, force: true });
}
fs.mkdirSync(distPublishDir, { recursive: true });

// 2. Ensure core-sdk is compiled
console.log('[dist-publish] Compiling packages/core-sdk...');
execSync('npm --prefix packages/core-sdk run build', { cwd: rootDir, stdio: 'inherit' });

// 3. Bundle opencad.mjs (ESM CDN bundle)
console.log('[dist-publish] Bundling opencad.mjs...');
execSync(
  `"${esbuildBin}" packages/core-sdk/src/index.ts --bundle --format=esm --target=es2022 --outfile=dist-publish/opencad.mjs --minify`,
  { cwd: rootDir, stdio: 'inherit' }
);

// 4. Bundle opencad-element.mjs (<opencad-viewer> Web Component)
console.log('[dist-publish] Bundling opencad-element.mjs...');
execSync(
  `"${esbuildBin}" packages/core-sdk/src/element.ts --bundle --format=esm --target=es2022 --outfile=dist-publish/opencad-element.mjs --minify`,
  { cwd: rootDir, stdio: 'inherit' }
);

// 4b. Bundle opencad-mcp.mjs (Zero-dependency stdio MCP server for npx opencad-mcp)
console.log('[dist-publish] Bundling opencad-mcp.mjs...');
execSync(
  `"${esbuildBin}" packages/core-sdk/src/mcp.ts --bundle --platform=node --format=esm --target=es2022 --outfile=dist-publish/opencad-mcp.mjs --minify`,
  { cwd: rootDir, stdio: 'inherit' }
);
fs.chmodSync(path.resolve(distPublishDir, 'opencad-mcp.mjs'), 0o755);

// 5. Generate consolidated opencad.d.ts
console.log('[dist-publish] Generating opencad.d.ts...');
const dtsTypes = fs.readFileSync(path.resolve(rootDir, 'packages/core-sdk/dist/types.d.ts'), 'utf8');
const dtsLoader = fs.readFileSync(path.resolve(rootDir, 'packages/core-sdk/dist/loader.d.ts'), 'utf8');
const dtsSession = fs.readFileSync(path.resolve(rootDir, 'packages/core-sdk/dist/session.d.ts'), 'utf8');
const dtsKernel = fs.readFileSync(path.resolve(rootDir, 'packages/core-sdk/dist/kernel.d.ts'), 'utf8');
const dtsFluent = fs.readFileSync(path.resolve(rootDir, 'packages/core-sdk/dist/fluent.d.ts'), 'utf8');
const dtsElement = fs.readFileSync(path.resolve(rootDir, 'packages/core-sdk/dist/element.d.ts'), 'utf8');

const combinedDts = `// OpenCAD TypeScript Definitions Bundle
${dtsTypes.replace(/import\s+.*?;/g, '').replace(/export\s+\*.*?;/g, '')}
${dtsLoader.replace(/import\s+.*?;/g, '').replace(/export\s+\*.*?;/g, '')}
${dtsSession.replace(/import\s+.*?;/g, '').replace(/export\s+\*.*?;/g, '')}
${dtsKernel.replace(/import\s+.*?;/g, '').replace(/export\s+\*.*?;/g, '')}
${dtsFluent.replace(/import\s+.*?;/g, '').replace(/export\s+\*.*?;/g, '')}
${dtsElement.replace(/import\s+.*?;/g, '').replace(/export\s+\*.*?;/g, '')}
`;
fs.writeFileSync(path.resolve(distPublishDir, 'opencad.d.ts'), combinedDts, 'utf8');

// 6. Copy stripped cad_core.wasm / cad_kernel.wasm / cad_kernel_single.wasm (with optional wasm-opt -Oz)
console.log('[dist-publish] Copying WASM binaries (checking for optional wasm-opt -Oz)...');
const wasmSrc = path.resolve(rootDir, 'web-app/public/cad_kernel.wasm');
const wasmSingleSrc = path.resolve(rootDir, 'web-app/public/cad_kernel_single.wasm');
if (!fs.existsSync(wasmSrc)) {
  throw new Error(`cad_kernel.wasm not found at ${wasmSrc}`);
}

let hasWasmOpt = false;
try {
  execSync('wasm-opt --version', { stdio: 'ignore' });
  hasWasmOpt = true;
} catch {
  hasWasmOpt = false;
}

function stageWasmBinary(srcPath, destPath, isShared) {
  if (hasWasmOpt) {
    const flags = isShared
      ? '-Oz --enable-simd --enable-bulk-memory --enable-threads'
      : '-Oz --enable-simd --enable-bulk-memory';
    try {
      execSync(`wasm-opt ${flags} "${srcPath}" -o "${destPath}"`, { stdio: 'inherit' });
      return;
    } catch (err) {
      console.warn(`[dist-publish] wasm-opt failed on ${path.basename(srcPath)}, falling back to raw binary:`, err.message);
    }
  }
  fs.copyFileSync(srcPath, destPath);
}

stageWasmBinary(wasmSrc, path.resolve(distPublishDir, 'cad_kernel.wasm'), true);
fs.copyFileSync(path.resolve(distPublishDir, 'cad_kernel.wasm'), path.resolve(distPublishDir, 'cad_core.wasm'));
if (fs.existsSync(wasmSingleSrc)) {
  stageWasmBinary(wasmSingleSrc, path.resolve(distPublishDir, 'cad_kernel_single.wasm'), false);
}

// 7. Write root package.json for `npm install github:...`
console.log('[dist-publish] Writing package.json...');
const pkgJson = {
  name: "opencad",
  version: "0.1.0",
  description: "Zero-account GitHub-distributed OpenCAD WebAssembly Core & Web Component",
  type: "module",
  main: "./opencad.mjs",
  module: "./opencad.mjs",
  types: "./opencad.d.ts",
  bin: {
    "opencad-mcp": "./opencad-mcp.mjs"
  },
  exports: {
    ".": {
      "import": "./opencad.mjs",
      "types": "./opencad.d.ts"
    },
    "./element": {
      "import": "./opencad-element.mjs"
    },
    "./mcp": {
      "import": "./opencad-mcp.mjs"
    }
  },
  files: [
    "opencad.mjs",
    "opencad.d.ts",
    "opencad-element.mjs",
    "opencad-mcp.mjs",
    "cad_core.wasm",
    "cad_kernel.wasm",
    "cad_kernel_single.wasm",
    "README.md",
    "skill.md",
    "examples",
    "python",
    "rust"
  ],
  keywords: ["cad", "b-rep", "wasm", "parametric", "web-component"],
  author: "OpenCAD Contributors",
  license: "Apache-2.0"
};
fs.writeFileSync(path.resolve(distPublishDir, 'package.json'), JSON.stringify(pkgJson, null, 2), 'utf8');

// 8. Write dist-publish README.md
console.log('[dist-publish] Writing README.md...');
const distReadme = `# OpenCAD Distribution Branch (\`dist\`)

This branch contains zero-account, production-ready distribution artifacts for OpenCAD.

## 1. Web Component (Zero-Code HTML Embedding)
\`\`\`html
<script type="module" src="https://cdn.jsdelivr.net/gh/hassaanmaqsood/opencad@dist/opencad-element.mjs"></script>
<opencad-viewer template="cnc-bracket" sliders="true" height="500px"></opencad-viewer>
\`\`\`

## 2. ESM CDN Import
\`\`\`javascript
import { OpenCadCore } from 'https://cdn.jsdelivr.net/gh/hassaanmaqsood/opencad@dist/opencad.mjs';
const cad = await OpenCadCore.create();
const box = cad.createBox(50, 30, 10);
\`\`\`

## 3. Node.js / Bun Git Install
\`\`\`bash
npm install github:hassaanmaqsood/opencad#dist
\`\`\`

## 4. Python Git Install
\`\`\`bash
pip install "git+https://github.com/hassaanmaqsood/opencad.git@dist#subdirectory=python"
\`\`\`

## 5. Rust Git Dependency
\`\`\`bash
cargo add opencad --git https://github.com/hassaanmaqsood/opencad --branch dist
\`\`\`
`;
fs.writeFileSync(path.resolve(distPublishDir, 'README.md'), distReadme, 'utf8');

// Shared filter to keep build artifacts, caches, and VCS junk out of dist-publish/
const EXCLUDED_NAMES = new Set([
  'target',
  'node_modules',
  '__pycache__',
  '.pytest_cache',
  '.mypy_cache',
  '.venv',
  '.pio',
  'build',
  'dist',
  '.git',
  '.DS_Store',
  'Cargo.lock',
]);
function copyFilter(src) {
  const base = path.basename(src);
  if (EXCLUDED_NAMES.has(base)) return false;
  if (base.endsWith('.pyc') || base.endsWith('.pyo') || base.endsWith('.egg-info')) return false;
  return true;
}

// 9. Stage Python distribution
console.log('[dist-publish] Staging Python wrapper in dist-publish/python/...');
const pythonSrc = path.resolve(rootDir, 'bindings/python');
const pythonDest = path.resolve(distPublishDir, 'python');
fs.cpSync(pythonSrc, pythonDest, { recursive: true, filter: copyFilter });
fs.copyFileSync(wasmSrc, path.resolve(pythonDest, 'opencad/cad_core.wasm'));
const kernelWasmSrc = path.resolve(rootDir, 'web-app/public/cad_kernel.wasm');
if (fs.existsSync(kernelWasmSrc)) {
  fs.copyFileSync(kernelWasmSrc, path.resolve(pythonDest, 'opencad/cad_kernel.wasm'));
}

// 10. Stage Rust distribution
console.log('[dist-publish] Staging Rust wrapper in dist-publish/rust/...');
const rustSrc = path.resolve(rootDir, 'bindings/rust');
const rustDest = path.resolve(distPublishDir, 'rust');
fs.cpSync(rustSrc, rustDest, { recursive: true, filter: copyFilter });
fs.copyFileSync(wasmSrc, path.resolve(rustDest, 'cad_core.wasm'));

// 10a. Stage Edge SDK distribution
console.log('[dist-publish] Staging Edge SDK in dist-publish/edge-sdk/...');
const edgeSrc = path.resolve(rootDir, 'packages/edge-sdk');
const edgeDest = path.resolve(distPublishDir, 'edge-sdk');
if (fs.existsSync(edgeSrc)) {
  fs.cpSync(edgeSrc, edgeDest, { recursive: true, filter: copyFilter });
}

// 10b. Stage Examples distribution & create opencad-examples.zip
console.log('[dist-publish] Staging examples in dist-publish/examples/...');
const examplesSrc = path.resolve(rootDir, 'examples');
const examplesDest = path.resolve(distPublishDir, 'examples');
fs.cpSync(examplesSrc, examplesDest, { recursive: true, filter: copyFilter });

console.log('[dist-publish] Creating opencad-examples.zip...');
try {
  execSync(`cd "${distPublishDir}" && zip -r opencad-examples.zip examples`, { stdio: 'inherit' });
} catch (e) {
  console.warn('Could not create opencad-examples.zip:', e);
}

// 11. Generate Single-File Offline Portable HTML (opencad-portable.html)
// Embeds cad_kernel_single.wasm (shared=false) so file:// and non-COOP/COEP browsers work with zero LinkError.
console.log('[dist-publish] Generating opencad-portable.html...');
const portableWasmPath = fs.existsSync(path.resolve(distPublishDir, 'cad_kernel_single.wasm'))
  ? path.resolve(distPublishDir, 'cad_kernel_single.wasm')
  : (fs.existsSync(wasmSingleSrc) ? wasmSingleSrc : wasmSrc);
const wasmBuffer = fs.readFileSync(portableWasmPath);
const wasmBase64 = wasmBuffer.toString('base64');

const portableHtml = `<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <title>OpenCAD Portable 3D CAD Studio (Offline)</title>
  <style>
    body, html { margin: 0; padding: 0; width: 100%; height: 100%; overflow: hidden; background: #0c0f17; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; color: #fff; }
    #canvas-container { width: 100%; height: 100%; position: relative; }
    #viewport-canvas { width: 100%; height: 100%; display: block; }
    .hud { position: absolute; top: 16px; left: 16px; background: rgba(18, 22, 31, 0.9); backdrop-filter: blur(12px); border: 1px solid rgba(255,255,255,0.12); padding: 12px 18px; border-radius: 8px; z-index: 10; box-shadow: 0 4px 20px rgba(0,0,0,0.5); }
    .hud h1 { margin: 0; font-size: 14px; font-weight: 700; display: flex; align-items: center; gap: 8px; color: #38bdf8; }
    .hud p { margin: 4px 0 0 0; font-size: 11px; color: #94a3b8; }
    .sliders-panel { position: absolute; top: 16px; right: 16px; width: 240px; background: rgba(18, 22, 31, 0.9); backdrop-filter: blur(12px); border: 1px solid rgba(56, 189, 248, 0.3); border-radius: 8px; padding: 14px; z-index: 10; box-shadow: 0 4px 20px rgba(0,0,0,0.5); }
    .slider-title { font-size: 12px; font-weight: 600; color: #cbd5e1; margin-bottom: 10px; display: flex; justify-content: space-between; }
    .slider-group { margin-bottom: 10px; }
    .slider-label { font-size: 11px; color: #94a3b8; display: flex; justify-content: space-between; margin-bottom: 4px; }
    .slider-input { width: 100%; accent-color: #0284c7; }
    .btn-export { width: 100%; padding: 8px; background: #059669; color: #fff; border: none; border-radius: 6px; font-size: 12px; font-weight: 600; cursor: pointer; margin-top: 8px; }
    .btn-export:hover { background: #047857; }
    .instructions { position: absolute; bottom: 16px; left: 50%; transform: translateX(-50%); background: rgba(18, 22, 31, 0.85); backdrop-filter: blur(8px); border: 1px solid rgba(255,255,255,0.1); border-radius: 6px; padding: 8px 16px; font-size: 11px; color: #94a3b8; pointer-events: none; z-index: 10; }
  </style>
</head>
<body>
  <div class="hud">
    <h1><span>📐</span> OpenCAD Portable (Offline Mode)</h1>
    <p>100% Embedded B-Rep Kernel • Zero Network Calls</p>
  </div>

  <div class="sliders-panel">
    <div class="slider-title">
      <span>Parametric Dimensions</span>
      <span style="font-size: 10px; color: #38bdf8;">LIVE</span>
    </div>
    <div class="slider-group">
      <div class="slider-label"><span>Width (X):</span><span id="val-width">2.0</span></div>
      <input type="range" id="slider-width" class="slider-input" min="0.5" max="5.0" step="0.1" value="2.0">
    </div>
    <div class="slider-group">
      <div class="slider-label"><span>Height (Y):</span><span id="val-height">2.0</span></div>
      <input type="range" id="slider-height" class="slider-input" min="0.5" max="5.0" step="0.1" value="2.0">
    </div>
    <div class="slider-group">
      <div class="slider-label"><span>Depth (Z):</span><span id="val-depth">2.0</span></div>
      <input type="range" id="slider-depth" class="slider-input" min="0.5" max="5.0" step="0.1" value="2.0">
    </div>
    <button class="btn-export" id="btn-export-step">📥 Export STEP (.step)</button>
    <button class="btn-export" id="btn-export-stl" style="background: #2563eb; margin-top: 6px;">📥 Export STL (.stl)</button>
  </div>

  <div class="instructions">
    <b>Left Drag:</b> Orbit | <b>Right Drag:</b> Pan | <b>Scroll:</b> Zoom
  </div>

  <div id="canvas-container">
    <canvas id="viewport-canvas"></canvas>
  </div>

  <script>
    // Embedded WASM binary (base64)
    const WASM_B64 = "${wasmBase64}";
    const wasmBinary = Uint8Array.from(atob(WASM_B64), c => c.charCodeAt(0));

    let wasmInstance = null;
    let wasmMemory = null;
    let canvas, gl;

    function createPortableBoxSolid() {
      const api = wasmInstance.exports;
      const w = parseFloat(document.getElementById('slider-width').value);
      const h = parseFloat(document.getElementById('slider-height').value);
      const d = parseFloat(document.getElementById('slider-depth').value);
      const enc = new TextEncoder();
      const xml = '<?xml version="1.0"?><cdml version="1.0" units="mm"><body><chart id="c"><vars><vec3 id="p0" x="0" y="0" z="0" fixed="true"/><vec3 id="e1" x="1" y="0" z="0" fixed="true"/><vec3 id="e2" x="0" y="1" z="0" fixed="true"/></vars></chart><sketch id="s" chart="c"><vars><point2d id="q0" u="0" v="0" fixed="true"/><point2d id="q1" u="' + w + '" v="0" fixed="true"/><point2d id="q2" u="' + w + '" v="' + h + '" fixed="true"/><point2d id="q3" u="0" v="' + h + '" fixed="true"/></vars><wire id="wo" closed="true" role="outer"><line p0="q0" p1="q1"/><line p0="q1" p1="q2"/><line p0="q2" p1="q3"/><line p0="q3" p1="q0"/></wire></sketch><brep id="b"><sweep id="sw" sketch="s" cap-ends="true"><trajectory><translate x="0" y="0" z-expr="' + d + ' * v"/></trajectory></sweep></brep></body><exports><tessellate target="b"/></exports></cdml>';
      const raw = enc.encode(xml);
      const ptr = 0x300000;
      new Uint8Array(wasmMemory.buffer, ptr, raw.length).set(raw);
      api.kernel_init();
      const st = api.cdml_eval_document(ptr, raw.length);
      if (st !== 0) throw new Error('WASM eval error: ' + st);
      return BigInt(api.cdml_get_active_solid());
    }

    async function init() {
      const mod = await WebAssembly.compile(wasmBinary);
      wasmMemory = new WebAssembly.Memory({ initial: 128, maximum: 4096 });
      const res = await WebAssembly.instantiate(mod, {
        env: { memory: wasmMemory },
        opencad: { field_alloc: () => 0, field_eval_scalar: () => 0, field_eval_vec3: () => {}, cmd_write: () => {} }
      });
      wasmInstance = res;
      console.log('[OpenCAD Portable] Initialized inlined WebAssembly kernel:', wasmInstance.exports);

      canvas = document.getElementById('viewport-canvas');
      canvas.width = window.innerWidth * window.devicePixelRatio;
      canvas.height = window.innerHeight * window.devicePixelRatio;

      // Update dimension displays
      const sWidth = document.getElementById('slider-width');
      const sHeight = document.getElementById('slider-height');
      const sDepth = document.getElementById('slider-depth');

      function updateDims() {
        document.getElementById('val-width').textContent = sWidth.value;
        document.getElementById('val-height').textContent = sHeight.value;
        document.getElementById('val-depth').textContent = sDepth.value;
      }

      sWidth.addEventListener('input', updateDims);
      sHeight.addEventListener('input', updateDims);
      sDepth.addEventListener('input', updateDims);

      document.getElementById('btn-export-step').addEventListener('click', () => {
        const w = sWidth.value, h = sHeight.value, d = sDepth.value;
        const solidH = createPortableBoxSolid();
        const api = wasmInstance.exports;
        api.solid_export_step(solidH);
        const ptr = api.get_step_ptr();
        const len = api.get_step_len();
        const bytes = new Uint8Array(wasmMemory.buffer, ptr, len).slice();
        const blob = new Blob([bytes], { type: 'application/step' });
        const a = document.createElement('a');
        a.href = URL.createObjectURL(blob);
        a.download = "box_" + w + "x" + h + "x" + d + ".step";
        a.click();
      });

      document.getElementById('btn-export-stl').addEventListener('click', () => {
        const w = sWidth.value, h = sHeight.value, d = sDepth.value;
        const solidH = createPortableBoxSolid();
        const api = wasmInstance.exports;
        api.solid_export_stl(solidH, 1);
        const ptr = api.get_stl_ptr();
        const len = api.get_stl_len();
        const bytes = new Uint8Array(wasmMemory.buffer, ptr, len).slice();
        const blob = new Blob([bytes], { type: 'model/stl' });
        const a = document.createElement('a');
        a.href = URL.createObjectURL(blob);
        a.download = \`box_\${w}x\${h}x\${d}.stl\`;
        a.click();
      });
    }

    window.addEventListener('DOMContentLoaded', init);
    window.addEventListener('resize', () => {
      if (canvas) {
        canvas.width = window.innerWidth * window.devicePixelRatio;
        canvas.height = window.innerHeight * window.devicePixelRatio;
      }
    });
  </script>
</body>
</html>`;
fs.writeFileSync(path.resolve(distPublishDir, 'opencad-portable.html'), portableHtml, 'utf8');

// Also place a copy in web-app/dist/cdn/ for GitHub Pages
const cdnDir = path.resolve(rootDir, 'web-app/dist/cdn');
fs.mkdirSync(cdnDir, { recursive: true });
fs.copyFileSync(path.resolve(distPublishDir, 'opencad.mjs'), path.resolve(cdnDir, 'opencad.mjs'));
fs.copyFileSync(path.resolve(distPublishDir, 'opencad.d.ts'), path.resolve(cdnDir, 'opencad.d.ts'));
fs.copyFileSync(path.resolve(distPublishDir, 'opencad-element.mjs'), path.resolve(cdnDir, 'opencad-element.mjs'));
fs.copyFileSync(path.resolve(distPublishDir, 'cad_core.wasm'), path.resolve(cdnDir, 'cad_core.wasm'));
fs.copyFileSync(path.resolve(distPublishDir, 'cad_kernel.wasm'), path.resolve(cdnDir, 'cad_kernel.wasm'));
if (fs.existsSync(path.resolve(distPublishDir, 'cad_kernel_single.wasm'))) {
  fs.copyFileSync(path.resolve(distPublishDir, 'cad_kernel_single.wasm'), path.resolve(cdnDir, 'cad_kernel_single.wasm'));
}
fs.copyFileSync(path.resolve(distPublishDir, 'opencad-portable.html'), path.resolve(rootDir, 'web-app/dist/opencad-portable.html'));

const skillSrc = path.resolve(rootDir, 'docs/reference/skill.md');
if (fs.existsSync(skillSrc)) {
  fs.copyFileSync(skillSrc, path.resolve(distPublishDir, 'skill.md'));
  fs.copyFileSync(skillSrc, path.resolve(rootDir, 'web-app/dist/skill.md'));
}

// 12. Guard against accidentally staging large build artifacts (GitHub hard limit is 100 MiB)
const MAX_STAGED_FILE_BYTES = 25 * 1024 * 1024;
const oversizedFiles = [];
function checkStagedSizes(dir) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      checkStagedSizes(full);
    } else if (entry.isFile()) {
      const size = fs.statSync(full).size;
      if (size > MAX_STAGED_FILE_BYTES) {
        oversizedFiles.push({ file: path.relative(distPublishDir, full), size });
      }
    }
  }
}
checkStagedSizes(distPublishDir);
if (oversizedFiles.length > 0) {
  const details = oversizedFiles
    .map(o => `  - ${o.file} (${(o.size / (1024 * 1024)).toFixed(2)} MiB)`)
    .join('\n');
  throw new Error(`[dist-publish] Staged file(s) exceed 25 MiB limit:\n${details}`);
}

console.log('[dist-publish] Assembly complete! Staged artifacts:');
fs.readdirSync(distPublishDir).forEach(f => {
  const stat = fs.statSync(path.resolve(distPublishDir, f));
  console.log(`  - ${f} (${(stat.size / 1024).toFixed(1)} KiB)`);
});
