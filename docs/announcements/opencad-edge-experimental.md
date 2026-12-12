# Experimental: OpenCAD Edge SDK (`opencad-edge`)
*December 2026*

::: warning EXPERIMENTAL BUILD
`opencad-edge` (`packages/edge-sdk`) is an **early experimental embedded port** of OpenCAD's core geometric primitives and Rvachev R-function CSG formulas. APIs, compile-time profile defaults, and memory limits may change before `v2.0`.

- **Single-precision `float` only:** Designed for microcontroller FPUs/software float without the desktop Zig kernel's `f64` Shewchuk adaptive predicates, rational NURBS, 2D constraint solver, or AP214 STEP export. Not intended for precision CNC tooling or safety-critical production workloads.
- **Coarse bounded meshing:** Implicit CSG uses static-buffer Surface Nets (up to `10³` on `COMPACT` and `14³` on `FULL`), not adaptive octree Manifold Dual Contouring.
- **RTOS stack safety:** Declare `oc_solid_t` and `oc_scene_t` as `static` / global buffers rather than automatic variables on small RTOS task stacks (e.g., ESP32 `loopTask`).
:::

## Why `opencad-edge`?

Embedders and robotics firmware authors often need geometric primitives, collision/clearance queries, raycasting, feature edges, or lightweight Binary STL streaming directly from **C99 or C++17 code** on microcontrollers—without running a browser, WebAssembly, CDML XML parser, or `malloc`/`free`.

[`packages/edge-sdk/`](https://github.com/hassaanmaqsood/opencad/tree/main/packages/edge-sdk) packages this standalone subset under the library name **`opencad-edge`**, with zero dependencies on `a3drlib`, Arduino headers, or display/input drivers.

## Three Compile-Time Memory Profiles

| Profile | Target MCUs | Static Library `.bss` | Included Capabilities |
| :--- | :--- | :---: | :--- |
| **`OC_PROFILE_TINY`** (`1`) | 8-bit AVR (`ATmega328`), ATtiny, Cortex-M0 | **`0 B`** | Analytical SDF primitives, Rvachev R-functions, normals, conservative raycast, zero-buffer triangle & Binary STL streaming |
| **`OC_PROFILE_COMPACT`** (`2`) | ESP32-C3, RP2040, STM32F4, RV32 | `29,900 B` (`~29.2 KB`) | `TINY` + fixed `oc_solid_t` (`512V / 768T`), `10³` Surface Nets, feature-edge streaming, `oc_scene_t` CSG |
| **`OC_PROFILE_FULL`** (`3`) | ESP32-S3, Teensy 4, Linux / Host | `64,092 B` (`~62.6 KB`) | `COMPACT` + `1024V / 1600T`, `14³` Surface Nets, optional opt-in CDML v1.0 export (`-DOC_ENABLE_CDML_EXPORT=1`) |

## What Works Today vs. Current Limitations

- **Available now:**
  - Zero-heap freestanding C99 API (`opencad_edge.h`) and optional header-only C++17 fluent builder (`opencad_edge.hpp`).
  - Analytical SDF collision checks, smooth R-function unions/subtractions/intersections, polygon2D extrusions, conservative raycasting (`0.5×` R-function Lipschitz step + bisection), and streaming Binary STL emission.
  - Watertight (`openE == 0`) fixed-arena B-Rep primitives and coarse Surface Nets CSG meshing on `COMPACT` and `FULL` profiles.
  - Registry manifests (`library.json`, `library.properties`, `idf_component.yml`, `CMakeLists.txt`) verified via CI across all 3 profiles, plus automated `git subtree split` mirroring to standalone `opencad-edge`.
- **Not included yet:**
  - NURBS curve/surface evaluation, 2D Householder QR constraint solving, AP214 STEP import/export, or on-device CDML parsing (only optional XML export is available when `-DOC_ENABLE_CDML_EXPORT=1`).

See the [Embedded & Microcontroller Usage Guide](/guide/edge-sdk) to get started carefully in C99 or C++17, and track milestones in the [Changelog](/announcements/changelog).
