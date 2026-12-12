# Embedded & Microcontroller Usage (`opencad-edge`)

::: warning EXPERIMENTAL BUILD
`opencad-edge` (`packages/edge-sdk`) is an **experimental embedded build** extracted for microcontrollers. Expect API changes before `v2.0`.

- Evaluates single-precision `float` SDFs and coarse static-grid Surface Nets rather than the full `f64` Zig/WASM B-Rep + NURBS + STEP kernel.
- Uses fixed compile-time arrays with zero `malloc`/`free`; exceeding `OC_MAX_VERTS` or `OC_MAX_TRIS` returns `false` cleanly instead of allocating.
- **Always validate RAM and RTOS stack margins** on target hardware, and declare `oc_solid_t` / `oc_scene_t` as `static` rather than on a small task stack.
:::

## 1. Overview & Design Goals

- **Code-first C99 & C++17 (no CDML required):** Model directly with C functions (`oc_sdf_*`, `oc_stream_*`, `oc_scene_*`) or the header-only C++17 wrapper (`oc::Scene`, `oc::Solid`). CDML v1.0 serialization is off by default (`OC_ENABLE_CDML_EXPORT = 0`).
- **Freestanding & Zero-Heap:** Standard C99 headers only (`<stdint.h>`, `<stddef.h>`, `<stdbool.h>`, `<math.h>`). No `<Arduino.h>`, STL containers, exceptions, RTTI, or renderer dependencies inside the core library.
- **Renderer- & Peripheral-Agnostic:** Emits triangles (`oc_tri_sink_fn`), feature edges (`oc_edge_sink_fn`), and Binary STL bytes (`oc_byte_sink_fn`) through simple callbacks so you can feed OLEDs, UART, SD cards, DMA, or collision loops directly.

## 2. Installation

- **PlatformIO (`platformio.ini`):**
  ```ini
  lib_deps =
    https://github.com/hassaanmaqsood/opencad-edge.git#v1.0.0
  ```
  Or reference `packages/edge-sdk` directly inside the monorepo via `lib_extra_dirs` / local path dependency.
- **Arduino IDE / CLI:** Use the `opencad-edge-arduino.zip` CI build artifact (or copy `packages/edge-sdk`) via `library.properties` (`#include <opencad_edge.h>`).
- **ESP-IDF:** Add via `idf_component.yml` (`esp32`, `esp32s2`, `esp32s3`, `esp32c3`, `esp32c6`, `esp32h2`).
- **CMake (RISC-V / STM32 / RP2040 / Host):**
  ```cmake
  add_subdirectory(packages/edge-sdk)
  target_link_libraries(my_firmware PRIVATE opencad::edge)
  ```

## 3. Choosing a Memory Profile (`-DOC_PROFILE=...`)

`include/opencad/oc_config.h` auto-selects a profile from target compiler macros (`__AVR__`, `__ARM_ARCH_6M__`, `ESP_PLATFORM`, `ARDUINO_ARCH_RP2040`, `__riscv`), or you can pin `-DOC_PROFILE=1|2|3` explicitly:

| Profile | Value | Typical Targets | Library `.bss` | Included Features |
| :--- | :---: | :--- | :---: | :--- |
| **`OC_PROFILE_TINY`** | `1` | AVR (`ATmega328`), ATtiny, Cortex-M0 | **`0 B`** | Analytical SDF primitives, Rvachev R-functions, gradient normals, raycast, zero-buffer streaming primitives & Binary STL (`oc_stream.h`) |
| **`OC_PROFILE_COMPACT`** | `2` | ESP32-C3, RP2040, STM32F4, RV32 | `29,900 B` (`~29.2 KB`) | `TINY` + fixed `oc_solid_t` (`512V / 768T`), `10³` Surface Nets, feature-edge extraction (`OC_EDGE_HT_SIZE = 2048`), `oc_scene_t` |
| **`OC_PROFILE_FULL`** | `3` | ESP32-S3, Teensy 4, Linux / Host | `64,092 B` (`~62.6 KB`) | `COMPACT` + `1024V / 1600T`, `14³` Surface Nets, `OC_EDGE_HT_SIZE = 4096`, optional CDML export |

Every limit macro (`OC_MAX_VERTS`, `OC_MAX_TRIS`, `OC_EDGE_HT_SIZE`, `OC_SURFACENETS_MAX_GRID`, `OC_MAX_POLY_PTS`, `OC_MAX_NODES`, `OC_ENABLE_MESH`, `OC_ENABLE_SURFACENETS`, `OC_ENABLE_SCENE`, `OC_ENABLE_CDML_EXPORT`) is wrapped in `#ifndef` and can be tuned individually via compiler `-D` flags.

## 4. C99 Quickstart (`OC_PROFILE_TINY` — AVR & Ultra-Low-RAM MCUs)

