//! Pre-compile kernel configuration loaded from `opencad.config.json` via `build.zig` (`build_config`).
//! All parameters are validated against compile-time fail-safe ceilings so misconfigured builds cannot
//! trigger runaway memory allocation or infinite solver loops on a user's machine.

const std = @import("std");
const bc = @import("build_config");

// ============================================================================
// Implicit Field & Manifold Dual Contouring Parameters
// ============================================================================

pub const min_octree_depth: u5 = bc.min_octree_depth;
pub const max_octree_depth: u5 = bc.max_octree_depth;
pub const default_octree_depth: u5 = bc.default_octree_depth;

/// Aspect ratio threshold (max_span / min_span) above which long axes tile extra root octrees
/// to keep leaf voxels near-isotropic (avoiding thin-crest pancake artifacts).
pub const anisotropic_aspect_threshold: f64 = bc.anisotropic_aspect_threshold;

/// Hard fail-safe cap on per-axis root-tile multiplier (1 = disabled, up to 4x cells on long axes).
pub const max_anisotropic_axis_multiplier: usize = bc.max_anisotropic_axis_multiplier;

/// Hard fail-safe cap on total octree leaf grid cells after anisotropic root tiling.
pub const max_anisotropic_grid_cells: usize = bc.max_anisotropic_grid_cells;

pub const default_qef_reg: f64 = bc.default_qef_reg;
pub const qef_svd_tol: f64 = bc.qef_svd_tol;
pub const qef_smooth_trust_margin: f64 = bc.qef_smooth_trust_margin;
pub const qef_crease_trust_margin: f64 = bc.qef_crease_trust_margin;
pub const qef_crease_gauss_newton_iters: usize = bc.qef_crease_gauss_newton_iters;
pub const qef_surface_newton_iters: usize = bc.qef_surface_newton_iters;
pub const qef_crease_surface_fallback_tol: f64 = bc.qef_crease_surface_fallback_tol;

pub const quad_isosurface_tie_tol: f64 = bc.quad_isosurface_tie_tol;
pub const quad_quality_tie_tol: f64 = bc.quad_quality_tie_tol;

pub const sharp_edge_recovery_enabled: bool = bc.sharp_edge_recovery_enabled;
pub const sharp_edge_recovery_cos_threshold: f64 = bc.sharp_edge_recovery_cos_threshold;
pub const sharp_edge_recovery_sdf_tol: f64 = bc.sharp_edge_recovery_sdf_tol;

pub const singularity_probe_delta_mm: f64 = bc.singularity_probe_delta_mm;
pub const singularity_neighbor_threshold: f64 = bc.singularity_neighbor_threshold;
pub const fold_repair_enabled: bool = bc.fold_repair_enabled;
pub const fold_repair_iters: usize = bc.fold_repair_iters;
pub const fold_repair_qef_weight: f64 = bc.fold_repair_qef_weight;
pub const fold_repair_needle_fraction: f64 = bc.fold_repair_needle_fraction;

// ============================================================================
// Tessellation & Manifold Sliver Cleanup Parameters
// ============================================================================

pub const default_chord_tol_mm: f32 = bc.default_chord_tol_mm;
pub const default_angle_tol_rad: f32 = bc.default_angle_tol_rad;
pub const sliver_cleanup_enabled: bool = bc.sliver_cleanup_enabled;
pub const sliver_cleanup_passes: usize = bc.sliver_cleanup_passes;
pub const sliver_flip_quality_threshold: f64 = bc.sliver_flip_quality_threshold;

// ============================================================================
// Analytic / Merged-Face AP214 STEP Export Parameters
// ============================================================================

pub const step_cylinder_fit_tol_mm: f64 = bc.step_cylinder_fit_tol_mm;
pub const step_planar_normal_dot_tol: f64 = bc.step_planar_normal_dot_tol;
pub const step_coplanar_dist_tol_mm: f64 = bc.step_coplanar_dist_tol_mm;

// ============================================================================
// Viewport & WASM Memory Metadata
// ============================================================================

pub const viewport_crease_normals_angle_deg: f32 = bc.viewport_crease_normals_angle_deg;
pub const wasm_initial_memory_pages: u32 = bc.wasm_initial_memory_pages;
pub const wasm_max_memory_pages: u32 = bc.wasm_max_memory_pages;

// ============================================================================
// Compile-Time Fail-Safe Invariant Checks
// ============================================================================

comptime {
    if (min_octree_depth < 2 or max_octree_depth > 7 or min_octree_depth > max_octree_depth) {
        @compileError("opencad.config.json: octree depth bounds must satisfy 2 <= min <= max <= 7");
    }
    if (default_octree_depth < min_octree_depth or default_octree_depth > max_octree_depth) {
        @compileError("opencad.config.json: default_octree_depth must lie within [min_octree_depth, max_octree_depth]");
    }
    if (max_anisotropic_axis_multiplier < 1 or max_anisotropic_axis_multiplier > 4) {
        @compileError("opencad.config.json: max_anisotropic_axis_multiplier must be within 1..4 for memory safety");
    }
    if (max_anisotropic_grid_cells < 4_096 or max_anisotropic_grid_cells > 524_288) {
        @compileError("opencad.config.json: max_anisotropic_grid_cells must be within 4096..524288 for memory safety");
    }
    if (qef_crease_gauss_newton_iters > 12 or qef_surface_newton_iters > 24) {
        @compileError("opencad.config.json: Newton iteration budgets exceed fail-safe ceiling");
    }
    if (sliver_cleanup_passes > 16) {
        @compileError("opencad.config.json: sliver_cleanup_passes exceeds fail-safe ceiling (16)");
    }
    if (fold_repair_iters > 16) {
        @compileError("opencad.config.json: fold_repair_iters exceeds fail-safe ceiling (16)");
    }
    if (wasm_initial_memory_pages < 64 or wasm_max_memory_pages > 4096 or wasm_initial_memory_pages > wasm_max_memory_pages) {
        @compileError("opencad.config.json: WASM memory pages must satisfy 64 <= initial <= max <= 4096");
    }
}

test "Pre-compile config invariants and fail-safe bounds" {
    try std.testing.expect(default_octree_depth >= min_octree_depth);
    try std.testing.expect(default_octree_depth <= max_octree_depth);
    try std.testing.expect(default_qef_reg > 0.0);
    try std.testing.expect(max_anisotropic_grid_cells >= 4_096 and max_anisotropic_grid_cells <= 524_288);
    try std.testing.expect(qef_crease_trust_margin >= qef_smooth_trust_margin);
    try std.testing.expect(viewport_crease_normals_angle_deg >= 5.0 and viewport_crease_normals_angle_deg <= 85.0);
}
