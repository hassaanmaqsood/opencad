import test from 'node:test';
import assert from 'node:assert/strict';
import { OpenCad, buildThreeGroup } from '../dist/index.js';

const SAMPLE_XML = `<?xml version="1.0" encoding="UTF-8"?>
<cdml version="1.1" units="mm">
  <defs>
    <var id="plate_x" value="40.0"/>
    <var id="plate_y" value="20.0"/>
    <var id="plate_z" value="10.0"/>
    <material id="al6061" name="Aluminum 6061">
      <prop name="rho" value="2.70" unit="g/cm3"/>
    </material>
    <material id="steel_1045" name="Steel 1045">
      <prop name="rho" value="7.85" unit="g/cm3"/>
    </material>
  </defs>
  <body>
    <sketch id="sk_box" chart="XY">
      <wire id="w_box" closed="true" role="outer">
        <polyline pts="-plate_x/2 -plate_y/2; plate_x/2 -plate_y/2; plate_x/2 plate_y/2; -plate_x/2 plate_y/2"/>
      </wire>
    </sketch>
    <brep id="part_box" material="al6061">
      <sweep id="sw_box" sketch="sk_box" cap-ends="true">
        <trajectory><translate x="0" y="0" z-expr="plate_z * v - plate_z/2"/></trajectory>
      </sweep>
    </brep>
    <probe id="vol" type="volume" target="part_box"/>
  </body>
  <exports>
    <tessellate target="part_box"/>
  </exports>
</cdml>`;

const SAMPLE_CDMLC = `cdml(version="1.1", units="mm") {
  defs {
    var(id="span_x", value="30");
    var(id="span_z", value="10");
  }
  body {
    sketch(id="sk_c", chart="XY") {
      wire(id="w_c", closed="true", role="outer") {
        polyline(pts="-span_x/2 -10; span_x/2 -10; span_x/2 10; -span_x/2 10");
      }
    }
    brep(id="b_c") {
      sweep(id="sw_c", sketch="sk_c", cap-ends="true") {
        trajectory { translate(x="0", y="0", z-expr="span_z * v"); }
      }
    }
    probe(id="vol_c", type="volume", target="b_c");
  }
}`;

