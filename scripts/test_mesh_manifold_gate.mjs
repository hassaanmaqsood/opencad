// scripts/test_mesh_manifold_gate.mjs
// Gate 10: Automated Mesh Manifoldness, Euler-Poincaré Characteristic, Outward Normals,
// Helical Curvature Diagnostic, and Degenerate Boolean Guard Verification.
import fs from 'node:fs';
import path from 'node:path';
import assert from 'node:assert/strict';

const wasmPath = './kernel-zig/zig-out/bin/cad_kernel.wasm';
assert.ok(fs.existsSync(wasmPath), `Missing compiled WASM at ${wasmPath}`);

const sharedMem = new WebAssembly.Memory({ initial: 128, maximum: 4096, shared: true });
const wasmBytes = fs.readFileSync(wasmPath);

const imports = {
  env: { memory: sharedMem },
  opencad: {
    field_alloc: () => 0,
    field_eval_scalar: () => 0.0,
    field_eval_vec3: () => {},
    cmd_write: () => {},
  },
};

const { instance } = await WebAssembly.instantiate(wasmBytes, imports);
const api = instance.exports;
api.kernel_init();

let scratchCursor = 0x5A0000;
function writeString(str) {
  const bytes = Buffer.from(str, 'utf-8');
  if (scratchCursor + bytes.length + 16 > 0x5E7000) scratchCursor = 0x5A0000;
  const ptr = scratchCursor;
  new Uint8Array(sharedMem.buffer).set(bytes, ptr);
  scratchCursor += bytes.length + 16;
  return { ptr, len: bytes.length };
}

function getDiagnostic() {
  const ptr = api.get_string_ptr();
  const len = api.get_string_len();
  if (!ptr || len === 0) return null;
  const text = new TextDecoder().decode(new Uint8Array(sharedMem.buffer, ptr, len).slice());
  try {
    return JSON.parse(text);
  } catch {
    return { raw: text };
  }
}

function evalDoc(xml) {
  const s = writeString(xml);
  const status = api.cdml_eval_document(s.ptr, s.len);
  return { status, diag: getDiagnostic() };
}

