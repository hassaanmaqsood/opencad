const std = @import("std");

const ImplicitConfig = struct {
    default_octree_depth: u5 = 5,
    min_octree_depth: u5 = 2,
    max_octree_depth: u5 = 6,
    anisotropic_aspect_threshold: f64 = 2.0,
    max_anisotropic_axis_multiplier: usize = 4,
    max_anisotropic_grid_cells: usize = 131_072,
    default_qef_reg: f64 = 1e-4,
    qef_svd_tol: f64 = 0.05,
    qef_smooth_trust_margin: f64 = 0.08,
    qef_crease_trust_margin: f64 = 0.40,
    qef_crease_gauss_newton_iters: usize = 3,
    qef_surface_newton_iters: usize = 8,
    qef_crease_surface_fallback_tol: f64 = 0.015,
    quad_isosurface_tie_tol: f64 = 0.04,
    quad_quality_tie_tol: f64 = 0.02,
    sharp_edge_recovery_enabled: bool = true,
    sharp_edge_recovery_cos_threshold: f64 = 0.75,
    sharp_edge_recovery_sdf_tol: f64 = 0.04,
    singularity_probe_delta_mm: f64 = 0.015,
    singularity_neighbor_threshold: f64 = 0.5,
    fold_repair_enabled: bool = true,
    fold_repair_iters: usize = 8,
    fold_repair_qef_weight: f64 = 0.1,
    fold_repair_needle_fraction: f64 = 0.01,
};

const TessellationConfig = struct {
    default_chord_tol_mm: f32 = 0.05,
    default_angle_tol_rad: f32 = 0.1,
    sliver_cleanup_enabled: bool = true,
    sliver_cleanup_passes: usize = 4,
    sliver_flip_quality_threshold: f64 = 0.16,
};

const StepExportConfig = struct {
    cylinder_fit_tol_mm: f64 = 1e-3,
    planar_normal_dot_tol: f64 = 0.99999,
    coplanar_dist_tol_mm: f64 = 1e-4,
};

const ViewportConfig = struct {
    crease_normals_angle_deg: f32 = 48.0,
    default_wireframe: bool = false,
};

const WasmConfig = struct {
    initial_memory_pages: u32 = 128,
    max_memory_pages: u32 = 4096,
};

const PrecompileConfig = struct {
    implicit: ImplicitConfig = .{},
    tessellation: TessellationConfig = .{},
    step_export: StepExportConfig = .{},
    viewport: ViewportConfig = .{},
    wasm: WasmConfig = .{},
};

fn loadPrecompileConfig(b: *std.Build, config_rel_path: []const u8) PrecompileConfig {
    const raw = b.root.root_dir.handle.readFileAlloc(b.graph.io, config_rel_path, b.allocator, .limited(64 * 1024)) catch
        std.Io.Dir.cwd().readFileAlloc(b.graph.io, config_rel_path, b.allocator, .limited(64 * 1024)) catch |err| {
        std.log.warn("loadPrecompileConfig: could not read '{s}' ({s}); using defaults", .{ config_rel_path, @errorName(err) });
        return .{};
    };
    const parsed = std.json.parseFromSlice(PrecompileConfig, b.allocator, raw, .{
        .ignore_unknown_fields = true,
    }) catch |err| {
        std.log.warn("loadPrecompileConfig: JSON parse failed for '{s}' ({s}); using defaults", .{ config_rel_path, @errorName(err) });
        return .{};
    };
    var cfg = parsed.value;

    // Enforce hard fail-safe ceilings at pre-compile time
    cfg.implicit.min_octree_depth = std.math.clamp(cfg.implicit.min_octree_depth, 2, 6);
    cfg.implicit.max_octree_depth = std.math.clamp(cfg.implicit.max_octree_depth, cfg.implicit.min_octree_depth, 7);
    cfg.implicit.default_octree_depth = std.math.clamp(cfg.implicit.default_octree_depth, cfg.implicit.min_octree_depth, cfg.implicit.max_octree_depth);
    cfg.implicit.max_anisotropic_axis_multiplier = std.math.clamp(cfg.implicit.max_anisotropic_axis_multiplier, 1, 4);
    cfg.implicit.max_anisotropic_grid_cells = std.math.clamp(cfg.implicit.max_anisotropic_grid_cells, 4_096, 524_288);
    cfg.implicit.anisotropic_aspect_threshold = std.math.clamp(cfg.implicit.anisotropic_aspect_threshold, 1.25, 16.0);
    cfg.implicit.default_qef_reg = std.math.clamp(cfg.implicit.default_qef_reg, 1e-8, 1e-1);
    cfg.implicit.qef_svd_tol = std.math.clamp(cfg.implicit.qef_svd_tol, 1e-4, 0.5);
    cfg.implicit.qef_smooth_trust_margin = std.math.clamp(cfg.implicit.qef_smooth_trust_margin, 0.0, 0.5);
    cfg.implicit.qef_crease_trust_margin = std.math.clamp(cfg.implicit.qef_crease_trust_margin, cfg.implicit.qef_smooth_trust_margin, 0.75);
    cfg.implicit.qef_crease_gauss_newton_iters = std.math.clamp(cfg.implicit.qef_crease_gauss_newton_iters, 0, 12);
    cfg.implicit.qef_surface_newton_iters = std.math.clamp(cfg.implicit.qef_surface_newton_iters, 0, 24);
    cfg.implicit.fold_repair_iters = std.math.clamp(cfg.implicit.fold_repair_iters, 0, 16);
    cfg.implicit.fold_repair_qef_weight = std.math.clamp(cfg.implicit.fold_repair_qef_weight, 0.0, 1.0);
    cfg.implicit.fold_repair_needle_fraction = std.math.clamp(cfg.implicit.fold_repair_needle_fraction, 0.001, 0.25);
    cfg.tessellation.sliver_cleanup_passes = std.math.clamp(cfg.tessellation.sliver_cleanup_passes, 0, 16);
    cfg.viewport.crease_normals_angle_deg = std.math.clamp(cfg.viewport.crease_normals_angle_deg, 5.0, 85.0);
    cfg.wasm.initial_memory_pages = std.math.clamp(cfg.wasm.initial_memory_pages, 64, 512);
    cfg.wasm.max_memory_pages = std.math.clamp(cfg.wasm.max_memory_pages, cfg.wasm.initial_memory_pages, 8192);

    return cfg;
}

