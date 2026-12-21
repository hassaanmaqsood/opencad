//! Kernel configuration system with 4-tier precedence:
//!   Tier 1: Host Hard Ceilings (`comptime HardCeilings`) — immutable fail-safe envelope
//!   Tier 2: Per-Model CDML `<config>` / `<solver-policy>` override (clamped to HardCeilings)
//!   Tier 3: Runtime Initialization Config (`cad_kernel_init_with_config` / `cad_kernel_init_json`)
//!   Tier 4: Pre-Compile Config (`opencad.config.json` via `build_config`)

const std = @import("std");
const bc = @import("build_config");
const c_abi = @import("c_abi.zig");

// ============================================================================
// Tier 1: Immutable Compile-Time Hard Ceilings (Fail-Safe Envelope)
// ============================================================================

pub const HardCeilings = struct {
    pub const min_octree_depth: u5 = 2;
    pub const max_octree_depth: u5 = 7;
    pub const max_adaptive_octree_depth: u5 = 8;
    pub const max_anisotropic_axis_multiplier: usize = 4;
    pub const min_anisotropic_grid_cells: usize = 4_096;
    pub const max_anisotropic_grid_cells: usize = 524_288;
    pub const min_qef_reg: f64 = 1e-8;
    pub const max_qef_reg: f64 = 1e-1;
    pub const max_qef_crease_gauss_newton_iters: usize = 12;
    pub const max_qef_surface_newton_iters: usize = 24;
    pub const max_fold_repair_iters: usize = 16;
    pub const max_sliver_cleanup_passes: usize = 16;
    pub const min_chord_tol_mm: f32 = 1e-4;
    pub const max_chord_tol_mm: f32 = 10.0;
    pub const min_angle_tol_rad: f32 = 1e-3;
    pub const max_angle_tol_rad: f32 = 1.5;
    pub const min_crease_angle_deg: f32 = 5.0;
    pub const max_crease_angle_deg: f32 = 85.0;
    pub const min_wasm_memory_bytes: u64 = 8 * 1024 * 1024; // 8 MiB
    pub const max_wasm_memory_bytes: u64 = 512 * 1024 * 1024; // 512 MiB
    pub const min_active_leaves: u32 = 64;
    pub const max_active_leaves: u32 = 2_000_000;
    pub const min_output_triangles: u32 = 32;
    pub const max_output_triangles: u32 = 2_000_000;
    pub const min_solver_iterations: u32 = 1;
    pub const max_solver_iterations: u32 = 5_000;
    pub const max_eval_fuel_limit: u32 = 2_000_000_000;
    pub const min_wasm_memory_pages: u32 = 64;
    pub const max_wasm_memory_pages: u32 = 8192;
};

// ============================================================================
// Compiled Metadata Constants
// ============================================================================

pub const wasm_initial_memory_pages: u32 = bc.wasm_initial_memory_pages;
pub const wasm_max_memory_pages: u32 = bc.wasm_max_memory_pages;

// ============================================================================
// Mutable Runtime Configuration (Tiers 2–4)
// ============================================================================

