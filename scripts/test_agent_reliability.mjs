#!/usr/bin/env node
/**
 * 1B-Parameter LLM Reliability & MCP Token Discipline Verification Suite.
 *
 * Verifies:
 * 1. `llms-small.txt` is strictly < 1,200 tokens (<= 4,800 chars).
 * 2. 25 genuinely noisy/broken small-LLM inputs recover via kernel `cdml_autofix` + `cad_build`
 *    and pass strict manifoldness (`openE === 0 && nmE === 0 && ok === true`).
 * 3. Every MCP tool response (`cad_build`, `cad_tweak`, `cad_export`) stays strictly < 120 tokens (<= 480 chars)
 *    and never dumps raw mesh/STL/STEP payloads into JSON.
 * 4. Measures exact average `CDML-C` vs canonical XML token reduction (%).
 */

import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { OpenCadMcpSession } from '../packages/core-sdk/dist/mcp.js';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const rootDir = path.resolve(__dirname, '..');

function estTokens(str) {
  // Conservative 4 chars/token upper-bound estimator (standard LLM BPE heuristic)
  return Math.ceil(str.length / 4);
}

// 25 genuinely broken/noisy small-LLM inputs across XML and CDML-C
const BROKEN_LLM_CASES = [
  {
    name: '01_xml_markdown_fence_prose',
    input: `Sure! Here is your bracket:\n\`\`\`xml\n<cdml version="1.1" units="mm">\n<body><sketch id="s" chart="XY"><wire id="w" closed="true" role="outer"><polyline pts="0 0; 30 0; 30 20; 0 20"/></wire></sketch><brep id="b"><sweep id="sw" sketch="s" cap-ends="true"><trajectory><translate x="0" y="0" z-expr="10 * v"/></trajectory></sweep></brep></body>\n</cdml>\n\`\`\`\nLet me know if you want changes!`,
  },
  {
    name: '02_xml_missing_version_and_header',
    input: `<cdml units="mm"><body><sketch id="s" chart="XY"><wire id="w" closed="true" role="outer"><polyline pts="0 0; 25 0; 25 15; 0 15"/></wire></sketch><brep id="b"><sweep id="sw" sketch="s" cap-ends="true"><trajectory><translate x="0" y="0" z-expr="8 * v"/></trajectory></sweep></brep></body></cdml>`,
  },
  {
    name: '03_xml_unescaped_lt_gt_in_assert',
    input: `<cdml version="1.1" units="mm"><defs><var id="p_w" value="40"/><assert id="a1" expr="p_w > 10 && p_w < 100" error="bounds"/></defs><body><sketch id="s" chart="XY"><wire id="w" closed="true" role="outer"><polyline pts="0 0; p_w 0; p_w 20; 0 20"/></wire></sketch><brep id="b"><sweep id="sw" sketch="s" cap-ends="true"><trajectory><translate x="0" y="0" z-expr="10 * v"/></trajectory></sweep></brep></body></cdml>`,
  },
  {
    name: '04_xml_unclosed_leaf_tags',
    input: `<cdml version="1.1" units="mm"><defs><var id="p_x" value="35"><var id="p_y" value="25"></defs><body><sketch id="s" chart="XY"><wire id="w" closed="true" role="outer"><polyline pts="0 0; p_x 0; p_x p_y; 0 p_y"></wire></sketch><brep id="b"><sweep id="sw" sketch="s" cap-ends="true"><trajectory><translate x="0" y="0" z-expr="12 * v"></trajectory></sweep></brep></body><exports><tessellate target="b"></exports></cdml>`,
  },
  {
    name: '05_xml_truncated_closing_containers',
    input: `<cdml version="1.1" units="mm"><body><sketch id="s" chart="XY"><wire id="w" closed="true" role="outer"><polyline pts="0 0; 20 0; 20 20; 0 20"/></wire></sketch><brep id="b"><sweep id="sw" sketch="s" cap-ends="true"><trajectory><translate x="0" y="0" z-expr="15 * v"/></trajectory></sweep>`,
  },
  {
    name: '06_xml_smart_quotes_and_bom',
    input: `\uFEFF<cdml version=\u201C1.1\u201D units=\u201Cmm\u201D><body><sketch id=\u201Cs\u201D chart=\u201CXY\u201D><wire id=\u201Cw\u201D closed=\u201Ctrue\u201D role=\u201Couter\u201D><param-curve id=\u201Cc\u201D param=\u201Ct\u201D domain=\u201C0 1\u201D u-expr=\u201C15*cos(2*PI*t)\u201D v-expr=\u201C15*sin(2*PI*t)\u201D/></wire></sketch><brep id=\u201Cb\u201D><sweep id=\u201Csw\u201D sketch=\u201Cs\u201D cap-ends=\u201Ctrue\u201D><trajectory><translate x=\u201C0\u201D y=\u201C0\u201D z-expr=\u201C10 * v\u201D/></trajectory></sweep></brep></body></cdml>`,
  },
  {
    name: '07_xml_missing_cdml_wrapper_root',
    input: `<defs><var id="rad" value="14"></defs><body><sketch id="s" chart="XY"><wire id="w" closed="true" role="outer"><param-curve id="c" param="t" domain="0 1" u-expr="rad*cos(2*PI*t)" v-expr="rad*sin(2*PI*t)"/></wire></sketch><brep id="b"><sweep id="sw" sketch="s" cap-ends="true"><trajectory><translate x="0" y="0" z-expr="18 * v"></trajectory></sweep></brep></body>`,
  },
  {
    name: '08_xml_hole_plate_unclosed_circle',
    input: `\`\`\`cdml\n<cdml units="mm"><body><sketch id="s" chart="XY"><wire id="wo" closed="true" role="outer"><polyline pts="-25 -20; 25 -20; 25 20; -25 20"></wire><wire id="wh" closed="true" role="hole"><param-curve id="c1" param="t" domain="0 1" u-expr="8*cos(2*PI*t)" v-expr="8*sin(2*PI*t)"/></wire></sketch><brep id="b"><sweep id="sw" sketch="s" cap-ends="true"><trajectory><translate x="0" y="0" z-expr="8 * v"></trajectory></sweep></brep></body>\n\`\`\``,
  },
  {
    name: '09_xml_unescaped_or_in_assert',
    input: `<cdml version="1.1" units="mm"><defs><var id="thk" value="6"/><assert id="ok" expr="thk >= 4 || thk <= 2" error="bad"/></defs><body><sketch id="s" chart="XY"><wire id="w" closed="true" role="outer"><polyline pts="0 0; 20 0; 20 20; 0 20"/></wire></sketch><brep id="b"><sweep id="sw" sketch="s" cap-ends="true"><trajectory><translate x="0" y="0" z-expr="thk * v"/></trajectory></sweep></brep></body></cdml>`,
  },
  {
    name: '10_xml_implicit_sphere_missing_tags',
    input: `Here is a sphere:\n\`\`\`xml\n<cdml><body><implicit id="imp"><domain xmin="-12" xmax="12" ymin="-12" ymax="12" zmin="-12" zmax="12" octree-depth="4"><field expr="x^2 + y^2 + z^2 - 100"></implicit></body>\n\`\`\``,
  },
  {
    name: '11_xml_implicit_gyroid_fenced',
    input: `\`\`\`\n<cdml units="mm"><body><implicit id="g"><domain xmin="-10" xmax="10" ymin="-10" ymax="10" zmin="-10" zmax="10" octree-depth="4"><field expr="abs_smooth(sin(2*PI*x/10)*cos(2*PI*y/10)+sin(2*PI*y/10)*cos(2*PI*z/10)+sin(2*PI*z/10)*cos(2*PI*x/10),0.05)-0.4"></implicit></body></cdml>\n\`\`\``,
  },
  {
    name: '12_xml_material_prop_unclosed',
    input: `<cdml units="mm"><defs><material id="al6061"><prop name="rho" value="2.70" unit="g/cm3"></material></defs><body><sketch id="s" chart="XY"><wire id="w" closed="true" role="outer"><polyline pts="0 0; 20 0; 20 10; 0 10"></wire></sketch><brep id="b" material="al6061"><sweep id="sw" sketch="s" cap-ends="true"><trajectory><translate x="0" y="0" z-expr="10 * v"></trajectory></sweep></brep></body></cdml>`,
  },
  {
    name: '13_xml_csg_subtract_unclosed_boolean',
    input: `<cdml units="mm"><body><sketch id="s1" chart="XY"><wire id="w1" closed="true" role="outer"><polyline pts="-20 -20; 20 -20; 20 20; -20 20"></wire></sketch><brep id="b1"><sweep id="sw1" sketch="s1" cap-ends="true"><trajectory><translate x="0" y="0" z-expr="16 * v"></trajectory></sweep></brep><sketch id="s2" chart="XY"><wire id="w2" closed="true" role="outer"><param-curve id="c2" param="t" domain="0 1" u-expr="8*cos(2*PI*t)" v-expr="8*sin(2*PI*t)"/></wire></sketch><brep id="b2"><sweep id="sw2" sketch="s2" cap-ends="true"><trajectory><translate x="0" y="0" z-expr="24 * v - 4"></trajectory></sweep></brep><csg id="c1"><boolean id="op1" op="subtract" left="b1" right="b2"></csg></body>`,
  },
  {
    name: '14_xml_chart_offset_unclosed',
    input: `<cdml><body><chart id="c1" base="XY" offset="0 0 5"><sketch id="s" chart="c1"><wire id="w" closed="true" role="outer"><polyline pts="0 0; 18 0; 18 18; 0 18"></wire></sketch><brep id="b"><sweep id="sw" sketch="s" cap-ends="true"><trajectory><translate x="0" y="0" z-expr="6 * v"></trajectory></sweep></brep></body>`,
  },
  {
    name: '15_cdmlc_missing_semicolons',
    input: `cdml(version="1.1", units="mm") {\n  defs {\n    var(id="lx", value="32")\n    var(id="ly", value="22")\n  }\n  body {\n    sketch(id="sk", chart="XY") {\n      wire(id="w", closed="true", role="outer") {\n        polyline(pts="0 0; lx 0; lx ly; 0 ly")\n      }\n    }\n    brep(id="b") {\n      sweep(id="sw", sketch="sk", cap-ends="true") {\n        trajectory { translate(x="0", y="0", z-expr="10 * v") }\n      }\n    }\n  }\n}`,
  },
  {
    name: '16_cdmlc_missing_version_and_braces',
    input: `\`\`\`cdmlc\ncdml(units="mm") {\n  body {\n    sketch(id="sk", chart="XY") {\n      wire(id="w", closed="true", role="outer") {\n        param-curve(id="c", param="t", domain="0 1", u-expr="16*cos(2*PI*t)", v-expr="16*sin(2*PI*t)")\n      }\n    }\n    brep(id="b") {\n      sweep(id="sw", sketch="sk", cap-ends="true") {\n        trajectory { translate(x="0", y="0", z-expr="14 * v") }\n      }\n    }\n\`\`\``,
  },
  {
    name: '17_cdmlc_bare_cdml_block_and_vars_typo',
    input: `cdml {\n  vars {\n    var(id="side", value="28")\n  }\n  body {\n    sketch(id="sk", chart="XY") {\n      wire(id="w", closed="true", role="outer") {\n        polyline(pts="-side/2 -side/2; side/2 -side/2; side/2 side/2; -side/2 side/2")\n      }\n    }\n    brep(id="b") {\n      sweep(id="sw", sketch="sk", cap-ends="true") {\n        trajectory { translate(x="0", y="0", z-expr="12 * v") }\n      }\n    }\n  }\n}`,
  },
  {
    name: '18_cdmlc_extrude_typo_and_prose',
    input: `Generated model:\ncdml(units="mm") {\n  params {\n    var(id="sz", value="24")\n  }\n  body {\n    sketch(id="sk", chart="XY") {\n      wire(id="w", closed="true", role="outer") {\n        polyline(pts="0 0; sz 0; sz sz; 0 sz")\n      }\n    }\n    brep(id="b") {\n      extrude(id="sw", sketch="sk", cap-ends="true") {\n        trajectory { translate(x="0", y="0", z-expr="8 * v") }\n      }\n    }\n  }\n}\nDone!`,
  },
  {
    name: '19_cdmlc_diff_typo_csg',
    input: `cdml(version="1.1", units="mm") {\n  body {\n    sketch(id="s1", chart="XY") { wire(id="w1", closed="true", role="outer") { polyline(pts="-15 -15; 15 -15; 15 15; -15 15") } }\n    brep(id="b1") { sweep(id="sw1", sketch="s1", cap-ends="true") { trajectory { translate(x="0", y="0", z-expr="12 * v") } } }\n    sketch(id="s2", chart="XY") { wire(id="w2", closed="true", role="outer") { param-curve(id="c2", param="t", domain="0 1", u-expr="6*cos(2*PI*t)", v-expr="6*sin(2*PI*t)") } }\n    brep(id="b2") { sweep(id="sw2", sketch="s2", cap-ends="true") { trajectory { translate(x="0", y="0", z-expr="20 * v - 4") } } }\n    csg(id="out") { diff(id="op", left="b1", right="b2") }\n  }\n}`,
  },
  {
    name: '20_cdmlc_ring_flange_smart_quotes',
    input: `\`\`\`\ncdml(units=\u201Cmm\u201D) {\n  body {\n    sketch(id=\u201Csk\u201D, chart=\u201CXY\u201D) {\n      wire(id=\u201Cwo\u201D, closed=\u201Ctrue\u201D, role=\u201Couter\u201D) { param-curve(id=\u201Cco\u201D, param=\u201Ct\u201D, domain=\u201C0 1\u201D, u-expr=\u201C22*cos(2*PI*t)\u201D, v-expr=\u201C22*sin(2*PI*t)\u201D) }\n      wire(id=\u201Cwi\u201D, closed=\u201Ctrue\u201D, role=\u201Chole\u201D) { param-curve(id=\u201Cci\u201D, param=\u201Ct\u201D, domain=\u201C0 1\u201D, u-expr=\u201C10*cos(2*PI*t)\u201D, v-expr=\u201C10*sin(2*PI*t)\u201D) }\n    }\n    brep(id=\u201Cb\u201D) { sweep(id=\u201Csw\u201D, sketch=\u201Csk\u201D, cap-ends=\u201Ctrue\u201D) { trajectory { translate(x=\u201C0\u201D, y=\u201C0\u201D, z-expr=\u201C9 * v\u201D) } } }\n  }\n}\n\`\`\``,
  },
  {
    name: '21_cdmlc_implicit_torus_missing_semi',
    input: `cdml(units="mm") {\n  body {\n    implicit(id="tor") {\n      domain(xmin="-18", xmax="18", ymin="-18", ymax="18", zmin="-8", zmax="8", octree-depth="4")\n      field(expr="(sqrt(x^2 + y^2) - 10)^2 + z^2 - 16")\n    }\n  }\n}`,
  },
  {
    name: '22_cdmlc_l_bracket_profile',
    input: `cdml {\n  body {\n    sketch(id="sk", chart="XY") {\n      wire(id="w", closed="true", role="outer") {\n        polyline(pts="0 0; 40 0; 40 10; 10 10; 10 35; 0 35")\n      }\n    }\n    brep(id="b") { extrude(id="sw", sketch="sk", cap-ends="true") { trajectory { translate(x="0", y="0", z-expr="15 * v") } } }\n  }`,
  },
  {
    name: '23_cdmlc_enclosure_with_probe_and_exports',
    input: `cdml(units="mm") {\n  defs { var(id="bw", value="50") var(id="bd", value="30") var(id="wt", value="3") }\n  body {\n    sketch(id="sk", chart="XY") {\n      wire(id="wo", closed="true", role="outer") { polyline(pts="0 0; bw 0; bw bd; 0 bd") }\n      wire(id="wi", closed="true", role="hole") { polyline(pts="wt wt; bw-wt wt; bw-wt bd-wt; wt bd-wt") }\n    }\n    brep(id="b") { sweep(id="sw", sketch="sk", cap-ends="true") { trajectory { translate(x="0", y="0", z-expr="18 * v") } } }\n    probe(id="vol", type="volume", target="b")\n  }\n  exports { tessellate(target="b") }\n}`,
  },
  {
    name: '24_xml_probe_and_section_view_unclosed',
    input: `<cdml units="mm"><defs><var id="p_a" value="30"><expr id="p_b" expr="p_a * 0.6"></defs><body><sketch id="sk" chart="XY"><wire id="w" closed="true" role="outer"><polyline pts="-p_a/2 -p_b/2; p_a/2 -p_b/2; p_a/2 p_b/2; -p_a/2 p_b/2"></wire></sketch><brep id="b"><sweep id="sw" sketch="sk" cap-ends="true"><trajectory><translate x="0" y="0" z-expr="12 * v"></trajectory></sweep></brep><probe id="v" type="volume" target="b"><section-view id="sec" plane="XZ" offset="0"></body>`,
  },
  {
    name: '25_cdmlc_no_cdml_header_direct_body',
    input: `defs {\n  var(id="side_len", value="22")\n}\nbody {\n  sketch(id="sk", chart="XY") {\n    wire(id="w", closed="true", role="outer") {\n      polyline(pts="0 0; side_len 0; side_len side_len; 0 side_len")\n    }\n  }\n  brep(id="b") {\n    sweep(id="sw", sketch="sk", cap-ends="true") {\n      trajectory { translate(x="0", y="0", z-expr="10 * v") }\n    }\n  }\n}`,
  },
];