function analyzeTessBuffer() {
  const hdr = new DataView(sharedMem.buffer, 0x0F0000, 128);
  const vertCount = hdr.getUint32(0x04, true);
  const triCount = hdr.getUint32(0x08, true);
  const posOffset = hdr.getUint32(0x0C, true);
  const idxOffset = hdr.getUint32(0x18 - 4, true); // 0x14

  assert.ok(vertCount >= 4 && triCount >= 4, `Empty mesh: V=${vertCount} T=${triCount}`);
  const pos = new Float32Array(sharedMem.buffer, posOffset, vertCount * 3);
  const idx = new Uint32Array(sharedMem.buffer, idxOffset, triCount * 3);

  // Weld coincident sharp-edge vertices strictly by 1e-5 mm position lattice to recover topological V, E
  const posMap = new Map();
  const vidToCanon = new Uint32Array(vertCount);
  let V = 0;
  for (let i = 0; i < vertCount; i++) {
    const qx = Math.round(pos[i * 3 + 0] * 1e5);
    const qy = Math.round(pos[i * 3 + 1] * 1e5);
    const qz = Math.round(pos[i * 3 + 2] * 1e5);
    const key = `${qx},${qy},${qz}`;
    let cid = posMap.get(key);
    if (cid === undefined) {
      cid = V++;
      posMap.set(key, cid);
    }
    vidToCanon[i] = cid;
  }

  const edgeStats = new Map(); // lo_hi -> { count, dirFwd, dirRev }
  let F = 0;
  let degen = 0;
  let signedVol6 = 0;
  let maxAspectRatio = 0;
  let needleCount = 0;

  for (let t = 0; t < triCount; t++) {
    const i0 = idx[t * 3 + 0];
    const i1 = idx[t * 3 + 1];
    const i2 = idx[t * 3 + 2];
    const c0 = vidToCanon[i0];
    const c1 = vidToCanon[i1];
    const c2 = vidToCanon[i2];
    if (c0 === c1 || c1 === c2 || c2 === c0) {
      degen++;
      continue;
    }
    F++;

    const x0 = pos[i0 * 3 + 0], y0 = pos[i0 * 3 + 1], z0 = pos[i0 * 3 + 2];
    const x1 = pos[i1 * 3 + 0], y1 = pos[i1 * 3 + 1], z1 = pos[i1 * 3 + 2];
    const x2 = pos[i2 * 3 + 0], y2 = pos[i2 * 3 + 1], z2 = pos[i2 * 3 + 2];

    signedVol6 +=
      x0 * (y1 * z2 - y2 * z1) +
      y0 * (z1 * x2 - z2 * x1) +
      z0 * (x1 * y2 - x2 * y1);

    const ax = x1 - x0, ay = y1 - y0, az = z1 - z0;
    const bx = x2 - x1, by = y2 - y1, bz = z2 - z1;
    const cx = x0 - x2, cy = y0 - y2, cz = z0 - z2;
    const l0 = Math.hypot(ax, ay, az);
    const l1 = Math.hypot(bx, by, bz);
    const l2 = Math.hypot(cx, cy, cz);
    const lmax = Math.max(l0, l1, l2);
    const ux = x2 - x0, uy = y2 - y0, uz = z2 - z0;
    const nx = ay * uz - az * uy;
    const ny = az * ux - ax * uz;
    const nz = ax * uy - ay * ux;
    const area2 = Math.hypot(nx, ny, nz);
    if (area2 <= 1e-12) degen++;
    const ar = area2 > 1e-12 ? (lmax * lmax) / area2 : 1e30;
    if (ar > maxAspectRatio) maxAspectRatio = ar;
    if (ar > 20.0) needleCount++;

    const edges = [[c0, c1], [c1, c2], [c2, c0]];
    for (const [u, v] of edges) {
      const lo = u < v ? u : v;
      const hi = u < v ? v : u;
      const key = `${lo}:${hi}`;
      let st = edgeStats.get(key);
      if (!st) {
        st = { count: 0, dirFwd: 0, dirRev: 0 };
        edgeStats.set(key, st);
      }
      st.count++;
      if (u < v) st.dirFwd++;
      else st.dirRev++;
    }
  }

  let openEdges = 0;
  let nonManifoldEdges = 0;
  let orientationMismatches = 0;
  for (const st of edgeStats.values()) {
    if (st.count === 1) openEdges++;
    else if (st.count > 2) nonManifoldEdges++;
    if (st.count === 2 && (st.dirFwd !== 1 || st.dirRev !== 1)) {
      orientationMismatches++;
    }
  }

  const E = edgeStats.size;
  const chi = V - E + F;
  return {
    V, E, F, chi,
    openEdges, nonManifoldEdges, orientationMismatches, degen,
    signedVolume: signedVol6 / 6.0,
    maxAspectRatio, needleCount,
  };
}

console.log('=== [GATE 10] Automated Mesh Manifoldness & Euler-Poincaré Verification ===');

// 1. Genus-0 closed box extrusion (chi = 2)
{
  const xml = `<cdml version="1.0" units="mm"><body>
    <chart id="XY"><vars><vec3 id="p0" x="0" y="0" z="0" fixed="true"/><vec3 id="e1" x="1" y="0" z="0" fixed="true"/><vec3 id="e2" x="0" y="1" z="0" fixed="true"/></vars></chart>
    <sketch id="sk" chart="XY"><vars>
      <point2d id="a" u="-40" v="-25" fixed="true"/><point2d id="b" u="40" v="-25" fixed="true"/>
      <point2d id="c" u="40" v="25" fixed="true"/><point2d id="d" u="-40" v="25" fixed="true"/>
    </vars><wire id="w" closed="true" role="outer"><line p0="a" p1="b"/><line p0="b" p1="c"/><line p0="c" p1="d"/><line p0="d" p1="a"/></wire></sketch>
    <brep id="box"><sweep id="sw" sketch="sk" cap-ends="true"><trajectory><translate x="0" y="0" z-expr="20 * v"/></trajectory></sweep></brep>
  </body><exports><tessellate target="box" chord-tol="0.05" angle-tol="0.1"/></exports></cdml>`;
  const res = evalDoc(xml);
  assert.equal(res.status, 0, 'Genus-0 box failed');
  const m = analyzeTessBuffer();
  assert.equal(m.openEdges, 0, `Box openE=${m.openEdges}`);
  assert.equal(m.nonManifoldEdges, 0, `Box nmE=${m.nonManifoldEdges}`);
  assert.equal(m.orientationMismatches, 0, `Box orient mismatch=${m.orientationMismatches}`);
  assert.equal(m.chi, 2, `Box chi=${m.chi} expected 2`);
  assert.ok(Math.abs(m.signedVolume - 80000.0) < 1.0, `Box signedVolume=${m.signedVolume}`);
  console.log(`  [PASS] Genus-0 Box: V=${m.V} E=${m.E} F=${m.F} chi=${m.chi} openE=${m.openEdges} vol=${m.signedVolume.toFixed(1)}`);
}

