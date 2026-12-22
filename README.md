# OpenCAD

### Parametric 3D CAD & Technical Drawings in 478 KiB of Freestanding WebAssembly — Zero Backend, Zero COOP/COEP Required.

> Compile declarative **CDML v1.0** (XML or concise **CDML-C**) into watertight manifold B-Rep & implicit TPMS solids (`openE = 0, nmE = 0`), **AP214 STEP**, **binary STL**, **4-layer HLR SVG/DXF**, and pure-Zig **2D ANSI31 section & 3D cutaway PNGs** — in any browser, Node.js, Python, Rust, Linux CLI, or 1B-parameter AI agent.

[![Live Studio](https://img.shields.io/badge/Live_Studio-hassaanmaqsood.github.io%2Fopencad%2Fstudio-0C71E4?style=for-the-badge&logo=googlechrome)](https://hassaanmaqsood.github.io/opencad/studio/)
[![Commercial Configurator](https://img.shields.io/badge/Zero--COOP_Configurator-Live_Example-0A50A8?style=for-the-badge)](./examples/commercial-configurator/)
[![FEAScript Loop Demo](https://img.shields.io/badge/FEAScript_FEM_Loop-Live_Demo-18181B?style=for-the-badge)](https://hassaanmaqsood.github.io/opencad/feascript-demo.html)
[![License: Apache-2.0](https://img.shields.io/badge/License-Apache_2.0-green.svg)](https://opensource.org/licenses/Apache-2.0)
[![Zig Tests](https://img.shields.io/badge/Zig_Unit_Tests-228%2F228_Passed-brightgreen.svg)](./kernel-zig)
[![Verification Gates](https://img.shields.io/badge/Verification_Gates-All_10_Passed-success.svg)](./scripts/verify_gates.sh)

<p align="center">
  <img src="./docs/public/hero-loop.gif" alt="OpenCAD 4-Beat Showcase: Parametric B-Rep, Pure-Zig 3D Cutaway & 2D ANSI31 Cross-Section PNGs, Gyroid TPMS & Helical Coil, and Zero-COOP/COEP Commercial Configurator + MCP Agent" width="840" />
</p>

<p align="center">
  <a href="https://hassaanmaqsood.github.io/opencad/studio/"><strong>Launch Live 3D Studio ↗</strong></a> ·
  <a href="./examples/commercial-configurator/"><strong>Zero-Backend Commercial Configurator</strong></a> ·
  <a href="./docs/public/hero-loop.mp4">1080p60 MP4</a> ·
  <a href="./docs/public/hero-loop.webp">Animated WebP</a> ·
  <a href="./llms-small.txt">AI Agent Spec (<code>llms-small.txt</code>)</a> ·
  <a href="./docs/guide/benchmarks.md">Peer Benchmarks</a>
</p>

---

<!-- BENCHMARKS:START -->
### Reproducible Peer-Kernel Benchmarks & Artifact Footprint

> Fresh OpenCAD numbers measured with `node benchmarks/run-node.mjs --kernels opencad --runs 8 --warmup 2` ([`benchmarks/results/latest-node-opencad.json`](./benchmarks/results/latest-node-opencad.json)) and `zlib.brotliCompressSync` (quality 11). Peer baseline numbers from [Benchmarks Guide](./docs/guide/benchmarks.md) · Harness: [`benchmarks/`](./benchmarks/README.md).

| Engine | WASM Raw / Brotli-11 (KiB) | Node Cold-Start med / p95 (ms) | S1 PrimBoolean (ms / MB) | S2 ParamBracket (ms / MB) | S3 HelicalCoil (ms / MB) | S4 ImplicitTPMS (ms) | S5 FieldCoupled (ms) |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **OpenCAD (Zig/WASM, `ReleaseFast`)** | **2189.1 / 477.8** | **10.62 / 13.52** | **531.8 / 565.7** (14.81 MB) | **147.3 / 154.1** (10.69 MB) | **18.82 / 19.35** (12.94 MB) | **198.6 / 354.5** | **562.8 / 581.9** |
| **Manifold (C++/WASM)** | 588 / 194 | 13.17 / 23.59 | 99.36 / 109.0 (57.63 MB) | 16.58 / 18.61 (16 MB) | 18.65 / 20.30 (16 MB) | 1091.4 / 1264.8 (n=18) | N/A |
| **OpenCASCADE.js (OCCT/WASM)** | 64320 / 11011 | 2204.0 / 38779.1 (n=6) | 2328.5 / 2735.5 (n=9) (64 MB) | 1228.8 / 1590.8 (n=16) (64 MB) | 18463.9 / 18607.8 (n=2) (132.75 MB) | N/A | N/A |
| **OpenSCAD WASM** | 10812 / 2989 | 68.33 / 123.17 | 390.1 / 441.5 (n=10) (16 MB) | 151.3 / 175.0 (n=10) (16 MB) | 2311.8 / 2421.6 (n=5) (16 MB) | N/A | N/A |

| Artifact | Mode | Raw Size | Brotli-11 Size | Purpose |
| :--- | :---: | :---: | :---: | :--- |
| [`cad_kernel.wasm`](./web-app/public/cad_kernel.wasm) | `ReleaseFast` (`shared=true`, `128..8192` pages / 8–512 MiB) | `2,241,685 B` (`2,189.1 KiB`) | `489,302 B` (`477.8 KiB`) | Zero-copy `SharedArrayBuffer` Studio, Node, Python, Rust |
| [`cad_kernel_single.wasm`](./web-app/public/cad_kernel_single.wasm) | `ReleaseFast` (`shared=false`, no `atomics`) | `2,241,753 B` (`2,189.2 KiB`) | `489,482 B` (`478.0 KiB`) | Standard browsers & SaaS embeds **without** COOP/COEP headers |

*All **24/24** corpus models pass exact watertight manifoldness (`openE = 0, nmE = 0, om = 0, degen = 0`), and OpenCAD runs **5.5× faster** than Manifold on `S4_ImplicitTPMS` while supporting closed-loop `0x1F0000` scalar-field coupling (`S5_FieldCoupled`).*
<!-- BENCHMARKS:END -->

---

## 3-Line Quickstarts (Stateful, Zero-Re-Eval Workflow)

Build a model once and export **STEP, binary STL, Three.js buffers, 3D shaded PNG, 3D cutaway PNG, 2D ANSI31 section PNG, and 4-layer HLR SVG/DXF** without re-evaluating geometry (`evalCount === 1`).

### TypeScript / Browser / Node.js (`@open-cad/core`)
Automatically selects `cad_kernel.wasm` (shared memory) or `cad_kernel_single.wasm` (non-COOP/COEP) via `shared: 'auto'`.

```ts
import { OpenCad } from '@open-cad/core';

const cad = await OpenCad.init({ wasm: { shared: 'auto' }, kernel: { evalFuelLimit: 50_000_000 } });
const part = cad.build(cdmlOrCdmlCSource); // builds once; all exports below do zero re-eval
const { step, stl, cut3d, sec2d } = { step: part.toStep(), stl: part.toStl({ binary: true }), cut3d: part.toSection({ mode: 'cutaway3d', format: 'png' }), sec2d: part.toSection({ mode: '2d', format: 'png' }) };
```

### Python (`opencad` via `wasmtime`)

```python
import opencad as cad

with cad.OpenCad(config={"eval_fuel_limit": 50_000_000}) as engine:
    part = engine.build(cdml_or_cdmlc_source)
    step, stl, cut_png = part.to_step(), part.to_stl(binary=True), part.to_section(mode="cutaway3d", format="png")
```

### Rust (`opencad` with `--features wasmtime`)

```rust
use opencad::OpenCad;

let mut cad = OpenCad::init(Some(r#"{"eval_fuel_limit":50000000}"#))?;
cad.build(cdml_source)?; // builds once; all exports below do zero re-eval
let (step, cut_png) = (cad.export_step()?, cad.export_cutaway_3d_png([1.0, -1.0, 0.8], [0.0, 0.0, 1.0], [0.0, 0.0, 0.0], [0.0, 0.0, 1.0], 2.0, 45.0, 640, 480)?);
```

### Native Linux CLI (`opencad`)

```bash
./kernel-zig/zig-out/bin/opencad check examples/automotive/vented_brake_rotor.cdml --config opencad.config.json --json
./kernel-zig/zig-out/bin/opencad section benchmarks/scenes/S2_ParamBracket.cdml --plane XY --offset 20 --cutaway --format png -o cutaway.png
./kernel-zig/zig-out/bin/opencad export benchmarks/scenes/S2_ParamBracket.cdml --format step -o bracket.step
```

---

## For AI Agents (1B-LLM & MCP Ready)

OpenCAD is engineered for both frontier coding agents and local 1B–8B parameter models:

- **Ultra-compact grammar (`llms-small.txt`):** `3,197` chars (`~800` tokens — strictly `< 1,200` tokens) teaching canonical zero-primitive XML & **CDML-C** (**`20.4%`** average token reduction vs. XML).
- **Deterministic kernel auto-repair (`cdml_autofix`):** Repairs markdown fences, prose wrappers, missing XML/version headers, unescaped `<`/`>`/`&&`/`||` in expressions, unclosed tags, and `CDML-C` typos without mutating valid math. Verified at **`25/25` (`100%`)** manifold recovery (`openE = 0 && nmE = 0`) on [`scripts/test_agent_reliability.mjs`](./scripts/test_agent_reliability.mjs).
- **Zero-dependency stdio MCP server (`opencad-mcp`):** Exposes 4 focused tools (`cad_template`, `cad_build`, `cad_tweak`, `cad_export`) with compact JSON replies (`<= 115` chars / `~29` tokens max — strictly `< 120` tokens, never dumping raw mesh/STEP/STL into agent context).

#### Claude Code
```bash
claude mcp add opencad -- npx -y -p github:hassaanmaqsood/opencad#dist opencad-mcp
```

#### Cursor / Claude Desktop (`mcpServers` JSON)
```json
{
  "mcpServers": {
    "opencad": {
      "command": "npx",
      "args": ["-y", "-p", "github:hassaanmaqsood/opencad#dist", "opencad-mcp"]
    }
  }
}
```

#### Codex CLI (`~/.codex/config.toml`)
```toml
[mcp_servers.opencad]
command = "npx"
args = ["-y", "-p", "github:hassaanmaqsood/opencad#dist", "opencad-mcp"]
```

See [`llms-small.txt`](./llms-small.txt), [`llms.txt`](./llms.txt), and [`docs/reference/skill.md`](./docs/reference/skill.md) for full agent instructions and structured diagnostics (`{ code, name, element_id, line, message, fix_hint }`).

---

## System Architecture

OpenCAD generates solids from mathematical equations and sweeps — zero hardcoded box or cylinder meshes exist anywhere in the kernel.

1. **Kernel (`cad_kernel.wasm`, `cad_kernel_single.wasm`) & Native CLI (`opencad`):**
   Freestanding WebAssembly and native Linux binary conforming to [`abi/cad_kernel.h`](./abi/cad_kernel.h). Includes Shewchuk indirect-predicate mesh Booleans with analytic SSI seam projection, a Keeter-inspired mixed-precision implicit evaluator (`RegTape`, bounded e-graph interval tightening, certified Lipschitz `L_alg`, `f32x4` SIMD128 slices + `f64` Newton polish), Householder QR constraint solving, NURBS & `SE(3)` sweeps, pure-Zig `a3drlib` CPU rasterization (`3D shaded`, `3D cutaway` with hatched cut caps, `2D ANSI31 cross-sections`), 4-layer HLR vector export (`SVG`/`DXF`), generic `<material>` property bags with computed `mass_g`, and AP214 STEP / STL export.
2. **4-Tier Runtime Configuration & Inner-Loop Watchdogs:**
   Immutable `comptime HardCeilings` > CDML `<config>` > Runtime Init (`cad_kernel_init_with_config` / `cad_kernel_init_json`) > `opencad.config.json`. Actively enforces `eval_fuel_limit` (`ERR_FUEL_EXCEEDED = 0x0511`), `max_active_leaves`, `max_output_triangles`, and `max_wasm_memory_bytes` inside inner evaluation loops without trapping WASM or corrupting the previous mesh.
3. **Flexible Linear Memory (`128..8192` pages / 8–512 MiB):**
   Zero-copy `SharedArrayBuffer` layout (`0x000000..0x5F0000` fixed regions + dynamic heap above `0x600000`) for Studio/workers, plus non-shared `cad_kernel_single.wasm` (`shared: false`) for standard static hosting, Shopify/SaaS embeds, and iframes without COOP/COEP headers (demonstrated live in [`examples/commercial-configurator/`](./examples/commercial-configurator/)).
4. **Web Studio & `<opencad-viewer>` Web Component:**
   Split CDML code editor + Three.js 3D viewport, plus a standalone `<opencad-viewer>` custom element that runs cleanly with or without `crossOriginIsolated`.

---

## Installation & Distribution

OpenCAD distributes builds through GitHub Releases, the `dist` branch, and GitHub Actions artifacts:

| Artifact | Description |
| :--- | :--- |
| `opencad-wasm-sdk.zip` | TypeScript declarations, ES modules, C headers, `cad_kernel.wasm`, and `cad_kernel_single.wasm`. |
| `opencad-portable.html` | Single-file offline CAD studio (double-click in any modern browser). |
| `opencad.mjs` / `opencad-element.mjs` | Standalone ES module and `<opencad-viewer>` custom element. |
| `feascript-demo.html` | Closed-loop parametric CAD + FEAScript 2D thermal FEM demo ([guide](./examples/feascript-loop/README.md)). |

#### Install via npm / CDN / pip
```bash
# Node / TypeScript
npm install github:hassaanmaqsood/opencad#dist

# Python (wasmtime)
pip install "git+https://github.com/hassaanmaqsood/opencad.git#subdirectory=bindings/python"
```

#### Embed `<opencad-viewer>` (works without COOP/COEP!)
```html
<script type="module" src="https://cdn.jsdelivr.net/gh/hassaanmaqsood/opencad@dist/opencad-element.mjs"></script>
<opencad-viewer
  src="https://raw.githubusercontent.com/hassaanmaqsood/opencad/main/examples/aerospace/tpms_rib_bracket.cdml"
  data-gui="true"
  data-gui-vars="flange_w,flange_h,bore_r"
  data-gui-exports="step,stl">
</opencad-viewer>
```

#### Microcontrollers & Embedded Systems (`opencad-edge` — Experimental)
Zero-heap freestanding C99/C++17 library in [`packages/edge-sdk/`](./packages/edge-sdk) (with synced `cad_kernel_config_t` ABI) for ESP32, AVR, RISC-V, RP2040, and STM32, plus a complete `ESP32-C3 SuperMini` + `128×64 OLED` handheld CAD example in [`examples/esp32c3-oled-cad/`](./examples/esp32c3-oled-cad).

---

## Current Limitations

OpenCAD is actively developed and passes `228/228` native Zig zero-leak unit tests, all 10 verification gates, `14/14` Playwright E2E tests, and `24/24` watertight corpus models. Be aware of these real engineering boundaries today:

1. **Boolean Edge Cases & Fillet Complexity:**
   Exact Shewchuk indirect-predicate Booleans guarantee watertight manifoldness on the 24-model corpus and explicitly guard coplanar/tangent degeneracies (`ERR_BOOLEAN_COPLANAR` / `ERR_BOOLEAN_TANGENT`). Multi-edge apex rolling-ball fillets and extreme variable-radius curvature transitions remain experimental.
2. **Nonlinear Sketch Constraints:**
   Householder QR and damped Gauss-Newton converge reliably on standard engineering profiles; heavily over-constrained sketches or near-collinear tangent chains can still fail to converge.
3. **Standalone `cad_op_thread` C-ABI Stub:**
   Helical threads are built declaratively in CDML via revolved ridges or `SE(3)` helical sweeps (up to 1025 stations with self-intersection curvature guards). The standalone C-ABI function `cad_op_thread` returns `CAD_STATUS_ERROR_NOT_IMPLEMENTED` until full B-Rep helical Boolean cutting lands.
4. **Native DWG Output (Apache-2.0 Boundary):**
   OpenCAD intentionally excludes GPL libraries such as LibreDWG to preserve a strictly Apache-2.0 core. Vector exports produce 4-layer **SVG** and **DXF** natively; DWG conversion is supported via the pluggable `dwgConverter` hook in `model.toVector({ format: 'dwg', dwgConverter })` (e.g., ODA File Converter or cloud service).
5. **Single-Threaded Non-COOP/COEP Mode & Embedded Edge Subset:**
   `cad_kernel_single.wasm` enables zero-header browser deployment (`crossOriginIsolated === false`) at the cost of single-threaded evaluation without `SharedArrayBuffer` zero-copy worker sharing. `packages/edge-sdk` provides a zero-heap implicit/raycast/SurfaceNets subset without NURBS, QR constraint solving, or STEP export.
6. **Multi-Part Kinematic Assemblies:**
   `<import>` supports external libraries (e.g., `lib/materials.cdml` and reusable sub-parts), while declarative kinematic mate constraints and clash detection remain on the roadmap ([`ROADMAP.md`](./ROADMAP.md)).

---

## Build & Verification

```bash
cd kernel-zig
zig build test                        # 228/228 native zero-leak Zig unit tests
zig build -Doptimize=ReleaseFast      # cad_kernel.wasm + cad_kernel_single.wasm
zig build cli -Doptimize=ReleaseFast  # headless native Linux opencad CLI

cd ..
./scripts/verify_gates.sh all         # Gates 0, 0B, 1, 2, 3, 3B, 4, 5, 7, 8, 6 (Playwright E2E)
node scripts/test_agent_reliability.mjs
node scripts/test_commercial_configurator.mjs
```

| Gate | Target | Scope |
| :--- | :--- | :--- |
| **Gate 0 / 0B** | Zero-Primitive & Anti-Cheat | Verifies zero hardcoded box/cylinder meshes and clean AST/symbols. |
| **Gate 1** | WebAssembly Geometry | Verifies all geometry originates in WASM with zero JS fallbacks. |
| **Gate 2** | Native Zig Tests | Runs `228/228` native unit tests with `std.testing.allocator` zero-leak checks. |
| **Gate 3 / 3B** | C-ABI & CDML Compiler | Tests C-ABI operators, normative CDML models, assertions, and parameter updates. |
| **Gate 4** | Shared Memory | Verifies single `SharedArrayBuffer` memory contract and zero-copy transfer. |
| **Gate 5** | Python Execution | Verifies Python builder and headless `wasmtime` evaluation. |
| **Gate 7 / 8** | Manifoldness & Precision | Verifies `24/24` corpus Euler-Poincaré invariants (`openE=0, nmE=0, om=0, degen=0`). |
| **Gate 6** | Browser E2E Tests | Runs `14/14` Playwright tests for Studio layout, URL-loaded SDK security, differential probe, and 60-FPS WebGL rendering. |

---

## Documentation Index

- [**User Guide & Getting Started (`docs/guide/index.md`)**](./docs/guide/index.md) — Studio overview, [platform quickstarts](./docs/guide/getting-started.md), [interactive CDML recipes](./docs/guide/recipes.md), and the [examples catalog](./docs/guide/examples.md).
- [**Commercial Configurator Example (`examples/commercial-configurator/`)**](./examples/commercial-configurator/) — Zero-backend parametric flange configurator running without COOP/COEP headers with external `lib/materials.cdml`, live BOM mass/cost, 2D ANSI31 PNG preview, and 1-click STEP + STL + DXF pack.
- [**Peer-Kernel Benchmarks (`docs/guide/benchmarks.md`)**](./docs/guide/benchmarks.md) — Reproducible comparison against Manifold, OpenCASCADE.js, and OpenSCAD WASM ([harness](./benchmarks/README.md)).
- [**AI Agent Guides (`llms-small.txt`, `llms.txt`, `docs/reference/skill.md`)**](./llms-small.txt) — Ultra-compact `<1,200`-token spec, full reference, and MCP server integration.
- [**Architecture & Math (`docs/guide/architecture.md`, `docs/guide/math-foundations.md`)**](./docs/guide/architecture.md) — Linear memory map, C-ABI, Dual-Ring SSA, Rvachev $R_\alpha$ blends, and Shewchuk exact predicates.
- [**Edge SDK (`docs/guide/edge-sdk.md`) & ESP32-C3 OLED Example**](./docs/guide/esp32c3-oled-cad.md) — Freestanding C99/C++17 microcontroller CAD subset.
- [**CDML v1.0 Spec (`docs/reference/cdml-spec.md`)**](./docs/reference/cdml-spec.md) · [**Solver Field ABI v1 (`docs/reference/solver-field-abi.md`)**](./docs/reference/solver-field-abi.md) · [**API Header (`abi/cad_kernel.h`)**](./abi/cad_kernel.h) · [**Roadmap (`ROADMAP.md`)**](./ROADMAP.md)