pub const RuntimeConfig = struct {
    min_octree_depth: u5 = bc.min_octree_depth,
    max_octree_depth: u5 = bc.max_octree_depth,
    default_octree_depth: u5 = bc.default_octree_depth,

    anisotropic_aspect_threshold: f64 = bc.anisotropic_aspect_threshold,
    max_anisotropic_axis_multiplier: usize = bc.max_anisotropic_axis_multiplier,
    max_anisotropic_grid_cells: usize = bc.max_anisotropic_grid_cells,

    default_qef_reg: f64 = bc.default_qef_reg,
    qef_svd_tol: f64 = bc.qef_svd_tol,
    qef_smooth_trust_margin: f64 = bc.qef_smooth_trust_margin,
    qef_crease_trust_margin: f64 = bc.qef_crease_trust_margin,
    qef_crease_gauss_newton_iters: usize = bc.qef_crease_gauss_newton_iters,
    qef_surface_newton_iters: usize = bc.qef_surface_newton_iters,
    qef_crease_surface_fallback_tol: f64 = bc.qef_crease_surface_fallback_tol,

    quad_isosurface_tie_tol: f64 = bc.quad_isosurface_tie_tol,
    quad_quality_tie_tol: f64 = bc.quad_quality_tie_tol,

    sharp_edge_recovery_enabled: bool = bc.sharp_edge_recovery_enabled,
    sharp_edge_recovery_cos_threshold: f64 = bc.sharp_edge_recovery_cos_threshold,
    sharp_edge_recovery_sdf_tol: f64 = bc.sharp_edge_recovery_sdf_tol,

    singularity_probe_delta_mm: f64 = bc.singularity_probe_delta_mm,
    singularity_neighbor_threshold: f64 = bc.singularity_neighbor_threshold,
    fold_repair_enabled: bool = bc.fold_repair_enabled,
    fold_repair_iters: usize = bc.fold_repair_iters,
    fold_repair_qef_weight: f64 = bc.fold_repair_qef_weight,
    fold_repair_needle_fraction: f64 = bc.fold_repair_needle_fraction,

    default_chord_tol_mm: f32 = bc.default_chord_tol_mm,
    default_angle_tol_rad: f32 = bc.default_angle_tol_rad,
    sliver_cleanup_enabled: bool = bc.sliver_cleanup_enabled,
    sliver_cleanup_passes: usize = bc.sliver_cleanup_passes,
    sliver_flip_quality_threshold: f64 = bc.sliver_flip_quality_threshold,

    step_cylinder_fit_tol_mm: f64 = bc.step_cylinder_fit_tol_mm,
    step_planar_normal_dot_tol: f64 = bc.step_planar_normal_dot_tol,
    step_coplanar_dist_tol_mm: f64 = bc.step_coplanar_dist_tol_mm,

    viewport_crease_normals_angle_deg: f32 = bc.viewport_crease_normals_angle_deg,

    // Resource Guardrails
    max_wasm_memory_bytes: u64 = @as(u64, bc.wasm_max_memory_pages) * 65536,
    max_active_leaves: u32 = 500_000,
    max_output_triangles: u32 = 1_000_000,
    max_solver_iterations: u32 = 500,
    eval_fuel_limit: u32 = 50_000_000,

    pub fn defaults() RuntimeConfig {
        var cfg = RuntimeConfig{};
        cfg.clampToHardCeilings();
        return cfg;
    }

    pub fn clampToHardCeilings(self: *RuntimeConfig) void {
        self.min_octree_depth = std.math.clamp(self.min_octree_depth, HardCeilings.min_octree_depth, HardCeilings.max_octree_depth);
        self.max_octree_depth = std.math.clamp(self.max_octree_depth, self.min_octree_depth, HardCeilings.max_octree_depth);
        self.default_octree_depth = std.math.clamp(self.default_octree_depth, self.min_octree_depth, self.max_octree_depth);

        self.max_anisotropic_axis_multiplier = std.math.clamp(self.max_anisotropic_axis_multiplier, 1, HardCeilings.max_anisotropic_axis_multiplier);
        self.max_anisotropic_grid_cells = std.math.clamp(self.max_anisotropic_grid_cells, HardCeilings.min_anisotropic_grid_cells, HardCeilings.max_anisotropic_grid_cells);
        self.anisotropic_aspect_threshold = std.math.clamp(self.anisotropic_aspect_threshold, 1.25, 16.0);

        if (!std.math.isFinite(self.default_qef_reg) or self.default_qef_reg <= 0.0) {
            self.default_qef_reg = bc.default_qef_reg;
        }
        self.default_qef_reg = std.math.clamp(self.default_qef_reg, HardCeilings.min_qef_reg, HardCeilings.max_qef_reg);
        self.qef_crease_gauss_newton_iters = @min(self.qef_crease_gauss_newton_iters, HardCeilings.max_qef_crease_gauss_newton_iters);
        self.qef_surface_newton_iters = @min(self.qef_surface_newton_iters, HardCeilings.max_qef_surface_newton_iters);
        self.fold_repair_iters = @min(self.fold_repair_iters, HardCeilings.max_fold_repair_iters);
        self.sliver_cleanup_passes = @min(self.sliver_cleanup_passes, HardCeilings.max_sliver_cleanup_passes);

        if (!std.math.isFinite(self.default_chord_tol_mm) or self.default_chord_tol_mm <= 0.0) {
            self.default_chord_tol_mm = bc.default_chord_tol_mm;
        }
        self.default_chord_tol_mm = std.math.clamp(self.default_chord_tol_mm, HardCeilings.min_chord_tol_mm, HardCeilings.max_chord_tol_mm);

        if (!std.math.isFinite(self.default_angle_tol_rad) or self.default_angle_tol_rad <= 0.0) {
            self.default_angle_tol_rad = bc.default_angle_tol_rad;
        }
        self.default_angle_tol_rad = std.math.clamp(self.default_angle_tol_rad, HardCeilings.min_angle_tol_rad, HardCeilings.max_angle_tol_rad);

        if (!std.math.isFinite(self.viewport_crease_normals_angle_deg) or self.viewport_crease_normals_angle_deg <= 0.0) {
            self.viewport_crease_normals_angle_deg = bc.viewport_crease_normals_angle_deg;
        }
        self.viewport_crease_normals_angle_deg = std.math.clamp(self.viewport_crease_normals_angle_deg, HardCeilings.min_crease_angle_deg, HardCeilings.max_crease_angle_deg);

        self.max_wasm_memory_bytes = std.math.clamp(self.max_wasm_memory_bytes, HardCeilings.min_wasm_memory_bytes, HardCeilings.max_wasm_memory_bytes);
        self.max_active_leaves = std.math.clamp(self.max_active_leaves, HardCeilings.min_active_leaves, HardCeilings.max_active_leaves);
        self.max_output_triangles = std.math.clamp(self.max_output_triangles, HardCeilings.min_output_triangles, HardCeilings.max_output_triangles);
        self.max_solver_iterations = std.math.clamp(self.max_solver_iterations, HardCeilings.min_solver_iterations, HardCeilings.max_solver_iterations);
        if (self.eval_fuel_limit > HardCeilings.max_eval_fuel_limit) {
            self.eval_fuel_limit = HardCeilings.max_eval_fuel_limit;
        }
    }

    pub fn applyAbiStruct(self: *RuntimeConfig, cfg: *const c_abi.CadKernelConfig) void {
        if (cfg.max_octree_depth > 0) {
            const clamped_u32 = std.math.clamp(cfg.max_octree_depth, @as(u32, HardCeilings.min_octree_depth), @as(u32, HardCeilings.max_octree_depth));
            self.max_octree_depth = @intCast(clamped_u32);
        }
        if (cfg.default_octree_depth > 0) {
            const clamped_u32 = std.math.clamp(cfg.default_octree_depth, @as(u32, HardCeilings.min_octree_depth), @as(u32, HardCeilings.max_octree_depth));
            self.default_octree_depth = @intCast(clamped_u32);
        }
        if (cfg.default_qef_reg > 0.0 and std.math.isFinite(cfg.default_qef_reg)) {
            self.default_qef_reg = cfg.default_qef_reg;
        }
        if (cfg.sharp_edge_recovery == 1) {
            self.sharp_edge_recovery_enabled = true;
        } else if (cfg.sharp_edge_recovery == 2) {
            self.sharp_edge_recovery_enabled = false;
        }
        if (cfg.fold_repair_iters > 0) {
            self.fold_repair_enabled = true;
            self.fold_repair_iters = cfg.fold_repair_iters;
        }
        if (cfg.default_chord_tol_mm > 0.0 and std.math.isFinite(cfg.default_chord_tol_mm)) {
            self.default_chord_tol_mm = cfg.default_chord_tol_mm;
        }
        if (cfg.default_angle_tol_rad > 0.0 and std.math.isFinite(cfg.default_angle_tol_rad)) {
            self.default_angle_tol_rad = cfg.default_angle_tol_rad;
        }
        if (cfg.sliver_cleanup_passes > 0) {
            self.sliver_cleanup_enabled = true;
            self.sliver_cleanup_passes = cfg.sliver_cleanup_passes;
        }
        if (cfg.viewport_crease_angle_deg > 0.0 and std.math.isFinite(cfg.viewport_crease_angle_deg)) {
            self.viewport_crease_normals_angle_deg = cfg.viewport_crease_angle_deg;
        }
        if (cfg.max_wasm_memory_bytes > 0) {
            self.max_wasm_memory_bytes = cfg.max_wasm_memory_bytes;
        }
        if (cfg.max_active_leaves > 0) {
            self.max_active_leaves = cfg.max_active_leaves;
        }
        if (cfg.max_output_triangles > 0) {
            self.max_output_triangles = cfg.max_output_triangles;
        }
        if (cfg.max_solver_iterations > 0) {
            self.max_solver_iterations = cfg.max_solver_iterations;
        }
        if (cfg.eval_fuel_limit > 0) {
            self.eval_fuel_limit = cfg.eval_fuel_limit;
        }
        self.clampToHardCeilings();
    }

    pub fn applyJson(self: *RuntimeConfig, alloc: std.mem.Allocator, raw_json: []const u8) !void {
        const JsonPatch = struct {
            // Flat fields (snake_case & camelCase aliases)
            default_octree_depth: ?u32 = null,
            defaultOctreeDepth: ?u32 = null,
            min_octree_depth: ?u32 = null,
            minOctreeDepth: ?u32 = null,
            max_octree_depth: ?u32 = null,
            maxOctreeDepth: ?u32 = null,
            default_qef_reg: ?f64 = null,
            defaultQefReg: ?f64 = null,
            sharp_edge_recovery: ?bool = null,
            sharp_edge_recovery_enabled: ?bool = null,
            sharpEdgeRecovery: ?bool = null,
            fold_repair_enabled: ?bool = null,
            fold_repair_iters: ?u32 = null,
            foldRepairIters: ?u32 = null,
            default_chord_tol_mm: ?f32 = null,
            defaultChordTolMm: ?f32 = null,
            default_angle_tol_rad: ?f32 = null,
            defaultAngleTolRad: ?f32 = null,
            sliver_cleanup_enabled: ?bool = null,
            sliver_cleanup_passes: ?u32 = null,
            sliverCleanupPasses: ?u32 = null,
            viewport_crease_angle_deg: ?f32 = null,
            viewport_crease_normals_angle_deg: ?f32 = null,
            viewportCreaseAngleDeg: ?f32 = null,
            max_wasm_memory_bytes: ?u64 = null,
            maxWasmMemoryBytes: ?u64 = null,
            max_active_leaves: ?u32 = null,
            maxActiveLeaves: ?u32 = null,
            max_output_triangles: ?u32 = null,
            maxOutputTriangles: ?u32 = null,
            max_solver_iterations: ?u32 = null,
            maxSolverIterations: ?u32 = null,
            eval_fuel_limit: ?u32 = null,
            evalFuelLimit: ?u32 = null,
            // Nested sections matching opencad.config.json structure
            implicit: ?struct {
                default_octree_depth: ?u32 = null,
                min_octree_depth: ?u32 = null,
                max_octree_depth: ?u32 = null,
                default_qef_reg: ?f64 = null,
                sharp_edge_recovery_enabled: ?bool = null,
                fold_repair_enabled: ?bool = null,
                fold_repair_iters: ?u32 = null,
            } = null,
            tessellation: ?struct {
                default_chord_tol_mm: ?f32 = null,
                default_angle_tol_rad: ?f32 = null,
                sliver_cleanup_enabled: ?bool = null,
                sliver_cleanup_passes: ?u32 = null,
            } = null,
            viewport: ?struct {
                crease_normals_angle_deg: ?f32 = null,
            } = null,
            guardrails: ?struct {
                max_wasm_memory_bytes: ?u64 = null,
                max_active_leaves: ?u32 = null,
                max_output_triangles: ?u32 = null,
                max_solver_iterations: ?u32 = null,
                eval_fuel_limit: ?u32 = null,
            } = null,
        };

        const parsed = try std.json.parseFromSlice(JsonPatch, alloc, raw_json, .{
            .ignore_unknown_fields = true,
        });
        defer parsed.deinit();
        const p = parsed.value;

        if (p.implicit) |imp| {
            if (imp.min_octree_depth) |v| self.min_octree_depth = @intCast(std.math.clamp(v, @as(u32, HardCeilings.min_octree_depth), @as(u32, HardCeilings.max_octree_depth)));
            if (imp.max_octree_depth) |v| self.max_octree_depth = @intCast(std.math.clamp(v, @as(u32, HardCeilings.min_octree_depth), @as(u32, HardCeilings.max_octree_depth)));
            if (imp.default_octree_depth) |v| self.default_octree_depth = @intCast(std.math.clamp(v, @as(u32, HardCeilings.min_octree_depth), @as(u32, HardCeilings.max_octree_depth)));
            if (imp.default_qef_reg) |v| self.default_qef_reg = v;
            if (imp.sharp_edge_recovery_enabled) |v| self.sharp_edge_recovery_enabled = v;
            if (imp.fold_repair_enabled) |v| self.fold_repair_enabled = v;
            if (imp.fold_repair_iters) |v| self.fold_repair_iters = v;
        }
        if (p.tessellation) |tess| {
            if (tess.default_chord_tol_mm) |v| self.default_chord_tol_mm = v;
            if (tess.default_angle_tol_rad) |v| self.default_angle_tol_rad = v;
            if (tess.sliver_cleanup_enabled) |v| self.sliver_cleanup_enabled = v;
            if (tess.sliver_cleanup_passes) |v| self.sliver_cleanup_passes = v;
        }
        if (p.viewport) |vp| {
            if (vp.crease_normals_angle_deg) |v| self.viewport_crease_normals_angle_deg = v;
        }
        if (p.guardrails) |g| {
            if (g.max_wasm_memory_bytes) |v| self.max_wasm_memory_bytes = v;
            if (g.max_active_leaves) |v| self.max_active_leaves = v;
            if (g.max_output_triangles) |v| self.max_output_triangles = v;
            if (g.max_solver_iterations) |v| self.max_solver_iterations = v;
            if (g.eval_fuel_limit) |v| self.eval_fuel_limit = v;
        }

        if (p.min_octree_depth orelse p.minOctreeDepth) |v| {
            self.min_octree_depth = @intCast(std.math.clamp(v, @as(u32, HardCeilings.min_octree_depth), @as(u32, HardCeilings.max_octree_depth)));
        }
        if (p.max_octree_depth orelse p.maxOctreeDepth) |v| {
            self.max_octree_depth = @intCast(std.math.clamp(v, @as(u32, HardCeilings.min_octree_depth), @as(u32, HardCeilings.max_octree_depth)));
        }
        if (p.default_octree_depth orelse p.defaultOctreeDepth) |v| {
            self.default_octree_depth = @intCast(std.math.clamp(v, @as(u32, HardCeilings.min_octree_depth), @as(u32, HardCeilings.max_octree_depth)));
        }
        if (p.default_qef_reg orelse p.defaultQefReg) |v| self.default_qef_reg = v;
        if (p.sharp_edge_recovery orelse p.sharp_edge_recovery_enabled orelse p.sharpEdgeRecovery) |v| self.sharp_edge_recovery_enabled = v;
        if (p.fold_repair_enabled) |v| self.fold_repair_enabled = v;
        if (p.fold_repair_iters orelse p.foldRepairIters) |v| {
            self.fold_repair_iters = v;
            self.fold_repair_enabled = v > 0;
        }
        if (p.default_chord_tol_mm orelse p.defaultChordTolMm) |v| self.default_chord_tol_mm = v;
        if (p.default_angle_tol_rad orelse p.defaultAngleTolRad) |v| self.default_angle_tol_rad = v;
        if (p.sliver_cleanup_enabled) |v| self.sliver_cleanup_enabled = v;
        if (p.sliver_cleanup_passes orelse p.sliverCleanupPasses) |v| {
            self.sliver_cleanup_passes = v;
            self.sliver_cleanup_enabled = v > 0;
        }
        if (p.viewport_crease_angle_deg orelse p.viewport_crease_normals_angle_deg orelse p.viewportCreaseAngleDeg) |v| {
            self.viewport_crease_normals_angle_deg = v;
        }
        if (p.max_wasm_memory_bytes orelse p.maxWasmMemoryBytes) |v| self.max_wasm_memory_bytes = v;
        if (p.max_active_leaves orelse p.maxActiveLeaves) |v| self.max_active_leaves = v;
        if (p.max_output_triangles orelse p.maxOutputTriangles) |v| self.max_output_triangles = v;
        if (p.max_solver_iterations orelse p.maxSolverIterations) |v| self.max_solver_iterations = v;
        if (p.eval_fuel_limit orelse p.evalFuelLimit) |v| self.eval_fuel_limit = v;

        self.clampToHardCeilings();
    }

    pub fn writeJson(self: RuntimeConfig, out: *std.ArrayList(u8), alloc: std.mem.Allocator) !void {
        out.clearRetainingCapacity();
        try out.print(alloc,
            \\{{"abi_version":{d},"min_octree_depth":{d},"default_octree_depth":{d},"max_octree_depth":{d},"default_qef_reg":{d:.8},"sharp_edge_recovery":{s},"fold_repair_enabled":{s},"fold_repair_iters":{d},"default_chord_tol_mm":{d:.6},"default_angle_tol_rad":{d:.6},"sliver_cleanup_enabled":{s},"sliver_cleanup_passes":{d},"viewport_crease_angle_deg":{d:.3},"max_wasm_memory_bytes":{d},"max_active_leaves":{d},"max_output_triangles":{d},"max_solver_iterations":{d},"eval_fuel_limit":{d},"wasm_initial_memory_pages":{d},"wasm_max_memory_pages":{d}}}
        , .{
            c_abi.CAD_KERNEL_CONFIG_ABI_VERSION,
            self.min_octree_depth,
            self.default_octree_depth,
            self.max_octree_depth,
            self.default_qef_reg,
            if (self.sharp_edge_recovery_enabled) "true" else "false",
            if (self.fold_repair_enabled) "true" else "false",
            self.fold_repair_iters,
            self.default_chord_tol_mm,
            self.default_angle_tol_rad,
            if (self.sliver_cleanup_enabled) "true" else "false",
            self.sliver_cleanup_passes,
            self.viewport_crease_normals_angle_deg,
            self.max_wasm_memory_bytes,
            self.max_active_leaves,
            self.max_output_triangles,
            self.max_solver_iterations,
            self.eval_fuel_limit,
            wasm_initial_memory_pages,
            wasm_max_memory_pages,
        });
    }
};