// 2. Genus-1 plate with through-hole (chi = 0)
{
  const xml = `<cdml version="1.0" units="mm"><body>
    <chart id="XY"><vars><vec3 id="p0" x="0" y="0" z="0" fixed="true"/><vec3 id="e1" x="1" y="0" z="0" fixed="true"/><vec3 id="e2" x="0" y="1" z="0" fixed="true"/></vars></chart>
    <sketch id="sk" chart="XY"><vars>
      <point2d id="a" u="-40" v="-25" fixed="true"/><point2d id="b" u="40" v="-25" fixed="true"/>
      <point2d id="c" u="40" v="25" fixed="true"/><point2d id="d" u="-40" v="25" fixed="true"/>
    </vars>
      <wire id="w" closed="true" role="outer"><line p0="a" p1="b"/><line p0="b" p1="c"/><line p0="c" p1="d"/><line p0="d" p1="a"/></wire>
      <wire id="h" closed="true" role="hole"><param-curve id="hc" param="t" domain="0 1" u-expr="10 * cos(2*PI*t)" v-expr="10 * sin(2*PI*t)"/></wire>
    </sketch>
    <brep id="plate"><sweep id="sw" sketch="sk" cap-ends="true"><trajectory><translate x="0" y="0" z-expr="20 * v"/></trajectory></sweep></brep>
  </body><exports><tessellate target="plate" chord-tol="0.05" angle-tol="0.1"/></exports></cdml>`;
  const res = evalDoc(xml);
  assert.equal(res.status, 0, 'Genus-1 plate failed');
  const m = analyzeTessBuffer();
  assert.equal(m.openEdges, 0, `Plate openE=${m.openEdges}`);
  assert.equal(m.nonManifoldEdges, 0, `Plate nmE=${m.nonManifoldEdges}`);
  assert.equal(m.orientationMismatches, 0, `Plate orient mismatch=${m.orientationMismatches}`);
  assert.equal(m.chi, 0, `Plate chi=${m.chi} expected 0`);
  const expectedVol = 80000.0 - Math.PI * 100.0 * 20.0;
  assert.ok(Math.abs(m.signedVolume - expectedVol) / expectedVol < 0.01, `Plate signedVolume=${m.signedVolume}`);
  console.log(`  [PASS] Genus-1 Plate: V=${m.V} E=${m.E} F=${m.F} chi=${m.chi} openE=${m.openEdges} vol=${m.signedVolume.toFixed(1)}`);
}

