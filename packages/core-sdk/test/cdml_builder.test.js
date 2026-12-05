// packages/core-sdk/test/cdml_builder.test.js
import test from 'node:test';
import assert from 'node:assert/strict';
import { cdml, evalCDML } from '../dist/index.js';

test('CDML 4-Step Fluent Builder and Evaluation (B-Rep + Wire)', async () => {
  const doc = cdml('mm')
    .var('W', 80.0, { min: 40.0, max: 120.0 })
    .var('H', 20.0)
    .var('R', 10.0)
    .chartXY('c_xy')
    .sketch('sk1', { chart: 'c_xy' })
      .rectWire('w_out', { width: 'ref(W)', height: '50.0', role: 'outer' })
      .circleWire('w_hole', { radius: 'ref(R)', role: 'hole' })
    .brep('b1')
      .sweepExtrude('sw1', { sketch: 'sk1', zExpr: 'ref(H) * v' })
    .probe('vol', { type: 'volume', target: 'b1' })
    .exportTessellate('b1')
    .exportStep('b1')
    .exportStl('b1', { binary: true });

  const xml = doc.toCDML();
  assert.ok(xml.includes('<cdml version="1.0"'));
  assert.ok(xml.includes('<chart id="c_xy">'));
  assert.ok(xml.includes('<wire id="w_out" closed="true" role="outer">'));
  assert.ok(xml.includes('<wire id="w_hole" closed="true" role="hole">'));

  const res = await doc.evaluate({
    'lib/bolts.cdml': '<?xml version="1.0"?><cdml version="1.0"><defs><var id="m6_bolt" value="6.0"/></defs><body/></cdml>',
  });
  assert.equal(res.status, 0, `CDML eval failed: ${res.diagnostic}`);
  assert.ok(res.probe('vol') > 60000.0, `Unexpected volume: ${res.probe('vol')}`);
  assert.ok(res.toStep().includes('MANIFOLD_SOLID_BREP'));
  assert.ok(res.toStl().length > 84);
});

test('CDML Full v1.0 Schema Serialization + Order Preservation + Hybrid CSG Eval', async () => {
  const doc = cdml('mm', '1e-7', '1e-11')
    .importDoc('lib/bolts.cdml', { prefix: 'm6', select: ['m6_bolt'] })
    .var('R', 12.0, { min: 4.0, max: 30.0, step: 0.5, unit: 'mm' })
    .var('H', 24.0)
    .expr('D', '2 * ref(R)')
    .assertRule('r_pos', 'ref(R) - 2.0', 'Radius too small')
    .material('al6061', { density: [2.7e-6, 'kg/mm3'] })
      .prop('E', 68900, 'MPa')
    .fieldSlot('stress', { slot: 0, semantic: 'scalar', gridX: 8, gridY: 8, gridZ: 8, default: 1.0 })
    .chartXY('ch_0')
    .chart('ch_1')
      .vec3('p0', 0, 0, 'ref(H)', { fixed: true })
      .vec3('e1', 1, 0, 0, { fixed: true })
      .vec3('e2', 0, 1, 0, { fixed: true })
    .sketch('sk_bot', { chart: 'ch_0' })
      .circleWire('w_bot', { radius: 'ref(R)' })
    .sketch('sk_top', { chart: 'ch_1' })
      .circleWire('w_top', { radius: 'ref(R) * 0.7' })
    .brep('shell_solid', { material: 'al6061' })
      .loft('lf_cone', { continuity: 'G1', capEnds: true })
        .section(0.0, { sketch: 'sk_bot' })
        .section(1.0, { sketch: 'sk_top' })
    .probe('pre_probe', { type: 'volume', target: 'shell_solid' })
    .implicit('core_hole')
      .domain(-15, 15, -15, 15, -2, 26, { octreeDepth: 4, qefReg: 1e-4 })
      .define('r2', 'x^2 + y^2')
      .field('sqrt(r2 + 1e-6) - 4.0')
    .csg('final_part')
      .subtract('op_bore', 'shell_solid', 'core_hole', { preserveBrepTags: true, collarTol: 0.05 })
    .probe('final_vol', { type: 'volume', target: 'final_part' })
    .exportStep('final_part')
    .exportStl('final_part', { binary: true });

  const xml = doc.toCDML();
  // Check order preservation: probe pre_probe MUST appear before implicit core_hole, which appears before csg
  assert.ok(xml.indexOf('<probe id="pre_probe"') < xml.indexOf('<implicit id="core_hole"'));
  assert.ok(xml.indexOf('<implicit id="core_hole"') < xml.indexOf('<csg id="final_part"'));
  assert.ok(xml.includes('<import src="lib/bolts.cdml" prefix="m6" select="m6_bolt"/>'));
  assert.ok(xml.includes('<assert id="r_pos" expr="ref(R) - 2.0" error="Radius too small"/>'));
  assert.ok(xml.includes('<material id="al6061">'));
  assert.ok(xml.includes('<loft id="lf_cone" continuity="G1" cap-ends="true">'));
  assert.ok(xml.includes('<boolean id="op_bore" op="subtract" left="shell_solid" right="core_hole" preserve-brep-tags="true" collar-tol="0.05"/>'));

  const res = await doc.evaluate({
    'lib/bolts.cdml': '<?xml version="1.0"?><cdml version="1.0"><defs><var id="m6_bolt" value="6.0"/></defs><body/></cdml>',
  });
  assert.equal(res.status, 0, `Loft + Implicit + CSG eval failed: ${res.diagnostic}`);
  assert.ok(res.probe('pre_probe') > res.probe('final_vol'), 'Subtracting bore must reduce volume');
  assert.ok(res.probe('final_vol') > 1000.0);
});

