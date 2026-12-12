# Announcements

Release highlights, kernel milestones, and ecosystem updates for OpenCAD. For a complete chronological list of changes, see the [Changelog](/announcements/changelog).

---

## Experimental: `opencad-edge` — Freestanding C99/C++17 Embedded CAD SDK
*December 2026*

An early **experimental** embedded build of OpenCAD (`packages/edge-sdk`, published as `opencad-edge`) is now available for microcontrollers including **ESP32 / ESP32-C3 / ESP32-S3, AVR, RISC-V, RP2040, STM32, and ARM Cortex-M**.

- **Zero heap, zero CDML required:** Evaluate SDF primitives, Rvachev R-function CSG, normals, raycasts, feature edges, and Binary STL streams directly from C99 (`opencad_edge.h`) or C++17 (`opencad_edge.hpp`).
- **Three compile-time profiles:** Scales from **`0 B` library `.bss`** (`OC_PROFILE_TINY` for 2 KB SRAM AVR) up to fixed-arena B-Rep & coarse Surface Nets CSG (`OC_PROFILE_COMPACT` / `OC_PROFILE_FULL`).
- **Experimental caveats:** Uses single-precision `float` and bounded grids without NURBS, 2D QR constraint solving, or STEP export; APIs may change before `v2.0`.

Read the [Experimental Announcement](/announcements/opencad-edge-experimental) and the [Embedded & Microcontroller Usage Guide](/guide/edge-sdk).

---

## 22-Model Parametric CDML Suite & 5–15× Implicit/CSG Speedup
*December 2026*

We curated **22 concise, self-contained parametric `.cdml` models** spanning Fabrication, Biomedical, Aerospace, Automotive, Materials (TPMS), and Textile domains—every model has live `<var>` sliders, `<probe>` telemetry, and zero baked meshes.

Alongside the catalog rewrite, we shipped major kernel improvements:
- **Single-pass `Dual3` automatic differentiation** and `.Pow` fast-paths in `autodiff.zig`.
- **Lazy flat AABB-BVH (`BrepBvh`)** on B-Rep solids for $O(\log N)$ point-in-mesh and CSG box-straddle queries.
- **Smooth-surface guard in `recoverSubVoxelSharpEdges`** eliminating tilted wedge flaps inside curved implicit bores.
- **Configurable anisotropic grid tiling** (`max_anisotropic_axis_multiplier: 4`, `max_anisotropic_grid_cells: 131072`) in `opencad.config.json`, allowing 13 implicit models—including TPMS lattices, pipe flanges, drill jigs, and loom combs—to run smoothly at `octree-depth="5"`.

Explore the new catalog in [CDML Examples Catalog](/guide/examples) or try the interactive tricks in [CDML Tricks & Recipes](/guide/recipes).

---

## Manifold Dual Contouring, Analytic AP214 STEP & Pre-Compile Config
*December 2026*

- **Manifold Dual Contouring & Sliver Cleanup:** Partitioned inside cell corners into connected components to eliminate 4-manifold bowtie pinch edges, added active-crease Gauss–Newton projection, and introduced multi-pass manifold sliver cleanup.
- **Non-Truncating Analytic AP214 STEP Export:** Welded manifold `CLOSED_SHELL` export with coplanar face merging and analytic cylinder fitting, exporting full solids without face-count truncation.
- **Pre-Compile Kernel Config (`opencad.config.json`):** Centralized tuning for octree depth, QEF tolerances, sliver cleanup, STEP tolerances, crease-normal angle, and WASM memory pages with compile-time fail-safe ceilings.

---

## FEAScript × OpenCAD — Closed-Loop Browser FEM
*November 2026*

OpenCAD now couples directly with **FEAScript v0.4.1** in a single browser tab with zero server backend:
- Extract 2D domains and rational NURBS boundaries straight from CDML `<sketch>` definitions.
- Solve 2D steady-state heat conduction on unstructured triangular meshes in the browser.
- Write nearest-wall extrapolated 3D thermal fields into shared WASM memory at `0x1F0000` for live `<probe>` evaluation.

Read the full walkthrough in [FEAScript × OpenCAD Thermal Loop](/announcements/feascript-thermal-loop) or launch the <a href="/opencad/feascript-demo.html" target="_self">Live Thermal Demo ↗</a>.