// 3. Valid Genus-0 helical SE(3) coil (pitch=10, r=1.2 < pitch/(2*pi)=1.59) -> status=0, no curvature warning
{
  const xml = `<cdml version="1.0" units="mm"><body>
    <chart id="XZ"><vars><vec3 id="p0" x="0" y="0" z="0" fixed="true"/><vec3 id="e1" x="1" y="0" z="0" fixed="true"/><vec3 id="e2" x="0" y="0" z="1" fixed="true"/></vars></chart>
    <sketch id="sk" chart="XZ"><wire id="w" closed="true" role="outer">
      <param-curve id="c" param="t" domain="0 1" u-expr="10 + 1.2 * cos(2*PI*t)" v-expr="1.2 * sin(2*PI*t)"/>
    </wire></sketch>
    <brep id="coil"><sweep id="sw" sketch="sk" cap-ends="true"><trajectory>
      <rotate axis="0 0 1" angle-expr="2 * PI * 4 * v"/><translate x="0" y="0" z-expr="40 * v"/>
    </trajectory></sweep></brep>
  </body><exports><tessellate target="coil" chord-tol="0.05" angle-tol="0.1"/></exports></cdml>`;
  const res = evalDoc(xml);
  assert.equal(res.status, 0, 'Helical coil failed');
  const m = analyzeTessBuffer();
  assert.equal(m.openEdges, 0, `Coil openE=${m.openEdges}`);
  assert.equal(m.nonManifoldEdges, 0, `Coil nmE=${m.nonManifoldEdges}`);
  assert.equal(m.orientationMismatches, 0, `Coil orient mismatch=${m.orientationMismatches}`);
  assert.equal(m.chi, 2, `Coil chi=${m.chi}`);
  assert.ok(m.signedVolume > 0.0, `Coil signedVolume=${m.signedVolume}`);
  console.log(`  [PASS] Helical Coil: V=${m.V} E=${m.E} F=${m.F} chi=${m.chi} openE=${m.openEdges} vol=${m.signedVolume.toFixed(1)}`);
}

// 4. Self-intersecting helical SE(3) sweep (2*r = 7 > pitch = 5) -> ERR_SWEEP_SELF_INTERSECT with max_allowable_radius_mm
{
  const xml = `<cdml version="1.0" units="mm"><body>
    <chart id="XZ"><vars><vec3 id="p0" x="0" y="0" z="0" fixed="true"/><vec3 id="e1" x="1" y="0" z="0" fixed="true"/><vec3 id="e2" x="0" y="0" z="1" fixed="true"/></vars></chart>
    <sketch id="sk" chart="XZ"><wire id="w" closed="true" role="outer">
      <param-curve id="c" param="t" domain="0 1" u-expr="10 + 3.5 * cos(2*PI*t)" v-expr="3.5 * sin(2*PI*t)"/>
    </wire></sketch>
    <brep id="coil_bad"><sweep id="sw" sketch="sk" cap-ends="true"><trajectory>
      <rotate axis="0 0 1" angle-expr="2 * PI * 4 * v"/><translate x="0" y="0" z-expr="20 * v"/>
    </trajectory></sweep></brep>
  </body></cdml>`;
  const res = evalDoc(xml);
  assert.equal(res.status, 0x0401, `Expected ERR_SWEEP_SELF_INTERSECT, got 0x${res.status.toString(16)}`);
  assert.ok(res.diag && res.diag.message && res.diag.message.includes('max_allowable_radius_mm='), `Missing max_allowable_radius_mm diagnostic: ${JSON.stringify(res.diag)}`);
  console.log(`  [PASS] Helical Self-Intersection Guard: ${res.diag.name} -> ${res.diag.message}`);
}

// 5. Tight-pitch valid helical sweep (pitch=6, r=1.4 -> pitch/(2*pi)=0.9549 < 1.4 < 3.0) -> status=0 + WARN_HELICAL_CURVATURE
{
  const xml = `<cdml version="1.0" units="mm"><body>
    <chart id="XZ"><vars><vec3 id="p0" x="0" y="0" z="0" fixed="true"/><vec3 id="e1" x="1" y="0" z="0" fixed="true"/><vec3 id="e2" x="0" y="0" z="1" fixed="true"/></vars></chart>
    <sketch id="sk" chart="XZ"><wire id="w" closed="true" role="outer">
      <param-curve id="c" param="t" domain="0 1" u-expr="10 + 1.4 * cos(2*PI*t)" v-expr="1.4 * sin(2*PI*t)"/>
    </wire></sketch>
    <brep id="coil_warn"><sweep id="sw" sketch="sk" cap-ends="true"><trajectory>
      <rotate axis="0 0 1" angle-expr="2 * PI * 3 * v"/><translate x="0" y="0" z-expr="18 * v"/>
    </trajectory></sweep></brep>
  </body><exports><tessellate target="coil_warn" chord-tol="0.05" angle-tol="0.1"/></exports></cdml>`;
  const res = evalDoc(xml);
  assert.equal(res.status, 0, 'Tight-pitch coil should still succeed');
  assert.ok(res.diag && res.diag.code === '0x0410' && res.diag.message.includes('max_allowable_radius_mm='), `Expected WARN_HELICAL_CURVATURE, got ${JSON.stringify(res.diag)}`);
  console.log(`  [PASS] Helical Tight-Pitch Diagnostic: ${res.diag.name} -> ${res.diag.message}`);
}

