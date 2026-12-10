# Changelog

All notable changes to OpenCAD, the Zig/WASM kernel, CDML v1.0, Studio, and documentation are tracked here.

## Unreleased / December 2026

### Added
- **Scale-Invariant Medial-Offset Thin-Shell Mesher (`kernel-zig/src/autodiff.zig`, `kernel-zig/src/implicit_field.zig`):** Added automatic RPN thin-shell decomposition (`extractThinShellCandidates`) and exact Offset-First Medial-Surface Dual-Offset Shell Meshing (`tryMeshMedialOffsetShell`) that extracts the single-sided medial level set `g(x) = 0` at `O(1)` memory, offsets `+h_eff` and `-h_eff` sheets first into a closed prism slab, and clips against `B_eff <= 0` using canonical Dompierre 3-tetrahedra prism decomposition (`openE == 0`, `nmE == 0`) with 2-surface Newton boundary polishing and `cellDiag()`-scaled Dual Contouring tolerances — resolving infinitesimal micron shells (`0.001 mm`) through `1000+ mm` large domains with crisp flush cut faces and zero protruding shards.
- **Interval-Driven Tape Shortening & Adaptive Octree Dual Contouring (`kernel-zig/src/autodiff.zig`, `kernel-zig/src/implicit_field.zig`, `kernel-zig/src/cdml/evaluator.zig`):** Zero-allocation RPN sub-tape shortening (`evalIntervalAndShorten`), flat-arena adaptive octree (`AdaptiveOctreeBuilder`) with Ju et al. (2002) crack-free mixed-depth dual walk (`cellProc`/`faceProc`/`edgeProc`) scaling up to effective depth `8` ($256^3$) on sharp creases, and optional `<domain>` knobs (`quality="draft|standard|adaptive|fine"`, `adapt-tol`, `max-depth`, `fold-repair`, `fold-repair-iters`).
- **Web Studio CDML Linter, Auto-Fix, Autocomplete & Horizontal Scrolling (`web-app/src/cdml_editor.ts`):** Real-time CodeMirror 6 CDML v1.1 diagnostics with 1-click quick-fixes, `Fix` button (`Ctrl/Cmd+Shift+F`), context-aware tag/attribute/math completions, and non-wrapping horizontal scrolling.
- **In-Kernel Analytical HLR, SVG/DXF Vector Export & 3D Part-Edge Extraction (`kernel-zig/src/hlr/mod.zig`):** Pure-Zig arena-backed port of `a3drlib` with $O(1)$ edge hashing, 192-bit `TopoId` $\to$ `EDGE_BREP_EXPLICIT` seam tagging (eliminating 66–80% of interior mesh diagonals while recovering $G^1$ tangent fillet seams), and explicit `edge_mask` + `include_hidden` toggles (`hlr_project_active_svg`, `hlr_project_active_dxf`, `hlr_extract_part_edges`).
- **CDML v1.1 Ergonomics & Bijective Compact Syntax (`CDML-C`):** Pre-bound `XY`/`XZ`/`YZ` datum frames, shorthand `<chart base="..." offset="..."/>`, inline `<polyline pts="..."/>`, natural comparison `<assert>` + XML-safe `lt`/`le`/`gt`/`ge` operators, XML 1.0 entity decoding, `<variant-set>`, hardened `autodiff.zig` intrinsics (`r_subtract`, variadic `r_union`/`r_intersect`, associative $C^\infty$ `r_smooth_union`/`r_smooth_intersect`, continuous `fold_tri`, `min`/`max`/`clamp`/`mix`/`smoothstep`/`tan`/`atan2`, `pi`/`tau`/`e`, 1-arg `abs_smooth`), and transparent `CDML-C` lowering (`kernel-zig/src/cdml/compact.zig`).
- **External Geometry Importers (`kernel-zig/src/import/`):** Unified binary asset bridge (`cdml_register_asset`) + `<import format="stl|obj|svg|dxf|step" as="..."/>` covering Binary/ASCII STL, Wavefront OBJ (with Generalized Winding Numbers & Meyer discrete curvature), SVG/DXF 2D profiles (with explicit `units`/`dpi`/`layer`), and ISO 10303-21 STEP AP214 B-Rep ingestion.
- **Core Hygiene:** Archived non-core Wave 7/8 prototypes (`fea_flexure`, `sheetmetal`, legacy `cam_hlr` stubs) into `archive/zig-modules/` and moved `stl_io`/`threemf`/`section` into `kernel-zig/src/io/`.
- **22-Model Parametric CDML Examples Suite** across 6 domains (`fabrication`, `biomedical`, `aerospace`, `automotive`, `materials`, `textile`), replacing the legacy static example archive.
- **Single-pass `Dual3` forward-mode AD** (`evalGrad3`) and `.Pow` fast-paths in `kernel-zig/src/autodiff.zig`.
- **Lazy `BrepBvh` AABB tree** on `BRepSolid` in `kernel-zig/src/surface_brep.zig` for $O(\log N)$ CSG point-in-mesh and box-straddle queries.
- **Pre-compile kernel configuration** via `opencad.config.json` (`default_octree_depth`, `max_anisotropic_axis_multiplier`, `max_anisotropic_grid_cells`, QEF/sliver/STEP tolerances, viewport crease angle, WASM memory pages) with compile-time fail-safe bounds.
- **Documentation Guides & Announcements:** Added [Getting Started by Platform](/guide/getting-started), [CDML Tricks & Recipes](/guide/recipes) with live embedded Studio iframes, [Announcements](/announcements/), and this Changelog.