/// Tier 3/4 persistent runtime baseline (updated by cad_kernel_init_with_config / cad_kernel_init_json)
pub var base_runtime: RuntimeConfig = RuntimeConfig.defaults();

/// Active effective config for the current evaluation (Tier 2 CDML <config> overrides applied on top of base_runtime)
pub var runtime: RuntimeConfig = RuntimeConfig.defaults();

pub fn resetToCompiledDefaults() void {
    base_runtime = RuntimeConfig.defaults();
    runtime = base_runtime;
    fuel_enabled = false;
    fuel_exhausted = false;
    fuel_remaining = 0;
    budget_clamped = false;
    budget_clamp_reason_len = 0;
}

pub fn resetRuntimeToBase() void {
    runtime = base_runtime;
    runtime.clampToHardCeilings();
    fuel_enabled = false;
    fuel_exhausted = false;
    fuel_remaining = 0;
    budget_clamped = false;
    budget_clamp_reason_len = 0;
}

// ============================================================================
// Deterministic Inner-Loop Fuel & Budget Guardrails
// ============================================================================

pub var fuel_remaining: u64 = 0;
pub var fuel_enabled: bool = false;
pub var fuel_exhausted: bool = false;
pub var budget_clamped: bool = false;
var budget_clamp_reason_buf: [192]u8 = undefined;
var budget_clamp_reason_len: usize = 0;