test('OpenCad stateful session proves zero re-evaluation (evalCount === 1) across build + all exports + setVar + cutaway3d', async () => {
  let dwgConverterCalled = false;
  const cad = await OpenCad.init({
    wasm: { initialMemoryPages: 128, maxMemoryPages: 4096, shared: 'auto' },
    kernel: {
      maxOctreeDepth: 99,
      maxOutputTriangles: 999_999_999,
      evalFuelLimit: 50_000_000,
    },
    dwgConverter: (dxfBytes) => {
      dwgConverterCalled = true;
      assert.ok(dxfBytes.length > 50);
      return new Uint8Array([0x41, 0x43, 0x31, 0x30, 0x31, 0x35, ...dxfBytes.slice(0, 16)]);
    },
  });

  try {
    // 1. Clamping proof
    const eff = cad.effectiveConfig();
    assert.equal(eff.max_octree_depth, 7);
    assert.equal(eff.max_output_triangles, 2_000_000);

    // 2. Single build() followed by 8 export/inspection calls -> evalCount MUST remain 1!
    const model = cad.build(SAMPLE_XML);
    assert.equal(model.status, 0, model.diagnostic.raw);
    assert.equal(cad.evalCount, 1);

    const chk = model.check();
    assert.equal(chk.pass, true);
    assert.equal(chk.openE, 0);
    assert.equal(chk.nmE, 0);
    assert.ok(Math.abs(chk.signedVolume - 8000) < 10);

    const tess = model.toTessellation();
    assert.ok(tess.positions.length >= 24);
    assert.ok(tess.indices.length >= 36);
    assert.ok(tess.edgeVertices.length >= 72);

    const threeData = model.toThreeData();
    assert.equal(threeData.transferables.length, 5);

    const stl = model.toStl({ binary: true });
    assert.ok(stl instanceof Uint8Array && stl.length > 84);

    const step = model.toStep();
    assert.ok(step.includes('MANIFOLD_SOLID_BREP'));

    const mats = model.materials();
    assert.equal(mats.active_material, 'al6061');
    assert.ok(mats.mass_g !== null && Math.abs(mats.mass_g - 21.6) < 0.2);

    const fullPng = model.toImage({ format: 'png', dir: [1, -1, 0.8], up: [0, 0, 1], width: 160, height: 120 });
    assert.equal(fullPng[0], 0x89);
    assert.equal(fullPng[1], 0x50);

    const svg = await model.toVector({ format: 'svg', view: 'iso' });
    assert.ok(typeof svg === 'string' && svg.includes('<svg'));

    const dxf = await model.toVector({ format: 'dxf', view: 'top' });
    assert.ok(typeof dxf === 'string' && dxf.includes('ENTITIES'));

    const dwg = await model.toVector({ format: 'dwg', view: 'top' });
    assert.equal(dwgConverterCalled, true);
    assert.ok(dwg instanceof Uint8Array && dwg.length > 6);

    const sec2d = model.toSection({ format: 'png', mode: '2d', plane: 'XY', offset: 0, width: 160, height: 120 });
    assert.ok(sec2d instanceof Uint8Array && sec2d[0] === 0x89 && sec2d[1] === 0x50);

    const cut3d = model.toSection({ format: 'png', mode: 'cutaway3d', plane: 'XY', offset: 0, dir: [1, -1, 0.8], up: [0, 0, 1], width: 160, height: 120 });
    assert.ok(cut3d instanceof Uint8Array && cut3d[0] === 0x89 && cut3d[1] === 0x50);
    let diff = 0;
    for (let i = 0; i < Math.min(fullPng.length, cut3d.length); i++) if (fullPng[i] !== cut3d[i]) diff++;
    assert.ok(diff > 500, `Expected cutaway3d PNG to differ measurably from unclipped PNG, diff=${diff}`);

    // Differential surface probe & eval telemetry (strictly zero re-eval!)
    const triProbe = model.exports.probeTriangle(0);
    assert.ok(triProbe !== null, 'Expected probeTriangle(0) to return differential probe JSON');
    assert.equal(triProbe.tri_index, 0);
    assert.equal(triProbe.hex192.length, 48);
    assert.equal(triProbe.feature_id, 'part_box');
    assert.ok(triProbe.from_id.startsWith("from_id('") && triProbe.from_id.endsWith("')"));
    assert.ok(Math.abs(triProbe.k_gauss) < 1e-4);
    assert.equal(model.exports.probeTriangle(999999), null);

    const tel = model.exports.evalTelemetry();
    assert.ok(tel.fuel_limit > 0);
    assert.ok(tel.triangle_count > 0);
    assert.ok(tel.solver && typeof tel.solver.dof === 'number');
    assert.ok(Array.isArray(tel.asserts));

    // CRITICAL: Still strictly ONE cdml_eval_document invocation!
    assert.equal(cad.evalCount, 1, 'Zero re-eval violated: exports invoked cdml_eval_document again!');

    // 3. setVar updates probe volume without re-instantiating WASM or calling cdml_eval_document
    assert.ok(Math.abs(model.probe('vol') - 8000) < 10);
    const svStatus = model.setVar('plate_z', 20.0);
    assert.equal(svStatus, 0);
    assert.ok(Math.abs(model.probe('vol') - 16000) < 10);
    assert.equal(cad.evalCount, 1);

    model.dispose();

    // 4. CDML-C direct build (no <exports><tessellate>) + setVar mesh refresh check
    const cModel = cad.build(SAMPLE_CDMLC);
    assert.equal(cModel.status, 0, cModel.diagnostic.raw);
    assert.ok(Math.abs(cModel.probe('vol_c') - 6000) < 10);
    assert.ok(Math.abs(cModel.check().signedVolume - 6000) < 10);
    assert.equal(cModel.setVar('span_x', 40.0), 0);
    assert.ok(Math.abs(cModel.check().signedVolume - 8000) < 10);
    assert.equal(cad.evalCount, 2);
    cModel.dispose();

    // 5. buildThreeGroup helper with minimal THREE mock (no Three.js primitive geometry)
    const mockThree = {
      FrontSide: 0,
      Group: class { children = []; add(c) { this.children.push(c); } },
      BufferGeometry: class { attrs = {}; setAttribute(k, v) { this.attrs[k] = v; } setIndex(v) { this.idx = v; } computeBoundingBox() {} computeBoundingSphere() {} },
      BufferAttribute: class { constructor(a, s) { this.array = a; this.itemSize = s; } },
      MeshStandardMaterial: class { constructor(o) { Object.assign(this, o); } },
      LineBasicMaterial: class { constructor(o) { Object.assign(this, o); } },
      Mesh: class { constructor(g, m) { this.geometry = g; this.material = m; } },
      LineSegments: class { constructor(g, m) { this.geometry = g; this.material = m; } },
    };
    const grp = buildThreeGroup(mockThree, tess);
    assert.equal(grp.children.length, 2);
  } finally {
    cad.dispose();
  }
});

test('OpenCad.init({ wasm: { shared: false, maxMemoryPages: 512 } }) loads cad_kernel_single.wasm cleanly', async () => {
  const cad = await OpenCad.init({
    wasm: { shared: false, initialMemoryPages: 128, maxMemoryPages: 512 },
  });
  try {
    assert.equal(cad.shared, false);
    const broken = '```xml\n<cdml units="mm"><body><sketch id="s" chart="XY"><wire id="w" closed="true" role="outer"><polyline pts="0 0; 10 0; 10 10; 0 10"></wire></sketch><brep id="b"><sweep id="sw" sketch="s" cap-ends="true"><trajectory><translate x="0" y="0" z-expr="10 * v"></trajectory></sweep></brep></body>\n```';
    const fixed = cad.autofix(broken);
    assert.ok(fixed.includes('version="1.1"'));
    const model = cad.build(fixed);
    assert.equal(model.status, 0, model.diagnostic.raw);
    const chk = model.check();
    assert.equal(chk.pass, true);
    assert.equal(chk.openE, 0);
    assert.equal(chk.nmE, 0);
  } finally {
    cad.dispose();
  }
});

