#!/usr/bin/env node
/**
 * @file cli.ts
 * Canonical OpenCAD WASM CLI (`@open-cad/core/cli`) powered by the stateful `OpenCad` session.
 */
import { OpenCad } from './session.js';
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
        exportSectionPng: false,
        exportCutawayPng: false,
    };
    let i = 0;
    while (i < args.length) {
        const arg = args[i];
        if (arg === 'build') {
            result.command = 'build';
            if (args[i + 1] && !args[i + 1].startsWith('-'))
                result.file = args[++i];
        }
        else if (arg === 'template') {
            result.command = 'template';
            if (args[i + 1] && !args[i + 1].startsWith('-'))
                result.templateName = args[++i];
        }
        else if (arg === 'info') {
            result.command = 'info';
        }
        else if (arg === '--config' && args[i + 1]) {
            result.configPath = args[++i];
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
        else if (arg === '--section-png') {
            result.exportSectionPng = true;
        }
        else if (arg === '--cutaway-png') {
            result.exportCutawayPng = true;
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
export const STARTER_TEMPLATES = {
    bracket: `<?xml version="1.0" encoding="UTF-8"?>
<cdml version="1.1" units="mm">
  <defs>
    <var id="w" value="80.0"/>
    <var id="d" value="50.0"/>
    <var id="h" value="20.0"/>
  </defs>
  <body>
    <sketch id="sk_base" chart="XY">
      <wire id="w_outer" closed="true" role="outer">
        <polyline pts="0 0; w 0; w d; 0 d"/>
      </wire>
    </sketch>
    <brep id="solid_bracket">
      <sweep id="sw_base" sketch="sk_base" cap-ends="true">
        <trajectory><translate x="0" y="0" z-expr="h * v"/></trajectory>
      </sweep>
    </brep>
    <probe id="vol_bracket" type="volume" target="solid_bracket"/>
  </body>
  <exports>
    <tessellate target="solid_bracket" chord-tol="0.02" angle-tol="0.05"/>
  </exports>
</cdml>
`,
    enclosure: `<?xml version="1.0" encoding="UTF-8"?>
<cdml version="1.1" units="mm">
  <defs>
    <var id="w" value="100.0"/>
    <var id="d" value="60.0"/>
    <var id="h" value="30.0"/>
    <var id="wall" value="2.5"/>
  </defs>
  <body>
    <sketch id="sk_outer" chart="XY">
      <wire id="w_out" closed="true" role="outer">
        <polyline pts="0 0; w 0; w d; 0 d"/>
      </wire>
      <wire id="w_in" closed="true" role="hole">
        <polyline pts="wall wall; w-wall wall; w-wall d-wall; wall d-wall"/>
      </wire>
    </sketch>
    <brep id="solid_enclosure">
      <sweep id="sw_enc" sketch="sk_outer" cap-ends="true">
        <trajectory><translate x="0" y="0" z-expr="h * v"/></trajectory>
      </sweep>
    </brep>
  </body>
  <exports>
    <tessellate target="solid_enclosure"/>
  </exports>
</cdml>
`,
    gyroid: `<?xml version="1.0" encoding="UTF-8"?>
<cdml version="1.1" units="mm">
  <defs>
    <var id="cell_sz" value="16.0"/>
    <var id="wall_t" value="1.6"/>
  </defs>
  <body>
    <implicit id="solid_gyroid_block">
      <domain xmin="-16" xmax="16" ymin="-16" ymax="16" zmin="-16" zmax="16" octree-depth="5"/>
      <field expr="abs_smooth(sin(2*PI*x/cell_sz)*cos(2*PI*y/cell_sz) + sin(2*PI*y/cell_sz)*cos(2*PI*z/cell_sz) + sin(2*PI*z/cell_sz)*cos(2*PI*x/cell_sz), 0.05) - wall_t * 0.25"/>
    </implicit>
  </body>
  <exports>
    <tessellate target="solid_gyroid_block"/>
  </exports>
</cdml>
`,
};
function printHelp() {
    console.log(`
OpenCAD WASM CLI (@open-cad/core/cli) — Stateful Zero-Re-Eval Runner
====================================================================
Usage:
  opencad-wasm build <model.cdml|model.cdmlc> [options]
  opencad-wasm template <bracket|enclosure|gyroid> [--out-dir ./models]
  opencad-wasm info

Options:
  --config <path.json>  Apply runtime kernel config JSON overrides
  --step                Export ISO-10303-21 STEP AP214
  --stl                 Export watertight binary STL
  --dxf                 Export HLR 4-layer DXF
  --svg                 Export HLR 2D SVG
  --png                 Export headless a3drlib PNG render
  --section-png         Export 2D ANSI31 section PNG
  --cutaway-png         Export 3D cutaway PNG with hatched cut cap
  --all                 Export STEP, STL, DXF, SVG, and PNG
  --out-dir <dir>       Output directory (default: ./dist)
`);
}
export async function runCli(argv) {
    const proc = getNodeProcess();
    const args = parseArgs(argv ?? (proc?.argv ? proc.argv.slice(2) : []));
    const fs = await loadNodeBuiltin('node:fs');
    const path = await loadNodeBuiltin('node:path');
    if (!args.command || args.command === 'help') {
        printHelp();
        return;
    }
    if (args.command === 'info') {
        console.log('OpenCAD Stateful WASM SDK CLI (@open-cad/core/cli)');
        console.log('Engine: Pure-Zig B-Rep + Implicit SDF + a3drlib (Zero JS Fallbacks)');
        return;
    }
    if (args.command === 'template') {
        const name = args.templateName ?? 'bracket';
        const tpl = STARTER_TEMPLATES[name];
        if (!tpl) {
            throw new Error(`Unknown template '${name}'. Available: ${Object.keys(STARTER_TEMPLATES).join(', ')}`);
        }
        fs.mkdirSync(args.outDir, { recursive: true });
        const outPath = path.join(args.outDir, `${name}.cdml`);
        fs.writeFileSync(outPath, tpl, 'utf8');
        console.log(`Created starter CDML template: ${outPath}`);
        return;
    }
    if (args.command === 'build') {
        if (!args.file)
            throw new Error('Missing input file path for `build` command');
        const source = fs.readFileSync(args.file, 'utf8');
        const kernelCfg = args.configPath ? JSON.parse(fs.readFileSync(args.configPath, 'utf8')) : undefined;
        const baseName = path.basename(args.file).replace(/\.(cdml|cdmlc|xml)$/i, '');
        fs.mkdirSync(args.outDir, { recursive: true });
        const cad = await OpenCad.initialize({ kernel: kernelCfg });
        try {
            const model = cad.cdml(source);
            if (model.status !== 0) {
                throw new Error(`CDML evaluation failed (0x${model.status.toString(16)}): ${model.diagnostic.raw}`);
            }
            const anyExplicit = args.exportStep || args.exportStl || args.exportDxf || args.exportSvg || args.exportPng || args.exportSectionPng || args.exportCutawayPng;
            if (args.exportStep || !anyExplicit) {
                const step = model.exports.toStep();
                const p = path.join(args.outDir, `${baseName}.step`);
                fs.writeFileSync(p, step, 'utf8');
                console.log(`  Generated STEP B-Rep (${step.length} B): ${p}`);
            }
            if (args.exportStl || !anyExplicit) {
                const stl = model.exports.toStl({ binary: true });
                const p = path.join(args.outDir, `${baseName}.stl`);
                fs.writeFileSync(p, stl);
                console.log(`  Generated Watertight Binary STL (${stl.length} B): ${p}`);
            }
            if (args.exportDxf || !anyExplicit) {
                const dxf = (await model.exports.toVector({ format: 'dxf', view: 'iso' }));
                const p = path.join(args.outDir, `${baseName}.dxf`);
                fs.writeFileSync(p, dxf, 'utf8');
                console.log(`  Generated HLR DXF (${dxf.length} B): ${p}`);
            }
            if (args.exportSvg || !anyExplicit) {
                const svg = (await model.exports.toVector({ format: 'svg', view: 'iso' }));
                const p = path.join(args.outDir, `${baseName}.svg`);
                fs.writeFileSync(p, svg, 'utf8');
                console.log(`  Generated HLR SVG (${svg.length} B): ${p}`);
            }
            if (args.exportPng || !anyExplicit) {
                const png = model.exports.toImage({ format: 'png', view: 'iso', width: 640, height: 480 });
                const p = path.join(args.outDir, `${baseName}.png`);
                fs.writeFileSync(p, png);
                console.log(`  Generated a3drlib PNG (${png.length} B): ${p}`);
            }
            if (args.exportSectionPng) {
                const sec = model.exports.toSection({ format: 'png', mode: '2d', plane: 'XZ', offset: 0, width: 640, height: 480 });
                const p = path.join(args.outDir, `${baseName}_section.png`);
                fs.writeFileSync(p, sec);
                console.log(`  Generated 2D Section PNG (${sec.length} B): ${p}`);
            }
            if (args.exportCutawayPng) {
                const cut = model.exports.toSection({ format: 'png', mode: 'cutaway3d', plane: 'XZ', offset: 0, width: 640, height: 480 });
                const p = path.join(args.outDir, `${baseName}_cutaway.png`);
                fs.writeFileSync(p, cut);
                console.log(`  Generated 3D Cutaway PNG (${cut.length} B): ${p}`);
            }
            cad.clear();
        }
        finally {
            cad.dispose();
        }
    }
}
const cliProc = getNodeProcess();
const cliArgv1 = cliProc?.argv?.[1] ?? '';
if (import.meta.url === `file://${cliArgv1}` || cliArgv1.endsWith('/cli.js') || cliArgv1.endsWith('\\cli.js')) {
    runCli().catch((err) => {
        console.error(err);
        cliProc?.exit?.(1);
    });
}
//# sourceMappingURL=cli.js.map