pub fn resetEvalBudget() void {
    fuel_exhausted = false;
    budget_clamped = false;
    budget_clamp_reason_len = 0;
    if (runtime.eval_fuel_limit > 0) {
        fuel_enabled = true;
        fuel_remaining = @as(u64, runtime.eval_fuel_limit);
    } else {
        fuel_enabled = false;
        fuel_remaining = 0;
    }
}

pub inline fn consumeFuel(cost: u32) bool {
    if (!fuel_enabled) return true;
    if (fuel_exhausted) return false;
    if (fuel_remaining <= cost) {
        fuel_remaining = 0;
        fuel_exhausted = true;
        return false;
    }
    fuel_remaining -= cost;
    return true;
}

pub fn noteBudgetClamped(reason: []const u8) void {
    budget_clamped = true;
    const n = @min(reason.len, budget_clamp_reason_buf.len);
    @memcpy(budget_clamp_reason_buf[0..n], reason[0..n]);
    budget_clamp_reason_len = n;
}

pub fn getBudgetClampReason() []const u8 {
    return budget_clamp_reason_buf[0..budget_clamp_reason_len];
}

// ============================================================================
// Compile-Time Fail-Safe Invariant Checks
// ============================================================================

comptime {
    if (bc.min_octree_depth < HardCeilings.min_octree_depth or bc.max_octree_depth > HardCeilings.max_octree_depth or bc.min_octree_depth > bc.max_octree_depth) {
        @compileError("opencad.config.json: octree depth bounds must satisfy 2 <= min <= max <= 7");
    }
    if (bc.default_octree_depth < bc.min_octree_depth or bc.default_octree_depth > bc.max_octree_depth) {
        @compileError("opencad.config.json: default_octree_depth must lie within [min_octree_depth, max_octree_depth]");
    }
    if (bc.max_anisotropic_axis_multiplier < 1 or bc.max_anisotropic_axis_multiplier > HardCeilings.max_anisotropic_axis_multiplier) {
        @compileError("opencad.config.json: max_anisotropic_axis_multiplier must be within 1..4 for memory safety");
    }
    if (bc.max_anisotropic_grid_cells < HardCeilings.min_anisotropic_grid_cells or bc.max_anisotropic_grid_cells > HardCeilings.max_anisotropic_grid_cells) {
        @compileError("opencad.config.json: max_anisotropic_grid_cells must be within 4096..524288 for memory safety");
    }
    if (bc.qef_crease_gauss_newton_iters > HardCeilings.max_qef_crease_gauss_newton_iters or bc.qef_surface_newton_iters > HardCeilings.max_qef_surface_newton_iters) {
        @compileError("opencad.config.json: Newton iteration budgets exceed fail-safe ceiling");
    }
    if (bc.sliver_cleanup_passes > HardCeilings.max_sliver_cleanup_passes) {
        @compileError("opencad.config.json: sliver_cleanup_passes exceeds fail-safe ceiling (16)");
    }
    if (bc.fold_repair_iters > HardCeilings.max_fold_repair_iters) {
        @compileError("opencad.config.json: fold_repair_iters exceeds fail-safe ceiling (16)");
    }
    if (wasm_initial_memory_pages < HardCeilings.min_wasm_memory_pages or wasm_max_memory_pages > HardCeilings.max_wasm_memory_pages or wasm_initial_memory_pages > wasm_max_memory_pages) {
        @compileError("opencad.config.json: WASM memory pages must satisfy 64 <= initial <= max <= 8192");
    }
}