test('Canonical 4-stage lifecycle: initialize -> cdml -> exports -> clear -> cdml', async () => {
  const cad = await OpenCad.initialize({
    wasm: { shared: 'auto', maxMemoryPages: 4096 },
    kernel: { evalFuelLimit: 42_000_000 },
  });
  try {
    assert.equal(cad.effectiveConfig().eval_fuel_limit, 42_000_000);
    assert.equal(cad.activeModel, null);

    // Stage 2: cdml()
    const m1 = cad.cdml(SAMPLE_XML);
    assert.equal(m1.status, 0, m1.diagnostic.raw);
    assert.equal(cad.evalCount, 1);

    // Stage 3: exports (both model.exports and cad.exports, zero re-eval)
    const three = m1.exports.three;
    assert.ok(three.positions.length >= 24 && three.transferables.length >= 5);
    assert.ok(Math.abs(cad.exports.probe('vol') - 8000) < 10);
    assert.ok(cad.exports.toStep().includes('MANIFOLD_SOLID_BREP'));
    assert.equal(cad.evalCount, 1);

    // Stage 4: clear() resets WASM active solid & tessellation while preserving session + config
    cad.clear();
    assert.equal(cad.activeModel, null);
    assert.equal(Number(cad.wasmExports.cdml_get_active_solid()), 0);
    assert.equal(Number(cad.wasmExports.get_positions_len()), 0);
    assert.equal(cad.effectiveConfig().eval_fuel_limit, 42_000_000);
    assert.throws(() => cad.exports, /no active model/i);
    assert.throws(() => m1.toStep(), /disposed/i);

    // Subsequent cdml() on same initialized session auto-clears & works cleanly
    const m2 = cad.cdml(SAMPLE_CDMLC);
    assert.equal(m2.status, 0, m2.diagnostic.raw);
    assert.ok(Math.abs(m2.exports.probe('vol_c') - 6000) < 10);
    const prevClearCount = cad.clearCount;
    const m3 = cad.cdml(SAMPLE_XML);
    assert.equal(m3.status, 0, m3.diagnostic.raw);
    assert.equal(cad.clearCount, prevClearCount + 1, 'cdml() must clear prior active model automatically');
    assert.ok(Math.abs(m3.exports.probe('vol') - 8000) < 10);

    // Regression: toThreeData().edgeVertices must be view-independent (0x07 only, no frozen silhouettes on smooth cylinder wall)
    const cylXml = `<?xml version="1.0" encoding="UTF-8"?>
<cdml version="1.1" units="mm">
  <body>
    <sketch id="sk" chart="XY">
      <wire id="w" closed="true" role="outer">
        <param-curve id="c" param="t" domain="0 1" u-expr="10*cos(2*PI*t)" v-expr="10*sin(2*PI*t)"/>
      </wire>
    </sketch>
    <brep id="cyl"><sweep id="sw" sketch="sk" cap-ends="true"><trajectory><translate x="0" y="0" z-expr="20 * v"/></trajectory></sweep></brep>
  </body>
  <exports><tessellate target="cyl"/></exports>
</cdml>`;
    const mCyl = cad.cdml(cylXml);
    assert.equal(mCyl.status, 0, mCyl.diagnostic.raw);
    const cylThree = mCyl.exports.toThreeData();
    let wallVerticalEdges = 0;
    for (let i = 0; i < cylThree.edgeVertices.length; i += 6) {
      const az = cylThree.edgeVertices[i + 2];
      const bz = cylThree.edgeVertices[i + 5];
      if (Math.abs(az - bz) > 1.0) wallVerticalEdges++;
    }
    assert.equal(wallVerticalEdges, 0, 'toThreeData().edgeVertices must have zero frozen longitudinal silhouette/seam lines on smooth cylinder wall');

    // Regression: implicit solid handles (bit 63 set) must be unsigned BigInt (> 0n) matching 0x0F0000 tess header
    const impXml = `<?xml version="1.0" encoding="UTF-8"?>
<cdml version="1.1" units="mm">
  <body>
    <implicit id="sph">
      <domain xmin="-10" xmax="10" ymin="-10" ymax="10" zmin="-10" zmax="10" octree-depth="4"/>
      <field expr="x^2 + y^2 + z^2 - 64"/>
    </implicit>
  </body>
  <exports><tessellate target="sph"/></exports>
</cdml>`;
    const mImp = cad.cdml(impXml);
    assert.equal(mImp.status, 0, mImp.diagnostic.raw);
    assert.ok(mImp.activeSolid > 0n, 'implicit activeSolid handle must be unsigned 64-bit BigInt');
    const dv = new DataView(cad.memory.buffer, 0x0F0000, 32);
    const tessSolid = (BigInt(dv.getUint32(0x1C, true)) << 32n) | BigInt(dv.getUint32(0x00, true));
    assert.equal(mImp.activeSolid, tessSolid, 'activeSolid must match unsigned tessellation header solid handle');
  } finally {
    cad.dispose();
  }
});