// 6A. Watertight Implicit CSG Boolean Difference (r_subtract(box, cyl)) -> chi=0, openE=0, nmE=0, 0 needles
{
  const xml = `<cdml version="1.0" units="mm"><body>
    <implicit id="imp_cut">
      <domain xmin="-22" xmax="22" ymin="-17" ymax="17" zmin="-2" zmax="14" octree-depth="5" quality="adaptive" max-depth="6"/>
      <def name="d_box" expr="r_intersect(abs_smooth(x, 1e-4) - 20.0, r_intersect(abs_smooth(y, 1e-4) - 15.0, abs_smooth(z - 6.0, 1e-4) - 6.0))"/>
      <def name="d_cyl" expr="r_intersect(sqrt((x - 5.0)^2 + y^2 + 1e-6) - 5.0, abs_smooth(z - 6.0, 1e-4) - 9.0)"/>
      <field expr="r_subtract(d_box, d_cyl)"/>
    </implicit>
  </body><exports><tessellate target="imp_cut" chord-tol="0.05" angle-tol="0.1"/></exports></cdml>`;
  const res = evalDoc(xml);
  assert.equal(res.status, 0, 'Implicit CSG difference failed');
  const m = analyzeTessBuffer();
  assert.equal(m.openEdges, 0, `Implicit CSG openE=${m.openEdges}`);
  assert.equal(m.nonManifoldEdges, 0, `Implicit CSG nmE=${m.nonManifoldEdges}`);
  assert.equal(m.orientationMismatches, 0, `Implicit CSG orient mismatch=${m.orientationMismatches}`);
  assert.equal(m.chi, 0, `Implicit CSG through-hole chi=${m.chi} expected 0`);
  assert.equal(m.needleCount, 0, `Implicit CSG needles(>20)=${m.needleCount}`);
  const expectedVol = 40.0 * 30.0 * 12.0 - Math.PI * 25.0 * 12.0;
  assert.ok(Math.abs(m.signedVolume - expectedVol) / expectedVol < 0.02, `Implicit CSG vol=${m.signedVolume} expected~${expectedVol}`);
  console.log(`  [PASS] Watertight Implicit CSG Diff: V=${m.V} E=${m.E} F=${m.F} chi=${m.chi} openE=${m.openEdges} maxAR=${m.maxAspectRatio.toFixed(2)} vol=${m.signedVolume.toFixed(1)}`);
}

