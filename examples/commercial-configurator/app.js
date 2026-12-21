import { OpenCad } from './opencad.mjs';

let cad = null;
let model = null;
let materialsXml = '';
let lastSecPngBytes = 0;
let last3dPngBytes = 0;

function $(id) {
  return document.getElementById(id);
}

function buildFlangeCdml({ w, d, h, r, alloy }) {
  return `<?xml version="1.0" encoding="UTF-8"?>
<cdml version="1.1" units="mm">
  <imports>
    <import src="lib/materials.cdml"/>
  </imports>
  <defs>
    <var id="fl_w" value="${w}"/>
    <var id="fl_d" value="${d}"/>
    <var id="fl_h" value="${h}"/>
    <var id="bore_r" value="${r}"/>
    <expr id="hw" expr="fl_w / 2"/>
    <expr id="hd" expr="fl_d / 2"/>
  </defs>
  <body>
    <sketch id="sk_flange" chart="XY">
      <wire id="w_outer" closed="true" role="outer">
        <polyline pts="-hw -hd; hw -hd; hw hd; -hw hd"/>
      </wire>
      <wire id="w_bore" closed="true" role="hole">
        <param-curve id="c_bore" param="t" domain="0 1" u-expr="bore_r*cos(2*PI*t)" v-expr="bore_r*sin(2*PI*t)"/>
      </wire>
    </sketch>
    <brep id="part_flange" material="${alloy}">
      <sweep id="sw_flange" sketch="sk_flange" cap-ends="true">
        <trajectory><translate x="0" y="0" z-expr="fl_h * v - fl_h / 2"/></trajectory>
      </sweep>
    </brep>
    <probe id="vol" type="volume" target="part_flange"/>
  </body>
  <exports>
    <tessellate target="part_flange" chord-tol="0.03" angle-tol="0.08"/>
  </exports>
</cdml>`;
}

function bytesToBlobUrl(bytes, mime) {
  return URL.createObjectURL(new Blob([bytes], { type: mime }));
}

function getParams() {
  return {
    w: Number($('sl-w').value),
    d: Number($('sl-d').value),
    h: Number($('sl-h').value),
    r: Number($('sl-r').value),
    alloy: $('alloy').value,
    plane: $('sec-plane').value,
    cutaway: $('chk-cutaway').checked,
  };
}

let prev3dUrl = '';
let prevSecUrl = '';

function rebuild() {
  if (!cad) return;
  const p = getParams();
  $('lbl-w').textContent = `${p.w} mm`;
  $('lbl-d').textContent = `${p.d} mm`;
  $('lbl-h').textContent = `${p.h} mm`;
  $('lbl-r').textContent = `${p.r} mm`;
  $('sec-meta').textContent = `${p.plane} @ 0 mm`;

  const t0 = performance.now();
  if (model) model.dispose();
  model = cad.build(buildFlangeCdml(p), {
    imports: { 'lib/materials.cdml': materialsXml },
  });
  const elapsed = performance.now() - t0;

  if (model.status !== 0) {
    $('badge-manifold').textContent = `Error: 0x${model.status.toString(16)}`;
    return;
  }

  const chk = model.check();
  const mats = model.materials();
  const activeMat = mats.materials.find((m) => m.id === p.alloy) ?? mats.materials[0];
  const massG = mats.mass_g ?? (activeMat?.mass_g ?? 0);
  const costPerKg = Number(activeMat?.props?.cost_per_kg ?? 10);
  const unitCost = 12.5 + (massG / 1000) * costPerKg * 2.4;

  $('bom-mass').textContent = `${massG.toFixed(2)} g`;
  $('bom-cost').textContent = `$${unitCost.toFixed(2)}`;
  $('bom-vol').textContent = `${(mats.volume_mm3 / 1000).toFixed(2)} cm³`;
  $('bom-ms').textContent = `${elapsed.toFixed(1)} ms`;
  $('badge-manifold').textContent = chk.pass
    ? `Manifold OK (V=${chk.V} F=${chk.F} openE=0 nmE=0)`
    : `Check Warn (openE=${chk.openE} nmE=${chk.nmE})`;

  // Live 3D Shaded or Cutaway PNG
  const img3dBytes = p.cutaway
    ? model.toSection({ format: 'png', mode: 'cutaway3d', plane: p.plane, offset: 0, view: 'iso', width: 520, height: 390 })
    : model.toImage({ format: 'png', view: 'iso', width: 520, height: 390, shaded: true, centerlines: true });
  last3dPngBytes = img3dBytes.length;
  if (prev3dUrl) URL.revokeObjectURL(prev3dUrl);
  prev3dUrl = bytesToBlobUrl(img3dBytes, 'image/png');
  $('img-3d').src = prev3dUrl;

  // Live 2D ANSI31 Section PNG
  const sec2dBytes = model.toSection({ format: 'png', mode: '2d', plane: p.plane, offset: 0, width: 520, height: 390 });
  lastSecPngBytes = sec2dBytes.length;
  if (prevSecUrl) URL.revokeObjectURL(prevSecUrl);
  prevSecUrl = bytesToBlobUrl(sec2dBytes, 'image/png');
  $('img-sec2d').src = prevSecUrl;

  window.__configuratorState = {
    crossOriginIsolated: window.crossOriginIsolated === true,
    sharedMemory: cad.shared,
    alloy: p.alloy,
    volume_mm3: mats.volume_mm3,
    mass_g: massG,
    unit_cost_usd: unitCost,
    manifoldPass: chk.pass,
    sec2dBytes: lastSecPngBytes,
    img3dBytes: last3dPngBytes,
    sec2dPngHeader: Array.from(sec2dBytes.slice(0, 4)),
  };
}

