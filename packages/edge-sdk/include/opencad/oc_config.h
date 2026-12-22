#ifndef OPENCAD_OC_CONFIG_H
#define OPENCAD_OC_CONFIG_H

#include <stdint.h>

#define OC_VERSION_MAJOR 1
#define OC_VERSION_MINOR 0
#define OC_VERSION_PATCH 0

#define OC_PROFILE_TINY    1
#define OC_PROFILE_COMPACT 2
#define OC_PROFILE_FULL    3

#if defined(OC_PROFILE) && (OC_PROFILE == 0)
#undef OC_PROFILE
#endif

#ifndef OC_PROFILE
  #if defined(__AVR__) || defined(__ARM_ARCH_6M__)
    #define OC_PROFILE OC_PROFILE_TINY
  #elif defined(ESP_PLATFORM) || defined(ARDUINO_ARCH_ESP32) || defined(ARDUINO_ARCH_RP2040) || defined(STM32F4) || defined(__riscv)
    #define OC_PROFILE OC_PROFILE_COMPACT
  #else
    #define OC_PROFILE OC_PROFILE_FULL
  #endif
#endif

#if OC_PROFILE == OC_PROFILE_TINY
  #ifndef OC_ENABLE_MESH
    #define OC_ENABLE_MESH 0
  #endif
  #ifndef OC_ENABLE_SURFACENETS
    #define OC_ENABLE_SURFACENETS 0
  #endif
  #ifndef OC_ENABLE_SCENE
    #define OC_ENABLE_SCENE 0
  #endif
  #ifndef OC_ENABLE_CDML_EXPORT
    #define OC_ENABLE_CDML_EXPORT 0
  #endif
  #ifndef OC_MAX_POLY_PTS
    #define OC_MAX_POLY_PTS 16
  #endif
  #ifndef OC_MAX_NODES
    #define OC_MAX_NODES 8
  #endif
#elif OC_PROFILE == OC_PROFILE_COMPACT
  #ifndef OC_ENABLE_MESH
    #define OC_ENABLE_MESH 1
  #endif
  #ifndef OC_ENABLE_SURFACENETS
    #define OC_ENABLE_SURFACENETS 1
  #endif
  #ifndef OC_ENABLE_SCENE
    #define OC_ENABLE_SCENE 1
  #endif
  #ifndef OC_ENABLE_CDML_EXPORT
    #define OC_ENABLE_CDML_EXPORT 0
  #endif
  #ifndef OC_MAX_VERTS
    #define OC_MAX_VERTS 512
  #endif
  #ifndef OC_MAX_TRIS
    #define OC_MAX_TRIS 768
  #endif
  #ifndef OC_EDGE_HT_SIZE
    #define OC_EDGE_HT_SIZE 2048u
  #endif
  #ifndef OC_SURFACENETS_MAX_GRID
    #define OC_SURFACENETS_MAX_GRID 10
  #endif
  #ifndef OC_MAX_POLY_PTS
    #define OC_MAX_POLY_PTS 32
  #endif
  #ifndef OC_MAX_NODES
    #define OC_MAX_NODES 8
  #endif
#else /* OC_PROFILE_FULL */
  #ifndef OC_ENABLE_MESH
    #define OC_ENABLE_MESH 1
  #endif
  #ifndef OC_ENABLE_SURFACENETS
    #define OC_ENABLE_SURFACENETS 1
  #endif
  #ifndef OC_ENABLE_SCENE
    #define OC_ENABLE_SCENE 1
  #endif
  #ifndef OC_ENABLE_CDML_EXPORT
    #define OC_ENABLE_CDML_EXPORT 0
  #endif
  #ifndef OC_MAX_VERTS
    #define OC_MAX_VERTS 1024
  #endif
  #ifndef OC_MAX_TRIS
    #define OC_MAX_TRIS 1600
  #endif
  #ifndef OC_EDGE_HT_SIZE
    #define OC_EDGE_HT_SIZE 4096u
  #endif
  #ifndef OC_SURFACENETS_MAX_GRID
    #define OC_SURFACENETS_MAX_GRID 14
  #endif
  #ifndef OC_MAX_POLY_PTS
    #define OC_MAX_POLY_PTS 64
  #endif
  #ifndef OC_MAX_NODES
    #define OC_MAX_NODES 8
  #endif
#endif

typedef uint32_t oc_topo_id_t;

/* ------------------------------------------------------------------------- */
/* Synced Runtime Kernel Configuration ABI (matches abi/cad_kernel.h v1)     */
/* ------------------------------------------------------------------------- */
#define CAD_KERNEL_CONFIG_ABI_VERSION 1u

#ifdef __cplusplus
extern "C" {
#endif

typedef struct cad_kernel_config_s {
  uint32_t struct_size;
  uint32_t abi_version;
  uint32_t default_octree_depth;
  uint32_t max_octree_depth;
  double   default_qef_reg;
  uint32_t sharp_edge_recovery;
  uint32_t fold_repair_iters;
  float    default_chord_tol_mm;
  float    default_angle_tol_rad;
  uint32_t sliver_cleanup_passes;
  float    viewport_crease_angle_deg;
  uint64_t max_wasm_memory_bytes;
  uint32_t max_active_leaves;
  uint32_t max_output_triangles;
  uint32_t max_solver_iterations;
  uint32_t eval_fuel_limit;
} cad_kernel_config_t;

/**
 * Initialize/update Edge runtime config with HardCeilings clamping.
 * Returns 0 (OK) on success, 1 (INVALID_ARGUMENT) on bad abi_version.
 */
int cad_kernel_init_with_config(const cad_kernel_config_t *cfg);

/** Read back the active clamped Edge runtime configuration. */
cad_kernel_config_t cad_kernel_get_effective_config_struct(void);

/**
 * Clear active runtime scratch/session state while preserving the initialized
 * Edge runtime configuration. Returns 0 (OK).
 */
int cad_kernel_clear(void);

#ifdef __cplusplus
}
#endif

#endif /* OPENCAD_OC_CONFIG_H */