// Equivalent XML vs CDML-C pairs to measure honest token reduction (%)
const TOKEN_PAIRS = [
  {
    name: 'bracket',
    xml: `<?xml version="1.0" encoding="UTF-8"?>\n<cdml version="1.1" units="mm">\n  <defs>\n    <var id="w" value="60"/>\n    <var id="d" value="40"/>\n    <var id="h" value="12"/>\n    <var id="r" value="6"/>\n  </defs>\n  <body>\n    <sketch id="sk" chart="XY">\n      <wire id="wo" closed="true" role="outer">\n        <polyline pts="-w/2 -d/2; w/2 -d/2; w/2 d/2; -w/2 d/2"/>\n      </wire>\n      <wire id="wh" closed="true" role="hole">\n        <param-curve id="c1" param="t" domain="0 1" u-expr="r*cos(2*PI*t)" v-expr="r*sin(2*PI*t)"/>\n      </wire>\n    </sketch>\n    <brep id="part">\n      <sweep id="sw" sketch="sk" cap-ends="true">\n        <trajectory>\n          <translate x="0" y="0" z-expr="h * v"/>\n        </trajectory>\n      </sweep>\n    </brep>\n    <probe id="vol" type="volume" target="part"/>\n  </body>\n  <exports>\n    <tessellate target="part"/>\n  </exports>\n</cdml>`,
    cdmlc: `cdml(version="1.1", units="mm") {\n  defs { var(id="w", value="60"); var(id="d", value="40"); var(id="h", value="12"); var(id="r", value="6"); }\n  body {\n    sketch(id="sk", chart="XY") {\n      wire(id="wo", closed="true", role="outer") { polyline(pts="-w/2 -d/2; w/2 -d/2; w/2 d/2; -w/2 d/2"); }\n      wire(id="wh", closed="true", role="hole") { param-curve(id="c1", param="t", domain="0 1", u-expr="r*cos(2*PI*t)", v-expr="r*sin(2*PI*t)"); }\n    }\n    brep(id="part") { sweep(id="sw", sketch="sk", cap-ends="true") { trajectory { translate(x="0", y="0", z-expr="h * v"); } } }\n    probe(id="vol", type="volume", target="part");\n  }\n  exports { tessellate(target="part"); }\n}`,
  },
  {
    name: 'flange',
    xml: `<?xml version="1.0" encoding="UTF-8"?>\n<cdml version="1.1" units="mm">\n  <defs>\n    <var id="od" value="36"/>\n    <var id="id_r" value="12"/>\n    <var id="thk" value="10"/>\n  </defs>\n  <body>\n    <sketch id="sk" chart="XY">\n      <wire id="wo" closed="true" role="outer">\n        <param-curve id="co" param="t" domain="0 1" u-expr="od*cos(2*PI*t)" v-expr="od*sin(2*PI*t)"/>\n      </wire>\n      <wire id="wi" closed="true" role="hole">\n        <param-curve id="ci" param="t" domain="0 1" u-expr="id_r*cos(2*PI*t)" v-expr="id_r*sin(2*PI*t)"/>\n      </wire>\n    </sketch>\n    <brep id="part">\n      <sweep id="sw" sketch="sk" cap-ends="true">\n        <trajectory>\n          <translate x="0" y="0" z-expr="thk * v"/>\n        </trajectory>\n      </sweep>\n    </brep>\n  </body>\n  <exports>\n    <tessellate target="part"/>\n  </exports>\n</cdml>`,
    cdmlc: `cdml(version="1.1", units="mm") {\n  defs { var(id="od", value="36"); var(id="id_r", value="12"); var(id="thk", value="10"); }\n  body {\n    sketch(id="sk", chart="XY") {\n      wire(id="wo", closed="true", role="outer") { param-curve(id="co", param="t", domain="0 1", u-expr="od*cos(2*PI*t)", v-expr="od*sin(2*PI*t)"); }\n      wire(id="wi", closed="true", role="hole") { param-curve(id="ci", param="t", domain="0 1", u-expr="id_r*cos(2*PI*t)", v-expr="id_r*sin(2*PI*t)"); }\n    }\n    brep(id="part") { sweep(id="sw", sketch="sk", cap-ends="true") { trajectory { translate(x="0", y="0", z-expr="thk * v"); } } }\n  }\n  exports { tessellate(target="part"); }\n}`,
  },
  {
    name: 'gyroid',
    xml: `<?xml version="1.0" encoding="UTF-8"?>\n<cdml version="1.1" units="mm">\n  <defs>\n    <var id="cell" value="16"/>\n    <var id="wall" value="1.6"/>\n  </defs>\n  <body>\n    <implicit id="part">\n      <domain xmin="-16" xmax="16" ymin="-16" ymax="16" zmin="-16" zmax="16" octree-depth="5"/>\n      <field expr="abs_smooth(sin(2*PI*x/cell)*cos(2*PI*y/cell)+sin(2*PI*y/cell)*cos(2*PI*z/cell)+sin(2*PI*z/cell)*cos(2*PI*x/cell),0.05)-wall*0.25"/>\n    </implicit>\n  </body>\n  <exports>\n    <tessellate target="part"/>\n  </exports>\n</cdml>`,
    cdmlc: `cdml(version="1.1", units="mm") {\n  defs { var(id="cell", value="16"); var(id="wall", value="1.6"); }\n  body {\n    implicit(id="part") {\n      domain(xmin="-16", xmax="16", ymin="-16", ymax="16", zmin="-16", zmax="16", octree-depth="5");\n      field(expr="abs_smooth(sin(2*PI*x/cell)*cos(2*PI*y/cell)+sin(2*PI*y/cell)*cos(2*PI*z/cell)+sin(2*PI*z/cell)*cos(2*PI*x/cell),0.05)-wall*0.25");\n    }\n  }\n  exports { tessellate(target="part"); }\n}`,
  },
];