With `OC_PROFILE=1`, no static mesh or Surface Nets grid buffers are compiled (`0 B` library `.bss`), making SDF clearance checks, robotics raycasts, and zero-buffer Binary STL streaming safe on `2 KB` SRAM AVR targets:

```c
#define OC_PROFILE 1
#include <opencad_edge.h>

static float bracket_sdf(oc_vec3_t p, void *user) {
  (void)user;
  return oc_r_subtract(
    oc_sdf_box(p, oc_v3(10.0f, 7.0f, 4.0f)),
    oc_sdf_cylinder(p, 4.0f, 5.0f)
  );
}

static bool count_tri(oc_vec3_t v0, oc_vec3_t v1, oc_vec3_t v2,
                      oc_topo_id_t face_id, void *user) {
  (void)v0; (void)v1; (void)v2; (void)face_id;
  (*(uint32_t *)user)++;
  return true;
}

void check_geometry(void) {
  float d_bore = bracket_sdf(oc_v3(0.0f, 0.0f, 0.0f), NULL); /* > 0 inside hole */
  oc_vec3_t n  = oc_sdf_normal(bracket_sdf, NULL, oc_v3(4.0f, 0.0f, 0.0f), 1e-3f);

  float hit_t = 0.0f;
  bool hit = oc_sdf_raycast(bracket_sdf, NULL,
                            oc_v3(20.0f, 0.0f, 0.0f), oc_v3(-1.0f, 0.0f, 0.0f),
                            30.0f, 48, 1e-3f, &hit_t, NULL);

  uint32_t tri_count = 0;
  oc_stream_box(oc_v3(0, 0, 0), oc_v3(20, 14, 8), 1u, count_tri, &tri_count);
  (void)d_bore; (void)n; (void)hit;
}
```

## 5. C++17 Fluent Quickstart (`OC_PROFILE_COMPACT` / `OC_PROFILE_FULL`)

Include `opencad_edge.hpp` for a thin header-only C++17 builder over `oc_scene_t` and `oc_solid_t` (still zero heap, zero STL):

```cpp
#include <opencad_edge.hpp>
#include <stdio.h>

static bool count_edge(oc_vec3_t a, oc_vec3_t b, oc_edge_kind_t kind, void *user) {
  (void)a; (void)b; (void)kind;
  (*(uint32_t *)user)++;
  return true;
}

int build_bracket(void) {
  static oc::Scene scene;
  static oc::Solid solid;

  scene.clear()
       .addBox(oc::v3(0.0f, 0.0f, 0.0f), oc::v3(24.0f, 18.0f, 8.0f), OC_OP_UNION)
       .addCylinder(oc::v3(0.0f, 0.0f, 0.0f), 5.0f, 12.0f, 16, OC_OP_DIFF)
       .addTorus(oc::v3(0.0f, 0.0f, 4.0f), 6.5f, 1.4f, OC_OP_FILLET);

  if (!scene.evaluate(solid)) return 1;

  uint32_t open_edges = solid.openEdges();
  uint32_t feat_edges = 0;
  solid.streamFeatureEdges(38.0f, count_edge, &feat_edges);

  printf("V=%u T=%u openE=%u featE=%u vol=%.2f mm^3\n",
         (unsigned)solid.raw.vert_count, (unsigned)solid.raw.tri_count,
         (unsigned)open_edges, (unsigned)feat_edges, solid.volume());
  return (open_edges == 0u) ? 0 : 2;
}
```

## 6. Optional CDML Export

CDML XML export is compiled out by default (`OC_ENABLE_CDML_EXPORT = 0`) to save Flash and avoid `<stdio.h>` formatting overhead. Pass `-DOC_ENABLE_CDML_EXPORT=1` (or enable `-DOC_ENABLE_CDML_EXPORT=ON` in CMake) when you want `oc_scene_export_cdml(...)` / `scene.exportCdml(...)` on `COMPACT` or `FULL` profiles.

## 7. Embedded Caveats & Hardware Notes

- **Use `static` / global storage for `oc_solid_t` and `oc_scene_t`:** On `FULL` (`1024` vertices / `1600` triangles), one `oc_solid_t` is ~`28 KB`; putting it on an 8 KB RTOS task stack causes an immediate stack overflow.
- **Avoid boot-strapping pins for peripherals (ESP32-C3):** Do not attach unpowered or pulled-low I2C/SPI devices to boot-strapping pins such as `GPIO9` (`BOOT`) or `GPIO8`, as pulling `GPIO9` low on reset forces USB download boot instead of running application Flash.
- **Mesh capacity vs. TPMS lattices:** High-frequency TPMS lattices inside `OC_PROFILE_COMPACT` (`OC_MAX_TRIS = 768`) can exceed the fixed triangle budget at higher grid counts; use coarser lattice cells, `OC_PROFILE_FULL`, or increase `-DOC_MAX_VERTS` / `-DOC_MAX_TRIS`.