### Changed
- **Helical Trapezoidal Thread Examples (`examples/fabrication/iso_metric_bolt.cdml`, `examples/fabrication/iso_machine_screw.cdml`):** Upgraded both parametric fastener threads from radial cosine cross-sections to crisp XZ-plane 60° ISO trapezoidal tooth profiles (`w_tooth`) swept helically (`<rotate>` + `<translate>`) and unioned with minor-diameter core shafts (`solid_core`).
- **SIMD4 Batch Evaluation & Flat Cell Storage (`kernel-zig/src/autodiff.zig`, `kernel-zig/src/implicit_field.zig`, `kernel-zig/build.zig`):** Added `@Vector(4, f64)` `evalScalarBatch4` with WASM `simd128`, 1-step SIMD4 5-way N-ary root-finding bracket narrowing, flat `flat_cell_comp` arrays replacing `cell_processed`/`cell_corner_comp` HashMaps, and shared adaptive corner/edge caches (`1.66×` faster adaptive TPMS meshing).
- **Implicit Meshing Performance:** Added flat dense corner cache, shared sign-changing `edge_cache`, packed `u32` cell corner component map, `Div`-gated singularity probing, smooth-quad diagonal short-circuit, and lazy on-demand `levelSetCurvature`.
- **Higher Default Resolution:** Upgraded 13 implicit & TPMS examples to `octree-depth="5"` and raised `max_anisotropic_axis_multiplier` to `4` (capped by `max_anisotropic_grid_cells = 131072`).
- **Viewport Crease Normal Threshold (`opencad.config.json`):** Raised `viewport.crease_normals_angle_deg` from `35.0°` to `48.0°` so curved high-frequency TPMS pores shade smoothly while retaining crisp creases on flat cut faces and 60°/90° CAD features.
- **Orthotic Insole (`examples/biomedical/orthotic_insole.cdml`):** Simplified to a clean solid sculpted footbed with `foot_side` (`+1` Right / `-1` Left) mirror toggle, arch support, heel cup, and toe taper at `octree-depth="5"`.

