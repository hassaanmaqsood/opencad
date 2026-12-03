# Changelog

All notable changes to OpenCAD, the Zig/WASM kernel, CDML v1.0, Studio, and documentation are tracked here.

## Unreleased / December 2026

### Added
- **22-Model Parametric CDML Examples Suite** across 6 domains (`fabrication`, `biomedical`, `aerospace`, `automotive`, `materials`, `textile`), replacing the legacy 1,000-file static library.
- **Single-pass `Dual3` forward-mode AD** (`evalGrad3`) and `.Pow` fast-paths in `kernel-zig/src/autodiff.zig`.
- **Lazy `BrepBvh` AABB tree** on `BRepSolid` in `kernel-zig/src/surface_brep.zig` for $O(\log N)$ CSG point-in-mesh and box-straddle queries.
- **Pre-compile kernel configuration** via `opencad.config.json` (`default_octree_depth`, `max_anisotropic_axis_multiplier`, `max_anisotropic_grid_cells`, QEF/sliver/STEP tolerances, viewport crease angle, WASM memory pages) with compile-time fail-safe bounds.
- **Documentation Guides & Announcements:** Added [Getting Started by Platform](/guide/getting-started), [CDML Tricks & Recipes](/guide/recipes) with live embedded Studio iframes, [Announcements](/announcements/), and this Changelog.

### Changed
- **Implicit Meshing Performance:** Added flat dense corner cache, shared sign-changing `edge_cache`, packed `u32` cell corner component map, `Div`-gated singularity probing, smooth-quad diagonal short-circuit, and lazy on-demand `levelSetCurvature`.
- **Higher Default Resolution:** Upgraded 13 implicit & TPMS examples to `octree-depth="5"` and raised `max_anisotropic_axis_multiplier` to `4` (capped by `max_anisotropic_grid_cells = 131072`).
- **Orthotic Insole (`examples/biomedical/orthotic_insole.cdml`):** Simplified to a clean solid sculpted footbed with `foot_side` (`+1` Right / `-1` Left) mirror toggle, arch support, heel cup, and toe taper at `octree-depth="5"`.

### Fixed
- **CSG Adaptive Refinement:** Added interval-pruned longest-edge bisection in `clipAndEmitCsgTriangle` so coarse B-Rep cap faces cleanly cut small implicit holes and periodic slots.
- **Curved-Hole Wedge Flaps:** Guarded `recoverSubVoxelSharpEdges` with unpolished 2-plane error and local normal-discontinuity checks so smooth cylindrical bores no longer split into inward flaps.
- **Comb Thin-Slot Sampling:** 4× anisotropic tiling ensures all 11 warp dent slots in `loom_heddle_comb_jig.cdml` generate complete vertical walls.
- **Documentation Image Links:** Fixed malformed Markdown image links in [Mathematical Foundations](/guide/math-foundations).

---

## November 2026

### Added
- **Manifold Dual Contouring & Sliver Cleanup:** Connected-component cell partitioning, active-crease Gauss–Newton projection, and multi-pass manifold edge-flip sliver cleanup.
- **Analytic Non-Truncating AP214 STEP Export:** Welded `CLOSED_SHELL` output with coplanar `PLANE` merging and analytic `CYLINDRICAL_SURFACE` fitting.
- **FEAScript × OpenCAD Closed-Loop Thermal Demo:** Browser-native 2D FEM coupling (`examples/feascript-loop/`) with `custom-loop.js` runner, zero-eval CDML expression parser, and Cox–de Boor NURBS discretization.
- **Unified GitHub Pages Portal:** Single VitePress + Studio + FEAScript demo build pipeline (`npm run build:pages`) with Cobalt Azure (`#0C71E4`) Zero-Box design system and dark/light theme toggle.

### Fixed
- Dynamic telemetry volume updates across all `<probe>` IDs and live slider changes.
- Same-origin `coi-serviceworker.js` and plain `WebAssembly.Memory` fallback when `SharedArrayBuffer` headers are unavailable.
- VitePress router bypass (`target="_self"`) for Studio and FEAScript demo links.