test "Runtime config clamping against HardCeilings and JSON parsing" {
    resetToCompiledDefaults();
    defer resetToCompiledDefaults();

    var cfg = c_abi.CadKernelConfig{
        .default_octree_depth = 99,
        .max_octree_depth = 99,
        .max_output_triangles = 999_999_999,
        .max_active_leaves = 999_999_999,
        .max_wasm_memory_bytes = 999_999_999_999,
        .fold_repair_iters = 99,
        .sliver_cleanup_passes = 99,
        .eval_fuel_limit = 500,
    };
    base_runtime.applyAbiStruct(&cfg);
    runtime = base_runtime;

    try std.testing.expectEqual(HardCeilings.max_octree_depth, runtime.max_octree_depth);
    try std.testing.expectEqual(HardCeilings.max_octree_depth, runtime.default_octree_depth);
    try std.testing.expectEqual(HardCeilings.max_output_triangles, runtime.max_output_triangles);
    try std.testing.expectEqual(HardCeilings.max_active_leaves, runtime.max_active_leaves);
    try std.testing.expectEqual(HardCeilings.max_wasm_memory_bytes, runtime.max_wasm_memory_bytes);
    try std.testing.expectEqual(HardCeilings.max_fold_repair_iters, runtime.fold_repair_iters);
    try std.testing.expectEqual(HardCeilings.max_sliver_cleanup_passes, runtime.sliver_cleanup_passes);
    try std.testing.expectEqual(@as(u32, 500), runtime.eval_fuel_limit);

    // JSON override + clamping
    const json_str = "{\"max_octree_depth\": 42, \"max_output_triangles\": 123456789, \"defaultChordTolMm\": 0.02, \"eval_fuel_limit\": 100}";
    try base_runtime.applyJson(std.testing.allocator, json_str);
    resetRuntimeToBase();
    try std.testing.expectEqual(HardCeilings.max_octree_depth, runtime.max_octree_depth);
    try std.testing.expectEqual(HardCeilings.max_output_triangles, runtime.max_output_triangles);
    try std.testing.expectApproxEqAbs(@as(f32, 0.02), runtime.default_chord_tol_mm, 1e-6);
    try std.testing.expectEqual(@as(u32, 100), runtime.eval_fuel_limit);

    // Fuel budget exhaustion
    resetEvalBudget();
    var consumed: u32 = 0;
    while (consumeFuel(10)) : (consumed += 10) {}
    try std.testing.expect(fuel_exhausted);
    try std.testing.expect(consumed <= 100);
}