### Fixed
- **Field-Guided Implicit Fold & Needle Repair (`kernel-zig/src/implicit_field.zig`):** Added `f64` exact-AD post-DC fold & needle repair (`repairFoldedAndNeedleTriangles`) with vertex-normal pre-filtering and dirty-triangle tracking (~0% overhead on `tpms_core`, cutting backward folds `34 → 17` and eliminating all needles on `ball_valve_plug`), plus graceful zero-gradient tie nudging (`evalSurfaceNormalWithTieNudge`).
- **High-Frequency Thin-Shell TPMS Speedup & Watertight Clip Padding (`kernel-zig/src/implicit_field.zig`):** Added `smooth_medial_mode` on `OctreeContext` (skipping redundant kink/active-crease Gauss-Newton passes on smooth medial level sets `g = 0`), Nyquist-aware `36`/`40` grid sizing for high-frequency lattices, constant fast-paths in `evalHalfThickAndGrad`, and widened dynamic clip padding (`pad_c`, `far_pad_thresh`) eliminating boundary clip holes (`openE = 0`, `nmE = 0` on `w=32, cs=8` and `w=60, cs=8`).
- **Solid Bolt & Screw Minor-Diameter Cores (`kernel-zig/src/surface_brep.zig`, `examples/fabrication/iso_metric_bolt.cdml`, `examples/fabrication/iso_machine_screw.cdml`):** Removed legacy 512-triangle CSG bisection depth/edge-length cliff (`getCsgMaxBisectDepth`, `getCsgSeamTargetEdge`) using mean-edge seam sizing, paired with 64-station core sweeps and ISO 68-1 tooth proportions to eliminate see-through core strips between helical turns.
- **WASM Store-Reuse Spillover Cleanup & 256 MiB Heap Ceiling (`kernel-zig/src/tess_export.zig`, `kernel-zig/src/cdml/evaluator.zig`, `kernel-zig/build.zig`, `opencad.config.json`, `packages/core-sdk/`, `bindings/python/opencad/`):** Added `freeDynamicExportBuffers()` at evaluation reset and repaired `build.zig` config loading so the 4096-page (256 MiB) WASM memory limit is compiled into `cad_kernel.wasm` and matched by all hosts, preventing silent thin-shell fallback when switching from multi-megabyte STEP-exported models.
- **Watertight CSG Seam Stitching & Coplanar Needle Cleanup (`kernel-zig/src/surface_brep.zig`):** Added adaptive grazing endpoint snapping in `findEdgeZeroCrossing`, 3-pass conformal T-junction & seam edge splitting, guarded mutual-nearest seam snapping, and coplanar needle-sliver edge flips (`stitchAndCleanCsgMesh`) — reducing total open edges across the 22-model suite by **68.0%** (`60,317 → 19,317`, with `tpms_rib_bracket` reaching `0` open edges).
- **CSG Adaptive Refinement:** Added interval-pruned longest-edge bisection in `clipAndEmitCsgTriangle` so coarse B-Rep cap faces cleanly cut small implicit holes and periodic slots.
- **Curved-Hole Wedge Flaps:** Guarded `recoverSubVoxelSharpEdges` with unpolished 2-plane error and local normal-discontinuity checks so smooth cylindrical bores no longer split into inward flaps.
- **Comb Thin-Slot Sampling:** 4× anisotropic tiling ensures all 11 warp dent slots in `loom_heddle_comb_jig.cdml` generate complete vertical walls.
- **Documentation Image Links:** Fixed malformed Markdown image links in [Mathematical Foundations](/guide/math-foundations).

### Known Issues
- **Residual Hybrid CSG Seam Edges:** Watertight seam stitching reduced open boundary edges by 68% across the 22-model suite (and to `0` on `tpms_rib_bracket` and all pure `<brep>`/`<implicit>` models), though complex hybrid `<csg>` intersections (e.g. `vented_brake_rotor`, `loom_heddle_comb_jig`, `tpms_metamaterial_core`) still retain residual open seam edges and occasional coplanar slivers around steep cut collars. Tracked in Roadmap Track 1.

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
