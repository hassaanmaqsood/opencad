# Getting Started on Every Platform

OpenCAD runs from a single ~930 KB WebAssembly kernel (`cad_kernel.wasm`) with zero server dependencies. Pick the workflow that fits your environment.

## 1. Browser Studio (Zero Install)

The fastest way to learn CDML v1.0 is the live browser Studio:

- **Live Studio:** <a href="/opencad/studio/" target="_self">Launch OpenCAD Studio ↗</a>
- **Load any example directly:** Pass `?cdml=/opencad/examples/<domain>/<file>.cdml` to the Studio URL, e.g. <a href="/opencad/studio/?cdml=/opencad/examples/fabrication/pipe_flange_fitting.cdml" target="_self">Pipe Flange Fitting ↗</a>.
- **Offline Single-File Studio:** Download `opencad-portable.html` from [GitHub Releases](https://github.com/hassaanmaqsood/opencad/releases) and open it directly in any modern browser—no internet connection or local server required.

## 2. JavaScript & TypeScript (`@open-cad/core`)

### Option A: Zero-Bundler Browser ES Module (CDN)
```html
<script type="module">
  import { cdml } from 'https://cdn.jsdelivr.net/gh/hassaanmaqsood/opencad@dist/opencad.mjs';

  const res = await cdml('mm')
    .var('w', 60, { min: 20, max: 120, unit: 'mm' })
    .var('h', 12, { min: 4, max: 40, unit: 'mm' })
    .chartXY('xy')
    .sketch('sk', { chart: 'xy' })
      .rectWire('outer', { width: 'ref(w)', height: 'ref(w)', role: 'outer' })
    .brep('plate')
      .sweepExtrude('ext', { sketch: 'sk', zExpr: 'ref(h) * v', capEnds: true })
    .probe('vol', { type: 'volume', target: 'plate' })
    .exportStep('plate', { schema: 'AP214' })
    .evaluate();

  console.log('Volume (mm^3):', res.probe('vol'));
</script>
```

### Option B: Node.js / Vite / TypeScript via npm
```bash
npm install github:hassaanmaqsood/opencad#dist
```

Then import `{ cdml, Part, OpenCadKernel }` from `@open-cad/core`. See the [Polyglot API Reference](/reference/polyglot-api) for the full TypeScript API.

## 3. Embed in Any Web Page or Docs Site

### Iframe Embed
Point an `<iframe>` at `/opencad/studio/` with `?embed=true`:

```html
<iframe
  src="https://hassaanmaqsood.github.io/opencad/studio/?embed=true&cdml=/opencad/examples/materials/tpms_metamaterial_core.cdml&gui=true"
  width="100%"
  height="460"
  style="border: 0; border-radius: 10px;"
  loading="lazy"
  title="OpenCAD Interactive Viewer">
</iframe>
```

Key query parameters:
- `embed=true` — hides the code editor for a full-bleed 3D viewport.
- `cdml=...` or `src=...` — URL, relative `/opencad/examples/...` path, or inline XML.
- `gui=true|false` — show or hide the parameter slider panel.
- `vars=a,b`, `probes=vol`, `exports=step,stl` — filter which controls appear.

### Web Component (`<opencad-viewer>`)
```html
<script type="module" src="https://cdn.jsdelivr.net/gh/hassaanmaqsood/opencad@dist/opencad-element.mjs"></script>

<opencad-viewer
  src="https://raw.githubusercontent.com/hassaanmaqsood/opencad/main/examples/fabrication/drill_alignment_jig.cdml"
  data-gui="true"
  style="width: 100%; height: 480px; display: block;">
</opencad-viewer>
```

## 4. Python (`wasmtime`)

Evaluate CDML documents, sweep parameters, and export STEP/STL headlessly in Python:

```bash
pip install wasmtime
# Install the OpenCAD Python bindings from the repository:
pip install ./bindings/python
```

```python
import opencad as cad

doc = (
    cad.cdml(units="mm")
    .var("r", 15.0, min=5.0, max=40.0, unit="mm")
    .var("h", 25.0, min=5.0, max=80.0, unit="mm")
    .chart_xy("xy")
    .sketch("sk", chart="xy")
    .circle_wire("outer", radius="ref(r)", role="outer")
    .brep("cyl")
    .sweep_extrude("ext", sketch="sk", z_expr="ref(h) * v", cap_ends=True)
    .probe("vol", type="volume", target="cyl")
    .export_step("cyl", schema="AP214")
)
res = doc.evaluate()
print("Volume (mm^3):", res.probe("vol"))
```

## 5. Microcontrollers & Embedded Systems (`opencad-edge` — Experimental)

> **Experimental build:** `opencad-edge` (`packages/edge-sdk`) is an early microcontroller port using single-precision `float` SDFs, zero-buffer streaming primitives, and coarse fixed-grid Surface Nets without `malloc`, CDML parsing, NURBS, or STEP export. APIs may change before `v2.0`.

Run code-first C99/C++17 CAD primitives and Rvachev R-function CSG directly on ESP32, AVR, RISC-V, RP2040, or STM32 via PlatformIO, Arduino, ESP-IDF, or CMake:

```cpp
#include <opencad_edge.hpp>

static oc::Scene scene;
static oc::Solid solid;

void build_part() {
  scene.clear()
       .addBox(oc::v3(0, 0, 0), oc::v3(24, 18, 8), OC_OP_UNION)
       .addCylinder(oc::v3(0, 0, 0), 5.0f, 12.0f, 16, OC_OP_DIFF);
  scene.evaluate(solid);
}
```

See the full [Embedded & Microcontroller Usage Guide](/guide/edge-sdk) for memory profiles (`TINY` / `COMPACT` / `FULL`), AVR `0 B` `.bss` streaming, and hardware caveats.

## 6. Building from Source (Zig Kernel + Studio)

Prerequisites: **Zig 0.14+** and **Node.js 20+**.

```bash
git clone https://github.com/hassaanmaqsood/opencad.git
cd opencad
npm install

# 1. Run Zig unit tests (zero-leak checks) and build cad_kernel.wasm
cd kernel-zig && zig build test && zig build && cd ..

# 2. Start the local Studio dev server
npm --prefix web-app run dev

# 3. Build the unified documentation + Studio bundle (dist-pages/)
npm run build:pages
```

### Tuning Kernel Defaults (`opencad.config.json`)
Edit `opencad.config.json` at the repository root before running `zig build` to tune pre-compile defaults such as `default_octree_depth`, `max_anisotropic_axis_multiplier`, `max_anisotropic_grid_cells`, QEF/sliver cleanup settings, and WASM memory page limits. All values are clamped to compile-time fail-safe ceilings in `kernel-zig/build.zig` and `kernel-zig/src/config.zig`.