test('CDML Equation Objects, Region, Solid Revolve, Sweep Transform, Repeat, Compose Serialization', () => {
  const doc = cdml('mm')
    .surface('s_plane', { eq: 'z - 5' })
    .curve('c_helix', { param: 't', domain: '0 1', xExpr: '10*cos(2*PI*t)', yExpr: '10*sin(2*PI*t)', zExpr: '20*t' })
    .point('pt_hit', { eq: ['x - 1', 'y - 2', 'z - 3'], hint: [1, 2, 3] })
    .region('reg_band')
      .andGroup()
        .ineq('z_lo', 'z - 2', { sense: '+' })
        .ineq('z_hi', 'z - 10', { sense: '-' })
    .chartXY('c_xz')
    .sketch('sk_rev', { chart: 'c_xz' })
      .point2d('p0', 20, -4, { fixed: true })
      .point2d('p1', 28, -4, { fixed: true })
      .wire('w_prof', { role: 'outer', closed: true })
        .line('p0')
        .line('p1')
      .paramCurve('pc_side', { param: 't', domain: '0 1', uExpr: '28', vExpr: '-4 + 8*t' })
    .brep('b_sweep', { region: 'reg_band' })
      .sweep('sw_twist', { sketch: 'sk_rev', frame: 'rmf', stations: 12 })
        .translate({ zExpr: '20 * v' })
        .rotate({ axis: 'vec3(0,0,1)', angleExpr: '0.5 * v' })
        .scale({ sExpr: '1.0 - 0.2 * v' })
        .twist({ angleExpr: '0.2 * v' })
      .fillet('f1', { edgePredicate: 'abs(tz) > 0.9', radiusExpr: '1.5' })
    .brep('b_rev')
      .solidRevolve('rev_1', { sketch: 'sk_rev', angle: 360, axisOrigin: [0, 0, 0], axisDirection: [0, 1, 0] })
    .repeat('pat_ribs', { count: 4, ref: 'b_sweep' })
      .rotate('vec3(0, 0, 1)', 1.57079632679)
    .compose('assy_1')
      .layer({ ref: 'b_sweep', role: 'shell' })
      .layer({ ref: 'b_rev', role: 'feature', inside: 'reg_band' })
    .bodyAssert('chk_b', '10.0', 'Always true');

  const xml = doc.toCDML();
  for (const needle of [
    '<surface id="s_plane">',
    '<curve id="c_helix" param="t" domain="0 1" x-expr="10*cos(2*PI*t)"',
    '<point id="pt_hit">',
    '<region id="reg_band">',
    '<brep id="b_sweep" region="reg_band">',
    '<sweep id="sw_twist" sketch="sk_rev" frame="rmf" cap-ends="true">',
    '<twist angle-expr="0.2 * v"/>',
    '<fillet id="f1" edge-predicate="abs(tz) > 0.9" radius-expr="1.5"/>',
    '<solid_revolve id="rev_1" sketch="sk_rev"',
    '<repeat id="pat_ribs" count="4" ref="b_sweep">',
    '<compose id="assy_1">',
    '<assert id="chk_b" expr="10.0" error="Always true"/>',
  ]) {
    assert.ok(xml.includes(needle), `Missing expected XML snippet: ${needle}`);
  }
});
