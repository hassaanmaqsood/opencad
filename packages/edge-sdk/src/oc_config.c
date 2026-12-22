#include "opencad/oc_config.h"
#include <stddef.h>

static cad_kernel_config_t g_edge_cfg;
static int g_edge_cfg_initialized = 0;

static uint32_t clamp_u32(uint32_t v, uint32_t lo, uint32_t hi) {
  if (v < lo) return lo;
  if (v > hi) return hi;
  return v;
}

static uint64_t clamp_u64(uint64_t v, uint64_t lo, uint64_t hi) {
  if (v < lo) return lo;
  if (v > hi) return hi;
  return v;
}

static float clamp_f32(float v, float lo, float hi) {
  if (v < lo) return lo;
  if (v > hi) return hi;
  return v;
}

static double clamp_f64(double v, double lo, double hi) {
  if (v < lo) return lo;
  if (v > hi) return hi;
  return v;
}

static cad_kernel_config_t edge_default_config(void) {
  cad_kernel_config_t d;
  d.struct_size = (uint32_t)sizeof(cad_kernel_config_t);
  d.abi_version = CAD_KERNEL_CONFIG_ABI_VERSION;
  d.default_octree_depth = 5u;
  d.max_octree_depth = 6u;
  d.default_qef_reg = 1e-4;
  d.sharp_edge_recovery = 1u;
  d.fold_repair_iters = 8u;
  d.default_chord_tol_mm = 0.05f;
  d.default_angle_tol_rad = 0.10f;
  d.sliver_cleanup_passes = 4u;
  d.viewport_crease_angle_deg = 48.0f;
  d.max_wasm_memory_bytes = 512ULL * 1024ULL * 1024ULL;
  d.max_active_leaves = 500000u;
  d.max_output_triangles = 1000000u;
  d.max_solver_iterations = 500u;
  d.eval_fuel_limit = 50000000u;
  return d;
}

int cad_kernel_init_with_config(const cad_kernel_config_t *cfg) {
  cad_kernel_config_t eff = edge_default_config();
  if (cfg != NULL) {
    if (cfg->abi_version != 0u && cfg->abi_version != CAD_KERNEL_CONFIG_ABI_VERSION) {
      return 1;
    }
    if (cfg->struct_size != 0u && cfg->struct_size < (uint32_t)(sizeof(uint32_t) * 2u)) {
      return 1;
    }
    if (cfg->max_octree_depth > 0u) {
      eff.max_octree_depth = clamp_u32(cfg->max_octree_depth, 2u, 7u);
    }
    if (cfg->default_octree_depth > 0u) {
      eff.default_octree_depth = clamp_u32(cfg->default_octree_depth, 2u, eff.max_octree_depth);
    }
    if (cfg->default_qef_reg > 0.0) {
      eff.default_qef_reg = clamp_f64(cfg->default_qef_reg, 1e-8, 1e-1);
    }
    if (cfg->sharp_edge_recovery == 1u || cfg->sharp_edge_recovery == 2u) {
      eff.sharp_edge_recovery = cfg->sharp_edge_recovery;
    }
    if (cfg->fold_repair_iters > 0u) {
      eff.fold_repair_iters = clamp_u32(cfg->fold_repair_iters, 1u, 16u);
    }
    if (cfg->default_chord_tol_mm > 0.0f) {
      eff.default_chord_tol_mm = clamp_f32(cfg->default_chord_tol_mm, 1e-4f, 10.0f);
    }
    if (cfg->default_angle_tol_rad > 0.0f) {
      eff.default_angle_tol_rad = clamp_f32(cfg->default_angle_tol_rad, 1e-3f, 1.5f);
    }
    if (cfg->sliver_cleanup_passes > 0u) {
      eff.sliver_cleanup_passes = clamp_u32(cfg->sliver_cleanup_passes, 1u, 16u);
    }
    if (cfg->viewport_crease_angle_deg > 0.0f) {
      eff.viewport_crease_angle_deg = clamp_f32(cfg->viewport_crease_angle_deg, 5.0f, 85.0f);
    }
    if (cfg->max_wasm_memory_bytes > 0u) {
      eff.max_wasm_memory_bytes = clamp_u64(cfg->max_wasm_memory_bytes, 8ULL * 1024ULL * 1024ULL, 512ULL * 1024ULL * 1024ULL);
    }
    if (cfg->max_active_leaves > 0u) {
      eff.max_active_leaves = clamp_u32(cfg->max_active_leaves, 64u, 2000000u);
    }
    if (cfg->max_output_triangles > 0u) {
      eff.max_output_triangles = clamp_u32(cfg->max_output_triangles, 32u, 2000000u);
    }
    if (cfg->max_solver_iterations > 0u) {
      eff.max_solver_iterations = clamp_u32(cfg->max_solver_iterations, 1u, 5000u);
    }
    if (cfg->eval_fuel_limit > 0u) {
      eff.eval_fuel_limit = clamp_u32(cfg->eval_fuel_limit, 1u, 2000000000u);
    }
  }
  g_edge_cfg = eff;
  g_edge_cfg_initialized = 1;
  return 0;
}

cad_kernel_config_t cad_kernel_get_effective_config_struct(void) {
  if (!g_edge_cfg_initialized) {
    (void)cad_kernel_init_with_config(NULL);
  }
  return g_edge_cfg;
}

int cad_kernel_clear(void) {
  if (!g_edge_cfg_initialized) {
    (void)cad_kernel_init_with_config(NULL);
  }
  return 0;
}