async function generateMfgPack() {
  if (!model || model.status !== 0) return;
  const p = getParams();
  const stepText = model.toStep();
  const stlBytes = model.toStl({ binary: true });
  const dxfText = await model.toVector({ format: 'dxf', view: 'top', centerlines: true });

  const stepUrl = bytesToBlobUrl(new TextEncoder().encode(stepText), 'application/step');
  const stlUrl = bytesToBlobUrl(stlBytes, 'model/stl');
  const dxfUrl = bytesToBlobUrl(new TextEncoder().encode(dxfText), 'application/dxf');

  $('pack-status').textContent = `Manufacturing Pack ready: STEP (${stepText.length} B), Binary STL (${stlBytes.length} B), 4-Layer DXF (${dxfText.length} B).`;
  const links = $('pack-links');
  links.innerHTML = '';
  const items = [
    [`flange_${p.alloy}.step`, stepUrl, 'Download AP214 STEP'],
    [`flange_${p.alloy}.stl`, stlUrl, 'Download Binary STL'],
    [`flange_${p.alloy}.dxf`, dxfUrl, 'Download 4-Layer DXF'],
  ];
  for (const [fname, href, label] of items) {
    const a = document.createElement('a');
    a.href = href;
    a.download = fname;
    a.textContent = label;
    links.appendChild(a);
  }

  window.__configuratorLastPack = {
    stepLen: stepText.length,
    stepHasManifoldSolidBrep: stepText.includes('MANIFOLD_SOLID_BREP'),
    stlLen: stlBytes.length,
    dxfLen: dxfText.length,
    dxfHasEntities: dxfText.includes('ENTITIES'),
  };
}

function resolveWasmBase() {
  const params = new URLSearchParams(window.location.search);
  if (params.get('wasmBase')) return params.get('wasmBase');
  if (window.location.hostname.endsWith('github.io')) return '../../';
  return '../../web-app/public/';
}

async function boot() {
  $('badge-isolation').textContent = `crossOriginIsolated: ${window.crossOriginIsolated === true}`;
  const matResp = await fetch('./lib/materials.cdml');
  materialsXml = await matResp.text();
  const wasmBase = resolveWasmBase();

  cad = await OpenCad.init({
    wasm: {
      source: `${wasmBase}cad_kernel.wasm`,
      singleSource: `${wasmBase}cad_kernel_single.wasm`,
      shared: 'auto',
      initialMemoryPages: 128,
      maxMemoryPages: 512,
    },
  });

  $('badge-wasm').textContent = cad.shared
    ? 'WASM: cad_kernel.wasm (shared)'
    : 'WASM: cad_kernel_single.wasm (non-shared)';

  for (const id of ['sl-w', 'sl-d', 'sl-h', 'sl-r', 'alloy', 'sec-plane', 'chk-cutaway']) {
    $(id).addEventListener('input', rebuild);
    $(id).addEventListener('change', rebuild);
  }
  $('btn-mfg-pack').addEventListener('click', () => {
    void generateMfgPack();
  });

  rebuild();
}

boot().catch((err) => {
  console.error('Commercial configurator boot failed:', err);
  $('badge-wasm').textContent = `WASM Error: ${err.message}`;
});