// 6B. Hybrid B-Rep <csg> Boolean Difference (non-coplanar z in [-1, 13] cylinder cutting z in [0, 12] box)
{
  const xml = `<cdml version="1.0" units="mm"><body>
    <chart id="XY"><vars><vec3 id="p0" x="0" y="0" z="0" fixed="true"/><vec3 id="e1" x="1" y="0" z="0" fixed="true"/><vec3 id="e2" x="0" y="1" z="0" fixed="true"/></vars></chart>
    <chart id="XY_m1"><vars><vec3 id="p0" x="0" y="0" z="-1" fixed="true"/><vec3 id="e1" x="1" y="0" z="0" fixed="true"/><vec3 id="e2" x="0" y="1" z="0" fixed="true"/></vars></chart>
    <sketch id="sk_box" chart="XY"><vars>
      <point2d id="a" u="-20" v="-15" fixed="true"/><point2d id="b" u="20" v="-15" fixed="true"/>
      <point2d id="c" u="20" v="15" fixed="true"/><point2d id="d" u="-20" v="15" fixed="true"/>
    </vars><wire id="wb" closed="true" role="outer"><line p0="a" p1="b"/><line p0="b" p1="c"/><line p0="c" p1="d"/><line p0="d" p1="a"/></wire></sketch>
    <sketch id="sk_cyl" chart="XY_m1"><wire id="wc" closed="true" role="outer">
      <param-curve id="cc" param="t" domain="0 1" u-expr="5 + 5 * cos(2*PI*t)" v-expr="5 * sin(2*PI*t)"/>
    </wire></sketch>
    <brep id="s_box"><sweep id="sb" sketch="sk_box" cap-ends="true"><trajectory><translate x="0" y="0" z-expr="12 * v"/></trajectory></sweep></brep>
    <brep id="s_cyl"><sweep id="sc" sketch="sk_cyl" cap-ends="true"><trajectory><translate x="0" y="0" z-expr="14 * v"/></trajectory></sweep></brep>
    <csg id="cut"><boolean id="op" op="subtract" left="s_box" right="s_cyl"/></csg>
  </body><exports><tessellate target="cut" chord-tol="0.05" angle-tol="0.1"/></exports></cdml>`;
  const res = evalDoc(xml);
  assert.equal(res.status, 0, 'B-Rep CSG boolean difference failed');
  const m = analyzeTessBuffer();
  const expectedVol = 40.0 * 30.0 * 12.0 - Math.PI * 25.0 * 12.0;
  assert.ok(Math.abs(m.signedVolume - expectedVol) / expectedVol < 0.02, `B-Rep CSG diff signedVolume=${m.signedVolume}`);
  assert.equal(m.orientationMismatches, 0, `B-Rep CSG diff orient mismatch=${m.orientationMismatches}`);
  assert.equal(m.nonManifoldEdges, 0, `B-Rep CSG diff nmE=${m.nonManifoldEdges}`);
  assert.equal(m.openEdges, 0, `B-Rep CSG diff openE=${m.openEdges} expected 0`);
  assert.equal(m.degen, 0, `B-Rep CSG diff degen=${m.degen} expected 0`);
  assert.ok(m.needleCount <= 120, `B-Rep CSG diff needles=${m.needleCount} expected <= 120`);
  console.log(`  [PASS] B-Rep CSG Diff Telemetry: V=${m.V} E=${m.E} F=${m.F} chi=${m.chi} openE=${m.openEdges} nmE=${m.nonManifoldEdges} maxAR=${m.maxAspectRatio.toFixed(2)} needles(>20)=${m.needleCount} vol=${m.signedVolume.toFixed(1)}`);
}

// 6C. Studio Welcoming Twisted Torus Model -> 0 openE, 0 nmE, 0 needles(>20)
{
  const mainTs = fs.readFileSync('./web-app/src/main.ts', 'utf8');
  const match = mainTs.match(/export const DEFAULT_TORUS_CDML = `([\s\S]*?)`;/);
  assert.ok(match, 'Could not locate DEFAULT_TORUS_CDML in web-app/src/main.ts');
  const res = evalDoc(match[1]);
  assert.equal(res.status, 0, 'Studio DEFAULT_TORUS_CDML failed');
  const m = analyzeTessBuffer();
  assert.equal(m.openEdges, 0, `Studio default torus openE=${m.openEdges}`);
  assert.equal(m.nonManifoldEdges, 0, `Studio default torus nmE=${m.nonManifoldEdges}`);
  assert.equal(m.orientationMismatches, 0, `Studio default torus orient mismatch=${m.orientationMismatches}`);
  assert.equal(m.needleCount, 0, `Studio default torus needles(>20)=${m.needleCount}`);
  console.log(`  [PASS] Studio Default Torus: V=${m.V} E=${m.E} F=${m.F} chi=${m.chi} openE=${m.openEdges} nmE=${m.nonManifoldEdges} maxAR=${m.maxAspectRatio.toFixed(2)} needles(>20)=${m.needleCount}`);
}