fn createBuildConfigOptions(b: *std.Build, cfg: PrecompileConfig) *std.Build.Step.Options {
    const opts = b.addOptions();
    opts.addOption(u5, "default_octree_depth", cfg.implicit.default_octree_depth);
    opts.addOption(u5, "min_octree_depth", cfg.implicit.min_octree_depth);
    opts.addOption(u5, "max_octree_depth", cfg.implicit.max_octree_depth);
    opts.addOption(f64, "anisotropic_aspect_threshold", cfg.implicit.anisotropic_aspect_threshold);
    opts.addOption(usize, "max_anisotropic_axis_multiplier", cfg.implicit.max_anisotropic_axis_multiplier);
    opts.addOption(usize, "max_anisotropic_grid_cells", cfg.implicit.max_anisotropic_grid_cells);
    opts.addOption(f64, "default_qef_reg", cfg.implicit.default_qef_reg);
    opts.addOption(f64, "qef_svd_tol", cfg.implicit.qef_svd_tol);
    opts.addOption(f64, "qef_smooth_trust_margin", cfg.implicit.qef_smooth_trust_margin);
    opts.addOption(f64, "qef_crease_trust_margin", cfg.implicit.qef_crease_trust_margin);
    opts.addOption(usize, "qef_crease_gauss_newton_iters", cfg.implicit.qef_crease_gauss_newton_iters);
    opts.addOption(usize, "qef_surface_newton_iters", cfg.implicit.qef_surface_newton_iters);
    opts.addOption(f64, "qef_crease_surface_fallback_tol", cfg.implicit.qef_crease_surface_fallback_tol);
    opts.addOption(f64, "quad_isosurface_tie_tol", cfg.implicit.quad_isosurface_tie_tol);
    opts.addOption(f64, "quad_quality_tie_tol", cfg.implicit.quad_quality_tie_tol);
    opts.addOption(bool, "sharp_edge_recovery_enabled", cfg.implicit.sharp_edge_recovery_enabled);
    opts.addOption(f64, "sharp_edge_recovery_cos_threshold", cfg.implicit.sharp_edge_recovery_cos_threshold);
    opts.addOption(f64, "sharp_edge_recovery_sdf_tol", cfg.implicit.sharp_edge_recovery_sdf_tol);
    opts.addOption(f64, "singularity_probe_delta_mm", cfg.implicit.singularity_probe_delta_mm);
    opts.addOption(f64, "singularity_neighbor_threshold", cfg.implicit.singularity_neighbor_threshold);
    opts.addOption(bool, "fold_repair_enabled", cfg.implicit.fold_repair_enabled);
    opts.addOption(usize, "fold_repair_iters", cfg.implicit.fold_repair_iters);
    opts.addOption(f64, "fold_repair_qef_weight", cfg.implicit.fold_repair_qef_weight);
    opts.addOption(f64, "fold_repair_needle_fraction", cfg.implicit.fold_repair_needle_fraction);

    opts.addOption(f32, "default_chord_tol_mm", cfg.tessellation.default_chord_tol_mm);
    opts.addOption(f32, "default_angle_tol_rad", cfg.tessellation.default_angle_tol_rad);
    opts.addOption(bool, "sliver_cleanup_enabled", cfg.tessellation.sliver_cleanup_enabled);
    opts.addOption(usize, "sliver_cleanup_passes", cfg.tessellation.sliver_cleanup_passes);
    opts.addOption(f64, "sliver_flip_quality_threshold", cfg.tessellation.sliver_flip_quality_threshold);

    opts.addOption(f64, "step_cylinder_fit_tol_mm", cfg.step_export.cylinder_fit_tol_mm);
    opts.addOption(f64, "step_planar_normal_dot_tol", cfg.step_export.planar_normal_dot_tol);
    opts.addOption(f64, "step_coplanar_dist_tol_mm", cfg.step_export.coplanar_dist_tol_mm);

    opts.addOption(f32, "viewport_crease_normals_angle_deg", cfg.viewport.crease_normals_angle_deg);
    opts.addOption(u32, "wasm_initial_memory_pages", cfg.wasm.initial_memory_pages);
    opts.addOption(u32, "wasm_max_memory_pages", cfg.wasm.max_memory_pages);
    return opts;
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const strip = b.option(bool, "strip", "Strip debug symbols") orelse true;
    const wasm_small = b.option(bool, "wasm-small", "Optimize WebAssembly targets with ReleaseSmall") orelse false;
    const wasm_optimize: std.builtin.OptimizeMode = if (wasm_small) .ReleaseSmall else .ReleaseFast;
    const config_path = b.option([]const u8, "config", "Path to pre-compile opencad.config.json (relative to kernel-zig)") orelse "../opencad.config.json";

    const pre_cfg = loadPrecompileConfig(b, config_path);
    const build_config_opts = createBuildConfigOptions(b, pre_cfg);

    const kernel_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    kernel_mod.addOptions("build_config", build_config_opts);

    const test_step = b.step("test", "Run all CAD kernel unit tests with leak checks");

    const test_files = [_][]const u8{
        "tests/test_brep.zig",
        "tests/test_tessellate.zig",
        "tests/test_c_abi.zig",
        "tests/test_sketch_solver.zig",
        "tests/test_topo_invariants.zig",
        "tests/test_nurbs.zig",
        "tests/test_ssi.zig",
        "tests/test_primitives_ops.zig",
        "tests/test_booleans.zig",
        "tests/test_assembly_solver.zig",
        "tests/test_adversarial_fuzz.zig",
        "tests/test_wave9_implicit.zig",
        "tests/test_wave13_features.zig",
        "tests/test_constraint_solver.zig",
        "tests/test_wave16_math_pipeline.zig",
    };

    inline for (test_files) |test_path| {
        const test_mod = b.createModule(.{
            .root_source_file = b.path(test_path),
            .target = target,
            .optimize = optimize,
        });
        test_mod.addImport("cad_kernel", kernel_mod);

        const t = b.addTest(.{
            .root_module = test_mod,
        });
        const run_t = b.addRunArtifact(t);
        test_step.dependOn(&run_t.step);
    }

    const main_test = b.addTest(.{
        .root_module = kernel_mod,
    });
    const run_main_test = b.addRunArtifact(main_test);
    test_step.dependOn(&run_main_test.step);

    // Harden step: Run all test runners with ReleaseSafe (integer bounds, overflow checks enabled)
    const harden_step = b.step("harden", "Run all CAD kernel unit tests compiled in ReleaseSafe mode");

    const kernel_mod_harden = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = .ReleaseSafe,
    });
    kernel_mod_harden.addOptions("build_config", build_config_opts);

    inline for (test_files) |test_path| {
        const test_mod_harden = b.createModule(.{
            .root_source_file = b.path(test_path),
            .target = target,
            .optimize = .ReleaseSafe,
        });
        test_mod_harden.addImport("cad_kernel", kernel_mod_harden);

        const t_harden = b.addTest(.{
            .root_module = test_mod_harden,
        });
        const run_t_harden = b.addRunArtifact(t_harden);
        harden_step.dependOn(&run_t_harden.step);
    }

    const main_test_harden = b.addTest(.{
        .root_module = kernel_mod_harden,
    });
    const run_main_test_harden = b.addRunArtifact(main_test_harden);
    harden_step.dependOn(&run_main_test_harden.step);

    // WebAssembly targets (wasm32-freestanding):
    // 1. Canonical shared-memory `cad_kernel.wasm` (compiled once; also aliased as `cad_core.wasm` for backward compat)
    // 2. Single-threaded non-shared `cad_kernel_single.wasm` (no `atomics` feature) for non-COOP/COEP browser embeds
    var wasm_shared_query: std.Target.Query = .{
        .cpu_arch = .wasm32,
        .os_tag = .freestanding,
    };
    const wasm_features = std.Target.wasm.Feature;
    wasm_shared_query.cpu_features_add.addFeature(@intFromEnum(wasm_features.atomics));
    wasm_shared_query.cpu_features_add.addFeature(@intFromEnum(wasm_features.bulk_memory));
    wasm_shared_query.cpu_features_add.addFeature(@intFromEnum(wasm_features.simd128));
    const wasm_shared_target = b.resolveTargetQuery(wasm_shared_query);

    const wasm_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = wasm_shared_target,
        .optimize = wasm_optimize,
        .strip = strip,
    });
    wasm_mod.addOptions("build_config", build_config_opts);

    const wasm = b.addExecutable(.{
        .name = "cad_kernel",
        .root_module = wasm_mod,
    });
    wasm.entry = .disabled;
    wasm.rdynamic = true;
    wasm.import_memory = true;
    wasm.export_memory = true;
    wasm.shared_memory = true;
    wasm.global_base = 0x600000;
    wasm.stack_size = 0x0E0000;
    wasm.initial_memory = @as(u64, pre_cfg.wasm.initial_memory_pages) * 65536;
    wasm.max_memory = @as(u64, pre_cfg.wasm.max_memory_pages) * 65536;

    b.installArtifact(wasm);
    // Deduplicate cad_core.wasm: alias the single compiled cad_kernel.wasm binary without compiling main.zig twice
    const install_core_alias = b.addInstallBinFile(wasm.getEmittedBin(), "cad_core.wasm");
    b.getInstallStep().dependOn(&install_core_alias.step);

    const copy_kernel_pub = b.addSystemCommand(&[_][]const u8{"cp"});
    copy_kernel_pub.addFileArg(wasm.getEmittedBin());
    copy_kernel_pub.addArg("../web-app/public/cad_kernel.wasm");
    b.getInstallStep().dependOn(&copy_kernel_pub.step);

    const copy_core_pub = b.addSystemCommand(&[_][]const u8{"cp"});
    copy_core_pub.addFileArg(wasm.getEmittedBin());
    copy_core_pub.addArg("../web-app/public/cad_core.wasm");
    b.getInstallStep().dependOn(&copy_core_pub.step);

    // Non-shared single-threaded WASM target (no atomics, shared_memory = false)
    var wasm_single_query: std.Target.Query = .{
        .cpu_arch = .wasm32,
        .os_tag = .freestanding,
    };
    wasm_single_query.cpu_features_add.addFeature(@intFromEnum(wasm_features.bulk_memory));
    wasm_single_query.cpu_features_add.addFeature(@intFromEnum(wasm_features.simd128));
    const wasm_single_target = b.resolveTargetQuery(wasm_single_query);

    const wasm_single_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = wasm_single_target,
        .optimize = wasm_optimize,
        .strip = strip,
    });
    wasm_single_mod.addOptions("build_config", build_config_opts);

    const wasm_single = b.addExecutable(.{
        .name = "cad_kernel_single",
        .root_module = wasm_single_mod,
    });
    wasm_single.entry = .disabled;
    wasm_single.rdynamic = true;
    wasm_single.import_memory = true;
    wasm_single.export_memory = true;
    wasm_single.shared_memory = false;
    wasm_single.global_base = 0x600000;
    wasm_single.stack_size = 0x0E0000;
    wasm_single.initial_memory = @as(u64, pre_cfg.wasm.initial_memory_pages) * 65536;
    wasm_single.max_memory = @as(u64, pre_cfg.wasm.max_memory_pages) * 65536;

    b.installArtifact(wasm_single);

    const copy_single_pub = b.addSystemCommand(&[_][]const u8{"cp"});
    copy_single_pub.addFileArg(wasm_single.getEmittedBin());
    copy_single_pub.addArg("../web-app/public/cad_kernel_single.wasm");
    b.getInstallStep().dependOn(&copy_single_pub.step);

    // Native Linux Headless CLI executable (`zig build cli -Doptimize=ReleaseFast`)
    const cli_kernel_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = strip,
    });
    cli_kernel_mod.addOptions("build_config", build_config_opts);

    const cli_mod = b.createModule(.{
        .root_source_file = b.path("src/cli_main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = strip,
    });
    cli_mod.addImport("cad_kernel", cli_kernel_mod);

    const cli_exe = b.addExecutable(.{
        .name = "opencad",
        .root_module = cli_mod,
    });
    const install_cli = b.addInstallArtifact(cli_exe, .{});
    const cli_step = b.step("cli", "Build native headless opencad Linux CLI executable");
    cli_step.dependOn(&install_cli.step);
}
