#!/usr/bin/env node
/**
 * @file cli.ts
 * Standalone OpenCAD WASM CLI (`opencad-wasm`) backed directly by `cad_kernel.wasm`.
 */
const loadNodeBuiltin = (specifier) => import(specifier);
const getNodeProcess = () => globalThis.process;
function parseArgs(args) {
    const result = {
        outDir: './dist',
        exportStep: false,
        exportStl: false,
        exportDxf: false,
        exportSvg: false,
        exportPng: false,
    };
    let i = 0;
    while (i < args.length) {
        const arg = args[i];
        if (arg === 'build') {
            result.command = 'build';
            if (args[i + 1] && !args[i + 1].startsWith('-')) {
                result.file = args[++i];
            }
        }
        else if (arg === 'template') {
            result.command = 'template';
            if (args[i + 1] && !args[i + 1].startsWith('-')) {
                result.templateName = args[++i];
            }
        }
        else if (arg === 'info') {
            result.command = 'info';
        }
        else if (arg === '--step') {
            result.exportStep = true;
        }
        else if (arg === '--stl') {
            result.exportStl = true;
        }
        else if (arg === '--dxf') {
            result.exportDxf = true;
        }
        else if (arg === '--svg') {
            result.exportSvg = true;
        }
        else if (arg === '--png') {
            result.exportPng = true;
        }
        else if (arg === '--all') {
            result.exportStep = true;
            result.exportStl = true;
            result.exportDxf = true;
            result.exportSvg = true;
            result.exportPng = true;
        }
        else if (arg === '--out-dir' && args[i + 1]) {
            result.outDir = args[++i];
        }
        else if (arg === '-h' || arg === '--help') {
            result.command = 'help';
        }
        i++;
    }
    return result;
}
const TEMPLATE_CDML = {
    bracket: `<?xml version="1.0" encoding="UTF-8"?>
<cdml version="1.0" units="mm">
  <defs>
    <var id="w" value="80.0"/>
    <var id="d" value="50.0"/>
    <var id="h" value="20.0"/>
  </defs>
  <body>
    <chart id="c_xy">
      <vars>
        <vec3 id="p0" x="0" y="0" z="0" fixed="true"/>
        <vec3 id="e1" x="1" y="0" z="0" fixed="true"/>
        <vec3 id="e2" x="0" y="1" z="0" fixed="true"/>
      </vars>
    </chart>
    <sketch id="sk_base" chart="c_xy">
      <vars>
        <point2d id="q0" u="0" v="0" fixed="true"/>
        <point2d id="q1" u="ref(w)" v="0" fixed="true"/>
        <point2d id="q2" u="ref(w)" v="ref(d)" fixed="true"/>
        <point2d id="q3" u="0" v="ref(d)" fixed="true"/>
      </vars>
      <wire id="w_outer" closed="true" role="outer">
        <line p0="q0" p1="q1"/><line p0="q1" p1="q2"/><line p0="q2" p1="q3"/><line p0="q3" p1="q0"/>
      </wire>
    </sketch>
    <brep id="solid_bracket">
      <sweep id="sw_base" sketch="sk_base" cap-ends="true">
        <trajectory><translate x="0" y="0" z-expr="ref(h) * v"/></trajectory>
      </sweep>
    </brep>
    <probe id="vol_bracket" type="volume" target="solid_bracket"/>
  </body>
  <exports>
    <tessellate target="solid_bracket" chord-tol="0.02" angle-tol="0.05"/>
    <step target="solid_bracket" schema="AP214"/>
  </exports>
</cdml>
`,
    enclosure: `<?xml version="1.0" encoding="UTF-8"?>
<cdml version="1.0" units="mm">
  <defs>
    <var id="w" value="100.0"/>
    <var id="d" value="60.0"/>
    <var id="h" value="30.0"/>
    <var id="wall" value="2.5"/>
  </defs>
  <body>
    <chart id="c_xy">
      <vars>
        <vec3 id="p0" x="0" y="0" z="0" fixed="true"/>
        <vec3 id="e1" x="1" y="0" z="0" fixed="true"/>
        <vec3 id="e2" x="0" y="1" z="0" fixed="true"/>
      </vars>
    </chart>
    <sketch id="sk_outer" chart="c_xy">
      <vars>
        <point2d id="q0" u="0" v="0" fixed="true"/>
        <point2d id="q1" u="ref(w)" v="0" fixed="true"/>
        <point2d id="q2" u="ref(w)" v="ref(d)" fixed="true"/>
        <point2d id="q3" u="0" v="ref(d)" fixed="true"/>
      </vars>
      <wire id="w_outer" closed="true" role="outer">
        <line p0="q0" p1="q1"/><line p0="q1" p1="q2"/><line p0="q2" p1="q3"/><line p0="q3" p1="q0"/>
      </wire>
    </sketch>
    <sketch id="sk_inner" chart="c_xy">
      <vars>
        <point2d id="i0" u="ref(wall)" v="ref(wall)" fixed="true"/>
        <point2d id="i1" u="ref(w) - ref(wall)" v="ref(wall)" fixed="true"/>
        <point2d id="i2" u="ref(w) - ref(wall)" v="ref(d) - ref(wall)" fixed="true"/>
        <point2d id="i3" u="ref(wall)" v="ref(d) - ref(wall)" fixed="true"/>
      </vars>
      <wire id="w_inner" closed="true" role="outer">
        <line p0="i0" p1="i1"/><line p0="i1" p1="i2"/><line p0="i2" p1="i3"/><line p0="i3" p1="i0"/>
      </wire>
    </sketch>
    <brep id="solid_outer"><sweep id="sw_out" sketch="sk_outer" cap-ends="true"><trajectory><translate x="0" y="0" z-expr="ref(h) * v"/></trajectory></sweep></brep>
    <brep id="solid_pocket"><sweep id="sw_in" sketch="sk_inner" cap-ends="true"><trajectory><translate x="0" y="0" z-expr="(ref(h) - ref(wall)) * v + ref(wall)"/></trajectory></sweep></brep>
    <csg id="solid_enclosure">
      <boolean id="op_enclosure" op="subtract" left="solid_outer" right="solid_pocket"/>
    </csg>
  </body>
  <exports>
    <tessellate target="solid_enclosure" chord-tol="0.02" angle-tol="0.05"/>
    <step target="solid_enclosure" schema="AP214"/>
  </exports>
</cdml>
`,
    flexure: `<?xml version="1.0" encoding="UTF-8"?>
<cdml version="1.0" units="mm">
  <body>
    <chart id="c_xy">
      <vars>
        <vec3 id="p0" x="0" y="0" z="0" fixed="true"/>
        <vec3 id="e1" x="1" y="0" z="0" fixed="true"/>
        <vec3 id="e2" x="0" y="1" z="0" fixed="true"/>
      </vars>
    </chart>
    <sketch id="sk_stage" chart="c_xy">
      <vars>
        <point2d id="p0" u="-30" v="-30" fixed="true"/>
        <point2d id="p1" u="30" v="-30" fixed="true"/>
        <point2d id="p2" u="30" v="30" fixed="true"/>
        <point2d id="p3" u="-30" v="30" fixed="true"/>
      </vars>
      <wire id="w_outer" closed="true" role="outer">
        <line p0="p0" p1="p1"/><line p0="p1" p1="p2"/><line p0="p2" p1="p3"/><line p0="p3" p1="p0"/>
      </wire>
    </sketch>
    <brep id="solid_flexure"><sweep id="sw_stage" sketch="sk_stage" cap-ends="true"><trajectory><translate x="0" y="0" z-expr="10 * v"/></trajectory></sweep></brep>
  </body>
  <exports>
    <tessellate target="solid_flexure" chord-tol="0.02" angle-tol="0.05"/>
    <step target="solid_flexure" schema="AP214"/>
  </exports>
</cdml>
`,
    gyroid: `<?xml version="1.0" encoding="UTF-8"?>
<cdml version="1.0" units="mm">
  <body>
    <chart id="c_xy">
      <vars>
        <vec3 id="p0" x="0" y="0" z="0" fixed="true"/>
        <vec3 id="e1" x="1" y="0" z="0" fixed="true"/>
        <vec3 id="e2" x="0" y="1" z="0" fixed="true"/>
      </vars>
    </chart>
    <sketch id="sk_blk" chart="c_xy">
      <vars>
        <point2d id="p0" u="-15" v="-15" fixed="true"/>
        <point2d id="p1" u="15" v="-15" fixed="true"/>
        <point2d id="p2" u="15" v="15" fixed="true"/>
        <point2d id="p3" u="-15" v="15" fixed="true"/>
      </vars>
      <wire id="w_outer" closed="true" role="outer">
        <line p0="p0" p1="p1"/><line p0="p1" p1="p2"/><line p0="p2" p1="p3"/><line p0="p3" p1="p0"/>
      </wire>
    </sketch>
    <brep id="solid_box"><sweep id="sw_blk" sketch="sk_blk" cap-ends="true"><trajectory><translate x="0" y="0" z-expr="30 * v - 15"/></trajectory></sweep></brep>
    <implicit id="imp_gyroid">
      <domain xmin="-16" xmax="16" ymin="-16" ymax="16" zmin="-16" zmax="16" octree-depth="5"/>
      <field expr="abs_smooth(sin(0.35*x)*cos(0.35*y) + sin(0.35*y)*cos(0.35*z) + sin(0.35*z)*cos(0.35*x), 1e-4) - 0.35"/>
    </implicit>
    <csg id="solid_gyroid">
      <boolean id="op_gyroid" op="intersect" left="solid_box" right="imp_gyroid"/>
    </csg>
  </body>
  <exports>
    <tessellate target="solid_gyroid" chord-tol="0.05" angle-tol="0.1"/>
    <step target="solid_gyroid" schema="AP214"/>
  </exports>
</cdml>
`,
};
function findWasmPath(fs, path, url) {
    const selfDir = path.dirname(url.fileURLToPath(import.meta.url));
    const pkgRoot = path.resolve(selfDir, '..');
    const repoRoot = path.resolve(pkgRoot, '..', '..');
    const candidates = [
        path.join(pkgRoot, 'cad_kernel.wasm'),
        path.join(pkgRoot, 'cad_core.wasm'),
        path.join(repoRoot, 'kernel-zig', 'zig-out', 'bin', 'cad_kernel.wasm'),
        path.join(repoRoot, 'web-app', 'public', 'cad_kernel.wasm'),
    ];
    const found = candidates.find((p) => fs.existsSync(p));
    if (!found) {
        throw new Error(`OpenCAD WASM binary not found in: ${candidates.join(', ')}`);
    }
    return found;
}
async function loadKernelWasm(fs, path, url) {
    const wasmBytes = fs.readFileSync(findWasmPath(fs, path, url));
    const mod = await WebAssembly.compile(wasmBytes);
    const sharedMem = new WebAssembly.Memory({ initial: 128, maximum: 4096, shared: true });
    const makeImports = (memory) => ({
        env: { memory },
        opencad: {
            field_alloc: () => 0,
            field_eval_scalar: () => 0.0,
            field_eval_vec3: () => { },
            cmd_write: () => { },
        },
    });
    try {
        const instance = await WebAssembly.instantiate(mod, makeImports(sharedMem));
        return { api: instance.exports, memory: sharedMem };
    }
    catch {
        const unshared = new WebAssembly.Memory({ initial: 128, maximum: 4096, shared: false });
        const instance = await WebAssembly.instantiate(mod, makeImports(unshared));
        return { api: instance.exports, memory: unshared };
    }
}
export function printHelp() {
    console.log(`
OpenCAD WASM CLI (opencad-wasm) - Headless CDML & WASM CAD Pipeline

Usage:
  opencad-wasm build <model.cdml|bracket|enclosure|flexure|gyroid> [options]
  opencad-wasm template <bracket|enclosure|flexure|gyroid>
  opencad-wasm info

Options:
  --step          Export ISO-10303-21 STEP AP214 via cad_kernel.wasm
  --stl           Export Watertight Binary STL via cad_kernel.wasm
  --dxf           Export HLR 2D Engineering Drawing DXF via cad_kernel.wasm
  --svg           Export HLR 2D Vector SVG via cad_kernel.wasm
  --png           Export headless a3drlib PNG render via cad_kernel.wasm
  --all           Export STEP, STL, DXF, SVG, and PNG
  --out-dir <dir> Output directory (default: ./dist)
  -h, --help      Show this help message
`);
}
export async function runCli(argv = (getNodeProcess()?.argv ?? []).slice(2)) {
    const args = parseArgs(argv);
    if (!args.command || args.command === 'help') {
        printHelp();
        return;
    }
    const [fs, path, url] = await Promise.all([
        loadNodeBuiltin('node:fs'),
        loadNodeBuiltin('node:path'),
        loadNodeBuiltin('node:url'),
    ]);
    const proc = getNodeProcess();
    if (args.command === 'info') {
        const wasmPath = findWasmPath(fs, path, url);
        console.log(`OpenCAD Standalone Kernel SDK (WASM)
Version: 0.2.0
Kernel ABI: abi/cad_kernel.h
WASM Engine: wasm32-freestanding Zig 0.17 (${path.basename(wasmPath)})
Supported Workbenches:
  - Design (B-Rep, Sketch, STEP AP214)
  - Sheet Metal (DIN 6935, K-Factor, Unfold)
  - Assembly (3D Kinematic Mates, InstancedMesh)
  - Simulation & Flexures (Tet10 FEA, FACT Matrix)
  - Implicit (TPMS Minimal Surfaces, Dual Contouring, Keeter Mixed-Precision Pipeline)
  - Manufacturing (a3drlib HLR 2D Drawings, 3MF Packing, CNC CAM)`);
        return;
    }
    if (args.command === 'template') {
        const tName = (args.templateName || 'bracket').toLowerCase();
        const xml = TEMPLATE_CDML[tName] || TEMPLATE_CDML.bracket;
        console.log(xml);
        return;
    }
    if (args.command === 'build') {
        const target = args.file || 'bracket';
        let xmlStr;
        let baseName;
        if (TEMPLATE_CDML[target.toLowerCase()]) {
            baseName = target.toLowerCase();
            xmlStr = TEMPLATE_CDML[baseName];
        }
        else if (fs.existsSync(target)) {
            baseName = path.basename(target).replace(/\.(cdml|cdmlc|xml)$/i, '');
            xmlStr = fs.readFileSync(target, 'utf8');
        }
        else {
            throw new Error(`Input CDML file or starter template not found: ${target}`);
        }
        const outDir = path.resolve(proc?.cwd?.() ?? '.', args.outDir);
        fs.mkdirSync(outDir, { recursive: true });
        const { api, memory } = await loadKernelWasm(fs, path, url);
        api.kernel_init();
        const enc = new TextEncoder();
        const dec = new TextDecoder();
        const docBytes = enc.encode(xmlStr);
        const docPtr = 0x300000;
        new Uint8Array(memory.buffer, docPtr, docBytes.length).set(docBytes);
        const status = Number(api.cdml_eval_document(docPtr, docBytes.length));
        if (status !== 0) {
            const diagPtr = Number(api.get_string_ptr());
            const diagLen = Number(api.get_string_len());
            const diag = diagPtr && diagLen > 0 ? dec.decode(new Uint8Array(memory.buffer, diagPtr, diagLen).slice()) : '';
            throw new Error(`CDML evaluation failed (status=0x${status.toString(16)}): ${diag}`);
        }
        const ctrlView = new DataView(memory.buffer, 0x0F0000, 128);
        const solidLo = ctrlView.getUint32(0x00, true);
        const solidHi = ctrlView.getUint32(0x1C, true);
        const fullHandle = solidLo !== 0
            ? (BigInt(solidHi) << 32n) | BigInt(solidLo)
            : (typeof api.cdml_get_active_solid === 'function' ? BigInt(api.cdml_get_active_solid()) : 0n);
        const exportAll = !args.exportStep && !args.exportStl && !args.exportDxf && !args.exportSvg && !args.exportPng;
        const doStep = args.exportStep || exportAll;
        const doStl = args.exportStl || exportAll;
        const doDxf = args.exportDxf || exportAll;
        const doSvg = args.exportSvg || exportAll;
        const doPng = args.exportPng || exportAll;
        if (doStep) {
            if (Number(api.get_step_len()) === 0)
                api.solid_export_step(fullHandle);
            const ptr = Number(api.get_step_ptr());
            const len = Number(api.get_step_len());
            if (!ptr || len <= 0)
                throw new Error('WASM STEP export produced empty buffer');
            const stepBytes = new Uint8Array(memory.buffer, ptr, len).slice();
            const stepPath = path.join(outDir, `${baseName}.step`);
            fs.writeFileSync(stepPath, stepBytes);
            console.log(`  Generated STEP B-Rep (${len} B): ${stepPath}`);
        }
        if (doStl) {
            if (Number(api.get_stl_len()) === 0)
                api.solid_export_stl(fullHandle, 1);
            const ptr = Number(api.get_stl_ptr());
            const len = Number(api.get_stl_len());
            if (!ptr || len <= 84)
                throw new Error('WASM STL export produced empty buffer');
            const stlBytes = new Uint8Array(memory.buffer, ptr, len).slice();
            const stlPath = path.join(outDir, `${baseName}.stl`);
            fs.writeFileSync(stlPath, stlBytes);
            console.log(`  Generated Watertight Binary STL (${len} B): ${stlPath}`);
        }
        if (doDxf) {
            const rSt = Number(api.hlr_project_active_dxf(3, 0x1F, 0));
            if (rSt !== 0)
                throw new Error(`WASM HLR DXF export failed (${rSt})`);
            const ptr = Number(api.get_hlr_ptr());
            const len = Number(api.get_hlr_len());
            const dxfBytes = new Uint8Array(memory.buffer, ptr, len).slice();
            const dxfPath = path.join(outDir, `${baseName}.dxf`);
            fs.writeFileSync(dxfPath, dxfBytes);
            console.log(`  Generated HLR DXF (${len} B): ${dxfPath}`);
        }
        if (doSvg) {
            const rSt = Number(api.hlr_project_active_svg(3, 0x1F, 0));
            if (rSt !== 0)
                throw new Error(`WASM HLR SVG export failed (${rSt})`);
            const ptr = Number(api.get_hlr_ptr());
            const len = Number(api.get_hlr_len());
            const svgBytes = new Uint8Array(memory.buffer, ptr, len).slice();
            const svgPath = path.join(outDir, `${baseName}.svg`);
            fs.writeFileSync(svgPath, svgBytes);
            console.log(`  Generated HLR SVG (${len} B): ${svgPath}`);
        }
        if (doPng) {
            const rSt = Number(api.hlr_render_active_image(3, 640, 480, 2, 0x1F, 0x06));
            if (rSt !== 0)
                throw new Error(`WASM a3drlib PNG render failed (${rSt})`);
            const ptr = Number(api.get_render_ptr());
            const len = Number(api.get_render_len());
            const pngBytes = new Uint8Array(memory.buffer, ptr, len).slice();
            const pngPath = path.join(outDir, `${baseName}.png`);
            fs.writeFileSync(pngPath, pngBytes);
            console.log(`  Generated a3drlib PNG (${len} B): ${pngPath}`);
        }
    }
}
const cliProc = getNodeProcess();
const cliArgv1 = cliProc?.argv?.[1] ?? '';
if (import.meta.url === `file://${cliArgv1}` || cliArgv1.endsWith('cli.js') || cliArgv1.endsWith('cli.ts')) {
    runCli().catch((err) => {
        console.error(err);
        cliProc?.exit?.(1);
    });
}
//# sourceMappingURL=cli.js.map