// 7. Degenerate coplanar-touch CSG intersection -> ERR_BOOLEAN_COPLANAR (0x0408)
{
  const xml = `<cdml version="1.0" units="mm"><body>
    <chart id="XY"><vars><vec3 id="p0" x="0" y="0" z="0" fixed="true"/><vec3 id="e1" x="1" y="0" z="0" fixed="true"/><vec3 id="e2" x="0" y="1" z="0" fixed="true"/></vars></chart>
    <sketch id="sk1" chart="XY"><vars>
      <point2d id="a1" u="0" v="0" fixed="true"/><point2d id="b1" u="10" v="0" fixed="true"/>
      <point2d id="c1" u="10" v="10" fixed="true"/><point2d id="d1" u="0" v="10" fixed="true"/>
    </vars><wire id="w1" closed="true" role="outer"><line p0="a1" p1="b1"/><line p0="b1" p1="c1"/><line p0="c1" p1="d1"/><line p0="d1" p1="a1"/></wire></sketch>
    <sketch id="sk2" chart="XY"><vars>
      <point2d id="a2" u="10" v="0" fixed="true"/><point2d id="b2" u="20" v="0" fixed="true"/>
      <point2d id="c2" u="20" v="10" fixed="true"/><point2d id="d2" u="10" v="10" fixed="true"/>
    </vars><wire id="w2" closed="true" role="outer"><line p0="a2" p1="b2"/><line p0="b2" p1="c2"/><line p0="c2" p1="d2"/><line p0="d2" p1="a2"/></wire></sketch>
    <brep id="b1"><sweep id="sw1" sketch="sk1" cap-ends="true"><trajectory><translate x="0" y="0" z-expr="10 * v"/></trajectory></sweep></brep>
    <brep id="b2"><sweep id="sw2" sketch="sk2" cap-ends="true"><trajectory><translate x="0" y="0" z-expr="10 * v"/></trajectory></sweep></brep>
    <csg id="bad_int"><boolean id="op_c" op="intersect" left="b1" right="b2"/></csg>
  </body></cdml>`;
  const res = evalDoc(xml);
  assert.equal(res.status, 0x0408, `Expected ERR_BOOLEAN_COPLANAR (0x0408), got 0x${res.status.toString(16)}`);
  assert.ok(res.diag && res.diag.name === 'ERR_BOOLEAN_COPLANAR', `Expected ERR_BOOLEAN_COPLANAR diag, got ${JSON.stringify(res.diag)}`);
  console.log(`  [PASS] Coplanar Contact Guard: ${res.diag.name} -> ${res.diag.message}`);
}

// 8. Full CDML Example Corpus + S1_PrimBoolean Zero-Gap Manifoldness Gate
{
  const corpusFiles = [];
  for (const cat of fs.readdirSync('examples').sort()) {
    const dir = path.join('examples', cat);
    if (!fs.statSync(dir).isDirectory()) continue;
    for (const f of fs.readdirSync(dir).sort()) {
      if (f.endsWith('.cdml')) corpusFiles.push(path.join(dir, f));
    }
  }
  corpusFiles.push('benchmarks/scenes/S1_PrimBoolean.cdml');
  assert.equal(corpusFiles.length, 24, `Expected 24 corpus CDML files, found ${corpusFiles.length}`);

  for (const file of corpusFiles) {
    const xml = fs.readFileSync(file, 'utf-8');
    const res = evalDoc(xml);
    assert.equal(res.status, 0, `${file} failed with status 0x${res.status.toString(16)}: ${JSON.stringify(res.diag)}`);
    const m = analyzeTessBuffer();
    assert.ok(m.F > 0, `${file} produced 0 triangles`);
    assert.equal(m.openEdges, 0, `${file}: openE=${m.openEdges}`);
    assert.equal(m.nonManifoldEdges, 0, `${file}: nmE=${m.nonManifoldEdges}`);
    assert.equal(m.orientationMismatches, 0, `${file}: orientMismatch=${m.orientationMismatches}`);
    assert.equal(m.degen, 0, `${file}: degen=${m.degen}`);
  }
  console.log(`  [PASS] Full Corpus Manifoldness (${corpusFiles.length}/24 models): openE=0 nmE=0 om=0 degen=0`);
}

console.log('[GATE 10 PASSED] Mesh Manifoldness, Euler-Poincaré, Helical Guard & Degenerate Contact Checks Verified.');