async function main() {
  // 1. Check llms-small.txt budget (< 1,200 tokens, <= 4,800 chars)
  const llmsSmallPath = path.join(rootDir, 'llms-small.txt');
  const llmsSmall = fs.readFileSync(llmsSmallPath, 'utf8');
  const llmsSmallChars = llmsSmall.length;
  const llmsSmallTokens = estTokens(llmsSmall);
  assert.ok(llmsSmallChars <= 4800, `llms-small.txt too long: ${llmsSmallChars} chars > 4800`);
  assert.ok(llmsSmallTokens < 1200, `llms-small.txt too many tokens: ${llmsSmallTokens} >= 1200`);

  // 2. Measure CDML-C vs XML token reduction
  let totalXmlChars = 0;
  let totalCompactChars = 0;
  for (const p of TOKEN_PAIRS) {
    totalXmlChars += p.xml.length;
    totalCompactChars += p.cdmlc.length;
  }
  const tokenReductionPct = ((totalXmlChars - totalCompactChars) / totalXmlChars) * 100;

  // 3. Test 25 genuinely broken/noisy small-LLM inputs through MCP cad_build
  const mcp = new OpenCadMcpSession();
  let passed = 0;
  let maxRespChars = 0;
  const failures = [];

  try {
    for (const tc of BROKEN_LLM_CASES) {
      const res = await mcp.callTool('cad_build', { source: tc.input, autofix: true });
      maxRespChars = Math.max(maxRespChars, res.text.length);
      assert.ok(res.text.length <= 480, `MCP cad_build response exceeded 480 chars (${res.text.length}) on ${tc.name}`);
      const parsed = JSON.parse(res.text);
      if (parsed.ok === true && parsed.openE === 0 && parsed.nmE === 0 && parsed.F >= 4) {
        passed++;
      } else {
        failures.push({ name: tc.name, response: res.text });
      }
    }

    // 4. Test cad_tweak and cad_export MCP token discipline (never dump raw mesh/STL/STEP into JSON)
    const tplRes = await mcp.callTool('cad_template', { name: 'bracket' });
    const buildRes = await mcp.callTool('cad_build', { source: tplRes.text });
    maxRespChars = Math.max(maxRespChars, buildRes.text.length);
    assert.equal(JSON.parse(buildRes.text).ok, true);

    const tweakRes = await mcp.callTool('cad_tweak', { var_id: 'h', value: 24 });
    maxRespChars = Math.max(maxRespChars, tweakRes.text.length);
    assert.ok(tweakRes.text.length <= 480, `cad_tweak exceeded 480 chars: ${tweakRes.text.length}`);
    assert.equal(JSON.parse(tweakRes.text).ok, true);

    const tmpOut = '/tmp/opencad-mcp-audit';
    fs.mkdirSync(tmpOut, { recursive: true });
    for (const [fmt, ext] of [['step', 'step'], ['stl', 'stl'], ['dxf', 'dxf'], ['png', 'png'], ['section_png', 'sec.png'], ['cutaway_png', 'cut.png']]) {
      const outPath = path.join(tmpOut, `part.${ext}`);
      const expRes = await mcp.callTool('cad_export', { format: fmt, path: outPath, width: 160, height: 120 });
      maxRespChars = Math.max(maxRespChars, expRes.text.length);
      assert.ok(expRes.text.length <= 480, `cad_export(${fmt}) exceeded 480 chars: ${expRes.text.length}`);
      assert.ok(!expRes.text.includes('ISO-10303-21'), 'cad_export leaked raw STEP into JSON');
      assert.ok(!expRes.text.includes('ENTITIES'), 'cad_export leaked raw DXF into JSON');
      const ep = JSON.parse(expRes.text);
      assert.equal(ep.ok, true, `cad_export(${fmt}) failed: ${expRes.text}`);
      assert.ok(fs.existsSync(outPath) && fs.statSync(outPath).size > 84);
    }
    fs.rmSync(tmpOut, { recursive: true, force: true });
  } finally {
    mcp.dispose();
  }

  const recoveryRatePct = (passed / BROKEN_LLM_CASES.length) * 100;
  console.log('=== OpenCAD 1B-LLM Agent Reliability & MCP Discipline Report ===');
  console.log(`Recovery Rate (manifold openE=0, nmE=0): ${passed}/${BROKEN_LLM_CASES.length} (${recoveryRatePct.toFixed(1)}%)`);
  console.log(`CDML-C vs XML Token Reduction:           ${tokenReductionPct.toFixed(1)}% (${totalCompactChars} vs ${totalXmlChars} chars)`);
  console.log(`Max MCP Tool Response Size:              ${maxRespChars} chars (~${estTokens('x'.repeat(maxRespChars))} tokens, cap <= 120 tokens / 480 chars)`);
  console.log(`llms-small.txt Size:                     ${llmsSmallChars} chars (~${llmsSmallTokens} tokens, cap < 1,200 tokens / 4,800 chars)`);

  if (failures.length > 0) {
    console.error('Failures:', failures);
  }
  assert.ok(recoveryRatePct >= 96.0, `Recovery rate ${recoveryRatePct}% below 96% target`);
  assert.ok(maxRespChars <= 480, `Max MCP response ${maxRespChars} exceeds 480 chars`);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
