/**
 * Closed-Loop Structural Co-Design Runner:
 *   OpenCAD (CDML B-Rep) -> Bounding Box & Geometry -> FEM von Mises Stress ->
 *   SharedArrayBuffer Field ABI v1 ("OCFD", Float64Array @ 0x1F0000) ->
 *   OpenCAD <probe id="max_rib_stress"> -> Parametric rib_t Resize -> Repeat
 */

import fs from 'node:fs';
import path from 'node:path';
import assert from 'node:assert/strict';
import { fileURLToPath } from 'node:url';
import { solveAndWriteVonMisesField } from './cantilever_solver.mjs';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const repoRoot = path.resolve(__dirname, '..', '..');

const wasmCandidates = [
  path.join(repoRoot, 'kernel-zig', 'zig-out', 'bin', 'cad_kernel.wasm'),
  path.join(repoRoot, 'packages', 'core-sdk', 'cad_kernel.wasm'),
  path.join(repoRoot, 'web-app', 'public', 'cad_kernel.wasm'),
];
const wasmPath = wasmCandidates.find((p) => fs.existsSync(p));
assert.ok(wasmPath, 'Missing cad_kernel.wasm');

const memory = new WebAssembly.Memory({ initial: 128, maximum: 4096, shared: true });
const { instance } = await WebAssembly.instantiate(fs.readFileSync(wasmPath), {
  env: { memory },
  opencad: {
    field_alloc: () => 0,
    field_eval_scalar: () => 0.0,
    field_eval_vec3: () => {},
    cmd_write: () => {},
  },
});
const api = instance.exports;
api.kernel_init();

let scratchCursor = 0x300000;
function writeStr(s) {
  const bytes = Buffer.from(s, 'utf8');
  const ptr = scratchCursor;
  new Uint8Array(memory.buffer, ptr, bytes.length).set(bytes);
  scratchCursor = (scratchCursor + bytes.length + 16) & ~15;
  return { ptr, len: bytes.length };
}

function readProbe(id) {
  const s = writeStr(id);
  const outPtr = 0x3E8000;
  const st = api.cdml_get_probe_value(s.ptr, s.len, outPtr);
  assert.equal(st, 0, `Probe '${id}' lookup failed with status 0x${st.toString(16)}`);
  return new Float64Array(memory.buffer, outPtr, 1)[0];
}

function readTessBbox() {
  const dv = new DataView(memory.buffer, 0x0F0000, 128);
  return [
    dv.getFloat64(0x20, true), dv.getFloat64(0x28, true), dv.getFloat64(0x30, true),
    dv.getFloat64(0x38, true), dv.getFloat64(0x40, true), dv.getFloat64(0x48, true),
  ];
}

const xmlStr = fs.readFileSync(path.join(__dirname, 'cantilever_bracket.cdml'), 'utf8');
const docStr = writeStr(xmlStr);
const ribVarStr = writeStr('rib_t');

const ALLOWABLE_STRESS_MPA = 120.0; // Al 6061-T6 design limit with safety factor
const SAFETY_FACTOR = 1.05;
const MAX_ITERS = 6;

let ribT = 3.0;
let evalStatus = api.cdml_eval_document(docStr.ptr, docStr.len);
assert.equal(evalStatus, 0, `Initial CDML evaluation failed: status=${evalStatus}`);

console.log('=== OpenCAD × Structural FEM Closed-Loop Cantilever Sizing (Field ABI v1 f64) ===');
let finalStress = Infinity;
let prevRibT = ribT;

for (let iter = 1; iter <= MAX_ITERS; iter++) {
  const bbox = readTessBbox();

  const feaRes = solveAndWriteVonMisesField(memory, {
    gx: 40,
    gy: 20,
    gz: 12,
    bbox,
    beamLen: 80.0,
    beamH: 36.0,
    flangeT: 12.0,
    ribT,
    tipLoadN: 150.0,
  });

  // Re-evaluate document so OpenCAD rebuilds CAD geometry at ribT and probes 0x1F0000 Field ABI v1
  evalStatus = api.cdml_set_var(ribVarStr.ptr, ribVarStr.len, ribT);
  assert.equal(evalStatus, 0, `cdml_set_var(rib_t=${ribT}) failed: status=${evalStatus}`);

  const volMm3 = readProbe('bracket_vol');
  const maxStressMpa = readProbe('max_rib_stress');
  const meanStressMpa = readProbe('mean_rib_stress');
  finalStress = maxStressMpa;

  console.log(
    `  [Iter ${iter}] rib_t=${ribT.toFixed(3)} mm | vol=${volMm3.toFixed(1)} mm^3 | ` +
    `probe max_vM=${maxStressMpa.toFixed(2)} MPa (mean=${meanStressMpa.toFixed(2)} MPa, gen=${feaRes.generation})`
  );

  assert.ok(maxStressMpa > 0.0, 'Expected positive max_rib_stress from Field ABI v1 f64 buffer');
  assert.ok(ribT >= prevRibT - 1e-9, 'Expected monotonic rib_t growth under over-stress');

  if (maxStressMpa <= ALLOWABLE_STRESS_MPA) {
    console.log(
      `[CONVERGED in ${iter} iterations] rib_t=${ribT.toFixed(3)} mm satisfies ` +
      `max_vM=${maxStressMpa.toFixed(2)} MPa <= ${ALLOWABLE_STRESS_MPA.toFixed(1)} MPa`
    );
    break;
  }

  prevRibT = ribT;
  // Bending stress scales inversely with rib_t (sigma ~ 1 / rib_t) -> proportional stress-ratio update
  const scale = Math.min(2.2, (maxStressMpa / ALLOWABLE_STRESS_MPA) * SAFETY_FACTOR);
  ribT = Math.min(18.0, Math.max(ribT + 0.25, ribT * scale));
  assert.ok(iter < MAX_ITERS, `Did not converge within ${MAX_ITERS} iterations (last=${maxStressMpa})`);
}

assert.ok(finalStress <= ALLOWABLE_STRESS_MPA, `Final stress ${finalStress} > ${ALLOWABLE_STRESS_MPA}`);
console.log('=== CANTILEVER MULTI-PHYSICS CO-DESIGN LOOP PASSED ===');
