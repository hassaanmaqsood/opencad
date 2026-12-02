# OpenCAD Engineering Roadmap

This roadmap tracks upcoming architecture and kernel-configuration milestones following the pre-compile configuration system (`opencad.config.json`) and Manifold Dual Contouring / analytic AP214 STEP upgrades.

---

## 1. Kernel Configuration & Fail-Safe Execution Policy

### 1.1 Implemented: File-Based Pre-Compile Configuration (`opencad.config.json`)
- Single root configuration file ([opencad.config.json](./opencad.config.json)) consumed at compile time by [kernel-zig/build.zig](./kernel-zig/build.zig) (`-Dconfig=<path>` override supported) and exposed as zero-overhead `comptime` constants via [kernel-zig/src/config.zig](./kernel-zig/src/config.zig), plus shared viewport/WASM defaults in [web-app/src/config/opencadConfig.ts](./web-app/src/config/opencadConfig.ts).
- Hard `comptime` fail-safe ceilings clamp octree depth (`2..7`), anisotropic tiling multiplier (`1..2`), Gauss–Newton/Newton iteration counts, sliver cleanup passes, crease-normal angle (`5°..85°`), and WASM memory pages (`64..4096`) before codegen.

### 1.2 Next: Runtime Kernel Initialization Configuration (C ABI / WASM / SDK)
- Introduce `cad_kernel_init_with_config(const cad_kernel_config_t* cfg)` (and JS/Python/Rust SDK `OpenCadKernel.create({ config })`) so host applications can override defaults at runtime without recompiling `cad_kernel.wasm`.
- Keep all defaults sourced from `opencad.config.json` when fields are `0` / omitted (`null` pointer falls back 100% to compile-time defaults).
- Expose a read-only `cad_kernel_get_effective_config(...)` introspection call so Studio telemetry, CLI runners, and differential tests can log the exact active configuration.

### 1.3 Planned: Optional Per-Model Configuration (`<config>` / `<solver-policy>` in CDML)
- Allow individual CDML documents to specify optional quality/performance hints (e.g., default octree depth, aspect-balancing toggle, QEF regularization, sharp-edge recovery toggle, tessellation deflection, and viewport crease-normal angle) scoped strictly to that document evaluation.
- Precedence hierarchy:
  1. **Host Hard Ceilings (immutable fail-safe envelope)** — always wins.
  2. **Per-Model CDML Override** — clamped into the host envelope.
  3. **Runtime Initialization Config** — host-selected session defaults.
  4. **Pre-Compile Config (`opencad.config.json`)** — compiled fallback defaults.

### 1.4 Planned: Fail-Safe Resource Guardrails & Machine Protection
To ensure untrusted or accidentally over-specified models can never freeze, OOM, or harm a user's browser tab or workstation:
- **Hard Octree Cell & Triangle Budgets:** Enforce a configurable ceiling on active Dual Contouring leaves, vertices, and triangles (`max_active_leaves`, `max_output_triangles`); if a model requests depth/tiling that would exceed budget, gracefully clamp depth and emit a structured `CDML_WARN_BUDGET_CLAMPED` diagnostic instead of crashing.
- **Deterministic Memory Ceiling:** Enforce `max_wasm_memory_bytes` and pre-check allocation headroom before Tier-2 heap spillover (tessellation, STEP, STL) or high-depth octree allocation.
- **Evaluation Watchdog / Step Fuel:** Bound total expression evaluations, Newton/QEF iterations, and CSG subdivision depth via a deterministic fuel counter (working identically in single-threaded WASM and native CLI without requiring OS signals), cleanly aborting runaway models with a structured timeout diagnostic.
- **Device-Aware Auto-Profile (Web Studio):** Probe `navigator.deviceMemory` / `hardwareConcurrency` on startup to scale default runtime ceilings conservatively on mobile and low-RAM devices.

---

## 2. Geometry, CDML Examples & Ecosystem Tracks

- **CDML Example Audit & Gallery Polish:** Audit all example models in `examples/` and docs snippets for clean manifold topology, exact analytic STEP export, and zero-artifact Dual Contouring.
- **Track 2 (True Parametric B-Rep Booleans & Analytic Intersections):** Upgrade CSG surface-surface intersection (SSI) curves from triangle clipping to exact analytic/NURBS trim curves for cylinder-cylinder, cylinder-plane, and torus-plane intersections.
- **Track 3 (Adaptive Multi-Resolution Octree Dual Contouring):** Support true spatially-varying octree leaf depths (e.g. depth 4 on flat/smooth faces, depth 6–7 only on Rank-2 sharp creases) with watertight transition faces, combining sub-millimeter crease fidelity with `< 5,000`-triangle meshes.
