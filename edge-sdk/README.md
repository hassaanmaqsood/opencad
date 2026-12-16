# `opencad-edge` (`packages/edge-sdk`)

> [!WARNING]
> **Experimental Build:** `opencad-edge` is an early experimental microcontroller extraction of OpenCAD's geometric primitives and Rvachev R-function CSG formulas. APIs and compile-time profile defaults may change before `v2.0`. It uses single-precision `float` arithmetic and coarse fixed-grid Surface Nets rather than the full `f64` Shewchuk/NURBS/STEP Zig kernel, so it is not intended for precision CNC tooling or safety-critical workloads. Always place `oc_solid_t` / `oc_scene_t` in `static` storage rather than small RTOS task stacks.

Zero-heap, freestanding **C99 / C++17** B-Rep and Implicit R-function CAD kernel for microcontrollers (**ESP32 / ESP32-C3 / ESP32-S3, AVR, RISC-V, RP2040, STM32, ARM Cortex-M**) — usable directly from code without CDML, display drivers, or dynamic memory allocation.

## Installation

- **PlatformIO (`platformio.ini`):**
  ```ini
  lib_deps =
    https://github.com/hassaanmaqsood/opencad-edge.git#v1.0.0
  ```
- **Arduino IDE / CLI:** Zip this directory (`opencad-edge-arduino.zip`) or install via `library.properties` (`#include <opencad_edge.h>`).
- **ESP-IDF:** Reference via `idf_component.yml` or drop into `components/opencad-edge`.
- **CMake (RISC-V / STM32 / RP2040 / Host):**
  ```cmake
  add_subdirectory(opencad-edge)
  target_link_libraries(my_firmware PRIVATE opencad::edge)
  ```

## Code-First Quickstart (No CDML Required)

### C99 SDF & Zero-Buffer Streaming (AVR / `OC_PROFILE_TINY`)

```c
#include <opencad_edge.h>

float bracket_sdf(oc_vec3_t p, void *user) {
  (void)user;
  return oc_r_subtract(
    oc_sdf_box(p, oc_v3(10.0f, 7.0f, 4.0f)),
    oc_sdf_cylinder(p, 4.0f, 5.0f)
  );
}
```

### C++17 Fluent CSG + Watertight Meshing (`OC_PROFILE_COMPACT` / `OC_PROFILE_FULL`)

```cpp
#include <opencad_edge.hpp>

static oc::Scene scene;
static oc::Solid solid;

void build_part() {
  scene.clear()
       .addBox(oc::v3(0, 0, 0), oc::v3(24, 18, 8), OC_OP_UNION)
       .addCylinder(oc::v3(0, 0, 0), 5.0f, 12.0f, 16, OC_OP_DIFF)
       .addTorus(oc::v3(0, 0, 4), 6.5f, 1.4f, OC_OP_FILLET);
  scene.evaluate(solid);
}
```

## Compile-Time Memory Profiles (`-DOC_PROFILE=...`)

| Profile | Value | Typical MCUs | Included Features | Static Library `.bss` |
| :--- | :---: | :--- | :--- | :---: |
| `OC_PROFILE_TINY` | `1` | AVR (`ATmega328`), ATtiny, Cortex-M0 | R-function CSG SDF, normals, raycast, streaming primitives + Binary STL (`oc_stream.h`) | **0 B** |
| `OC_PROFILE_COMPACT` | `2` | ESP32-C3, RP2040, STM32F4, RV32 | `TINY` + fixed `oc_solid_t` (`512V`/`768T`), `10^3` Surface Nets, feature edges, `oc_scene` | ~29.2 KB (`29,900 B`) |
| `OC_PROFILE_FULL` | `3` | ESP32-S3, Teensy 4, Linux/Host | `COMPACT` + `1024V`/`1600T`, `14^3` Surface Nets, optional CDML (`-DOC_ENABLE_CDML_EXPORT=1`) | ~62.6 KB (`64,092 B`) |

## Distribution Architecture

`opencad-edge` is authored inside the main `open-cad` monorepo at `packages/edge-sdk/` and automatically verified & mirrored by `.github/workflows/edge-sdk-release.yml` via `git subtree split` to a standalone package repository (`opencad-edge`) for SemVer releases (`edge-v*` -> `v*`) and single-click PlatformIO / Arduino / ESP-IDF / CMake consumption.
