# OpenCAD

> Parametric 3D CAD kernel, CDML v1.0 compiler, and web viewer.
> The kernel compiles from Zig to freestanding WebAssembly. The browser interface uses TypeScript and Three.js.

[![Live Studio](https://img.shields.io/badge/Live_Studio-hassaanmaqsood.github.io%2Fopencad%2Fstudio-0C71E4?style=for-the-badge&logo=googlechrome)](https://hassaanmaqsood.github.io/opencad/studio/)
[![Docs Portal](https://img.shields.io/badge/Docs_Portal-hassaanmaqsood.github.io%2Fopencad-0A50A8?style=for-the-badge)](https://hassaanmaqsood.github.io/opencad/)
[![FEAScript Loop Demo](https://img.shields.io/badge/FEAScript_FEM_Loop-Live_Demo-18181B?style=for-the-badge)](https://hassaanmaqsood.github.io/opencad/feascript-demo.html)
[![License: Apache-2.0](https://img.shields.io/badge/License-Apache_2.0-green.svg)](https://opensource.org/licenses/Apache-2.0)
[![Zig Tests](https://img.shields.io/badge/Zig_Unit_Tests-205%2F205_Passed-brightgreen.svg)](./kernel-zig)
[![Verification Gates](https://img.shields.io/badge/Verification_Gates-All_9_Passed-success.svg)](./scripts/verify_gates.sh)

---

## Stability Notice

OpenCAD is in active development. Core operations pass verification tests, but six areas remain experimental:

1. **Nonlinear Constraint Solver:**
   The solver handles simple orthogonal profiles and convex shapes. Sketches with over-constrained dimensions or near-collinear tangent lines may fail to converge.

2. **CSG Mesh Booleans:**
   Boolean operations succeed on standard volumetric intersections. Coplanar faces and tangent boundary contacts can produce mesh errors.

3. **Edge Fillets:**
   Rolling-ball fillets operate on uniform convex and concave edges. Apex corners and variable-radius sweeps with high curvature may fail.

4. **Helical Threads and `cad_op_thread`:**
   CDML models build threads through revolved ridge profiles or helical `SE(3)` sweeps. Those sweeps scale station density up to `1025` steps and spill large meshes onto the WASM heap above `0x600000`. However, the standalone C-ABI function `cad_op_thread` remains an unimplemented stub until full B-Rep helical boolean cutting is ready.

5. **CDML Schema:**
   The XML schema and language bindings will evolve before version 2.1. Do not expect long-term API stability yet.

6. **Embedded Edge SDK (`packages/edge-sdk` / `opencad-edge`):**
   An experimental zero-heap C99/C++17 extraction (`float` precision, coarse fixed-grid Surface Nets, zero CDML requirement) for microcontrollers such as ESP32, AVR, RISC-V, RP2040, and STM32. It omits NURBS, the 2D QR constraint solver, and STEP export, and APIs/profile defaults may change before version 2.0.

---

## System Architecture

OpenCAD generates solids from mathematical equations and sweeps. The engine contains no hardcoded box or cylinder meshes. The system consists of four parts:

1. **Kernel (`cad_kernel.wasm`):**
   A freestanding WebAssembly module. It exposes 18 C-ABI functions for automatic differentiation, sketch solving, curves, sweeps, and dual contouring.

2. **CDML v1.0 (Computational Design Markup Language):**
   An XML format that defines parametric variables, 2D sketches, 3D sweeps, physical probes, and file exports.

3. **Shared Memory (`SharedArrayBuffer`):**
   A single linear memory buffer (`0x000000..0x5F0000` fixed regions plus dynamic heap above `0x600000`). The 128-byte header stays pinned at `0x0F0000`. Meshes up to 1 MiB stay inline at `0x0F0080`, while larger meshes spill onto the heap above `0x600000` without copying data to WebGL.

4. **Web Studio and Embed Viewer:**
   A browser application with a split code editor and a Three.js 3D viewport. The viewer embeds into web pages through a custom HTML element.

---

## Installation and Distribution

OpenCAD does not publish packages to public npm or PyPI registries. You obtain releases from GitHub Actions and GitHub Releases.

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                          OpenCAD Distribution Files                         │
├─────────────────────┬─────────────────────┬─────────────────────────────────┤
│ GitHub Releases     │ GitHub dist Branch  │ GitHub Actions Artifacts        │
│ Standalone bundles  │ CDN & Git installs  │ Automated build outputs         │
└─────────────────────┴─────────────────────┴─────────────────────────────────┘
```

### 1. Download Release Artifacts (GitHub Releases)

Download precompiled archives from the [OpenCAD Releases](https://github.com/hassaanmaqsood/opencad/releases) page:

| File | Format | Description |
| :--- | :--- | :--- |
| `opencad-wasm-sdk.zip` | ZIP archive | Contains TypeScript declarations, JavaScript modules, C headers, and WASM binaries. |
| `opencad-portable.html` | HTML file | A single offline CAD studio. Runs in any modern web browser without an internet connection. |
| `cad_kernel.wasm` | WebAssembly | The freestanding mathematical kernel conforming to `abi/cad_kernel.h`. |
| `feascript-demo.html` | HTML demo | Closed-loop parametric CAD and FEAScript 2D thermal FEM demo ([live page](https://hassaanmaqsood.github.io/opencad/feascript-demo.html), [guide](./examples/feascript-loop/README.md)). |
| `opencad.mjs` | ES module | Standalone JavaScript module for browser and Node.js environments. |
| `opencad-element.mjs` | ES module | Web Component defining the `<opencad-viewer>` custom element. |
| `opencad-examples.zip` | ZIP archive | A curated suite of 22 parametric CDML v1.0 models across 6 engineering domains. |

### 2. JavaScript and TypeScript Usage

#### Option A: Import from CDN (Recommended for Browsers)
Import the ES module directly from the GitHub distribution branch:

```html
<script type="module">
  import { OpenCadKernel } from 'https://cdn.jsdelivr.net/gh/hassaanmaqsood/opencad@dist/opencad.mjs';

  const kernel = await OpenCadKernel.create();
  const result = kernel.evaluateCdml(xmlString);

  if (result.status === 0) {
    const mesh = kernel.getTessellationMesh();
    console.log(`Vertices: ${mesh.vertexCount}, Triangles: ${mesh.triangleCount}`);
    const stepText = kernel.exportStep();
    const stlData = kernel.exportStl({ binary: true });
  }
</script>
```

#### Option B: Install from GitHub via npm
Add the distribution branch directly to your `package.json`:

```bash
npm install github:hassaanmaqsood/opencad#dist
```

Import OpenCAD in your project:

```typescript
import { OpenCadKernel } from '@open-cad/core-sdk';

const kernel = await OpenCadKernel.create();
const result = kernel.evaluateCdml(xmlString);
```

#### Option C: Unpack the Release SDK Archive
Download `opencad-wasm-sdk.zip` from the latest release. Extract the archive into your project directory.

### 3. Embed 3D Models (Iframe and Web Component)

#### Option A: Embed with an HTML Iframe
Embed the live studio in any web page or documentation site with an `<iframe>` tag:

```html
<iframe
  src="https://hassaanmaqsood.github.io/opencad/studio/?embed=true&src=/opencad/examples/aerospace/tpms_rib_bracket.cdml&code=false&params=false"
  width="100%"
  height="500"
  style="border: 0; border-radius: 8px;"
  loading="lazy"
  title="OpenCAD 3D Model">
</iframe>
```

Use these URL query parameters to control the embedded view:

| Parameter | Values | Effect |
| :--- | :--- | :--- |
| `embed` | `true` / `false` | Hides the code editor pane and renders a full-bleed 3D viewport. |
| `src` or `cdml` | URL or XML string | Loads a CDML model file from an HTTPS URL, relative path, or inline XML string. |
| `code` or `code-toggle` | `true` / `false` | Hides or shows the Code toggle button and the editor pane. |
| `params` or `gui` | `true` / `false` | Hides or shows the Parameters panel and its toggle button. |
| `params-toggle` | `true` / `false` | Hides or shows the Parameters toggle button in the dock. |
| `vars` | Comma-separated IDs | Filters which variables appear in the Parameters panel. |
| `probes` | Comma-separated IDs | Filters which physical probes appear in the Parameters panel. |
| `exports` | `step`, `stl` | Filters which export buttons appear in the Parameters panel. |

Add `gui=true` and `params-toggle=false` when you want fixed parameter sliders without a hide button:

```html
<iframe
  src="https://hassaanmaqsood.github.io/opencad/studio/?embed=true&src=/opencad/examples/aerospace/tpms_rib_bracket.cdml&gui=true&code-toggle=false&params-toggle=false&vars=flange_w,bore_r&exports=stl"
  width="100%"
  height="500"
  style="border: 0;"
  title="OpenCAD Parametric Flange">
</iframe>
```

#### Option B: Embed with the Web Component
Load the custom element from the CDN:

```html
<script type="module" src="https://cdn.jsdelivr.net/gh/hassaanmaqsood/opencad@dist/opencad-element.mjs"></script>

<!-- Embedded 3D viewer -->
<opencad-viewer
  src="https://raw.githubusercontent.com/hassaanmaqsood/opencad/main/examples/aerospace/tpms_rib_bracket.cdml"
  data-gui="true"
  data-gui-vars="flange_w,flange_h,bore_r"
  data-gui-exports="step,stl">
</opencad-viewer>
```

### 4. Python Usage

#### Option A: Install from GitHub via pip
Install the Python bindings directly from the repository:

```bash
pip install "git+https://github.com/hassaanmaqsood/opencad.git#subdirectory=bindings/python"
```

#### Option B: Run Headless with Wasmtime
Download `cad_kernel.wasm` from the GitHub Release page. Use the Python SDK with `wasmtime`:

```python
import opencad as cad

doc = (cad.cdml(units="mm")
    .var("width", 80.0, min=40.0, max=120.0)
    .var("height", 20.0)
    .var("radius", 10.0)
    .chart_xy("c_xy")
    .sketch("sk1", chart="c_xy")
        .rect_wire("w_out", width="ref(width)", height="50.0", role="outer")
        .circle_wire("w_hole", radius="ref(radius)", role="hole")
    .brep("b1")
        .sweep_extrude("sw1", sketch="sk1", z_expr="ref(height) * v")
    .probe("vol", type="volume", target="b1")
    .export_step("b1")
    .export_stl("b1", binary=True))

res = doc.evaluate()
print("Status:", res.status)
print("Volume (mm3):", res.probe("vol"))
step_string = res.to_step()
stl_bytes = res.to_stl()
```

### 5. Offline Single-File Studio

Download `opencad-portable.html` from the release page. Double-click the file to open the CAD studio in your web browser. The file requires no server, no internet connection, and no installation.

### 6. Microcontrollers & Embedded Systems (`opencad-edge` — Experimental)

An experimental freestanding C99/C++17 library lives in [`packages/edge-sdk/`](./packages/edge-sdk) (packaged as `opencad-edge` for PlatformIO, Arduino Library Manager, ESP-IDF, and CMake) for ESP32, AVR, RISC-V, RP2040, and STM32 without CDML or dynamic memory allocation. See [`packages/edge-sdk/README.md`](./packages/edge-sdk/README.md) and [`docs/guide/edge-sdk.md`](./docs/guide/edge-sdk.md) for profile sizing (`TINY` / `COMPACT` / `FULL`) and hardware caveats.

---

## Known Issues

- **Hybrid B-Rep / Implicit CSG Hairline & Needle Artifacts:** On hybrid `<csg>` models where an `<implicit>` hole or slot cuts a coarse `<brep>` face (e.g., `nema_motor_mount`, `pipe_flange_fitting`, `bone_fixation_plate`, `corner_clamp_fixture`), adaptive longest-edge bisection in `clipAndEmitCsgTriangle` splits straddling triangles without splitting adjacent non-straddling neighbor triangles. This introduces non-conformal **T-junction open boundary edges** and micro-sliver **needle triangles** along the cut collar—visible as hairline cracks when zoomed in inside the browser viewport and as radiating hairline spikes in analytical HLR SVG/PNG exports. Pure `<brep>` models (`stepped_shaft_coupling`, `naca_airfoil_wing`, `venturi_thruster_nozzle`) are unaffected. Tracked for resolution in **Track 1** below.

---

## Product Roadmap

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                             OpenCAD Roadmap                                 │
├─────────────────────────────────────┬───────────────────────────────────────┤
│ Track 1: Conformal CSG & Mesh Fix   │ Track 2: Headless a3drlib & 2D Vector │
│ • Eliminate hairline T-junctions    │ • Pure browser-free PNG/PPM rendering │
│ • Stitch B-Rep/Implicit cut collars │ • SVG & DXF layers via a3drlib HLR    │
├─────────────────────────────────────┼───────────────────────────────────────┤
│ Track 3: Dynamic Section Views      │ Track 4: Visual Programming (Blockly) │
│ • CDML <section-view> plane tag     │ • Blockly & node-graph block schema   │
│ • 3D clipping + 2D SDF contour view │ • 1:1 bidirectional CDML v1.1 mapping │
├─────────────────────────────────────┼───────────────────────────────────────┤
│ Track 5: Queries & Assemblies       │ Track 6: Docs & 3D Tool Integration   │
│ • Post-model face/edge/mass queries │ • Live interactive WebGL tutorials    │
│ • Multi-part mates & assemblies     │ • Blender, FreeCAD & KiCad bridges    │
└─────────────────────────────────────┴───────────────────────────────────────┘
```

### Track 1: Conformal CSG Collar & Hairline/Needle Artifact Elimination
- Replace independent longest-edge bisection with conformal red-green / constrained Delaunay re-triangulation on cut B-Rep faces so adjacent triangles share every split vertex (eliminating T-junction hairline cracks).
- Stitch clipped B-Rep rim vertices directly onto Dual Contouring implicit wall loops to remove needle/sliver triangles and achieve zero open boundary edges on hybrid CSG cuts.

### Track 2: Headless Browser-Free Rendering (`a3drlib`) & 2D Vector Export
- Render orthographic and isometric views directly from `a3drlib`'s CPU software rasterizer to PNG/PPM/BMP image files inside native CLI/CI pipelines—with zero browser, Playwright, or GPU dependency.
- Expose full SVG and DXF technical drawing exports with semantic visible, hidden-dashed, silhouette, and centerline layers plus interactive Studio edge toggles.

### Track 3: Dynamic Section Views
- Add a `<section-view>` element to CDML to define cutting planes in technical drawings.
- Add an interactive 3D clipping gizmo and 2D $F(x,y,z)$ SDF contour slice inspector in the web studio to inspect interior geometry and implicit sign fields.

### Track 4: Visual Programming & Blockly Definitions for CDML
- Define a canonical block specification for **Google Blockly** and node-based visual programming languages mapping 1:1 to CDML v1.1 declarative tags (`<var>`, `<sketch>`, `<brep>`, `<implicit>`, `<csg>`, `<variant-set>`, `<probe>`).
- Enable bidirectional visual-blocks $\leftrightarrow$ canonical `.cdml` XML editing so students, makers, and domain engineers can author parametric models without writing XML by hand.

### Track 5: Post-Model Feature Queries & Multi-Part Assemblies
- **Post-Model Feature Queries:** Expose rich post-evaluation queries for face/edge geometry, clearances, bounding boxes, surface area, mass/center-of-mass, and minimum distance between features.
- **Assembly Features:** Add declarative multi-part assemblies with mate connectors (coincident, coaxial, planar, revolute/prismatic limits), sub-assembly instancing, interference/collision checks, and automated BOM extraction.

### Track 6: Interactive Documentation & 3D Software Integration
- Expand live interactive documentation with embedded WebGL viewports and step-by-step CAD recipes.
- Build bridges for Blender Geometry Nodes, FreeCAD feature trees, and KiCad PCB-to-enclosure workflows.

---

## Build and Verification

OpenCAD verifies mathematical precision, memory safety, and code requirements using automated test gates.

### 1. Build the Kernel and Run Native Tests
Compile the Zig kernel and run the unit tests:

```bash
cd kernel-zig
zig build test                        # Runs 205 unit tests with memory leak checks
zig build -Doptimize=ReleaseFast      # Compiles cad_kernel.wasm
```

### 2. Run Verification Gates
Execute all verification gates:

```bash
./scripts/verify_gates.sh all
```

| Gate | Target | Scope |
| :--- | :--- | :--- |
| **Gate 0** | Zero-Primitive Law | Verifies zero hardcoded box or cylinder meshes in the kernel. |
| **Gate 0B**| Anti-Cheat Scan | Scans AST and symbols to prevent hardcoded outputs. |
| **Gate 1** | WebAssembly Geometry | Verifies geometry generation occurs in WASM without JS fallbacks. |
| **Gate 2** | Native Zig Tests | Runs 205 native tests with zero memory leaks. |
| **Gate 3** | C-ABI Verification | Tests the 18 C-ABI functions in Node.js without a browser DOM. |
| **Gate 3B**| CDML Compiler | Tests CDML normative models, assertions, and parameter updates. |
| **Gate 4** | Shared Memory | Verifies data transfer across the single shared memory buffer. |
| **Gate 5** | Python Execution | Verifies the Python builder and headless wasmtime evaluation. |
| **Gate 6** | Browser E2E Tests | Runs Playwright tests for responsive layout and 60-FPS WebGL rendering. |

---

## Documentation Index

- [**User Guide & Getting Started (`docs/guide/index.md`)**](./docs/guide/index.md) — Studio overview, [platform quickstarts](./docs/guide/getting-started.md), [interactive CDML recipes](./docs/guide/recipes.md), and the [22-model examples catalog](./docs/guide/examples.md).
- [**Architecture Guide (`docs/guide/architecture.md`)**](./docs/guide/architecture.md) — Technical description of linear memory, C-ABI functions, constraint solver, `BrepBvh`, and contouring algorithms.
- [**Mathematical Foundations (`docs/guide/math-foundations.md`)**](./docs/guide/math-foundations.md) — Dual-Ring SSA (`Dual`/`Dual3`), Rvachev $R_\alpha$ $C^1$ blends, and Shewchuk exact predicates.
- [**OpenCAD Design System (`docs/guide/design-system.md`)**](./docs/guide/design-system.md) — Zero-Box layout, Cobalt Azure color system, and `IBM Plex Mono` typography.
- [**CDML v1.0 Specification (`docs/reference/cdml-spec.md`)**](./docs/reference/cdml-spec.md) — Specification for the Computational Design Markup Language.
- [**Skill Guide (`docs/reference/skill.md` / public `skill.md`)**](https://hassaanmaqsood.github.io/opencad/skill.md) — Complete usage, troubleshooting, and code examples for all languages ([repo copy](./docs/reference/skill.md)).
- [**Announcements & Changelog (`docs/announcements/index.md`)**](./docs/announcements/index.md) — Release news, [FEAScript × OpenCAD Thermal Loop](./docs/announcements/feascript-thermal-loop.md), and [Changelog](./docs/announcements/changelog.md).
- [**API Header (`abi/cad_kernel.h`)**](./abi/cad_kernel.h) — C header file defining kernel functions and data structures.
