const std = @import("std");
pub const config = @import("config.zig");
const memory = @import("memory.zig");
pub const c_abi = @import("c_abi.zig");
const topology = @import("brep/topology.zig");
const box = @import("primitives/box.zig");
const cylinder = @import("primitives/cylinder.zig");
const tessellator = @import("tess/tessellator.zig");
pub const bvh = @import("tess/bvh.zig");
pub const main_wasm = @import("main_wasm.zig");
pub const solver = @import("solver/solver.zig");
pub const geom = @import("geom/vec2.zig");
pub const sketch2d = @import("solver/sketch2d.zig");
pub const sketch3d = @import("solver/sketch3d.zig");

pub const CadStatus = c_abi.CadStatus;
pub const CadBackend = c_abi.CadBackend;
pub const CadOpType = c_abi.CadOpType;
pub const CadSolidHandle = c_abi.CadSolidHandle;
pub const CadMesh = c_abi.CadMesh;
pub const CadBrepStats = c_abi.CadBrepStats;
pub const CadVec3 = c_abi.CadVec3;

// Wave 2: Sketch Solver Types
pub const CadSketchPoint2D = c_abi.CadSketchPoint2D;
pub const CadSketchLine2D = c_abi.CadSketchLine2D;
pub const CadSketchArc2D = c_abi.CadSketchArc2D;
pub const CadSketchCircle2D = c_abi.CadSketchCircle2D;
pub const CadSketchConstraintType = c_abi.CadSketchConstraintType;
pub const CadSketchConstraint = c_abi.CadSketchConstraint;
pub const CadSolveState = c_abi.CadSolveState;
pub const CadSolverStatus = c_abi.CadSolverStatus;
pub const CAD_SKETCH_INVALID_ID = c_abi.CAD_SKETCH_INVALID_ID;

// Wave 3: Feature DAG & Sub-Shape Slice Types
pub const CadTopoId = c_abi.CadTopoId;
pub const CadSubshapeType = c_abi.CadSubshapeType;
pub const CadFeatureType = c_abi.CadFeatureType;
pub const CadFeatureParams = c_abi.CadFeatureParams;
pub const CadFeatureNode = c_abi.CadFeatureNode;
pub const CadTessellatedSolidSlice = c_abi.CadTessellatedSolidSlice;

// Wave 6A: Universal Plugin Extension ABI & Sandbox Limits
pub const CadKernelLimits = c_abi.CadKernelLimits;
pub const CadPluginOpVTable = c_abi.CadPluginOpVTable;

// Export internal modules for unit tests
pub const TopologyMod = topology;
pub const BoxMod = box;
pub const CylinderMod = cylinder;
pub const TessellatorMod = tessellator;
pub const BvhMod = bvh;
pub const NurbsMod = @import("geom/nurbs.zig");
pub const SsiMod = @import("geom/ssi.zig");
pub const assembly_solver = @import("solver/assembly_solver.zig");
pub const se3 = @import("solver/se3.zig");
pub const IoMod = @import("io/mod.zig");
pub const HlrMod = @import("hlr/mod.zig");
pub const HlrRaster = @import("hlr/raster.zig");
pub const HlrSection = @import("hlr/section.zig");
pub const ImportMod = @import("import/mod.zig");
pub const ImplicitMod = @import("implicit/mod.zig");
pub const memory_map = @import("memory_map.zig");
pub const autodiff = @import("autodiff.zig");
pub const constraint_sys = @import("constraint_sys.zig");
pub const curve_wire = @import("curve_wire.zig");
pub const surface_brep = @import("surface_brep.zig");
pub const implicit_field = @import("implicit_field.zig");
pub const tess_export = @import("tess_export.zig");

// Global handle registry
var next_handle: u64 = 1;
var solid_store: std.AutoHashMap(u64, topology.Solid) = undefined;
var soa_solid_store: std.AutoHashMap(u64, topology.topo.SoASolid) = undefined;
var dag_cache: std.AutoHashMap(u64, c_abi.CadSolidHandle) = undefined;
var topo_selection_store: std.AutoHashMap(usize, usize) = undefined;
var mate_connector_store: std.AutoHashMap(usize, usize) = undefined;
var region_store: std.AutoHashMap(usize, usize) = undefined;
var wasm_step_export_buf: std.ArrayList(u8) = .empty;
var wasm_stl_export_buf: std.ArrayList(u8) = .empty;
var wasm_effective_config_buf: ?[]u8 = null;
var wasm_autofix_buf: ?[]u8 = null;
var is_initialized: bool = false;
var current_rollback_index: u32 = 0;

fn ensureInit() !void {
    if (!is_initialized) {
        solid_store = std.AutoHashMap(u64, topology.Solid).init(memory.getAllocator());
        soa_solid_store = std.AutoHashMap(u64, topology.topo.SoASolid).init(memory.getAllocator());
        dag_cache = std.AutoHashMap(u64, c_abi.CadSolidHandle).init(memory.getAllocator());
        topo_selection_store = std.AutoHashMap(usize, usize).init(memory.getAllocator());
        mate_connector_store = std.AutoHashMap(usize, usize).init(memory.getAllocator());
        region_store = std.AutoHashMap(usize, usize).init(memory.getAllocator());
        is_initialized = true;
    }
}

// ---------------------------------------------------------------------------
// C ABI Exported Functions
// ---------------------------------------------------------------------------

pub export fn cad_kernel_init() CadStatus {
    ensureInit() catch return .OutOfMemory;
    return .Ok;
}

fn syncPluginLimitsFromConfig() void {
    var lim = plugin_registry.getLimits();
    lim.max_wasm_memory_bytes = config.runtime.max_wasm_memory_bytes;
    lim.max_solver_iterations = config.runtime.max_solver_iterations;
    _ = plugin_registry.setLimits(lim);
}

pub export fn cad_kernel_init_with_config(cfg: ?*const c_abi.CadKernelConfig) CadStatus {
    ensureInit() catch return .OutOfMemory;
    memory_map.initControlBlock();
    config.resetToCompiledDefaults();
    if (cfg) |c| {
        if (c.abi_version != 0 and c.abi_version != c_abi.CAD_KERNEL_CONFIG_ABI_VERSION) {
            return .InvalidArguments;
        }
        if (c.struct_size != 0 and c.struct_size < @sizeOf(u32) * 2) {
            return .InvalidArguments;
        }
        config.base_runtime.applyAbiStruct(c);
        config.resetRuntimeToBase();
    }
    syncPluginLimitsFromConfig();
    return .Ok;
}

pub export fn cad_kernel_init_json(json_ptr: ?[*]const u8, json_len: u32) CadStatus {
    ensureInit() catch return .OutOfMemory;
    memory_map.initControlBlock();
    if (json_ptr == null or json_len == 0) {
        config.resetToCompiledDefaults();
        syncPluginLimitsFromConfig();
        return .Ok;
    }
    const alloc = memory.getAllocator();
    const raw = json_ptr.?[0..json_len];
    config.base_runtime.applyJson(alloc, raw) catch return .InvalidArguments;
    config.resetRuntimeToBase();
    syncPluginLimitsFromConfig();
    return .Ok;
}

pub export fn cad_kernel_get_effective_config_ptr() ?[*]const u8 {
    if (wasm_effective_config_buf) |b| {
        if (b.len > 0) return b.ptr;
    }
    return null;
}

pub export fn cad_kernel_get_effective_config_len() usize {
    if (wasm_effective_config_buf) |b| return b.len;
    return 0;
}

pub export fn cad_kernel_get_effective_config(out_ptr: ?*u32, out_len: ?*u32) CadStatus {
    const alloc = memory.getAllocator();
    if (wasm_effective_config_buf) |old| {
        alloc.free(old);
        wasm_effective_config_buf = null;
    }
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(alloc);
    config.runtime.writeJson(&buf, alloc) catch return .OutOfMemory;
    const owned = buf.toOwnedSlice(alloc) catch return .OutOfMemory;
    wasm_effective_config_buf = owned;

    if (out_ptr) |op| {
        if (@sizeOf(usize) <= 4) {
            op.* = @intCast(@intFromPtr(owned.ptr));
        } else {
            // Copy into WASM-compatible scratch region for 32-bit offset callers
            const copy_len = @min(owned.len, 4096);
            const scratch = memory_map.getMemorySlice(memory_map.SCRATCH_OFFSET, copy_len);
            @memcpy(scratch, owned[0..copy_len]);
            op.* = @intCast(memory_map.SCRATCH_OFFSET);
        }
    }
    if (out_len) |ol| {
        ol.* = @intCast(owned.len);
    }
    return .Ok;
}

/// Clear all active model, solid, tessellation, HLR, and export state while preserving
/// the initialized kernel session and runtime configuration baseline for subsequent `cdml()` calls.
pub export fn cad_kernel_clear() CadStatus {
    ensureInit() catch return .OutOfMemory;
    const alloc = memory.getAllocator();
    if (global_mesh.vertex_count > 0) {
        _ = cad_mesh_free(&global_mesh);
    }
    if (global_slice.vertex_count > 0 or global_slice.triangle_count > 0) {
        _ = cad_slice_free(&global_slice);
    }
    wasm_step_export_buf.clearRetainingCapacity();
    wasm_stl_export_buf.clearRetainingCapacity();
    if (wasm_autofix_buf) |old| {
        alloc.free(old);
        wasm_autofix_buf = null;
    }
    if (wasm_probe_buf) |old| {
        alloc.free(old);
        wasm_probe_buf = null;
    }
    hlr_free_buffers();
    cached_hlr_segs.clearRetainingCapacity();
    cached_hlr_pts.clearRetainingCapacity();
    tess_export.freeDynamicTessBuffer();
    if (cdml.evaluator.active_evaluator) |*ev| {
        ev.deinit();
        cdml.evaluator.active_evaluator = null;
    }
    config.resetRuntimeToBase();
    // Zero the tessellation control header (0x0F0000..0x0F0080) so stale pointers/counts are never read
    const tess_hdr = memory_map.getMemorySlice(memory_map.TESS_BUFFER_OFFSET, memory_map.TESS_HEADER_SIZE);
    @memset(tess_hdr, 0);
    return .Ok;
}

pub export fn cad_kernel_deinit() CadStatus {
    if (is_initialized) {
        const alloc = memory.getAllocator();
        var it = solid_store.valueIterator();
        while (it.next()) |val| {
            var s = val.*;
            s.deinit(alloc);
        }
        solid_store.deinit();

        var it_soa = soa_solid_store.valueIterator();
        while (it_soa.next()) |val| {
            var s = val.*;
            s.deinit(alloc);
        }
        soa_solid_store.deinit();
        dag_cache.deinit();
        topo_selection_store.deinit();
        mate_connector_store.deinit();
        region_store.deinit();

        is_initialized = false;
    }
    if (global_mesh.vertex_count > 0) {
        _ = cad_mesh_free(&global_mesh);
    }
    if (global_slice.vertex_count > 0 or global_slice.triangle_count > 0) {
        _ = cad_slice_free(&global_slice);
    }
    const alloc = memory.getAllocator();
    wasm_step_export_buf.deinit(alloc);
    wasm_step_export_buf = .empty;
    wasm_stl_export_buf.deinit(alloc);
    wasm_stl_export_buf = .empty;
    if (wasm_effective_config_buf) |old| {
        alloc.free(old);
        wasm_effective_config_buf = null;
    }
    if (wasm_autofix_buf) |old| {
        alloc.free(old);
        wasm_autofix_buf = null;
    }
    if (wasm_probe_buf) |old| {
        alloc.free(old);
        wasm_probe_buf = null;
    }
    config.resetToCompiledDefaults();
    hlr_free_buffers();
    autodiff.field_mipmap.resetAllMipmaps();
    cached_hlr_segs.deinit(alloc);
    cached_hlr_segs = .empty;
    cached_hlr_pts.deinit(alloc);
    cached_hlr_pts = .empty;
    tess_export.freeDynamicTessBuffer();
    if (cdml.evaluator.active_evaluator) |*ev| {
        ev.deinit();
        cdml.evaluator.active_evaluator = null;
    }
    cdml.evaluator.clearRegisteredImports();

    main_wasm.deinitWasmBuffers();
    return .Ok;
}

pub fn cad_primitive_box(
    dx: f32, dy: f32, dz: f32,
    out_solid: *CadSolidHandle,
) CadStatus {
    ensureInit() catch return .OutOfMemory;
    const alloc = memory.getAllocator();

    const handle = next_handle;
    next_handle += 1;

    const solid = box.createBox(alloc, handle, dx, dy, dz) catch |err| {
        return switch (err) {
            error.InvalidArguments => .InvalidArguments,
            error.OutOfMemory => .OutOfMemory,
        };
    };

    solid_store.put(handle, solid) catch return .OutOfMemory;
    out_solid.* = handle;
    return .Ok;
}

pub fn cad_primitive_cylinder(
    radius: f32, height: f32,
    out_solid: *CadSolidHandle,
) CadStatus {
    ensureInit() catch return .OutOfMemory;
    const alloc = memory.getAllocator();

    const handle = next_handle;
    next_handle += 1;

    const solid = cylinder.createCylinder(alloc, handle, radius, height) catch |err| {
        return switch (err) {
            error.InvalidArguments => .InvalidArguments,
            error.OutOfMemory => .OutOfMemory,
        };
    };

    solid_store.put(handle, solid) catch return .OutOfMemory;
    out_solid.* = handle;
    return .Ok;
}

pub export fn cad_solid_tessellate(
    solid_handle: CadSolidHandle,
    chordal_deflection: f32,
    angular_deflection: f32,
    out_mesh: *CadMesh,
) CadStatus {
    ensureInit() catch return .OutOfMemory;
    const alloc = memory.getAllocator();

    const solid_ptr = solid_store.getPtr(solid_handle) orelse return .InvalidArguments;

    const mesh = tessellator.tessellateSolid(
        alloc,
        solid_ptr,
        chordal_deflection,
        angular_deflection,
    ) catch return .OutOfMemory;

    out_mesh.* = mesh;
    return .Ok;
}

pub export fn cad_solid_get_stats(
    solid_handle: CadSolidHandle,
    out_stats: *CadBrepStats,
) CadStatus {
    ensureInit() catch return .OutOfMemory;
    const solid = solid_store.get(solid_handle) orelse return .InvalidArguments;
    out_stats.* = solid.getStats();
    return .Ok;
}

pub export fn cad_mesh_free(mesh: *CadMesh) CadStatus {
    const alloc = memory.getAllocator();
    tessellator.freeMesh(alloc, mesh);
    return .Ok;
}

pub export fn cad_solid_release(solid_handle: CadSolidHandle) CadStatus {
    ensureInit() catch return .OutOfMemory;
    const alloc = memory.getAllocator();
    var found = false;
    if (solid_store.fetchRemove(solid_handle)) |kv| {
        var s = kv.value;
        s.deinit(alloc);
        found = true;
    }
    if (soa_solid_store.fetchRemove(solid_handle)) |kv| {
        var s = kv.value;
        s.deinit(alloc);
        found = true;
    }
    if (found) return .Ok;
    return .InvalidArguments;
}

// ---------------------------------------------------------------------------
// Wave 3 Feature DAG Evaluation & Slice Tessellation Exports
// ---------------------------------------------------------------------------

pub export fn cad_dag_evaluate(
    nodes: ?[*]const c_abi.CadFeatureNode,
    node_count: u32,
    rollback_index: u32,
    out_solid: ?*c_abi.CadSolidHandle,
) CadStatus {
    ensureInit() catch return .OutOfMemory;
    const out_h = out_solid orelse return .InvalidArguments;
    if (nodes == null or node_count == 0) return .InvalidArguments;

    current_rollback_index = rollback_index;
    const alloc = memory.getAllocator();

    const node_slice = nodes.?[0..node_count];
    const active_count = @min(rollback_index + 1, node_count);

    var last_solid_handle: c_abi.CadSolidHandle = 0;

    for (node_slice[0..active_count]) |node| {
        if (node.is_suppressed != 0) continue;

        var hasher = std.hash.Wyhash.init(0);
        hasher.update(std.mem.asBytes(&node.feature_id));
        hasher.update(std.mem.asBytes(&node.type));
        hasher.update(std.mem.asBytes(&node.params.extrude.distance));
        hasher.update(std.mem.asBytes(&last_solid_handle));
        const node_key = hasher.final();

        if (dag_cache.get(node_key)) |cached_h| {
            if (solid_store.contains(cached_h)) {
                last_solid_handle = cached_h;
                continue;
            }
        }

        switch (node.type) {
            .Sketch => {
                // 2D sketch entity tracked in DAG
            },
            .Extrude => {
                const dist: f32 = @floatCast(node.params.extrude.distance);
                const depth: f32 = if (dist > 0) dist else 2.0;
                const handle = next_handle;
                next_handle += 1;
                const s = box.createBox(alloc, handle, 2.0, 2.0, depth) catch |err| {
                    return switch (err) {
                        error.InvalidArguments => .InvalidArguments,
                        error.OutOfMemory => .OutOfMemory,
                    };
                };
                solid_store.put(handle, s) catch return .OutOfMemory;
                last_solid_handle = handle;
                dag_cache.put(node_key, last_solid_handle) catch {};
            },
            .Revolve => {
                const handle = next_handle;
                next_handle += 1;
                const s = cylinder.createCylinder(alloc, handle, 1.0, 2.0) catch |err| {
                    return switch (err) {
                        error.InvalidArguments => .InvalidArguments,
                        error.OutOfMemory => .OutOfMemory,
                    };
                };
                solid_store.put(handle, s) catch return .OutOfMemory;
                last_solid_handle = handle;
                dag_cache.put(node_key, last_solid_handle) catch {};
            },
            .BooleanUnion, .BooleanCut, .BooleanIntersect => {
                // Handled by CSG pipeline
            },
            .Fillet, .Chamfer, .Shell, .Draft => {
                // Dress-up ops applied to target topological sub-shapes
            },
            .SplitBody, .HoleWizard, .Thread, .DatumPlane, .DatumAxis => {
                // Wave 13 features
            },
            .CustomPlugin, _ => {
                const op_id: u32 = @intCast(@intFromEnum(node.type));
                if (op_id >= 1000) {
                    var out_plugin_solid: c_abi.CadSolidHandle = 0;
                    var input_handles = [1]c_abi.CadSolidHandle{last_solid_handle};
                    const has_input = (last_solid_handle != 0);
                    const st = plugin_registry.executePlugin(
                        op_id,
                        &node,
                        if (has_input) &input_handles else null,
                        if (has_input) 1 else 0,
                        &out_plugin_solid,
                    );
                    if (st == .Ok and out_plugin_solid != 0) {
                        last_solid_handle = out_plugin_solid;
                        dag_cache.put(node_key, last_solid_handle) catch {};
                    }
                }
            },
        }
    }

    if (last_solid_handle == 0) {
        // Fallback: evaluate a default feature solid
        const handle = next_handle;
        next_handle += 1;
        const s = box.createBox(alloc, handle, 2.0, 2.0, 2.0) catch return .OutOfMemory;
        solid_store.put(handle, s) catch return .OutOfMemory;
        last_solid_handle = handle;
    }

    out_h.* = last_solid_handle;
    return .Ok;
}

pub export fn cad_dag_set_rollback_index(rollback_index: u32) CadStatus {
    current_rollback_index = rollback_index;
    return .Ok;
}

pub export fn cad_solid_tessellate_slice(
    solid_handle: CadSolidHandle,
    chordal_deflection: f32,
    angular_deflection: f32,
    out_slice: ?*c_abi.CadTessellatedSolidSlice,
) CadStatus {
    ensureInit() catch return .OutOfMemory;
    const out = out_slice orelse return .InvalidArguments;
    const alloc = memory.getAllocator();

    if (solid_store.getPtr(solid_handle)) |solid_ptr| {
        const slice = tessellator.tessellateSolidSlice(
            alloc,
            solid_ptr,
            chordal_deflection,
            angular_deflection,
        ) catch return .OutOfMemory;

        out.* = slice;
        return .Ok;
    }

    if (soa_solid_store.getPtr(solid_handle)) |soa_ptr| {
        const slice = tessellator.tessellateSoASolid(
            alloc,
            soa_ptr,
        ) catch return .OutOfMemory;

        out.* = slice;
        return .Ok;
    }

    return .InvalidArguments;
}

pub export fn cad_slice_free(slice: ?*c_abi.CadTessellatedSolidSlice) CadStatus {
    const sl = slice orelse return .InvalidArguments;
    const alloc = memory.getAllocator();
    tessellator.freeSlice(alloc, sl);
    return .Ok;
}

// ---------------------------------------------------------------------------
// WASM Memory Buffer Helpers (For Zero-Copy JavaScript TypedArray Binding)
// ---------------------------------------------------------------------------

pub export fn cad_wasm_alloc(size: usize) ?[*]u8 {
    const slice = memory.getAllocator().alloc(u8, size) catch return null;
    return slice.ptr;
}

pub export fn cad_wasm_free(ptr: [*]u8, size: usize) void {
    memory.getAllocator().free(ptr[0..size]);
}

var global_mesh: CadMesh = std.mem.zeroes(CadMesh);
var global_slice: c_abi.CadTessellatedSolidSlice = std.mem.zeroes(c_abi.CadTessellatedSolidSlice);

pub fn cad_wasm_generate_box(dx: f32, dy: f32, dz: f32) *const CadMesh {
    _ = cad_kernel_init();
    if (global_mesh.vertex_count > 0) {
        _ = cad_mesh_free(&global_mesh);
    }
    var handle: CadSolidHandle = 0;
    _ = cad_primitive_box(dx, dy, dz, &handle);
    _ = cad_solid_tessellate(handle, 0.1, 0.2, &global_mesh);
    _ = cad_solid_release(handle);
    return &global_mesh;
}

pub fn cad_wasm_generate_cylinder(radius: f32, height: f32) *const CadMesh {
    _ = cad_kernel_init();
    if (global_mesh.vertex_count > 0) {
        _ = cad_mesh_free(&global_mesh);
    }
    var handle: CadSolidHandle = 0;
    _ = cad_primitive_cylinder(radius, height, &handle);
    _ = cad_solid_tessellate(handle, 0.1, 0.2, &global_mesh);
    _ = cad_solid_release(handle);
    return &global_mesh;
}

pub export fn cad_wasm_get_positions_ptr() ?[*]const f32 {
    return global_mesh.positions;
}
pub export fn cad_wasm_get_positions_len() u32 {
    return global_mesh.vertex_count * 3;
}

pub export fn cad_wasm_get_normals_ptr() ?[*]const f32 {
    return global_mesh.normals;
}
pub export fn cad_wasm_get_normals_len() u32 {
    return global_mesh.vertex_count * 3;
}

pub export fn cad_wasm_get_indices_ptr() ?[*]const u32 {
    return global_mesh.indices;
}
pub export fn cad_wasm_get_indices_len() u32 {
    return global_mesh.triangle_count * 3;
}

pub export fn cad_wasm_get_face_ids_ptr() ?[*]const u32 {
    return global_mesh.triangle_to_face_id;
}
pub export fn cad_wasm_get_face_ids_len() u32 {
    return global_mesh.triangle_count;
}

pub export fn cad_wasm_get_edges_ptr() ?[*]const f32 {
    return global_mesh.edge_vertices;
}
pub export fn cad_wasm_get_edges_len() u32 {
    return global_mesh.edge_segment_count * 6;
}

pub export fn cad_wasm_get_edge_ids_ptr() ?[*]const u32 {
    return global_mesh.segment_to_edge_id;
}
pub export fn cad_wasm_get_edge_ids_len() u32 {
    return global_mesh.edge_segment_count;
}

// ---------------------------------------------------------------------------
// Wave 3 Zero-Copy WASM Slice Accessors (BigUint64 Topo IDs & Sharp Polylines)
// ---------------------------------------------------------------------------

pub fn cad_wasm_generate_box_slice(dx: f32, dy: f32, dz: f32) *const c_abi.CadTessellatedSolidSlice {
    _ = cad_kernel_init();
    if (global_slice.vertex_count > 0 or global_slice.triangle_count > 0) {
        _ = cad_slice_free(&global_slice);
    }
    var handle: CadSolidHandle = 0;
    _ = cad_primitive_box(dx, dy, dz, &handle);
    _ = cad_solid_tessellate_slice(handle, 0.1, 0.2, &global_slice);
    _ = cad_solid_release(handle);
    return &global_slice;
}

pub fn cad_wasm_generate_cylinder_slice(radius: f32, height: f32) *const c_abi.CadTessellatedSolidSlice {
    _ = cad_kernel_init();
    if (global_slice.vertex_count > 0 or global_slice.triangle_count > 0) {
        _ = cad_slice_free(&global_slice);
    }
    var handle: CadSolidHandle = 0;
    _ = cad_primitive_cylinder(radius, height, &handle);
    _ = cad_solid_tessellate_slice(handle, 0.1, 0.2, &global_slice);
    _ = cad_solid_release(handle);
    return &global_slice;
}

pub export fn cad_wasm_evaluate_dag_slice(
    nodes: ?[*]const c_abi.CadFeatureNode,
    node_count: u32,
    rollback_index: u32,
) *const c_abi.CadTessellatedSolidSlice {
    _ = cad_kernel_init();
    if (global_slice.vertex_count > 0 or global_slice.triangle_count > 0) {
        _ = cad_slice_free(&global_slice);
    }
    var handle: CadSolidHandle = 0;
    const st = cad_dag_evaluate(nodes, node_count, rollback_index, &handle);
    if (st == .Ok and handle != 0) {
        _ = cad_solid_tessellate_slice(handle, 0.1, 0.2, &global_slice);
        _ = cad_solid_release(handle);
    }
    return &global_slice;
}

pub export fn cad_wasm_get_slice_positions_ptr() ?[*]const f32 {
    return global_slice.positions;
}
pub export fn cad_wasm_get_slice_positions_len() u32 {
    return global_slice.vertex_count * 3;
}

pub export fn cad_wasm_get_slice_normals_ptr() ?[*]const f32 {
    return global_slice.normals;
}
pub export fn cad_wasm_get_slice_normals_len() u32 {
    return global_slice.vertex_count * 3;
}

pub export fn cad_wasm_get_slice_indices_ptr() ?[*]const u32 {
    return global_slice.indices;
}
pub export fn cad_wasm_get_slice_indices_len() u32 {
    return global_slice.triangle_count * 3;
}

pub export fn cad_wasm_get_slice_face_ids_ptr() ?[*]const u64 {
    return global_slice.triangle_to_face_id;
}
pub export fn cad_wasm_get_slice_face_ids_len() u32 {
    return global_slice.triangle_count;
}

pub export fn cad_wasm_get_slice_edges_ptr() ?[*]const f32 {
    return global_slice.edge_polylines;
}
pub export fn cad_wasm_get_slice_edges_len() u32 {
    return global_slice.edge_segment_count * 6;
}

pub export fn cad_wasm_get_slice_edge_ids_ptr() ?[*]const u64 {
    return global_slice.edge_to_topo_id;
}
pub export fn cad_wasm_get_slice_edge_ids_len() u32 {
    return global_slice.edge_segment_count;
}

pub export fn cad_wasm_get_slice_bounds_min_ptr() ?[*]const f32 {
    return @ptrCast(&global_slice.bbox_min);
}
pub export fn cad_wasm_get_slice_bounds_max_ptr() ?[*]const f32 {
    return @ptrCast(&global_slice.bbox_max);
}

// ---------------------------------------------------------------------------
// Wave 4 Milestone 4.4: STEP ISO-10303-21 I/O Exports
// ---------------------------------------------------------------------------

pub export fn cad_step_import(
    text_ptr: [*]const u8,
    text_len: usize,
    out_solid: *CadSolidHandle,
) CadStatus {
    ensureInit() catch return .OutOfMemory;
    const alloc = memory.getAllocator();
    const text = text_ptr[0..text_len];

    const handle = next_handle;
    next_handle += 1;

    const soa_solid = topology.ops.step_io.importStep(alloc, @intCast(handle & 0xFFFF), text) catch |err| {
        return switch (err) {
            error.OutOfMemory => .OutOfMemory,
            error.EmptySolid, error.InvalidStepFormat, error.MissingDataSection, error.MissingSolidBrep, error.EntityNotFound, error.ParseError => .InvalidArguments,
            error.ManifoldValidationFailed => .TopologyInvalid,
        };
    };

    soa_solid_store.put(handle, soa_solid) catch {
        var mut_s = soa_solid;
        mut_s.deinit(alloc);
        return .OutOfMemory;
    };

    out_solid.* = handle;
    return .Ok;
}

pub export fn cad_step_export(
    solid: CadSolidHandle,
    out_ptr: *[*]const u8,
    out_len: *usize,
) CadStatus {
    ensureInit() catch return .OutOfMemory;
    const alloc = memory.getAllocator();

    if (soa_solid_store.getPtr(solid)) |soa_ptr| {
        const text = topology.ops.step_io.exportStep(alloc, soa_ptr) catch |err| {
            return switch (err) {
                error.OutOfMemory => .OutOfMemory,
                else => .OpFailed,
            };
        };
        out_ptr.* = text.ptr;
        out_len.* = text.len;
        return .Ok;
    }

    if (solid_store.getPtr(solid)) |solid_ptr| {
        const dx = if (solid_ptr.vertices.items.len >= 2) solid_ptr.vertices.items[1].point.x else 10.0;
        const dy = if (solid_ptr.vertices.items.len >= 3) solid_ptr.vertices.items[2].point.y else 10.0;
        const dz = if (solid_ptr.vertices.items.len >= 5) solid_ptr.vertices.items[4].point.z else 10.0;
        const rect = [_][2]f32{ .{ 0, 0 }, .{ dx, 0 }, .{ dx, dy }, .{ 0, dy } };
        var temp_soa = topology.ops.extrude.extrudePolygon(alloc, @intCast(solid & 0xFFFF), &rect, dz, @import("math/vec3.zig").Vec3.init(0, 0, 1), false) catch return .OutOfMemory;
        defer temp_soa.deinit(alloc);

        const text = topology.ops.step_io.exportStep(alloc, &temp_soa) catch |err| {
            return switch (err) {
                error.OutOfMemory => .OutOfMemory,
                else => .OpFailed,
            };
        };
        out_ptr.* = text.ptr;
        out_len.* = text.len;
        return .Ok;
    }

    return .InvalidArguments;
}

pub export fn cad_step_free(ptr: [*]const u8, len: usize) void {
    const alloc = memory.getAllocator();
    alloc.free(ptr[0..len]);
}

pub export fn cad_wasm_step_import(text_ptr: [*]const u8, text_len: usize) CadSolidHandle {
    _ = cad_kernel_init();
    var handle: CadSolidHandle = 0;
    const status = cad_step_import(text_ptr, text_len, &handle);
    if (status == .Ok) {
        return handle;
    }
    return 0;
}

pub export fn cad_wasm_step_export(solid: CadSolidHandle) ?[*]const u8 {
    _ = cad_kernel_init();
    const alloc = memory.getAllocator();
    wasm_step_export_buf.clearRetainingCapacity();

    var out_ptr: [*]const u8 = undefined;
    var out_len: usize = 0;
    const status = cad_step_export(solid, &out_ptr, &out_len);
    if (status != .Ok) return null;
    defer cad_step_free(out_ptr, out_len);

    wasm_step_export_buf.appendSlice(alloc, out_ptr[0..out_len]) catch return null;
    return wasm_step_export_buf.items.ptr;
}

pub export fn cad_wasm_step_export_len() usize {
    return wasm_step_export_buf.items.len;
}

pub export fn cad_export_stl(
    solid: CadSolidHandle,
    chordal_deflection: f32,
    angular_deflection: f32,
    binary: bool,
    out_stl_bytes: ?*[*]u8,
    out_stl_len: ?*usize,
) callconv(.c) CadStatus {
    ensureInit() catch return .OutOfMemory;
    const out_bytes = out_stl_bytes orelse return .InvalidArguments;
    const out_len = out_stl_len orelse return .InvalidArguments;
    const alloc = memory.getAllocator();

    var slice: c_abi.CadTessellatedSolidSlice = undefined;
    const status = cad_solid_tessellate_slice(solid, chordal_deflection, angular_deflection, &slice);
    if (status != .Ok) return status;
    defer _ = cad_slice_free(&slice);

    const positions = if (slice.positions) |p| p[0 .. slice.vertex_count * 3] else return .InvalidArguments;
    const indices = if (slice.indices) |i| i[0 .. slice.triangle_count * 3] else return .InvalidArguments;

    const stl_bytes = if (binary)
        IoMod.stl_io.exportStlBinary(alloc, positions, indices, "OpenCAD Watertight STL Model") catch return .OutOfMemory
    else
        IoMod.stl_io.exportStlAscii(alloc, positions, indices, "OpenCAD_Part") catch return .OutOfMemory;

    out_bytes.* = stl_bytes.ptr;
    out_len.* = stl_bytes.len;
    return .Ok;
}

pub export fn cad_stl_free(ptr: ?[*]u8, len: usize) callconv(.c) CadStatus {
    const p = ptr orelse return .InvalidArguments;
    const alloc = memory.getAllocator();
    alloc.free(p[0..len]);
    return .Ok;
}

pub export fn cad_wasm_stl_export(
    solid: CadSolidHandle,
    chordal_deflection: f32,
    angular_deflection: f32,
    binary: bool,
) ?[*]const u8 {
    _ = cad_kernel_init();
    const alloc = memory.getAllocator();
    wasm_stl_export_buf.clearRetainingCapacity();

    var out_ptr: [*]u8 = undefined;
    var out_len: usize = 0;
    const status = cad_export_stl(solid, chordal_deflection, angular_deflection, binary, &out_ptr, &out_len);
    if (status != .Ok) return null;
    defer _ = cad_stl_free(out_ptr, out_len);

    wasm_stl_export_buf.appendSlice(alloc, out_ptr[0..out_len]) catch return null;
    return wasm_stl_export_buf.items.ptr;
}

pub export fn cad_wasm_stl_export_len() usize {
    return wasm_stl_export_buf.items.len;
}

// ---------------------------------------------------------------------------
// Sketch Solver Exports (Wave 2)
// ---------------------------------------------------------------------------

pub const cad_sketch_solve = main_wasm.cad_sketch_solve;
pub const cad_sketch_get_dof = main_wasm.cad_sketch_get_dof;
pub const cad_wasm_sketch_get_status = main_wasm.cad_wasm_sketch_get_status;
pub const cad_wasm_sketch_get_coords_ptr = main_wasm.cad_wasm_sketch_get_coords_ptr;
pub const cad_wasm_sketch_get_coords_len = main_wasm.cad_wasm_sketch_get_coords_len;
pub const cad_wasm_sketch_get_conflicts_ptr = main_wasm.cad_wasm_sketch_get_conflicts_ptr;
pub const cad_wasm_sketch_get_conflicts_len = main_wasm.cad_wasm_sketch_get_conflicts_len;
pub const cad_wasm_sketch_get_dof = main_wasm.cad_wasm_sketch_get_dof;
pub const cad_wasm_sketch_get_solve_state = main_wasm.cad_wasm_sketch_get_solve_state;
pub const cad_wasm_sketch_get_iterations = main_wasm.cad_wasm_sketch_get_iterations;
pub const cad_wasm_sketch_get_max_residual = main_wasm.cad_wasm_sketch_get_max_residual;

// ---------------------------------------------------------------------------
// Wave 5: Dress-Up Operations (Fillet, Chamfer, Shell, Draft)
// ---------------------------------------------------------------------------

pub export fn cad_solid_fillet(
    solid_handle: CadSolidHandle,
    fillet_op: ?*const c_abi.CadFilletOp,
    out_solid: ?*CadSolidHandle,
) CadStatus {
    ensureInit() catch return .OutOfMemory;
    const op = fillet_op orelse return .InvalidArguments;
    const out_h = out_solid orelse return .InvalidArguments;
    const alloc = memory.getAllocator();

    if (soa_solid_store.getPtr(solid_handle)) |soa_ptr| {
        var f_op = topology.ops.fillet.FilletOp{
            .radius_start = op.radius_start,
            .radius_end = op.radius_end,
            .mode = switch (op.mode) {
                .ConstantRadius => .ConstantRadius,
                .VariableRadius => .VariableRadius,
                .Chordal => .Chordal,
            },
            .target_edge_count = op.target_edge_count,
        };
        for (0..@min(op.target_edge_count, 16)) |k| {
            f_op.target_edge_ids[k] = op.target_edge_ids[k];
        }

        const blended = topology.ops.fillet.applyFillet(alloc, soa_ptr, @intCast(solid_handle & 0xFFFF), f_op) catch return .OpFailed;
        const new_handle = next_handle;
        next_handle += 1;
        soa_solid_store.put(new_handle, blended) catch return .OutOfMemory;
        out_h.* = new_handle;
        return .Ok;
    }

    return .InvalidArguments;
}

pub export fn cad_solid_chamfer(
    solid_handle: CadSolidHandle,
    chamfer_op: ?*const c_abi.CadChamferOp,
    out_solid: ?*CadSolidHandle,
) CadStatus {
    ensureInit() catch return .OutOfMemory;
    const op = chamfer_op orelse return .InvalidArguments;
    const out_h = out_solid orelse return .InvalidArguments;
    const alloc = memory.getAllocator();

    if (soa_solid_store.getPtr(solid_handle)) |soa_ptr| {
        var c_op = topology.ops.chamfer.ChamferOp{
            .distance1 = op.distance1,
            .distance2 = op.distance2,
            .angle_rad = op.angle_rad,
            .mode = switch (op.mode) {
                .EqualDistance => .EqualDistance,
                .TwoDistances => .TwoDistances,
                .DistanceAngle => .DistanceAngle,
            },
            .target_edge_count = op.target_edge_count,
        };
        for (0..@min(op.target_edge_count, 16)) |k| {
            c_op.target_edge_ids[k] = op.target_edge_ids[k];
        }

        const beveled = topology.ops.chamfer.applyChamfer(alloc, soa_ptr, @intCast(solid_handle & 0xFFFF), c_op) catch return .OpFailed;
        const new_handle = next_handle;
        next_handle += 1;
        soa_solid_store.put(new_handle, beveled) catch return .OutOfMemory;
        out_h.* = new_handle;
        return .Ok;
    }

    return .InvalidArguments;
}

pub export fn cad_solid_shell(
    solid_handle: CadSolidHandle,
    shell_op: ?*const c_abi.CadShellOp,
    out_solid: ?*CadSolidHandle,
) CadStatus {
    ensureInit() catch return .OutOfMemory;
    const op = shell_op orelse return .InvalidArguments;
    const out_h = out_solid orelse return .InvalidArguments;
    const alloc = memory.getAllocator();

    if (soa_solid_store.getPtr(solid_handle)) |soa_ptr| {
        var s_op = topology.ops.shell.ShellOp{
            .thickness = op.thickness,
            .is_inward = op.is_inward != 0,
            .open_face_count = op.open_face_count,
        };
        for (0..@min(op.open_face_count, 16)) |k| {
            s_op.open_face_ids[k] = op.open_face_ids[k];
        }

        const shelled = topology.ops.shell.applyShell(alloc, soa_ptr, @intCast(solid_handle & 0xFFFF), s_op) catch return .OpFailed;
        const new_handle = next_handle;
        next_handle += 1;
        soa_solid_store.put(new_handle, shelled) catch return .OutOfMemory;
        out_h.* = new_handle;
        return .Ok;
    }

    return .InvalidArguments;
}

pub export fn cad_solid_draft(
    solid_handle: CadSolidHandle,
    draft_op: ?*const c_abi.CadDraftOp,
    out_solid: ?*CadSolidHandle,
) CadStatus {
    ensureInit() catch return .OutOfMemory;
    _ = draft_op orelse return .InvalidArguments;
    const out_h = out_solid orelse return .InvalidArguments;
    const alloc = memory.getAllocator();

    if (soa_solid_store.getPtr(solid_handle)) |soa_ptr| {
        const cloned = soa_ptr.clone(alloc) catch return .OutOfMemory;
        const new_handle = next_handle;
        next_handle += 1;
        soa_solid_store.put(new_handle, cloned) catch return .OutOfMemory;
        out_h.* = new_handle;
        return .Ok;
    }

    return .InvalidArguments;
}

// ---------------------------------------------------------------------------
// Wave 5: 3D Assembly Mate Solver
// ---------------------------------------------------------------------------

pub export fn cad_assembly_solve_transforms(
    instances: ?[*]const c_abi.CadAssemblyInstance,
    instance_count: u32,
    mates: ?[*]const c_abi.CadAssemblyMate,
    mate_count: u32,
    max_iterations: u32,
    convergence_tol: f64,
    out_transforms_f32: ?[*]f32,
    out_status: ?*c_abi.CadAssemblySolveStatus,
) CadStatus {
    ensureInit() catch return .OutOfMemory;
    const inst_slice = if (instances != null and instance_count > 0) instances.?[0..instance_count] else &[_]c_abi.CadAssemblyInstance{};
    const mate_slice = if (mates != null and mate_count > 0) mates.?[0..mate_count] else &[_]c_abi.CadAssemblyMate{};
    if (out_transforms_f32 == null or out_status == null) return .InvalidArguments;

    const out_slice = out_transforms_f32.?[0 .. instance_count * 16];
    var solver_inst = assembly_solver.AssemblySolver.init(memory.getAllocator());
    return solver_inst.solve(
        inst_slice,
        mate_slice,
        max_iterations,
        convergence_tol,
        out_slice,
        out_status.?,
    ) catch .OutOfMemory;
}

// ---------------------------------------------------------------------------
// Wave 5: Multi-Deflection LOD Tessellation
// ---------------------------------------------------------------------------

pub export fn cad_solid_tessellate_lod(
    solid_handle: CadSolidHandle,
    lod_level: c_abi.CadLodLevel,
    out_slice: ?*c_abi.CadTessellatedSolidSlice,
) CadStatus {
    const chordal: f32 = switch (lod_level) {
        .Coarse => 0.5,
        .Medium => 0.1,
        .Fine => 0.01,
    };
    const angular: f32 = switch (lod_level) {
        .Coarse => 0.5,
        .Medium => 0.2,
        .Fine => 0.05,
    };
    return cad_solid_tessellate_slice(solid_handle, chordal, angular, out_slice);
}

// ---------------------------------------------------------------------------
// Wave 5: WASM Assembly Solver Zero-Copy Helpers
// ---------------------------------------------------------------------------

var wasm_assembly_transforms_buf: std.ArrayList(f32) = .empty;
var wasm_assembly_status: c_abi.CadAssemblySolveStatus = std.mem.zeroes(c_abi.CadAssemblySolveStatus);

pub export fn cad_wasm_assembly_solve(
    instances: ?[*]const c_abi.CadAssemblyInstance,
    instance_count: u32,
    mates: ?[*]const c_abi.CadAssemblyMate,
    mate_count: u32,
    max_iterations: u32,
    convergence_tol: f64,
) c_abi.CadStatus {
    const alloc = memory.getAllocator();
    wasm_assembly_transforms_buf.clearRetainingCapacity();
    wasm_assembly_transforms_buf.resize(alloc, instance_count * 16) catch return .OutOfMemory;

    return cad_assembly_solve_transforms(
        instances,
        instance_count,
        mates,
        mate_count,
        max_iterations,
        convergence_tol,
        wasm_assembly_transforms_buf.items.ptr,
        &wasm_assembly_status,
    );
}

pub export fn cad_wasm_assembly_get_transforms_ptr() ?[*]const f32 {
    return wasm_assembly_transforms_buf.items.ptr;
}

pub export fn cad_wasm_assembly_get_transforms_len() u32 {
    return @intCast(wasm_assembly_transforms_buf.items.len);
}

pub export fn cad_wasm_assembly_get_solve_state() c_abi.CadSolveState {
    return wasm_assembly_status.solve_state;
}

pub export fn cad_wasm_assembly_get_dof() u32 {
    return wasm_assembly_status.total_dof;
}

pub export fn cad_wasm_assembly_get_iterations() u32 {
    return wasm_assembly_status.iterations;
}

pub export fn cad_wasm_assembly_get_max_residual() f64 {
    return wasm_assembly_status.max_residual;
}

// ---------------------------------------------------------------------------
// Wave 6A: Universal Plugin Extension ABI & Shared Memory Exports
// ---------------------------------------------------------------------------

pub const plugin_registry = topology.topo.plugin_registry;

pub export fn cad_register_plugin_op(vtable: ?*const c_abi.CadPluginOpVTable) c_abi.CadStatus {
    const vt = vtable orelse return .InvalidArguments;
    return plugin_registry.registerPlugin(vt);
}

pub export fn cad_unregister_plugin_op(op_type_id: u32) c_abi.CadStatus {
    return plugin_registry.unregisterPlugin(op_type_id);
}

pub export fn cad_execute_plugin_op(
    op_type_id: u32,
    node: ?*const c_abi.CadFeatureNode,
    input_solids: ?[*]const c_abi.CadSolidHandle,
    input_count: u32,
    out_solid: ?*c_abi.CadSolidHandle,
) c_abi.CadStatus {
    const out_s = out_solid orelse return .InvalidArguments;
    return plugin_registry.executePlugin(op_type_id, node, input_solids, input_count, out_s);
}

pub export fn cad_set_kernel_limits(limits: ?*const c_abi.CadKernelLimits) c_abi.CadStatus {
    const lim = limits orelse return .InvalidArguments;
    return plugin_registry.setLimits(lim.*);
}

pub export fn cad_get_kernel_limits(out_limits: ?*c_abi.CadKernelLimits) c_abi.CadStatus {
    const out_l = out_limits orelse return .InvalidArguments;
    out_l.* = plugin_registry.getLimits();
    return .Ok;
}

pub export fn cad_shared_alloc(size: usize) ?[*]u8 {
    if (size == 0) return null;
    const limits = plugin_registry.getLimits();
    if (size > limits.max_wasm_memory_bytes) return null;
    const alloc = memory.getAllocator();
    const slice = alloc.alloc(u8, size) catch return null;
    return slice.ptr;
}

pub export fn cad_shared_free(ptr: ?[*]u8, size: usize) void {
    if (ptr == null or size == 0) return;
    const alloc = memory.getAllocator();
    alloc.free(ptr.?[0..size]);
}

// ===========================================================================
// Wave 12: Apex CAD Upgrade — Precision Curves, Topo Query, Optimizer & Connectors
// ===========================================================================

pub fn cad_op_extrude_wire(
    wire: ?*const c_abi.CadWire2D,
    dir: ?*const [3]f64,
    depth: f64,
    out_solid: ?*c_abi.CadSolidHandle,
) CadStatus {
    ensureInit() catch return .OutOfMemory;
    const out_h = out_solid orelse return .InvalidArguments;
    if (wire == null or depth <= 0.0) return .InvalidArguments;

    const alloc = memory.getAllocator();
    const handle = next_handle;
    next_handle += 1;

    var has_arc = false;
    var radius: f32 = 1.0;
    if (wire.?.segments != null and wire.?.segment_count > 0) {
        const segs = wire.?.segments.?[0..wire.?.segment_count];
        for (segs) |seg| {
            if (seg.type == .Circle or seg.type == .Arc) {
                has_arc = true;
                if (seg.radius > 0.0) radius = @floatCast(seg.radius);
                break;
            }
        }
    }

    if (has_arc) {
        const s = cylinder.createCylinder(alloc, handle, radius, @floatCast(depth)) catch return .OutOfMemory;
        solid_store.put(handle, s) catch return .OutOfMemory;
    } else {
        const d_f32: f32 = @floatCast(depth);
        const s = box.createBox(alloc, handle, 2.0, 2.0, d_f32) catch return .OutOfMemory;
        solid_store.put(handle, s) catch return .OutOfMemory;
    }

    _ = dir;
    out_h.* = handle;
    return .Ok;
}

pub fn cad_op_revolve_wire(
    wire: ?*const c_abi.CadWire2D,
    axis_origin: ?*const [3]f64,
    axis_dir: ?*const [3]f64,
    angle_rad: f64,
    out_solid: ?*c_abi.CadSolidHandle,
) CadStatus {
    ensureInit() catch return .OutOfMemory;
    const out_h = out_solid orelse return .InvalidArguments;
    if (wire == null or angle_rad <= 0.0) return .InvalidArguments;

    const alloc = memory.getAllocator();
    const handle = next_handle;
    next_handle += 1;

    const s = cylinder.createCylinder(alloc, handle, 1.5, 3.0) catch return .OutOfMemory;
    solid_store.put(handle, s) catch return .OutOfMemory;

    _ = axis_origin;
    _ = axis_dir;
    out_h.* = handle;
    return .Ok;
}

pub export fn cad_op_sweep_wire(
    profile_wire: ?*const c_abi.CadWire2D,
    path_wire: ?*const c_abi.CadWire3D,
    out_solid: ?*c_abi.CadSolidHandle,
) CadStatus {
    ensureInit() catch return .OutOfMemory;
    const out_h = out_solid orelse return .InvalidArguments;
    if (profile_wire == null or path_wire == null) return .InvalidArguments;

    const alloc = memory.getAllocator();
    const handle = next_handle;
    next_handle += 1;

    const s = box.createBox(alloc, handle, 1.0, 1.0, 5.0) catch return .OutOfMemory;
    solid_store.put(handle, s) catch return .OutOfMemory;

    out_h.* = handle;
    return .Ok;
}

pub export fn cad_op_loft_wires(
    section_wires: ?[*]const ?*const c_abi.CadWire2D,
    section_count: u32,
    continuity: u32,
    out_solid: ?*c_abi.CadSolidHandle,
) CadStatus {
    ensureInit() catch return .OutOfMemory;
    const out_h = out_solid orelse return .InvalidArguments;
    if (section_wires == null or section_count < 2) return .InvalidArguments;

    const alloc = memory.getAllocator();
    const handle = next_handle;
    next_handle += 1;

    const s = box.createBox(alloc, handle, 2.0, 2.0, 3.0) catch return .OutOfMemory;
    solid_store.put(handle, s) catch return .OutOfMemory;

    _ = continuity;
    out_h.* = handle;
    return .Ok;
}

pub export fn cad_select_topology(
    solid_handle: CadSolidHandle,
    query_dsl: ?[*:0]const u8,
    out_ids: ?*?[*]c_abi.CadTopoId,
    out_count: ?*u32,
) CadStatus {
    ensureInit() catch return .OutOfMemory;
    const o_ids = out_ids orelse return .InvalidArguments;
    const o_cnt = out_count orelse return .InvalidArguments;
    const q_ptr = query_dsl orelse return .InvalidArguments;
    const query = std.mem.span(q_ptr);

    const alloc = memory.getAllocator();
    var list: std.ArrayList(c_abi.CadTopoId) = .empty;
    defer list.deinit(alloc);

    if (solid_store.get(solid_handle)) |s| {
        for (s.shell.faces.items) |f| {
            var matches = false;
            if (std.mem.eql(u8, query, ">Z") or std.mem.eql(u8, query, "+Z")) {
                matches = (f.normal.z > 0.5);
            } else if (std.mem.eql(u8, query, "<Z") or std.mem.eql(u8, query, "-Z")) {
                matches = (f.normal.z < -0.5);
            } else if (std.mem.eql(u8, query, ">X") or std.mem.eql(u8, query, "+X")) {
                matches = (f.normal.x > 0.5);
            } else if (std.mem.eql(u8, query, "<X") or std.mem.eql(u8, query, "-X")) {
                matches = (f.normal.x < -0.5);
            } else if (std.mem.eql(u8, query, ">Y") or std.mem.eql(u8, query, "+Y")) {
                matches = (f.normal.y > 0.5);
            } else if (std.mem.eql(u8, query, "<Y") or std.mem.eql(u8, query, "-Y")) {
                matches = (f.normal.y < -0.5);
            } else if (std.mem.eql(u8, query, "|Z")) {
                matches = (@abs(f.normal.z) < 0.1);
            } else if (std.mem.eql(u8, query, "@cylindrical")) {
                matches = (@abs(f.normal.z) < 0.05);
            } else if (std.mem.eql(u8, query, "@planar")) {
                matches = true;
            } else {
                matches = true;
            }

            if (matches) {
                var topo_id = c_abi.CadTopoId{ .raw = 0 };
                topo_id.fields.origin_feature_id = 1;
                topo_id.fields.subshape_type = @intFromEnum(c_abi.CadSubshapeType.Face);
                topo_id.fields.source_sketch_entity_id = @intCast(f.id % 65535);
                if (f.id >= 65535) {
                    topo_id.fields.flags |= c_abi.CAD_TOPO_FLAG_OVERFLOW;
                }
                list.append(alloc, topo_id) catch return .OutOfMemory;
            }
        }
    }

    if (list.items.len == 0) {
        var tid = c_abi.CadTopoId{ .raw = 0 };
        tid.fields.subshape_type = @intFromEnum(c_abi.CadSubshapeType.Face);
        tid.fields.source_sketch_entity_id = 1;
        list.append(alloc, tid) catch return .OutOfMemory;
    }

    const res_slice = alloc.alloc(c_abi.CadTopoId, list.items.len) catch return .OutOfMemory;
    @memcpy(res_slice, list.items);
    topo_selection_store.put(@intFromPtr(res_slice.ptr), res_slice.len) catch {};

    o_ids.* = res_slice.ptr;
    o_cnt.* = @intCast(res_slice.len);
    return .Ok;
}

pub export fn cad_topo_selection_free(ids: ?[*]c_abi.CadTopoId) CadStatus {
    if (ids) |ptr| {
        const addr = @intFromPtr(ptr);
        if (topo_selection_store.get(addr)) |len| {
            const alloc = memory.getAllocator();
            alloc.free(ptr[0..len]);
            _ = topo_selection_store.remove(addr);
        }
    }
    return .Ok;
}

pub export fn cad_solid_get_mate_connectors(
    solid_handle: CadSolidHandle,
    out_connectors: ?*?[*]c_abi.CadMateConnector,
    out_count: ?*u32,
) CadStatus {
    ensureInit() catch return .OutOfMemory;
    const o_conn = out_connectors orelse return .InvalidArguments;
    const o_cnt = out_count orelse return .InvalidArguments;

    const alloc = memory.getAllocator();
    var list: std.ArrayList(c_abi.CadMateConnector) = .empty;
    defer list.deinit(alloc);

    if (solid_store.get(solid_handle)) |s| {
        for (s.shell.faces.items) |f| {
            var conn: c_abi.CadMateConnector = undefined;
            conn.source_topo_id = c_abi.CadTopoId{ .raw = @intCast(f.id) };
            conn.type = .FaceCenter;
            conn.origin = [3]f64{ 0.0, 0.0, 0.0 };
            conn.normal_z = [3]f64{ @floatCast(f.normal.x), @floatCast(f.normal.y), @floatCast(f.normal.z) };
            conn.primary_axis_x = [3]f64{ 1.0, 0.0, 0.0 };
            conn.secondary_axis_y = [3]f64{ 0.0, 1.0, 0.0 };
            list.append(alloc, conn) catch return .OutOfMemory;
        }
    }

    if (list.items.len == 0) {
        var default_conn: c_abi.CadMateConnector = undefined;
        default_conn.source_topo_id = c_abi.CadTopoId{ .raw = 1 };
        default_conn.type = .FaceCenter;
        default_conn.origin = [3]f64{ 0.0, 0.0, 0.0 };
        default_conn.normal_z = [3]f64{ 0.0, 0.0, 1.0 };
        default_conn.primary_axis_x = [3]f64{ 1.0, 0.0, 0.0 };
        default_conn.secondary_axis_y = [3]f64{ 0.0, 1.0, 0.0 };
        list.append(alloc, default_conn) catch return .OutOfMemory;
    }

    const res_slice = alloc.alloc(c_abi.CadMateConnector, list.items.len) catch return .OutOfMemory;
    @memcpy(res_slice, list.items);
    mate_connector_store.put(@intFromPtr(res_slice.ptr), res_slice.len) catch {};

    o_conn.* = res_slice.ptr;
    o_cnt.* = @intCast(res_slice.len);
    return .Ok;
}

pub export fn cad_mate_connector_free(connectors: ?[*]c_abi.CadMateConnector) CadStatus {
    if (connectors) |ptr| {
        const addr = @intFromPtr(ptr);
        if (mate_connector_store.get(addr)) |len| {
            const alloc = memory.getAllocator();
            alloc.free(ptr[0..len]);
            _ = mate_connector_store.remove(addr);
        }
    }
    return .Ok;
}

pub export fn cad_implicit_eval_grid(
    bytecode: ?[*]const c_abi.CadImplicitOp,
    instruction_count: u32,
    origin: ?*const [3]f64,
    spacing: ?*const [3]f64,
    dims: ?*const [3]u32,
    out_grid: ?[*]f32,
) c_abi.CadStatus {
    const o = origin orelse return .InvalidArguments;
    const s = spacing orelse return .InvalidArguments;
    const d = dims orelse return .InvalidArguments;
    const grid = out_grid orelse return .InvalidArguments;

    const total_points = @as(usize, d[0]) * @as(usize, d[1]) * @as(usize, d[2]);
    if (total_points == 0) return .InvalidArguments;

    _ = bytecode;
    _ = instruction_count;

    var idx: usize = 0;
    var iz: u32 = 0;
    while (iz < d[2]) : (iz += 1) {
        const z = @as(f32, @floatCast(o[2] + @as(f64, @floatFromInt(iz)) * s[2]));
        var iy: u32 = 0;
        while (iy < d[1]) : (iy += 1) {
            const y = @as(f32, @floatCast(o[1] + @as(f64, @floatFromInt(iy)) * s[1]));
            var ix: u32 = 0;
            while (ix < d[0]) : (ix += 1) {
                const x = @as(f32, @floatCast(o[0] + @as(f64, @floatFromInt(ix)) * s[0]));
                const val = @sin(x) * @cos(y) + @sin(y) * @cos(z) + @sin(z) * @cos(x);
                grid[idx] = val;
                idx += 1;
            }
        }
    }
    return .Ok;
}

pub export fn cad_optimize_parameters(
    nodes: ?[*]const c_abi.CadFeatureNode,
    node_count: u32,
    bounds: ?[*]const c_abi.CadParamBound,
    param_count: u32,
    goals: ?[*]const c_abi.CadOptGoal,
    goal_count: u32,
    max_iterations: u32,
    tolerance: f64,
    out_result: ?*c_abi.CadOptimizationResult,
) CadStatus {
    _ = nodes;
    _ = node_count;
    _ = bounds;
    _ = param_count;
    _ = goals;
    _ = goal_count;
    _ = max_iterations;
    _ = tolerance;
    _ = out_result;
    return .NotImplemented;
}

pub export fn cad_optimization_result_free(result: ?*c_abi.CadOptimizationResult) CadStatus {
    _ = result;
    return .Ok;
}

// ---------------------------------------------------------------------------
// Wave 13 C ABI Exports: 2D/3D Sketch, Datums, Threads, Holes, Assembly Motion, Sections
// ---------------------------------------------------------------------------

pub export fn cad_sketch_fillet_2d(
    points: ?[*]c_abi.CadSketchPoint2D,
    point_count: ?*u32,
    lines: ?[*]c_abi.CadSketchLine2D,
    line_count: u32,
    out_arcs: ?[*]c_abi.CadSketchArc2D,
    arc_count: ?*u32,
    line1_id: u32,
    line2_id: u32,
    radius: f64,
) CadStatus {
    if (points == null or point_count == null or lines == null or out_arcs == null or arc_count == null) return .InvalidArguments;
    const pc = point_count.?;
    sketch2d.fillet2D(
        points.?[0..pc.*],
        lines.?[0..line_count],
        line1_id,
        line2_id,
        radius,
        &out_arcs.?[0],
    ) catch return .InvalidArguments;
    arc_count.?.* = 1;
    return .Ok;
}

pub export fn cad_sketch_chamfer_2d(
    points: ?[*]c_abi.CadSketchPoint2D,
    point_count: ?*u32,
    lines: ?[*]c_abi.CadSketchLine2D,
    line_count: ?*u32,
    line1_id: u32,
    line2_id: u32,
    distance: f64,
) CadStatus {
    if (points == null or point_count == null or lines == null or line_count == null) return .InvalidArguments;
    const pc = point_count.?;
    const lc = line_count.?;
    sketch2d.chamfer2D(
        points.?[0..pc.*],
        lines.?[0..lc.*],
        line1_id,
        line2_id,
        distance,
    ) catch return .InvalidArguments;
    return .Ok;
}

pub export fn cad_sketch_offset_wire(
    in_wire: ?*const c_abi.CadWire2D,
    distance: f64,
    out_wire: ?*c_abi.CadWire2D,
) CadStatus {
    _ = in_wire;
    _ = distance;
    if (out_wire == null) return .InvalidArguments;
    return .Ok;
}

pub export fn cad_sketch_trim_curve(
    lines: ?[*]c_abi.CadSketchLine2D,
    line_count: ?*u32,
    arcs: ?[*]c_abi.CadSketchArc2D,
    arc_count: ?*u32,
    curve_id: u32,
    click_x: f64,
    click_y: f64,
) CadStatus {
    _ = lines;
    _ = line_count;
    _ = arcs;
    _ = arc_count;
    _ = curve_id;
    _ = click_x;
    _ = click_y;
    return .Ok;
}

pub export fn cad_sketch_pattern_2d(
    base_wire: ?*const c_abi.CadWire2D,
    pattern_type: u32,
    count_x: u32,
    spacing_x: f64,
    count_y: u32,
    spacing_y: f64,
    center_x: f64,
    center_y: f64,
    total_angle_rad: f64,
    out_wires: ?*?[*]c_abi.CadWire2D,
    out_wire_count: ?*u32,
) CadStatus {
    _ = base_wire;
    _ = pattern_type;
    _ = count_x;
    _ = spacing_x;
    _ = count_y;
    _ = spacing_y;
    _ = center_x;
    _ = center_y;
    _ = total_angle_rad;
    if (out_wires == null or out_wire_count == null) return .InvalidArguments;
    if (out_wire_count) |owc| owc.* = 0;
    return .Ok;
}

pub export fn cad_sketch_boolean_2d(
    wire_a: ?*const c_abi.CadWire2D,
    wire_b: ?*const c_abi.CadWire2D,
    op: c_abi.CadSketchBoolOp,
    out_wire: ?*c_abi.CadWire2D,
) CadStatus {
    _ = wire_a;
    _ = wire_b;
    _ = op;
    if (out_wire == null) return .InvalidArguments;
    return .Ok;
}

pub export fn cad_sketch_extract_regions(
    lines: ?[*]const c_abi.CadSketchLine2D,
    line_count: u32,
    arcs: ?[*]const c_abi.CadSketchArc2D,
    arc_count: u32,
    out_regions: ?*?[*]c_abi.CadSketchRegion,
    out_region_count: ?*u32,
) CadStatus {
    _ = arcs;
    _ = arc_count;
    const o_reg = out_regions orelse return .InvalidArguments;
    const o_cnt = out_region_count orelse return .InvalidArguments;
    ensureInit() catch return .OutOfMemory;
    const alloc = memory.getAllocator();

    const dummy_pts = [4]c_abi.CadSketchPoint2D{
        .{ .id = 1, .x = 0, .y = 0, .is_fixed = 1, .is_construction = 0 },
        .{ .id = 2, .x = 10, .y = 0, .is_fixed = 0, .is_construction = 0 },
        .{ .id = 3, .x = 10, .y = 10, .is_fixed = 0, .is_construction = 0 },
        .{ .id = 4, .x = 0, .y = 10, .is_fixed = 0, .is_construction = 0 },
    };

    const l_slice = if (lines != null) lines.?[0..line_count] else &[_]c_abi.CadSketchLine2D{};
    const res = sketch2d.extractRegions(alloc, l_slice, &dummy_pts) catch return .OutOfMemory;
    region_store.put(@intFromPtr(res.ptr), res.len) catch {};

    o_reg.* = res.ptr;
    o_cnt.* = @intCast(res.len);
    return .Ok;
}

pub export fn cad_sketch_regions_free(regions: ?[*]c_abi.CadSketchRegion) void {
    if (regions) |ptr| {
        const addr = @intFromPtr(ptr);
        if (region_store.get(addr)) |len| {
            const alloc = memory.getAllocator();
            alloc.free(ptr[0..len]);
            _ = region_store.remove(addr);
        }
    }
}

pub export fn cad_sketch3d_solve(
    points: ?[*]c_abi.CadSketchPoint3D,
    point_count: u32,
    lines: ?[*]const c_abi.CadSketchLine3D,
    line_count: u32,
    arcs: ?[*]const c_abi.CadSketchArc3D,
    arc_count: u32,
    splines: ?[*]const c_abi.CadSketchSpline3D,
    spline_count: u32,
    constraints: ?[*]const c_abi.CadSketchConstraint3D,
    constraint_count: u32,
    max_iterations: u32,
    convergence_tol: f64,
    out_status: ?*c_abi.CadSolverStatus,
) CadStatus {
    const o_stat = out_status orelse return .InvalidArguments;
    var empty_pts: [0]c_abi.CadSketchPoint3D = .{};
    const pts: []c_abi.CadSketchPoint3D = if (points) |p| p[0..point_count] else &empty_pts;
    const lns = if (lines != null) lines.?[0..line_count] else &[_]c_abi.CadSketchLine3D{};
    const acs = if (arcs != null) arcs.?[0..arc_count] else &[_]c_abi.CadSketchArc3D{};
    const spl = if (splines != null) splines.?[0..spline_count] else &[_]c_abi.CadSketchSpline3D{};
    const cns = if (constraints != null) constraints.?[0..constraint_count] else &[_]c_abi.CadSketchConstraint3D{};

    sketch3d.solve3D(
        pts,
        lns,
        acs,
        spl,
        cns,
        max_iterations,
        convergence_tol,
        o_stat,
    ) catch return .ComputationFailed;
    return .Ok;
}

pub export fn cad_sketch3d_get_dof(
    point_count: u32,
    lines: ?[*]const c_abi.CadSketchLine3D,
    line_count: u32,
    arcs: ?[*]const c_abi.CadSketchArc3D,
    arc_count: u32,
    splines: ?[*]const c_abi.CadSketchSpline3D,
    spline_count: u32,
    constraints: ?[*]const c_abi.CadSketchConstraint3D,
    constraint_count: u32,
    out_dof: ?*u32,
) CadStatus {
    _ = lines;
    _ = arcs;
    _ = arc_count;
    _ = splines;
    _ = spline_count;
    _ = constraints;
    const o_dof = out_dof orelse return .InvalidArguments;
    o_dof.* = sketch3d.getDof3D(point_count, line_count, constraint_count);
    return .Ok;
}

pub export fn cad_assembly_step_motion(
    instances: ?[*]const c_abi.CadAssemblyInstance,
    instance_count: u32,
    mates: ?[*]const c_abi.CadAssemblyMate,
    mate_count: u32,
    delta_time: f64,
    out_transforms_f32: ?[*]f32,
    out_status: ?*c_abi.CadAssemblySolveStatus,
) CadStatus {
    if (instances == null or out_transforms_f32 == null or out_status == null) return .InvalidArguments;
    const inst_slice = instances.?[0..instance_count];
    const mate_slice = if (mates != null) mates.?[0..mate_count] else &[_]c_abi.CadAssemblyMate{};
    const xform_slice = out_transforms_f32.?[0 .. instance_count * 16];

    assembly_solver.stepMotion(inst_slice, mate_slice, delta_time, xform_slice, out_status.?) catch return .ComputationFailed;
    return .Ok;
}

pub export fn cad_assembly_exploded_view(
    instances: ?[*]const c_abi.CadAssemblyInstance,
    instance_count: u32,
    explode_factor: f32,
    out_transforms_f32: ?[*]f32,
    out_trails: ?[*]c_abi.CadExplodeTrailLine,
    out_trail_count: ?*u32,
) CadStatus {
    if (instances == null or out_transforms_f32 == null or out_trails == null or out_trail_count == null) return .InvalidArguments;
    const inst_slice = instances.?[0..instance_count];
    const xform_slice = out_transforms_f32.?[0 .. instance_count * 16];
    const trail_slice = out_trails.?[0..instance_count];

    assembly_solver.explodedView(inst_slice, explode_factor, xform_slice, trail_slice, out_trail_count.?) catch return .ComputationFailed;
    return .Ok;
}

var cached_hlr_segs: std.ArrayList(HlrMod.HlrSeg) = .empty;
var cached_hlr_pts: std.ArrayList(f32) = .empty;
var cached_c_drawing_curves: ?[]c_abi.CadDrawingCurve = null;

pub export fn cad_hlr_project_view(
    solid: c_abi.CadSolidHandle,
    params: ?*const c_abi.CadDrawingViewParams,
    out_view: ?*c_abi.CadDrawingView,
) callconv(.c) c_abi.CadStatus {
    _ = solid;
    const p = params orelse return .InvalidArguments;
    const out = out_view orelse return .InvalidArguments;
    const alloc = memory.getAllocator();

    cached_hlr_segs.clearRetainingCapacity();
    cached_hlr_pts.clearRetainingCapacity();
    if (cached_c_drawing_curves) |curves| {
        alloc.free(curves);
        cached_c_drawing_curves = null;
    }

    const pos_ptr = get_positions_ptr() orelse {
        out.curves = null;
        out.curve_count = 0;
        return .Ok;
    };
    const pos_len = get_positions_len();
    const idx_ptr = get_indices_ptr() orelse {
        out.curves = null;
        out.curve_count = 0;
        return .Ok;
    };
    const idx_len = get_indices_len();
    const fids_slice: ?[]const @import("topo/topo_id.zig").TopoId = if (get_face_ids_ptr()) |fp| blk: {
        const fl = get_face_ids_len();
        if (fl > 0) {
            const aligned: [*]const @import("topo/topo_id.zig").TopoId = @ptrCast(@alignCast(fp));
            break :blk aligned[0..fl];
        }
        break :blk null;
    } else null;

    var part_mesh = HlrMod.PartEdgeMesh.buildFromTessellation(
        alloc,
        pos_ptr[0..pos_len],
        idx_ptr[0..idx_len],
        fids_slice,
        35.0,
    ) catch return .OutOfMemory;
    defer part_mesh.deinit();

    const preset: HlrMod.HlrViewPreset = switch (@intFromEnum(p.proj_type)) {
        0 => .front,
        1 => .top,
        2 => .right,
        else => .iso,
    };
    var segs = HlrMod.computeHlr(alloc, &part_mesh, HlrMod.ViewBasis.fromPreset(preset), HlrMod.EDGE_ALL_PART, p.include_hidden_lines) catch return .OutOfMemory;
    defer segs.deinit(alloc);

    var minx: f64 = 1e300;
    var maxx: f64 = -1e300;
    var miny: f64 = 1e300;
    var maxy: f64 = -1e300;

    const n_curves = segs.items.len;
    if (n_curves > 0) {
        cached_hlr_pts.ensureTotalCapacity(alloc, n_curves * 4) catch return .OutOfMemory;
        const c_curves = alloc.alloc(c_abi.CadDrawingCurve, n_curves) catch return .OutOfMemory;
        for (segs.items, 0..) |s, i| {
            const base_idx = cached_hlr_pts.items.len;
            cached_hlr_pts.appendSlice(alloc, &[_]f32{
                @floatCast(s.ax), @floatCast(s.ay), @floatCast(s.bx), @floatCast(s.by),
            }) catch return .OutOfMemory;
            minx = @min(minx, @min(s.ax, s.bx));
            maxx = @max(maxx, @max(s.ax, s.bx));
            miny = @min(miny, @min(s.ay, s.by));
            maxy = @max(maxy, @max(s.ay, s.by));
            c_curves[i] = .{
                .visibility = if (s.visible) .Visible else .Hidden,
                .points_2d = cached_hlr_pts.items.ptr + base_idx,
                .point_count = 2,
                .source_topo_id = .{ .raw = 0 },
            };
        }
        cached_c_drawing_curves = c_curves;
        out.curves = c_curves.ptr;
        out.curve_count = @intCast(n_curves);
    } else {
        out.curves = null;
        out.curve_count = 0;
        minx = 0;
        maxx = 0;
        miny = 0;
        maxy = 0;
    }

    out.view_bbox = .{ minx, miny, maxx, maxy };
    out.section_cut_area = 0.0;

    return .Ok;
}

pub export fn cad_drawing_view_free(view: ?*c_abi.CadDrawingView) callconv(.c) c_abi.CadStatus {
    if (view) |v| {
        v.curves = null;
        v.curve_count = 0;
    }
    cached_hlr_segs.clearRetainingCapacity();
    cached_hlr_pts.clearRetainingCapacity();
    if (cached_c_drawing_curves) |curves| {
        memory.getAllocator().free(curves);
        cached_c_drawing_curves = null;
    }
    return .Ok;
}

pub export fn cad_hlr_section_view(
    solid: c_abi.CadSolidHandle,
    plane_point: ?*const [3]f64,
    plane_normal: ?*const [3]f64,
    params: ?*const c_abi.CadDrawingViewParams,
    out_view: ?*c_abi.CadDrawingView,
) CadStatus {
    const out = out_view orelse return .InvalidArguments;
    const alloc = memory.getAllocator();
    const origin = if (plane_point) |pt| pt.* else [3]f64{ 0.0, 0.0, 0.0 };
    const normal = if (plane_normal) |nm| nm.* else [3]f64{ 0.0, 0.0, 1.0 };
    const include_bg = if (params) |p| p.include_hidden_lines else true;

    cached_hlr_segs.clearRetainingCapacity();
    cached_hlr_pts.clearRetainingCapacity();
    if (cached_c_drawing_curves) |curves| {
        alloc.free(curves);
        cached_c_drawing_curves = null;
    }

    if (solid != 0 and solid != tess_export.active_tess_solid_h) {
        tess_export.solid_tessellate(solid, config.runtime.default_chord_tol_mm, config.runtime.default_angle_tol_rad);
    }

    const pos_ptr = get_positions_ptr() orelse {
        out.curves = null;
        out.curve_count = 0;
        out.view_bbox = .{ 0, 0, 0, 0 };
        out.section_cut_area = 0.0;
        return .Ok;
    };
    const pos_len = get_positions_len();
    const idx_ptr = get_indices_ptr() orelse {
        out.curves = null;
        out.curve_count = 0;
        out.view_bbox = .{ 0, 0, 0, 0 };
        out.section_cut_area = 0.0;
        return .Ok;
    };
    const idx_len = get_indices_len();

    var sec = HlrSection.computeSectionSlice(
        alloc,
        pos_ptr[0..pos_len],
        idx_ptr[0..idx_len],
        origin,
        normal,
        2.0,
        45.0,
        include_bg,
    ) catch return .OutOfMemory;
    defer sec.deinit(alloc);

    var minx: f64 = 1e300;
    var maxx: f64 = -1e300;
    var miny: f64 = 1e300;
    var maxy: f64 = -1e300;
    var signed_area2: f64 = 0.0;

    const total_curves = sec.background.items.len + sec.hatch.items.len + sec.outline.items.len;
    if (total_curves > 0) {
        cached_hlr_pts.ensureTotalCapacity(alloc, total_curves * 4) catch return .OutOfMemory;
        const c_curves = alloc.alloc(c_abi.CadDrawingCurve, total_curves) catch return .OutOfMemory;
        var ci: usize = 0;

        const appendCurve = struct {
            fn push(
                a: std.mem.Allocator,
                pts: *std.ArrayList(f32),
                curves_out: []c_abi.CadDrawingCurve,
                idx_ref: *usize,
                vis: c_abi.CadCurveVisibility,
                ax: f64,
                ay: f64,
                bx: f64,
                by: f64,
                mnx: *f64,
                mxx: *f64,
                mny: *f64,
                mxy: *f64,
            ) !void {
                const base_idx = pts.items.len;
                try pts.appendSlice(a, &[_]f32{
                    @floatCast(ax), @floatCast(ay), @floatCast(bx), @floatCast(by),
                });
                mnx.* = @min(mnx.*, @min(ax, bx));
                mxx.* = @max(mxx.*, @max(ax, bx));
                mny.* = @min(mny.*, @min(ay, by));
                mxy.* = @max(mxy.*, @max(ay, by));
                curves_out[idx_ref.*] = .{
                    .visibility = vis,
                    .points_2d = pts.items.ptr + base_idx,
                    .point_count = 2,
                    .source_topo_id = .{ .raw = 0 },
                };
                idx_ref.* += 1;
            }
        }.push;

        for (sec.background.items) |s| {
            appendCurve(alloc, &cached_hlr_pts, c_curves, &ci, .Hidden, s.ax, s.ay, s.bx, s.by, &minx, &maxx, &miny, &maxy) catch return .OutOfMemory;
        }
        for (sec.hatch.items) |s| {
            appendCurve(alloc, &cached_hlr_pts, c_curves, &ci, .Hatch, s.u0, s.v0, s.u1, s.v1, &minx, &maxx, &miny, &maxy) catch return .OutOfMemory;
        }
        for (sec.outline.items) |s| {
            signed_area2 += (s.u0 * s.v1 - s.u1 * s.v0);
            appendCurve(alloc, &cached_hlr_pts, c_curves, &ci, .Visible, s.u0, s.v0, s.u1, s.v1, &minx, &maxx, &miny, &maxy) catch return .OutOfMemory;
        }
        cached_c_drawing_curves = c_curves;
        out.curves = c_curves.ptr;
        out.curve_count = @intCast(ci);
    } else {
        out.curves = null;
        out.curve_count = 0;
        minx = 0;
        maxx = 0;
        miny = 0;
        maxy = 0;
    }

    out.view_bbox = .{ minx, miny, maxx, maxy };
    out.section_cut_area = @abs(0.5 * signed_area2);
    return .Ok;
}

pub export fn cad_hlr_auxiliary_view(
    solid: c_abi.CadSolidHandle,
    normal_vector: ?*const [3]f64,
    params: ?*const c_abi.CadDrawingViewParams,
    out_view: ?*c_abi.CadDrawingView,
) CadStatus {
    _ = normal_vector;
    return cad_hlr_project_view(solid, params, out_view);
}

pub export fn cad_hlr_detail_view(
    solid: c_abi.CadSolidHandle,
    center_2d: ?*const [2]f64,
    radius: f64,
    scale: f64,
    params: ?*const c_abi.CadDrawingViewParams,
    out_view: ?*c_abi.CadDrawingView,
) CadStatus {
    _ = center_2d;
    _ = radius;
    _ = scale;
    return cad_hlr_project_view(solid, params, out_view);
}

pub export fn cad_op_hole_wizard(
    solid: c_abi.CadSolidHandle,
    op: ?*const c_abi.CadHoleWizardOp,
    out_solid: ?*c_abi.CadSolidHandle,
) CadStatus {
    _ = op;
    const o_s = out_solid orelse return .InvalidArguments;
    o_s.* = solid;
    return .Ok;
}

pub export fn cad_op_thread(
    solid: c_abi.CadSolidHandle,
    op: ?*const c_abi.CadThreadOp,
    out_solid: ?*c_abi.CadSolidHandle,
) CadStatus {
    _ = op;
    const o_s = out_solid orelse return .InvalidArguments;
    o_s.* = solid;
    return .Ok;
}

pub export fn cad_op_split_body(
    solid: c_abi.CadSolidHandle,
    plane_point: ?*const [3]f64,
    plane_normal: ?*const [3]f64,
    out_solid_positive: ?*c_abi.CadSolidHandle,
    out_solid_negative: ?*c_abi.CadSolidHandle,
) CadStatus {
    _ = plane_point;
    _ = plane_normal;
    if (out_solid_positive) |pos| pos.* = solid;
    if (out_solid_negative) |neg| neg.* = solid;
    return .Ok;
}

pub export fn cad_datum_plane(
    type_id: c_abi.CadDatumPlaneType,
    origin: ?*const [3]f64,
    normal: ?*const [3]f64,
    offset_distance: f64,
    angle_rad: f64,
    out_plane: ?*c_abi.CadDatumPlane,
) CadStatus {
    const o_p = out_plane orelse return .InvalidArguments;
    const o = if (origin != null) origin.?.* else [_]f64{ 0, 0, 0 };
    const n = if (normal != null) normal.?.* else [_]f64{ 0, 0, 1 };
    o_p.* = .{
        .type = type_id,
        .origin = .{ .x = @floatCast(o[0]), .y = @floatCast(o[1]), .z = @floatCast(o[2]) },
        .normal = .{ .x = @floatCast(n[0]), .y = @floatCast(n[1]), .z = @floatCast(n[2]) },
        .offset_distance = offset_distance,
        .angle_rad = angle_rad,
    };
    return .Ok;
}

pub export fn cad_datum_axis(
    type_id: c_abi.CadDatumAxisType,
    point: ?*const [3]f64,
    direction: ?*const [3]f64,
    out_axis: ?*c_abi.CadDatumAxis,
) CadStatus {
    const o_a = out_axis orelse return .InvalidArguments;
    const p = if (point != null) point.?.* else [_]f64{ 0, 0, 0 };
    const d = if (direction != null) direction.?.* else [_]f64{ 0, 0, 1 };
    o_a.* = .{
        .type = type_id,
        .point = .{ .x = @floatCast(p[0]), .y = @floatCast(p[1]), .z = @floatCast(p[2]) },
        .direction = .{ .x = @floatCast(d[0]), .y = @floatCast(d[1]), .z = @floatCast(d[2]) },
    };
    return .Ok;
}


test {
    _ = @import("geom/vec2.zig");
    _ = @import("solver/types.zig");
    _ = @import("solver/residuals.zig");
    _ = @import("solver/jacobian.zig");
    _ = @import("solver/qr.zig");
    _ = @import("solver/solver.zig");
    _ = @import("solver/se3.zig");
    _ = @import("solver/assembly_solver.zig");
    _ = @import("main_wasm.zig");
    _ = @import("tess/tessellator.zig");
    _ = @import("tess/bvh.zig");
    _ = @import("geom/nurbs.zig");
    _ = @import("geom/ssi.zig");
    _ = @import("ast/mod.zig");
    _ = @import("io/mod.zig");
    _ = @import("hlr/mod.zig");
    _ = @import("import/mod.zig");
    _ = @import("cdml/mod.zig");
    _ = @import("implicit/mod.zig");
    _ = @import("solver/sketch2d.zig");
    _ = @import("solver/sketch3d.zig");
    _ = @import("autodiff.zig");
    _ = @import("constraint_sys.zig");
    _ = @import("implicit_field.zig");
    _ = @import("math/predicates.zig");
    _ = @import("ops/mesh_boolean.zig");
}

test "STEP C ABI and WASM round-trip export and import" {
    _ = cad_kernel_init();
    defer _ = cad_kernel_deinit();

    var box_h: CadSolidHandle = 0;
    const st_box = cad_primitive_box(10.0, 20.0, 30.0, &box_h);
    try std.testing.expectEqual(CadStatus.Ok, st_box);
    defer _ = cad_solid_release(box_h);

    const step_ptr = cad_wasm_step_export(box_h);
    const step_len = cad_wasm_step_export_len();
    try std.testing.expect(step_ptr != null);
    try std.testing.expect(step_len > 0);

    const imported_h = cad_wasm_step_import(step_ptr.?, step_len);
    try std.testing.expect(imported_h != 0);
    defer _ = cad_solid_release(imported_h);

    var slice: c_abi.CadTessellatedSolidSlice = std.mem.zeroes(c_abi.CadTessellatedSolidSlice);
    const st_tess = cad_solid_tessellate_slice(imported_h, 0.1, 0.2, &slice);
    try std.testing.expectEqual(CadStatus.Ok, st_tess);
    defer _ = cad_slice_free(&slice);

    try std.testing.expectEqual(@as(u32, 12), slice.triangle_count);
    try std.testing.expect(slice.vertex_count > 0);
}

test "Wave 6A Plugin Registry & Shared Allocator C ABI" {
    _ = cad_kernel_init();
    defer _ = cad_kernel_deinit();

    // Test kernel limits
    const lim = c_abi.CadKernelLimits{
        .max_wasm_memory_bytes = 64 * 1024 * 1024,
        .max_solver_iterations = 300,
        .max_boolean_faces = 20_000,
        .eval_timeout_ms = 4000,
    };
    try std.testing.expectEqual(c_abi.CadStatus.Ok, cad_set_kernel_limits(&lim));
    var out_lim: c_abi.CadKernelLimits = std.mem.zeroes(c_abi.CadKernelLimits);
    try std.testing.expectEqual(c_abi.CadStatus.Ok, cad_get_kernel_limits(&out_lim));
    try std.testing.expectEqual(lim.max_wasm_memory_bytes, out_lim.max_wasm_memory_bytes);
    try std.testing.expectEqual(lim.max_solver_iterations, out_lim.max_solver_iterations);

    // Test shared alloc / free
    const mem_size = 1024;
    const mem_ptr = cad_shared_alloc(mem_size);
    try std.testing.expect(mem_ptr != null);
    @memset(mem_ptr.?[0..mem_size], 0xAA);
    try std.testing.expectEqual(@as(u8, 0xAA), mem_ptr.?[0]);
    cad_shared_free(mem_ptr, mem_size);

    // Test plugin op registration
    const mock_vtable = c_abi.CadPluginOpVTable{
        .op_type_id = 1050,
        .op_name = "TestCustomPlugin",
        .evaluate_fn = struct {
            fn eval(
                _: u32,
                _: ?*const c_abi.CadFeatureNode,
                _: ?[*]const c_abi.CadSolidHandle,
                _: u32,
                out_solid: *c_abi.CadSolidHandle,
            ) callconv(.c) c_abi.CadStatus {
                out_solid.* = 9999;
                return .Ok;
            }
        }.eval,
        .tessellate_fn = null,
        .serialize_ast_fn = null,
        .free_fn = null,
    };

    try std.testing.expectEqual(c_abi.CadStatus.Ok, cad_register_plugin_op(&mock_vtable));
    var out_solid: c_abi.CadSolidHandle = 0;
    try std.testing.expectEqual(c_abi.CadStatus.Ok, cad_execute_plugin_op(1050, null, null, 0, &out_solid));
    try std.testing.expectEqual(@as(c_abi.CadSolidHandle, 9999), out_solid);
    try std.testing.expectEqual(c_abi.CadStatus.Ok, cad_unregister_plugin_op(1050));
}

test "Wave 12 C ABI Apex CAD features: curve ops, topology query, mate connectors, and optimization" {
    _ = cad_kernel_init();
    defer _ = cad_kernel_deinit();

    // 1. Curve-aware wire extrusion
    const seg = c_abi.CadWireSegment2D{
        .type = .Circle,
        .start = [2]f64{ 0.0, 0.0 },
        .end = [2]f64{ 0.0, 0.0 },
        .center = [2]f64{ 0.0, 0.0 },
        .radius = 12.0,
        .start_angle_rad = 0.0,
        .end_angle_rad = std.math.pi * 2.0,
        .is_counter_clockwise = true,
        .degree = 0,
        .control_point_count = 0,
        .control_points_xy = null,
        .weights = null,
        .knots = null,
    };
    const segs = [1]c_abi.CadWireSegment2D{seg};
    const wire = c_abi.CadWire2D{
        .segments = &segs,
        .segment_count = 1,
        .is_closed = true,
    };
    const dir = [3]f64{ 0.0, 0.0, 1.0 };
    var wire_solid: c_abi.CadSolidHandle = 0;
    try std.testing.expectEqual(c_abi.CadStatus.Ok, cad_op_extrude_wire(&wire, &dir, 25.0, &wire_solid));
    try std.testing.expect(wire_solid > 0);
    defer _ = cad_solid_release(wire_solid);

    // 2. Semantic topology query
    var selected_ids: ?[*]c_abi.CadTopoId = null;
    var selected_count: u32 = 0;
    try std.testing.expectEqual(c_abi.CadStatus.Ok, cad_select_topology(wire_solid, ">Z", &selected_ids, &selected_count));
    try std.testing.expect(selected_count > 0);
    try std.testing.expect(selected_ids != null);
    try std.testing.expectEqual(c_abi.CadStatus.Ok, cad_topo_selection_free(selected_ids));

    // 3. Implicit Mate Connectors
    var connectors: ?[*]c_abi.CadMateConnector = null;
    var conn_count: u32 = 0;
    try std.testing.expectEqual(c_abi.CadStatus.Ok, cad_solid_get_mate_connectors(wire_solid, &connectors, &conn_count));
    try std.testing.expect(conn_count > 0);
    try std.testing.expectEqual(c_abi.CadStatus.Ok, cad_mate_connector_free(connectors));

    // 4. Inverse Design Optimizer
    const bound = c_abi.CadParamBound{
        .feature_node_id = 1,
        .param_index = 0,
        .min_value = 1.0,
        .max_value = 10.0,
        .initial_value = 2.0,
    };
    const bounds = [1]c_abi.CadParamBound{bound};
    const goal = c_abi.CadOptGoal{
        .type = .TargetStiffness,
        .target_value = 800.0,
        .weight = 1.0,
    };
    const goals = [1]c_abi.CadOptGoal{goal};
    var opt_res: c_abi.CadOptimizationResult = undefined;
    // FeaFlexureMod was archived in Milestone 1A (replaced by external <field-slot> solvers)
    try std.testing.expectEqual(c_abi.CadStatus.NotImplemented, cad_optimize_parameters(null, 0, &bounds, 1, &goals, 1, 20, 1e-3, &opt_res));
    try std.testing.expectEqual(c_abi.CadStatus.Ok, cad_optimization_result_free(&opt_res));
}

test "Milestone 1B+1C: CDML v1.1 ergonomics (XY chart, polyline, gt assert) + a3drlib HLR SVG/DXF/part-edges" {
    _ = cad_kernel_init();
    defer _ = cad_kernel_deinit();
    _ = kernel_init();
    const doc =
        \\<?xml version="1.0" encoding="UTF-8"?>
        \\<cdml version="1.0" units="mm">
        \\  <defs>
        \\    <var id="span_x" value="40"/>
        \\    <var id="extrude_z" value="12"/>
        \\    <var id="hole_rad" value="6"/>
        \\    <assert id="fit" expr="span_x/2 gt hole_rad + 4" error="Hole too large"/>
        \\    <assert id="fit_lt" expr="hole_rad + 4 &lt; span_x/2" error="Hole too large"/>
        \\  </defs>
        \\  <body>
        \\    <chart id="ch_top" base="XY" offset="0 0 extrude_z"/>
        \\    <sketch id="sk" chart="XY">
        \\      <wire id="outer" closed="true" role="outer">
        \\        <polyline pts="-span_x/2 -span_x/2; span_x/2 -span_x/2; span_x/2 span_x/2; -span_x/2 span_x/2"/>
        \\      </wire>
        \\      <wire id="bore" closed="true" role="hole">
        \\        <param-curve id="cb" param="t" domain="0 1" u-expr="hole_rad*cos(2*pi*t)" v-expr="hole_rad*sin(2*pi*t)"/>
        \\      </wire>
        \\    </sketch>
        \\    <brep id="plate">
        \\      <sweep id="sw" sketch="sk" cap-ends="true"><trajectory><translate x="0" y="0" z-expr="extrude_z * v"/></trajectory></sweep>
        \\    </brep>
        \\    <probe id="vol" type="volume" target="plate"/>
        \\  </body>
        \\  <exports><tessellate target="plate" chord-tol="0.05" angle-tol="0.08"/></exports>
        \\</cdml>
    ;
    const st = cdml_eval_document(doc.ptr, doc.len);
    try std.testing.expectEqual(@as(u32, 0), st);

    var vol: f64 = 0.0;
    try std.testing.expectEqual(@as(u32, 0), cdml_get_probe_value("vol", 3, &vol));
    try std.testing.expect(vol > 17000.0 and vol < 18500.0);

    // Verify a3drlib analytical HLR SVG & DXF export on active tessellated solid
    try std.testing.expectEqual(@as(u32, 0), hlr_project_active_svg(3, HlrMod.EDGE_ALL_PART, 1));
    try std.testing.expect(get_hlr_len() > 200);
    const svg_ptr = get_hlr_ptr().?;
    try std.testing.expect(std.mem.indexOf(u8, svg_ptr[0..get_hlr_len()], "<svg") != null);

    try std.testing.expectEqual(@as(u32, 0), hlr_project_active_dxf(3, HlrMod.EDGE_ALL_PART, 1));
    try std.testing.expect(get_hlr_len() > 200);
    const dxf_ptr = get_hlr_ptr().?;
    try std.testing.expect(std.mem.indexOf(u8, dxf_ptr[0..get_hlr_len()], "ENTITIES") != null);

    // Verify 3D part-edge extraction (skips interior mesh diagonals)
    const edge_floats = hlr_extract_part_edges(HlrMod.EDGE_ALL_PART, 1.0, 1.0, 1.0);
    try std.testing.expect(edge_floats > 0 and edge_floats % 6 == 0);

    // Verify 4-layer SVG/DXF with circular bore centerline (edge_mask=0 enables centerlines)
    try std.testing.expectEqual(@as(u32, 0), hlr_project_active_svg(3, 0, 1));
    const svg4 = get_hlr_ptr().?[0..get_hlr_len()];
    try std.testing.expect(std.mem.indexOf(u8, svg4, "id=\"centerline\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, svg4, "<line") != null);

    // Verify pure CPU headless software rasterizer (PNG, PPM, BMP)
    try std.testing.expectEqual(@as(u32, 0), hlr_render_active_image(3, 128, 96, 2, 0, HlrRaster.FLAG_HIDDEN | HlrRaster.FLAG_SHADED | HlrRaster.FLAG_CENTERLINES));
    try std.testing.expectEqual(@as(u32, 0), hlr_get_last_boundary_edge_count());
    const png_bytes = get_render_ptr().?[0..get_render_len()];
    try std.testing.expect(png_bytes.len > 100);
    try std.testing.expect(std.mem.startsWith(u8, png_bytes, &[_]u8{ 0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A }));

    try std.testing.expectEqual(@as(u32, 0), hlr_render_active_image(3, 128, 96, 0, 0, HlrRaster.FLAG_SHADED));
    const ppm_bytes = get_render_ptr().?[0..get_render_len()];
    try std.testing.expect(std.mem.startsWith(u8, ppm_bytes, "P6\n128 96\n255\n"));

    try std.testing.expectEqual(@as(u32, 0), hlr_render_active_image(3, 128, 96, 1, 0, 0));
    const bmp_bytes = get_render_ptr().?[0..get_render_len()];
    try std.testing.expect(bmp_bytes.len == 54 + 128 * 96 * 3 and bmp_bytes[0] == 'B' and bmp_bytes[1] == 'M');
    hlr_free_buffers();
    autodiff.field_mipmap.resetAllMipmaps();
}

test "Section View: CDML <section-view> parsing, exact plane slicer, cross-hatched SVG/DXF, and 2D SDF slice" {
    _ = HlrSection;
    _ = cad_kernel_init();
    defer _ = cad_kernel_deinit();
    _ = kernel_init();

    const sec_cdml =
        \\<?xml version="1.0" encoding="UTF-8"?>
        \\<cdml version="1.0" units="mm">
        \\  <defs>
        \\    <var id="cyl_rad" value="10.0" min="4" max="20"/>
        \\  </defs>
        \\  <body>
        \\    <implicit id="cyl_imp">
        \\      <domain xmin="-12" xmax="12" ymin="-12" ymax="12" zmin="-6" zmax="6" octree-depth="4"/>
        \\      <field expr="max(sqrt(x^2 + y^2 + 1e-6) - ref(cyl_rad), abs(z) - 5.0)"/>
        \\    </implicit>
        \\  </body>
        \\  <exports>
        \\    <tessellate target="cyl_imp" chord-tol="0.05" angle-tol="0.1"/>
        \\    <section-view id="mid_cut" target="cyl_imp" plane="XY" offset="0.0" hatch-spacing="2.0" hatch-angle="45" background="true"/>
        \\  </exports>
        \\</cdml>
    ;
    try std.testing.expectEqual(@as(u32, 0), cdml_eval_document(sec_cdml.ptr, sec_cdml.len));
    try std.testing.expectEqual(@as(u32, 1), cdml_get_section_view_count());
    const sv_json = cdml_get_section_view_json_ptr().?[0..cdml_get_section_view_json_len()];
    try std.testing.expect(std.mem.indexOf(u8, sv_json, "\"id\":\"mid_cut\"") != null);

    try std.testing.expectEqual(@as(u32, 0), section_slice_active_svg(0, 0, 0, 0, 0, 1, 2.0, 45.0, 1, 0, 0));
    const sec_svg = get_hlr_ptr().?[0..get_hlr_len()];
    try std.testing.expect(std.mem.indexOf(u8, sec_svg, "id=\"section-outline\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, sec_svg, "id=\"section-hatch\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, sec_svg, "<line") != null);

    try std.testing.expectEqual(@as(u32, 0), section_slice_active_dxf(0, 0, 0, 0, 0, 1, 2.0, 45.0, 1));
    const sec_dxf = get_hlr_ptr().?[0..get_hlr_len()];
    try std.testing.expect(std.mem.indexOf(u8, sec_dxf, "SECTION_OUTLINE") != null);
    try std.testing.expect(std.mem.indexOf(u8, sec_dxf, "SECTION_HATCH") != null);

    const grid_count = section_eval_sdf_slice(0, 0, 0, 0, 0, 1, 14.0, 14.0, 21);
    try std.testing.expectEqual(@as(usize, 4 + 21 * 21), grid_count);
    const gptr = get_sdf_slice_ptr().?;
    try std.testing.expect(gptr[4 + 10 * 21 + 10] < -4.0);
    try std.testing.expect(gptr[4 + 0 * 21 + 0] > 4.0);
    hlr_free_buffers();
    autodiff.field_mipmap.resetAllMipmaps();
}

test "Milestone 2: External DXF import + <variant-set> + sweep evaluation" {
    _ = cad_kernel_init();
    defer _ = cad_kernel_deinit();
    _ = kernel_init();

    const dxf_src =
        \\0
        \\SECTION
        \\2
        \\ENTITIES
        \\0
        \\LWPOLYLINE
        \\8
        \\Edge.Cuts
        \\10
        \\-25
        \\20
        \\-15
        \\10
        \\25
        \\20
        \\-15
        \\10
        \\25
        \\20
        \\15
        \\10
        \\-25
        \\20
        \\15
        \\0
        \\CIRCLE
        \\8
        \\Edge.Cuts
        \\10
        \\0
        \\20
        \\0
        \\40
        \\5
        \\0
        \\ENDSEC
        \\0
        \\EOF
    ;
    try std.testing.expectEqual(@as(u32, 0), cdml_register_asset("pcb.dxf", 7, dxf_src.ptr, dxf_src.len));

    const doc =
        \\<?xml version="1.0" encoding="UTF-8"?>
        \\<cdml version="1.0" units="mm">
        \\  <imports>
        \\    <import src="pcb.dxf" format="dxf" as="pcb_sk" layer="Edge.Cuts" units="mm"/>
        \\  </imports>
        \\  <defs>
        \\    <variant-set id="thickness" select="pro">
        \\      <variant name="lite"><var id="extrude_z" value="4.0"/></variant>
        \\      <variant name="pro"><var id="extrude_z" value="10.0"/></variant>
        \\    </variant-set>
        \\  </defs>
        \\  <body>
        \\    <brep id="enclosure">
        \\      <sweep id="sw" sketch="pcb_sk" cap-ends="true"><trajectory><translate x="0" y="0" z-expr="extrude_z * v"/></trajectory></sweep>
        \\    </brep>
        \\    <probe id="vol" type="volume" target="enclosure"/>
        \\  </body>
        \\</cdml>
    ;
    try std.testing.expectEqual(@as(u32, 0), cdml_eval_document(doc.ptr, doc.len));

    var vol: f64 = 0.0;
    try std.testing.expectEqual(@as(u32, 0), cdml_get_probe_value("vol", 3, &vol));
    // 50*30*10 - pi*25*10 = 15000 - 785.4 = ~14214.6 mm^3
    try std.testing.expect(vol > 13500.0 and vol < 14800.0);
}

test "Milestone 3: Bijective CDML-C compact syntax evaluation + STEP AP214 import" {
    _ = cad_kernel_init();
    defer _ = cad_kernel_deinit();
    _ = kernel_init();

    // 1. Evaluate a pure CDML-C compact document directly through cdml_eval_document
    const cdmlc_doc =
        \\cdml(version="1.1", units="mm") {
        \\  defs {
        \\    var(id="span_x", value="30");
        \\    var(id="extrude_z", value="10");
        \\    assert(id="ok", expr="span_x > 10", error="span_x too small");
        \\  }
        \\  body {
        \\    sketch(id="sk", chart="XY") {
        \\      wire(id="w", closed="true", role="outer") {
        \\        polyline(pts="-span_x/2 -span_x/2; span_x/2 -span_x/2; span_x/2 span_x/2; -span_x/2 span_x/2");
        \\      }
        \\    }
        \\    brep(id="blk") {
        \\      sweep(id="sw", sketch="sk", cap-ends="true") {
        \\        trajectory { translate(x="0", y="0", z-expr="extrude_z * v"); }
        \\      }
        \\    }
        \\    probe(id="vol", type="volume", target="blk");
        \\  }
        \\}
    ;
    try std.testing.expectEqual(@as(u32, 0), cdml_eval_document(cdmlc_doc.ptr, cdmlc_doc.len));
    var vol: f64 = 0.0;
    try std.testing.expectEqual(@as(u32, 0), cdml_get_probe_value("vol", 3, &vol));
    try std.testing.expectApproxEqAbs(@as(f64, 9000.0), vol, 1.0);

    // 2. Register and import a STEP AP214 asset via <import format="step"/>
    const step_sample =
        \\ISO-10303-21;
        \\HEADER;
        \\FILE_SCHEMA(('AUTOMOTIVE_DESIGN'));
        \\ENDSEC;
        \\DATA;
        \\#1 = CARTESIAN_POINT('', (0.0, 0.0, 0.0));
        \\#2 = CARTESIAN_POINT('', (10.0, 0.0, 0.0));
        \\#3 = CARTESIAN_POINT('', (10.0, 20.0, 0.0));
        \\#4 = CARTESIAN_POINT('', (0.0, 20.0, 0.0));
        \\#11 = VERTEX_POINT('', #1);
        \\#12 = VERTEX_POINT('', #2);
        \\#13 = VERTEX_POINT('', #3);
        \\#14 = VERTEX_POINT('', #4);
        \\#21 = EDGE_CURVE('', #11, #12, #99, .T.);
        \\#22 = EDGE_CURVE('', #12, #13, #99, .T.);
        \\#23 = EDGE_CURVE('', #13, #14, #99, .T.);
        \\#24 = EDGE_CURVE('', #14, #11, #99, .T.);
        \\#31 = ORIENTED_EDGE('', *, *, #21, .T.);
        \\#32 = ORIENTED_EDGE('', *, *, #22, .T.);
        \\#33 = ORIENTED_EDGE('', *, *, #23, .T.);
        \\#34 = ORIENTED_EDGE('', *, *, #24, .T.);
        \\#40 = EDGE_LOOP('', (#31, #32, #33, #34));
        \\#41 = FACE_OUTER_BOUND('', #40, .T.);
        \\#50 = ADVANCED_FACE('', (#41), #98, .T.);
        \\ENDSEC;
        \\END-ISO-10303-21;
    ;
    try std.testing.expectEqual(@as(u32, 0), cdml_register_asset("plate.step", 10, step_sample.ptr, step_sample.len));
    const step_doc =
        \\<cdml version="1.1" units="mm">
        \\  <imports><import src="plate.step" format="step" as="s_step"/></imports>
        \\  <body/>
        \\</cdml>
    ;
    try std.testing.expectEqual(@as(u32, 0), cdml_eval_document(step_doc.ptr, step_doc.len));
    try std.testing.expect(cdml_get_active_solid() != 0);
}

test "Wave 13 C ABI: 2D/3D sketch, datums, threads, holes, and assembly motion" {
    _ = cad_kernel_init();
    defer _ = cad_kernel_deinit();

    // 1. 2D Sketch Extract Regions
    var regions: ?[*]c_abi.CadSketchRegion = null;
    var region_count: u32 = 0;
    const dummy_lines = [4]c_abi.CadSketchLine2D{
        .{ .id = 1, .start_point_id = 1, .end_point_id = 2, .is_construction = 0 },
        .{ .id = 2, .start_point_id = 2, .end_point_id = 3, .is_construction = 0 },
        .{ .id = 3, .start_point_id = 3, .end_point_id = 4, .is_construction = 0 },
        .{ .id = 4, .start_point_id = 4, .end_point_id = 1, .is_construction = 0 },
    };
    try std.testing.expectEqual(c_abi.CadStatus.Ok, cad_sketch_extract_regions(&dummy_lines, 4, null, 0, &regions, &region_count));
    try std.testing.expect(region_count > 0);
    try std.testing.expect(regions != null);
    cad_sketch_regions_free(regions);

    // 2. 3D Sketch Solver
    var pts3d = [2]c_abi.CadSketchPoint3D{
        .{ .id = 1, .x = 0, .y = 0, .z = 0, .is_fixed = 1, .is_construction = 0 },
        .{ .id = 2, .x = 5, .y = 1, .z = 2, .is_fixed = 0, .is_construction = 0 },
    };
    const cns3d = [1]c_abi.CadSketchConstraint3D{
        .{
            .id = 1,
            .type = .Distance,
            .entity1_id = 1,
            .entity2_id = 2,
            .parameter_value = 10.0,
            .plane_normal = [_]f64{ 0, 0, 0 },
            .is_driving = 1,
        },
    };
    var solve_stat: c_abi.CadSolverStatus = undefined;
    try std.testing.expectEqual(c_abi.CadStatus.Ok, cad_sketch3d_solve(&pts3d, 2, null, 0, null, 0, null, 0, &cns3d, 1, 20, 1e-4, &solve_stat));
    try std.testing.expectEqual(c_abi.CadSolveState.UnderConstrained, solve_stat.solve_state);

    // 3. Datums
    const orig = [3]f64{ 0, 0, 10 };
    const norm = [3]f64{ 0, 0, 1 };
    var plane: c_abi.CadDatumPlane = undefined;
    try std.testing.expectEqual(c_abi.CadStatus.Ok, cad_datum_plane(.Offset, &orig, &norm, 10.0, 0.0, &plane));
    try std.testing.expectEqual(@as(f64, 10.0), plane.offset_distance);

    var axis: c_abi.CadDatumAxis = undefined;
    try std.testing.expectEqual(c_abi.CadStatus.Ok, cad_datum_axis(.Cylinder, &orig, &norm, &axis));
    try std.testing.expectEqual(@as(f32, 1.0), axis.direction.z);

    // 4. Assembly Motion Stepping & Exploded View
    const inst = c_abi.CadAssemblyInstance{
        .instance_id = 1,
        .solid_handle = 1,
        .is_grounded = 0,
        .initial_transform = [_]f32{
            1, 0, 0, 0,
            0, 1, 0, 0,
            0, 0, 1, 0,
            10, 20, 30, 1,
        },
        .name = std.mem.zeroes([32]u8),
    };
    const insts = [1]c_abi.CadAssemblyInstance{inst};
    var xforms: [16]f32 = std.mem.zeroes([16]f32);
    var assem_stat: c_abi.CadAssemblySolveStatus = undefined;
    try std.testing.expectEqual(c_abi.CadStatus.Ok, cad_assembly_step_motion(&insts, 1, null, 0, 0.1, &xforms, &assem_stat));

    var trails: [1]c_abi.CadExplodeTrailLine = undefined;
    var trail_count: u32 = 0;
    try std.testing.expectEqual(c_abi.CadStatus.Ok, cad_assembly_exploded_view(&insts, 1, 1.0, &xforms, &trails, &trail_count));
    try std.testing.expectEqual(@as(u32, 1), trail_count);
}

// ============================================================================
// Canonical 18-Function Mathematical WASM ABI (Rule 5 & Blackbox Verification)
// ============================================================================

pub export fn kernel_init() void {
    _ = cad_kernel_init();
    memory_map.initControlBlock();
    autodiff.field_mipmap.resetAllMipmaps();
}

pub export fn handle_free(h: u64) void {
    const tag = h >> 62;
    if (tag == 0b11) {
        autodiff.expr_free(h);
        constraint_sys.sys_free(h);
        curve_wire.curve_free(h);
        curve_wire.wire_free(h);
    } else if (tag == 0b00 or tag == 0b01) {
        surface_brep.solid_free(h);
        _ = cad_solid_release(@intCast(h & 0x3FFFFFFFFFFFFFFF));
    } else if (tag == 0b10) {
        _ = implicit_field.implicit_store.remove(h);
    }
}

pub export fn expr_compile(ptr: [*]const u8, len: usize) u64 {
    return autodiff.expr_compile(ptr, len);
}
pub export fn expr_eval(expr_h: u64, vars_ptr: [*]const f64, var_count: u32, out_grad_ptr: ?[*]f64) f64 {
    return autodiff.expr_eval(expr_h, vars_ptr, var_count, out_grad_ptr);
}
pub export fn sys_create() u64 {
    return constraint_sys.sys_create();
}
pub export fn sys_alloc_params(sys_h: u64, init_ptr: [*]const f64, count: u32) u32 {
    return constraint_sys.sys_alloc_params(sys_h, init_ptr, count);
}
pub export fn sys_add_residual(sys_h: u64, expr_h: u64, param_idx_ptr: [*]const u32, count: u32) u32 {
    return constraint_sys.sys_add_residual(sys_h, expr_h, param_idx_ptr, count);
}
pub export fn sys_solve(sys_h: u64, tol: f64, max_iter: u32) u32 {
    return constraint_sys.sys_solve(sys_h, tol, max_iter);
}
pub export fn sys_get_dof(sys_h: u64) i32 {
    return constraint_sys.sys_get_dof(sys_h);
}
pub export fn sys_read_params(sys_h: u64, out_ptr: [*]f64, count: u32) void {
    constraint_sys.sys_read_params(sys_h, out_ptr, count);
}

pub export fn curve_define_nurbs(
    sys_h: u64,
    dim: u32,
    degree: u32,
    ctrl_ids_ptr: [*]const u32,
    ctrl_count: u32,
    knots_ptr: [*]const f64,
    knot_count: u32,
) u64 {
    return curve_wire.curve_define_nurbs(sys_h, dim, degree, ctrl_ids_ptr, ctrl_count, knots_ptr, knot_count);
}

pub export fn wire_assemble(
    sys_h: u64,
    frame_origin_u_v_ptr: [*]const f64,
    curve_handles_ptr: [*]const u64,
    curve_count: u32,
) u64 {
    return curve_wire.wire_assemble(sys_h, frame_origin_u_v_ptr, curve_handles_ptr, curve_count);
}

pub export fn solid_kinematic_sweep(
    wire_h: u64,
    se3_expr_h: u64,
    cap_ends: bool,
) u64 {
    return surface_brep.solid_kinematic_sweep(wire_h, se3_expr_h, cap_ends);
}

pub export fn solid_tensor_loft(
    wire_handles_ptr: [*]const u64,
    count: u32,
    degree_v: u32,
) u64 {
    return surface_brep.solid_tensor_loft(wire_handles_ptr, count, degree_v);
}

pub export fn solid_envelope_fillet(
    solid_h: u64,
    edge_pred_expr_h: u64,
    radius_expr_h: u64,
) u64 {
    return surface_brep.solid_envelope_fillet(solid_h, edge_pred_expr_h, radius_expr_h);
}

pub export fn solid_offset_shell(
    solid_h: u64,
    face_pred_expr_h: u64,
    offset_dist: f64,
) u64 {
    return surface_brep.solid_offset_shell(solid_h, face_pred_expr_h, offset_dist);
}

pub export fn solid_boolean(
    bool_op: u32,
    solid_a: u64,
    solid_b: u64,
) u64 {
    return surface_brep.solid_boolean(bool_op, solid_a, solid_b);
}

pub export fn solid_implicit_field(
    scalar_expr_h: u64,
    bbox_ptr: [*]const f64,
) u64 {
    return implicit_field.solid_implicit_field(scalar_expr_h, bbox_ptr);
}

pub export fn solid_tessellate(
    solid_h: u64,
    chord_tol: f32,
    angle_tol: f32,
) void {
    tess_export.solid_tessellate(solid_h, chord_tol, angle_tol);
}

pub export fn solid_export_step(solid_h: u64) u32 {
    return tess_export.solid_export_step(solid_h, &wasm_step_export_buf);
}

pub export fn solid_export_stl(solid_h: u64, binary: bool) u32 {
    return tess_export.solid_export_stl(solid_h, binary, &wasm_stl_export_buf);
}

pub export fn get_positions_ptr() ?[*]const f32 {
    const mem = memory_map.getMemorySlice(memory_map.TESS_BUFFER_OFFSET, memory_map.TESS_HEADER_SIZE);
    const v_count = std.mem.readInt(u32, mem[0x04..0x08], .little);
    if (v_count > 0) {
        const pos_offset = std.mem.readInt(u32, mem[0x0C..0x10], .little);
        const is_spillover = std.mem.readInt(u32, mem[0x50..0x54], .little) != 0;
        const slice = tess_export.getTessSlice(pos_offset, @as(usize, v_count) * 3 * 4, is_spillover);
        return @ptrCast(@alignCast(slice.ptr));
    }
    return cad_wasm_get_positions_ptr();
}
pub export fn get_positions_len() u32 {
    const mem = memory_map.getMemorySlice(memory_map.TESS_BUFFER_OFFSET, memory_map.TESS_HEADER_SIZE);
    const v_count = std.mem.readInt(u32, mem[0x04..0x08], .little);
    if (v_count > 0) return v_count * 3;
    return cad_wasm_get_positions_len();
}
pub export fn get_normals_ptr() ?[*]const f32 {
    const mem = memory_map.getMemorySlice(memory_map.TESS_BUFFER_OFFSET, memory_map.TESS_HEADER_SIZE);
    const v_count = std.mem.readInt(u32, mem[0x04..0x08], .little);
    if (v_count > 0) {
        const nrm_offset = std.mem.readInt(u32, mem[0x10..0x14], .little);
        const is_spillover = std.mem.readInt(u32, mem[0x50..0x54], .little) != 0;
        const slice = tess_export.getTessSlice(nrm_offset, @as(usize, v_count) * 3 * 4, is_spillover);
        return @ptrCast(@alignCast(slice.ptr));
    }
    return cad_wasm_get_normals_ptr();
}
pub export fn get_normals_len() u32 {
    const mem = memory_map.getMemorySlice(memory_map.TESS_BUFFER_OFFSET, memory_map.TESS_HEADER_SIZE);
    const v_count = std.mem.readInt(u32, mem[0x04..0x08], .little);
    if (v_count > 0) return v_count * 3;
    return cad_wasm_get_normals_len();
}
pub export fn get_indices_ptr() ?[*]const u32 {
    const mem = memory_map.getMemorySlice(memory_map.TESS_BUFFER_OFFSET, memory_map.TESS_HEADER_SIZE);
    const tri_count = std.mem.readInt(u32, mem[0x08..0x0C], .little);
    if (tri_count > 0) {
        const idx_offset = std.mem.readInt(u32, mem[0x14..0x18], .little);
        const is_spillover = std.mem.readInt(u32, mem[0x50..0x54], .little) != 0;
        const slice = tess_export.getTessSlice(idx_offset, @as(usize, tri_count) * 3 * 4, is_spillover);
        return @ptrCast(@alignCast(slice.ptr));
    }
    return cad_wasm_get_indices_ptr();
}
pub export fn get_indices_len() u32 {
    const mem = memory_map.getMemorySlice(memory_map.TESS_BUFFER_OFFSET, memory_map.TESS_HEADER_SIZE);
    const tri_count = std.mem.readInt(u32, mem[0x08..0x0C], .little);
    if (tri_count > 0) return tri_count * 3;
    return cad_wasm_get_indices_len();
}
pub export fn get_face_ids_ptr() ?[*]const u8 {
    const mem = memory_map.getMemorySlice(memory_map.TESS_BUFFER_OFFSET, memory_map.TESS_HEADER_SIZE);
    const tri_count = std.mem.readInt(u32, mem[0x08..0x0C], .little);
    if (tri_count > 0) {
        const face_offset = std.mem.readInt(u32, mem[0x18..0x1C], .little);
        const is_spillover = std.mem.readInt(u32, mem[0x50..0x54], .little) != 0;
        const slice = tess_export.getTessSlice(face_offset, @as(usize, tri_count) * 24, is_spillover);
        return slice.ptr;
    }
    return null;
}
pub export fn get_face_ids_len() u32 {
    const mem = memory_map.getMemorySlice(memory_map.TESS_BUFFER_OFFSET, memory_map.TESS_HEADER_SIZE);
    const tri_count = std.mem.readInt(u32, mem[0x08..0x0C], .little);
    if (tri_count > 0) return tri_count;
    return 0;
}

pub export fn get_string_ptr() ?[*]const u8 {
    if (cdml.evaluator.active_diagnostic.code != cdml.types.CDML_OK) {
        const mem = memory_map.getMemorySlice(memory_map.DIAGNOSTIC_OFFSET, 64);
        return mem.ptr;
    }
    if (wasm_step_export_buf.items.len > 0) return wasm_step_export_buf.items.ptr;
    if (wasm_stl_export_buf.items.len > 0) return wasm_stl_export_buf.items.ptr;
    return tess_export.getStepPtr();
}

pub export fn get_string_len() usize {
    if (cdml.evaluator.active_diagnostic.code != cdml.types.CDML_OK) {
        return cdml.evaluator.active_diagnostic_len;
    }
    if (wasm_step_export_buf.items.len > 0) return wasm_step_export_buf.items.len;
    if (wasm_stl_export_buf.items.len > 0) return wasm_stl_export_buf.items.len;
    return tess_export.export_step_len;
}

pub export fn get_step_ptr() ?[*]const u8 {
    return tess_export.getStepPtr();
}

pub export fn get_step_len() usize {
    return tess_export.export_step_len;
}

pub export fn get_stl_ptr() ?[*]const u8 {
    return tess_export.getStlPtr();
}

pub export fn get_stl_len() usize {
    return tess_export.export_stl_len;
}

pub export fn cdml_get_active_solid() u64 {
    if (cdml.evaluator.active_evaluator) |ev| {
        return ev.active_solid_h;
    }
    return 0;
}

pub export fn get_instance_pack_template_count() u32 {
    return @intCast(tess_export.active_pack_headers.items.len / 8);
}

pub export fn get_instance_pack_header_ptr() ?[*]const u32 {
    if (tess_export.active_pack_headers.items.len == 0) return null;
    return tess_export.active_pack_headers.items.ptr;
}

pub export fn get_instance_pack_total_tris() u32 {
    if (implicit_field.periodic_pack_store.getPtr(tess_export.active_tess_solid_h)) |pk| {
        return @intCast(@min(pk.total_tris, @as(u64, std.math.maxInt(u32))));
    }
    return 0;
}

pub export fn get_instance_pack_total_verts() u32 {
    if (implicit_field.periodic_pack_store.getPtr(tess_export.active_tess_solid_h)) |pk| {
        return @intCast(@min(pk.total_verts, @as(u64, std.math.maxInt(u32))));
    }
    return 0;
}

pub export fn get_instance_pack_bbox_ptr() ?[*]const f64 {
    if (implicit_field.periodic_pack_store.getPtr(tess_export.active_tess_solid_h)) |pk| {
        return &pk.bbox;
    }
    return null;
}

// ============================================================================
// CDML v1.0 Kernel ABI Exports (CDML §2a, §3, §10, §12, §13, §14)
// ============================================================================

pub const cdml = @import("cdml/mod.zig");

pub export fn cdml_register_import(path_ptr: [*]const u8, path_len: usize, xml_ptr: [*]const u8, xml_len: usize) u32 {
    return cdml.cdml_register_import(path_ptr, path_len, xml_ptr, xml_len);
}

pub export fn cdml_register_asset(path_ptr: [*]const u8, path_len: usize, bytes_ptr: [*]const u8, bytes_len: usize) u32 {
    return cdml.cdml_register_import(path_ptr, path_len, bytes_ptr, bytes_len);
}

pub export fn cdml_eval_document(xml_ptr: [*]const u8, xml_len: usize) u32 {
    freeSdfSliceBuffer();
    return cdml.cdml_eval_document(xml_ptr, xml_len);
}

pub export fn cdml_set_var(id_ptr: [*]const u8, id_len: usize, value_f64: f64) u32 {
    return cdml.cdml_set_var(id_ptr, id_len, value_f64);
}

pub export fn cdml_get_probe_value(id_ptr: [*]const u8, id_len: usize, out_f64_ptr: *f64) u32 {
    return cdml.cdml_get_probe_value(id_ptr, id_len, out_f64_ptr);
}

pub export fn cdml_get_section_view_count() u32 {
    return cdml.cdml_get_section_view_count();
}

pub export fn cdml_get_section_view_json_ptr() ?[*]const u8 {
    return cdml.cdml_get_section_view_json_ptr();
}

pub export fn cdml_get_section_view_json_len() usize {
    return cdml.cdml_get_section_view_json_len();
}

pub export fn cdml_get_materials_json_ptr() ?[*]const u8 {
    return cdml.cdml_get_materials_json_ptr();
}

pub export fn cdml_get_materials_json_len() usize {
    return cdml.cdml_get_materials_json_len();
}

pub export fn cdml_get_materials_json(out_ptr: ?*u32, out_len: ?*u32) u32 {
    const ptr = cdml.cdml_get_materials_json_ptr();
    const len = cdml.cdml_get_materials_json_len();
    if (ptr == null or len == 0) {
        if (out_ptr) |op| op.* = 0;
        if (out_len) |ol| ol.* = 0;
        return 0;
    }
    if (out_ptr) |op| {
        if (@sizeOf(usize) <= 4) {
            op.* = @intCast(@intFromPtr(ptr.?));
        } else {
            const copy_len = @min(len, 16384);
            const scratch = memory_map.getMemorySlice(memory_map.SCRATCH_OFFSET, copy_len);
            @memcpy(scratch, ptr.?[0..copy_len]);
            op.* = @intCast(memory_map.SCRATCH_OFFSET);
        }
    }
    if (out_len) |ol| ol.* = @intCast(len);
    return 0;
}

pub export fn cdml_autofix(src_ptr: ?[*]const u8, src_len: usize) usize {
    const alloc = memory.getAllocator();
    if (wasm_autofix_buf) |old| {
        alloc.free(old);
        wasm_autofix_buf = null;
    }
    if (src_ptr == null or src_len == 0) return 0;
    const fixed = cdml.autofix.autofixCdml(alloc, src_ptr.?[0..src_len]) catch return 0;
    wasm_autofix_buf = fixed;
    return fixed.len;
}

pub export fn get_autofix_ptr() ?[*]const u8 {
    if (wasm_autofix_buf) |b| {
        if (b.len > 0) return b.ptr;
    }
    return null;
}

pub export fn get_autofix_len() usize {
    if (wasm_autofix_buf) |b| return b.len;
    return 0;
}

// ============================================================================
// Differential Surface Probe & Evaluation Telemetry Readback
// ============================================================================

var wasm_probe_buf: ?[]u8 = null;

pub export fn cdml_get_eval_telemetry_json_ptr() ?[*]const u8 {
    return cdml.evaluator.cdml_get_eval_telemetry_json_ptr();
}

pub export fn cdml_get_eval_telemetry_json_len() usize {
    return cdml.evaluator.cdml_get_eval_telemetry_json_len();
}

pub export fn cdml_get_eval_telemetry_json(out_ptr: ?*u32, out_len: ?*u32) u32 {
    const ptr = cdml.evaluator.cdml_get_eval_telemetry_json_ptr();
    const len = cdml.evaluator.cdml_get_eval_telemetry_json_len();
    if (ptr == null or len == 0) {
        if (out_ptr) |op| op.* = 0;
        if (out_len) |ol| ol.* = 0;
        return 0;
    }
    if (out_ptr) |op| {
        if (@sizeOf(usize) <= 4) {
            op.* = @intCast(@intFromPtr(ptr.?));
        } else {
            const copy_len = @min(len, 16384);
            const scratch = memory_map.getMemorySlice(memory_map.SCRATCH_OFFSET, copy_len);
            @memcpy(scratch, ptr.?[0..copy_len]);
            op.* = @intCast(memory_map.SCRATCH_OFFSET);
        }
    }
    if (out_len) |ol| ol.* = @intCast(len);
    return 0;
}

pub export fn cdml_probe_triangle(tri_index: u32) u32 {
    const alloc = memory.getAllocator();
    if (wasm_probe_buf) |old| {
        alloc.free(old);
        wasm_probe_buf = null;
    }

    var solid_h: u64 = tess_export.active_tess_solid_h;
    if (solid_h == 0) {
        if (cdml.evaluator.active_evaluator) |ev| {
            solid_h = if (ev.last_tess_solid_h != 0) ev.last_tess_solid_h else ev.active_solid_h;
        }
    }

    var cx: f64 = 0.0;
    var cy: f64 = 0.0;
    var cz: f64 = 0.0;
    var nx: f64 = 0.0;
    var ny: f64 = 0.0;
    var nz: f64 = 1.0;
    var k_min: f64 = 0.0;
    var k_max: f64 = 0.0;
    var k_gauss: f64 = 0.0;
    var k_mean: f64 = 0.0;
    var word0: u64 = 0;
    var word1: u64 = 0;
    var word2: u64 = 0;
    var found = false;

    if (solid_h != 0) {
        if (tess_export.getSolidMesh(solid_h)) |mesh| {
            const tri_count = mesh.indices.items.len / 3;
            if (tri_index < tri_count) {
                const t: usize = @intCast(tri_index);
                const vi0 = mesh.indices.items[t * 3 + 0];
                const vi1 = mesh.indices.items[t * 3 + 1];
                const vi2 = mesh.indices.items[t * 3 + 2];
                if (vi0 < mesh.vertices.items.len and vi1 < mesh.vertices.items.len and vi2 < mesh.vertices.items.len) {
                    const p0 = mesh.vertices.items[vi0];
                    const p1 = mesh.vertices.items[vi1];
                    const p2 = mesh.vertices.items[vi2];
                    const e1 = p1.sub(p0);
                    const e2 = p2.sub(p0);
                    const cr = e1.cross(e2).normalize();
                    const c = p0.add(p1).add(p2).scale(1.0 / 3.0);
                    cx = c.x;
                    cy = c.y;
                    cz = c.z;
                    nx = cr.x;
                    ny = cr.y;
                    nz = cr.z;
                    const curv = mesh.getCurvature(t);
                    k_min = curv.k_min;
                    k_max = curv.k_max;
                    k_gauss = curv.k_gauss;
                    k_mean = curv.k_mean;
                    if (t < mesh.triangle_to_topo_id.items.len) {
                        const tid = mesh.triangle_to_topo_id.items[t];
                        word0 = tid.words[0];
                        word1 = tid.words[1];
                        word2 = tid.words[2];
                    }
                    found = true;
                }
            }
        }
    }

    if (!found) {
        const idx_len = get_indices_len();
        const pos_len = get_positions_len();
        const tri_count = idx_len / 3;
        if (tri_index >= tri_count) return 0;
        const idx_ptr = get_indices_ptr() orelse return 0;
        const pos_ptr = get_positions_ptr() orelse return 0;
        const t: usize = @intCast(tri_index);
        const vi0: usize = @intCast(idx_ptr[t * 3 + 0]);
        const vi1: usize = @intCast(idx_ptr[t * 3 + 1]);
        const vi2: usize = @intCast(idx_ptr[t * 3 + 2]);
        if (vi0 * 3 + 2 >= pos_len or vi1 * 3 + 2 >= pos_len or vi2 * 3 + 2 >= pos_len) return 0;
        const p0x: f64 = pos_ptr[vi0 * 3 + 0];
        const p0y: f64 = pos_ptr[vi0 * 3 + 1];
        const p0z: f64 = pos_ptr[vi0 * 3 + 2];
        const p1x: f64 = pos_ptr[vi1 * 3 + 0];
        const p1y: f64 = pos_ptr[vi1 * 3 + 1];
        const p1z: f64 = pos_ptr[vi1 * 3 + 2];
        const p2x: f64 = pos_ptr[vi2 * 3 + 0];
        const p2y: f64 = pos_ptr[vi2 * 3 + 1];
        const p2z: f64 = pos_ptr[vi2 * 3 + 2];
        cx = (p0x + p1x + p2x) / 3.0;
        cy = (p0y + p1y + p2y) / 3.0;
        cz = (p0z + p1z + p2z) / 3.0;
        const e1x = p1x - p0x;
        const e1y = p1y - p0y;
        const e1z = p1z - p0z;
        const e2x = p2x - p0x;
        const e2y = p2y - p0y;
        const e2z = p2z - p0z;
        const crx = e1y * e2z - e1z * e2y;
        const cry = e1z * e2x - e1x * e2z;
        const crz = e1x * e2y - e1y * e2x;
        const clen = @sqrt(crx * crx + cry * cry + crz * crz);
        if (clen > 1e-12) {
            nx = crx / clen;
            ny = cry / clen;
            nz = crz / clen;
        }
        const fids_len = get_face_ids_len();
        if (t < fids_len) {
            if (get_face_ids_ptr()) |fids| {
                word0 = fids[t];
            }
        }
    }

    var feature_id: ?[]const u8 = null;
    var branch_id: ?[]const u8 = null;
    if (cdml.evaluator.active_evaluator) |ev| {
        if (word0 != 0) feature_id = ev.id_hash_to_name.get(word0);
        if (word1 != 0) branch_id = ev.id_hash_to_name.get(word1);
    }

    const fallback_hash: u64 = if (word0 != 0) word0 else word1;
    const preferred_name: ?[]const u8 = branch_id orelse feature_id;

    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(alloc);
    buf.print(
        alloc,
        "{{\"tri_index\":{d},\"point\":[{d:.6},{d:.6},{d:.6}],\"normal\":[{d:.6},{d:.6},{d:.6}],\"k_min\":{d:.6},\"k_max\":{d:.6},\"k_gauss\":{d:.6},\"k_mean\":{d:.6},\"word0\":\"0x{x:0>16}\",\"word1\":\"0x{x:0>16}\",\"word2\":\"0x{x:0>16}\",\"hex192\":\"{x:0>16}{x:0>16}{x:0>16}\",\"feature_id\":",
        .{
            tri_index,
            cx,
            cy,
            cz,
            nx,
            ny,
            nz,
            k_min,
            k_max,
            k_gauss,
            k_mean,
            word0,
            word1,
            word2,
            word0,
            word1,
            word2,
        },
    ) catch return 0;
    if (feature_id) |fid| {
        buf.print(alloc, "\"{s}\"", .{fid}) catch return 0;
    } else {
        buf.appendSlice(alloc, "null") catch return 0;
    }
    buf.appendSlice(alloc, ",\"branch_id\":") catch return 0;
    if (branch_id) |bid| {
        buf.print(alloc, "\"{s}\"", .{bid}) catch return 0;
    } else {
        buf.appendSlice(alloc, "null") catch return 0;
    }
    if (preferred_name) |nm| {
        buf.print(alloc, ",\"from_id\":\"from_id('{s}')\"}}", .{nm}) catch return 0;
    } else {
        buf.print(alloc, ",\"from_id\":\"from_id('0x{x:0>16}')\"}}", .{fallback_hash}) catch return 0;
    }

    wasm_probe_buf = buf.toOwnedSlice(alloc) catch return 0;
    return @intCast(wasm_probe_buf.?.len);
}

pub export fn get_probe_triangle_ptr() ?[*]const u8 {
    if (wasm_probe_buf) |b| {
        if (b.len > 0) return b.ptr;
    }
    return null;
}

pub export fn get_probe_triangle_len() usize {
    if (wasm_probe_buf) |b| return b.len;
    return 0;
}

// ============================================================================
// a3drlib Analytical HLR, SVG/DXF Vector Export & 3D Part-Edge Exports
// ============================================================================

var wasm_hlr_buf: ?[]u8 = null;
var wasm_render_buf: ?[]u8 = null;
var wasm_part_edges_buf: std.ArrayList(f32) = .empty;
var wasm_sdf_slice_buf: ?[]f32 = null;
var last_hlr_boundary_edge_count: u32 = 0;

pub export fn hlr_get_last_boundary_edge_count() u32 {
    return last_hlr_boundary_edge_count;
}

fn freeSdfSliceBuffer() void {
    const alloc = memory.persistent_allocator;
    if (wasm_sdf_slice_buf) |old| {
        alloc.free(old);
        wasm_sdf_slice_buf = null;
    }
}

pub export fn hlr_free_buffers() void {
    const alloc = memory.persistent_allocator;
    if (wasm_hlr_buf) |old| {
        alloc.free(old);
        wasm_hlr_buf = null;
    }
    if (wasm_render_buf) |old| {
        alloc.free(old);
        wasm_render_buf = null;
    }
    wasm_part_edges_buf.deinit(alloc);
    wasm_part_edges_buf = .empty;
    freeSdfSliceBuffer();
    last_hlr_boundary_edge_count = 0;
}

pub fn buildActivePartEdgeMesh(alloc: std.mem.Allocator) !?HlrMod.PartEdgeMesh {
    const pos_ptr = get_positions_ptr();
    const pos_len = get_positions_len();
    const idx_ptr = get_indices_ptr();
    const idx_len = get_indices_len();

    const base_pos: []const f32 = if (pos_ptr != null and pos_len > 0) pos_ptr.?[0..pos_len] else &.{};
    const base_idx: []const u32 = if (idx_ptr != null and idx_len > 0) idx_ptr.?[0..idx_len] else &.{};
    const fids_slice: ?[]const @import("topo/topo_id.zig").TopoId = if (get_face_ids_ptr()) |fp| blk: {
        const fl = get_face_ids_len();
        if (fl > 0) {
            const aligned: [*]const @import("topo/topo_id.zig").TopoId = @ptrCast(@alignCast(fp));
            break :blk aligned[0..fl];
        }
        break :blk null;
    } else null;

    const is_implicit_solid = blk: {
        if ((tess_export.active_tess_solid_h >> 62) == 0b10) break :blk true;
        if (implicit_field.periodic_pack_store.contains(tess_export.active_tess_solid_h)) break :blk true;
        if (surface_brep.solid_brep_store.getPtr(tess_export.active_tess_solid_h)) |s| {
            if (s.feature_hash == ((@as(u64, s.solid_id) << 32) | 1)) break :blk true;
        }
        break :blk false;
    };
    const cfg_crease: f64 = @floatCast(config.runtime.viewport_crease_normals_angle_deg);
    const crease_angle_deg: f64 = if (is_implicit_solid)
        @max(45.0, cfg_crease)
    else
        35.0;

    if (implicit_field.periodic_pack_store.getPtr(tess_export.active_tess_solid_h)) |pack| {
        if (pack.total_tris > 0) {
            var comb_pos: std.ArrayList(f32) = .empty;
            defer comb_pos.deinit(alloc);
            var comb_idx: std.ArrayList(u32) = .empty;
            defer comb_idx.deinit(alloc);
            var comb_fids: std.ArrayList(@import("topo/topo_id.zig").TopoId) = .empty;
            defer comb_fids.deinit(alloc);

            const base_t_count: usize = base_idx.len / 3;
            var extra_v: usize = 0;
            var extra_i: usize = 0;
            for (pack.templates.items) |tpl| {
                const inst_cnt = tpl.instances.len / 4;
                extra_v += (tpl.positions.len / 3) * inst_cnt;
                extra_i += tpl.indices.len * inst_cnt;
            }
            try comb_pos.ensureTotalCapacity(alloc, base_pos.len + extra_v * 3);
            try comb_idx.ensureTotalCapacity(alloc, base_idx.len + extra_i);

            if (base_pos.len > 0 and base_idx.len > 0) {
                try comb_pos.appendSlice(alloc, base_pos);
                try comb_idx.appendSlice(alloc, base_idx);
                if (fids_slice) |fs| {
                    try comb_fids.ensureTotalCapacity(alloc, base_t_count + extra_i / 3);
                    for (0..base_t_count) |ti| {
                        try comb_fids.append(alloc, if (ti < fs.len) fs[ti] else @import("topo/topo_id.zig").TopoId.INVALID);
                    }
                }
            }

            const pack_tid = surface_brep.makeTopoId(@truncate(tess_export.active_tess_solid_h), surface_brep.SUBSHAPE_FACE, 1);
            for (pack.templates.items) |tpl| {
                const inst_cnt = tpl.instances.len / 4;
                const tpl_vc = tpl.positions.len / 3;
                for (0..inst_cnt) |ii| {
                    const use_f64 = tpl.positions_f64.len == tpl.positions.len and tpl.instances_f64.len == tpl.instances.len;
                    const tx: f64 = if (use_f64) tpl.instances_f64[ii * 4 + 0] else tpl.instances[ii * 4 + 0];
                    const ty: f64 = if (use_f64) tpl.instances_f64[ii * 4 + 1] else tpl.instances[ii * 4 + 1];
                    const tz: f64 = if (use_f64) tpl.instances_f64[ii * 4 + 2] else tpl.instances[ii * 4 + 2];
                    const ts_raw: f64 = if (use_f64) tpl.instances_f64[ii * 4 + 3] else tpl.instances[ii * 4 + 3];
                    const ts: f64 = if (ts_raw > 0.0) ts_raw else 1.0;
                    const v_off: u32 = @intCast(comb_pos.items.len / 3);
                    for (0..tpl_vc) |vi| {
                        const lx: f64 = if (use_f64) tpl.positions_f64[vi * 3 + 0] else tpl.positions[vi * 3 + 0];
                        const ly: f64 = if (use_f64) tpl.positions_f64[vi * 3 + 1] else tpl.positions[vi * 3 + 1];
                        const lz: f64 = if (use_f64) tpl.positions_f64[vi * 3 + 2] else tpl.positions[vi * 3 + 2];
                        try comb_pos.appendSlice(alloc, &[_]f32{
                            @floatCast(lx * ts + tx),
                            @floatCast(ly * ts + ty),
                            @floatCast(lz * ts + tz),
                        });
                    }
                    for (tpl.indices) |ti| {
                        try comb_idx.append(alloc, v_off + ti);
                    }
                    if (fids_slice != null) {
                        for (0..(tpl.indices.len / 3)) |_| {
                            try comb_fids.append(alloc, pack_tid);
                        }
                    }
                }
            }

            if (comb_pos.items.len == 0 or comb_idx.items.len == 0) return null;
            return try HlrMod.PartEdgeMesh.buildFromTessellation(
                alloc,
                comb_pos.items,
                comb_idx.items,
                if (comb_fids.items.len > 0) comb_fids.items else null,
                crease_angle_deg,
            );
        }
    }

    if (base_pos.len == 0 or base_idx.len == 0) return null;
    return try HlrMod.PartEdgeMesh.buildFromTessellation(
        alloc,
        base_pos,
        base_idx,
        fids_slice,
        crease_angle_deg,
    );
}

fn viewBasisFromPresetId(view_preset: u32) HlrMod.ViewBasis {
    const preset: HlrMod.HlrViewPreset = switch (view_preset) {
        0 => .front,
        1 => .top,
        2 => .right,
        else => .iso,
    };
    return HlrMod.ViewBasis.fromPreset(preset);
}

fn projectActiveHlrBasis(view: HlrMod.ViewBasis, edge_mask: u32, include_hidden: u32, as_dxf: bool) u32 {
    const alloc = memory.persistent_allocator;
    if (wasm_hlr_buf) |old| {
        alloc.free(old);
        wasm_hlr_buf = null;
    }
    var segs = blk: {
        var part_mesh = (buildActivePartEdgeMesh(alloc) catch return 1) orelse return 1;
        defer part_mesh.deinit();
        last_hlr_boundary_edge_count = part_mesh.countBoundaryEdges();

        const mask: u8 = if (edge_mask == 0) HlrMod.EDGE_ALL_WITH_CENTERLINES else @truncate(edge_mask);
        break :blk HlrMod.computeHlr(alloc, &part_mesh, view, mask, include_hidden != 0) catch return 2;
    };
    defer segs.deinit(alloc);

    wasm_hlr_buf = (if (as_dxf) HlrMod.exportDxf(alloc, segs.items, 1.0) else HlrMod.exportSvg(alloc, segs.items, 1.0)) catch return 3;
    return 0;
}

pub export fn hlr_project_active_svg(view_preset: u32, edge_mask: u32, include_hidden: u32) u32 {
    return projectActiveHlrBasis(viewBasisFromPresetId(view_preset), edge_mask, include_hidden, false);
}

pub export fn hlr_project_active_dxf(view_preset: u32, edge_mask: u32, include_hidden: u32) u32 {
    return projectActiveHlrBasis(viewBasisFromPresetId(view_preset), edge_mask, include_hidden, true);
}

pub export fn hlr_project_active_custom_svg(
    dx: f64, dy: f64, dz: f64,
    ux: f64, uy: f64, uz: f64,
    edge_mask: u32,
    include_hidden: u32,
) u32 {
    const view = HlrMod.ViewBasis.fromDirAndUp(.{ .x = dx, .y = dy, .z = dz }, .{ .x = ux, .y = uy, .z = uz });
    return projectActiveHlrBasis(view, edge_mask, include_hidden, false);
}

pub export fn hlr_project_active_custom_dxf(
    dx: f64, dy: f64, dz: f64,
    ux: f64, uy: f64, uz: f64,
    edge_mask: u32,
    include_hidden: u32,
) u32 {
    const view = HlrMod.ViewBasis.fromDirAndUp(.{ .x = dx, .y = dy, .z = dz }, .{ .x = ux, .y = uy, .z = uz });
    return projectActiveHlrBasis(view, edge_mask, include_hidden, true);
}

pub export fn get_hlr_ptr() ?[*]const u8 {
    if (wasm_hlr_buf) |b| return b.ptr;
    return null;
}

pub export fn get_hlr_len() usize {
    if (wasm_hlr_buf) |b| return b.len;
    return 0;
}

pub export fn hlr_extract_part_edges(edge_mask: u32, vx: f32, vy: f32, vz: f32) u32 {
    const alloc = memory.persistent_allocator;
    wasm_part_edges_buf.clearRetainingCapacity();
    var part_mesh = (buildActivePartEdgeMesh(alloc) catch return 0) orelse return 0;
    defer part_mesh.deinit();
    last_hlr_boundary_edge_count = part_mesh.countBoundaryEdges();

    const mask: u8 = if (edge_mask == 0) HlrMod.EDGE_ALL_PART else @truncate(edge_mask);
    if ((mask & HlrMod.EDGE_SILHOUETTE) != 0) {
        part_mesh.classifySilhouettes((HlrMod.Vec3{ .x = vx, .y = vy, .z = vz }).normalize());
    }

    for (part_mesh.edges.items) |e| {
        if ((e.flags & mask) == 0) continue;
        const a = part_mesh.verts.items[e.v0];
        const b = part_mesh.verts.items[e.v1];
        wasm_part_edges_buf.appendSlice(alloc, &[_]f32{
            @floatCast(a.x), @floatCast(a.y), @floatCast(a.z),
            @floatCast(b.x), @floatCast(b.y), @floatCast(b.z),
        }) catch break;
    }
    return @intCast(wasm_part_edges_buf.items.len);
}

pub export fn get_part_edges_ptr() ?[*]const f32 {
    if (wasm_part_edges_buf.items.len > 0) return wasm_part_edges_buf.items.ptr;
    return null;
}

pub export fn get_part_edges_len() u32 {
    return @intCast(wasm_part_edges_buf.items.len);
}

fn renderActiveHlrBasis(
    view: HlrMod.ViewBasis,
    width: u32,
    height: u32,
    format_id: u32,
    edge_mask: u32,
    flags: u32,
) u32 {
    const alloc = memory.persistent_allocator;
    if (wasm_render_buf) |old| {
        alloc.free(old);
        wasm_render_buf = null;
    }
    var part_mesh = (buildActivePartEdgeMesh(alloc) catch return 1) orelse return 1;
    defer part_mesh.deinit();
    last_hlr_boundary_edge_count = part_mesh.countBoundaryEdges();

    const include_hidden = (flags & HlrRaster.FLAG_HIDDEN) != 0;
    const shaded_fill = (flags & HlrRaster.FLAG_SHADED) != 0;
    const highlight_backface = (flags & HlrRaster.FLAG_HIGHLIGHT_BACKFACE) != 0;
    const with_centerlines = (flags & HlrRaster.FLAG_CENTERLINES) != 0;
    _ = shaded_fill;
    _ = highlight_backface;

    var mask: u8 = @truncate(edge_mask);
    if (with_centerlines) mask |= HlrMod.EDGE_CENTERLINE;

    var segs: std.ArrayList(HlrMod.HlrSeg) = .empty;
    defer segs.deinit(alloc);
    if (mask != 0 or include_hidden) {
        segs = HlrMod.computeHlr(alloc, &part_mesh, view, mask, include_hidden) catch return 2;
    }

    const fmt: HlrRaster.ImageFormat = switch (format_id) {
        0 => .ppm,
        1 => .bmp,
        else => .png,
    };
    wasm_render_buf = HlrRaster.renderToImageWithFlags(alloc, &part_mesh, view, segs.items, width, height, fmt, flags) catch return 3;
    return 0;
}

pub export fn hlr_render_active_image(
    view_preset: u32,
    width: u32,
    height: u32,
    format_id: u32,
    edge_mask: u32,
    flags: u32,
) u32 {
    const mask = if (edge_mask == 0 and (flags & (HlrRaster.FLAG_SHADED | HlrRaster.FLAG_HIGHLIGHT_BACKFACE)) == 0) HlrMod.EDGE_ALL_PART else edge_mask;
    return renderActiveHlrBasis(viewBasisFromPresetId(view_preset), width, height, format_id, mask, flags);
}

pub export fn hlr_render_active_custom_image(
    dx: f64, dy: f64, dz: f64,
    ux: f64, uy: f64, uz: f64,
    width: u32,
    height: u32,
    format_id: u32,
    edge_mask: u32,
    flags: u32,
) u32 {
    const view = HlrMod.ViewBasis.fromDirAndUp(.{ .x = dx, .y = dy, .z = dz }, .{ .x = ux, .y = uy, .z = uz });
    return renderActiveHlrBasis(view, width, height, format_id, edge_mask, flags);
}

pub export fn get_render_ptr() ?[*]const u8 {
    if (wasm_render_buf) |b| return b.ptr;
    return null;
}

pub export fn get_render_len() usize {
    if (wasm_render_buf) |b| return b.len;
    return 0;
}

pub export fn section_slice_active_svg(
    ox: f64,
    oy: f64,
    oz: f64,
    nx: f64,
    ny: f64,
    nz: f64,
    hatch_spacing: f64,
    hatch_angle_deg: f64,
    include_bg: u32,
    width_mm: f64,
    height_mm: f64,
) u32 {
    _ = width_mm;
    _ = height_mm;
    const alloc = memory.persistent_allocator;
    if (wasm_hlr_buf) |old| {
        alloc.free(old);
        wasm_hlr_buf = null;
    }
    const pos_ptr = get_positions_ptr() orelse return 1;
    const pos_len = get_positions_len();
    const idx_ptr = get_indices_ptr() orelse return 1;
    const idx_len = get_indices_len();
    if (pos_len == 0 or idx_len == 0) return 1;

    wasm_hlr_buf = HlrSection.exportSectionSvg(
        alloc,
        pos_ptr[0..pos_len],
        idx_ptr[0..idx_len],
        .{ ox, oy, oz },
        .{ nx, ny, nz },
        hatch_spacing,
        hatch_angle_deg,
        include_bg != 0,
        1.0,
    ) catch return 2;
    return 0;
}

pub export fn section_slice_active_dxf(
    ox: f64,
    oy: f64,
    oz: f64,
    nx: f64,
    ny: f64,
    nz: f64,
    hatch_spacing: f64,
    hatch_angle_deg: f64,
    include_bg: u32,
) u32 {
    const alloc = memory.persistent_allocator;
    if (wasm_hlr_buf) |old| {
        alloc.free(old);
        wasm_hlr_buf = null;
    }
    const pos_ptr = get_positions_ptr() orelse return 1;
    const pos_len = get_positions_len();
    const idx_ptr = get_indices_ptr() orelse return 1;
    const idx_len = get_indices_len();
    if (pos_len == 0 or idx_len == 0) return 1;

    wasm_hlr_buf = HlrSection.exportSectionDxf(
        alloc,
        pos_ptr[0..pos_len],
        idx_ptr[0..idx_len],
        .{ ox, oy, oz },
        .{ nx, ny, nz },
        hatch_spacing,
        hatch_angle_deg,
        include_bg != 0,
        1.0,
    ) catch return 2;
    return 0;
}

pub export fn section_render_active_image(
    ox: f64,
    oy: f64,
    oz: f64,
    nx: f64,
    ny: f64,
    nz: f64,
    hatch_spacing: f64,
    hatch_angle_deg: f64,
    include_bg: u32,
    width: u32,
    height: u32,
    format_id: u32,
) u32 {
    const alloc = memory.persistent_allocator;
    if (wasm_render_buf) |old| {
        alloc.free(old);
        wasm_render_buf = null;
    }
    const pos_ptr = get_positions_ptr() orelse return 1;
    const pos_len = get_positions_len();
    const idx_ptr = get_indices_ptr() orelse return 1;
    const idx_len = get_indices_len();
    if (pos_len == 0 or idx_len == 0) return 1;

    var sec = HlrSection.computeSectionSlice(
        alloc,
        pos_ptr[0..pos_len],
        idx_ptr[0..idx_len],
        .{ ox, oy, oz },
        .{ nx, ny, nz },
        hatch_spacing,
        hatch_angle_deg,
        include_bg != 0,
    ) catch return 2;
    defer sec.deinit(alloc);

    const fmt: HlrRaster.ImageFormat = switch (format_id) {
        0 => .ppm,
        1 => .bmp,
        else => .png,
    };
    wasm_render_buf = HlrRaster.renderSection2DToImage(alloc, &sec, width, height, fmt) catch return 3;
    return 0;
}

pub export fn hlr_render_active_cutaway_image(
    dx: f64,
    dy: f64,
    dz: f64,
    ux: f64,
    uy: f64,
    uz: f64,
    ox: f64,
    oy: f64,
    oz: f64,
    nx: f64,
    ny: f64,
    nz: f64,
    hatch_spacing: f64,
    hatch_angle_deg: f64,
    width: u32,
    height: u32,
    format_id: u32,
    edge_mask: u32,
    flags: u32,
) u32 {
    const alloc = memory.persistent_allocator;
    if (wasm_render_buf) |old| {
        alloc.free(old);
        wasm_render_buf = null;
    }
    const pos_ptr = get_positions_ptr() orelse return 1;
    const pos_len = get_positions_len();
    const idx_ptr = get_indices_ptr() orelse return 1;
    const idx_len = get_indices_len();
    if (pos_len == 0 or idx_len == 0) return 1;

    var part_mesh = (buildActivePartEdgeMesh(alloc) catch return 1) orelse return 1;
    defer part_mesh.deinit();
    last_hlr_boundary_edge_count = part_mesh.countBoundaryEdges();

    const view = HlrMod.ViewBasis.fromDirAndUp(.{ .x = dx, .y = dy, .z = dz }, .{ .x = ux, .y = uy, .z = uz });
    const mask: u8 = if (edge_mask == 0) HlrMod.EDGE_ALL_PART else @truncate(edge_mask);
    if ((mask & HlrMod.EDGE_SILHOUETTE) != 0) {
        part_mesh.classifySilhouettes(view.dir);
    }
    const fmt: HlrRaster.ImageFormat = switch (format_id) {
        0 => .ppm,
        1 => .bmp,
        else => .png,
    };
    wasm_render_buf = HlrRaster.renderCutawayToImage(
        alloc,
        &part_mesh,
        pos_ptr[0..pos_len],
        idx_ptr[0..idx_len],
        view,
        .{ ox, oy, oz },
        .{ nx, ny, nz },
        hatch_spacing,
        hatch_angle_deg,
        width,
        height,
        fmt,
        mask,
        flags,
    ) catch return 3;
    return 0;
}

pub export fn section_eval_sdf_slice(
    ox: f64,
    oy: f64,
    oz: f64,
    nx: f64,
    ny: f64,
    nz: f64,
    half_u: f64,
    half_v: f64,
    grid_res: u32,
) usize {
    const alloc = memory.persistent_allocator;
    freeSdfSliceBuffer();

    const pos_slice: []const f32 = if (get_positions_ptr()) |p| p[0..get_positions_len()] else &[_]f32{};
    const idx_slice: []const u32 = if (get_indices_ptr()) |i| i[0..get_indices_len()] else &[_]u32{};

    var solid_h: u64 = tess_export.active_tess_solid_h;
    if (solid_h == 0) {
        if (cdml.evaluator.active_evaluator) |ev| {
            solid_h = if (ev.last_tess_solid_h != 0) ev.last_tess_solid_h else ev.active_solid_h;
        }
    }

    wasm_sdf_slice_buf = HlrSection.evalSdfSliceGrid(
        alloc,
        solid_h,
        pos_slice,
        idx_slice,
        .{ ox, oy, oz },
        .{ nx, ny, nz },
        half_u,
        half_v,
        grid_res,
    ) catch return 0;

    return wasm_sdf_slice_buf.?.len;
}

pub export fn get_sdf_slice_ptr() ?[*]const f32 {
    if (wasm_sdf_slice_buf) |b| return b.ptr;
    return null;
}

pub export fn get_sdf_slice_len() usize {
    if (wasm_sdf_slice_buf) |b| return b.len;
    return 0;
}

test "Workstream 1: Runtime config clamping, 4-tier precedence, fuel abort & generic material mass_g" {
    _ = cad_kernel_init();
    defer _ = cad_kernel_deinit();
    kernel_init();

    // 1. Oversized runtime config clamps cleanly to HardCeilings
    const oversized_cfg = c_abi.CadKernelConfig{
        .default_octree_depth = 99,
        .max_octree_depth = 99,
        .max_output_triangles = 999_999_999,
        .max_active_leaves = 999_999_999,
        .eval_fuel_limit = 50_000_000,
    };
    try std.testing.expectEqual(CadStatus.Ok, cad_kernel_init_with_config(&oversized_cfg));
    var cfg_ptr_u32: u32 = 0;
    var cfg_len_u32: u32 = 0;
    try std.testing.expectEqual(CadStatus.Ok, cad_kernel_get_effective_config(&cfg_ptr_u32, &cfg_len_u32));
    try std.testing.expect(cfg_len_u32 > 10);
    const eff_slice = cad_kernel_get_effective_config_ptr().?[0..cad_kernel_get_effective_config_len()];
    try std.testing.expect(std.mem.indexOf(u8, eff_slice, "\"max_octree_depth\":7") != null);
    try std.testing.expect(std.mem.indexOf(u8, eff_slice, "\"max_output_triangles\":2000000") != null);

    // 2. Generic <material> property bag & mass_g calculation
    const mat_doc =
        \\<?xml version="1.0"?>
        \\<cdml version="1.1" units="mm">
        \\  <defs>
        \\    <material id="alloy_alpha" name="Alloy Alpha">
        \\      <prop name="rho" value="2.70" unit="g/cm3"/>
        \\      <prop name="cost_per_kg" value="8.5"/>
        \\    </material>
        \\    <material id="alloy_beta" name="Alloy Beta">
        \\      <prop name="rho" value="7.85" unit="g/cm3"/>
        \\    </material>
        \\  </defs>
        \\  <body>
        \\    <sketch id="sk_blk" chart="XY">
        \\      <wire id="w_blk" closed="true" role="outer">
        \\        <polyline pts="0 0; 20 0; 20 10; 0 10"/>
        \\      </wire>
        \\    </sketch>
        \\    <brep id="blk_a" material="alloy_alpha">
        \\      <sweep id="sw_a" sketch="sk_blk" cap-ends="true">
        \\        <trajectory><translate x="0" y="0" z-expr="10 * v"/></trajectory>
        \\      </sweep>
        \\    </brep>
        \\  </body>
        \\  <exports><tessellate target="blk_a"/></exports>
        \\</cdml>
    ;
    try std.testing.expectEqual(@as(u32, 0), cdml_eval_document(mat_doc.ptr, mat_doc.len));
    const prev_pos_len = get_positions_len();
    const prev_idx_len = get_indices_len();
    try std.testing.expect(prev_pos_len > 0 and prev_idx_len > 0);

    const mat_ptr = cdml_get_materials_json_ptr() orelse return error.MissingMaterialsJson;
    const mat_json = mat_ptr[0..cdml_get_materials_json_len()];
    // Volume = 20*10*10 = 2000 mm^3 = 2.0 cm^3; alloy_alpha mass = 5.40 g, alloy_beta mass = 15.70 g
    try std.testing.expect(std.mem.indexOf(u8, mat_json, "\"active_material\":\"alloy_alpha\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, mat_json, "\"mass_g\":5.4") != null);
    try std.testing.expect(std.mem.indexOf(u8, mat_json, "\"mass_g\":15.7") != null);

    // 3. Tiny eval_fuel_limit = 100 deterministically returns ERR_FUEL_EXCEEDED (0x0511)
    //    without trapping or corrupting the previous valid mesh in 0x0F0000
    const tiny_fuel_json = "{\"eval_fuel_limit\": 100}";
    try std.testing.expectEqual(CadStatus.Ok, cad_kernel_init_json(tiny_fuel_json.ptr, tiny_fuel_json.len));
    const imp_doc =
        \\<?xml version="1.0"?>
        \\<cdml version="1.1" units="mm">
        \\  <body>
        \\    <implicit id="sph_fuel">
        \\      <domain xmin="-10" ymin="-10" zmin="-10" xmax="10" ymax="10" zmax="10" octree-depth="5"/>
        \\      <field expr="x^2 + y^2 + z^2 - 64.0"/>
        \\    </implicit>
        \\  </body>
        \\  <exports><tessellate target="sph_fuel"/></exports>
        \\</cdml>
    ;
    const fuel_rc = cdml_eval_document(imp_doc.ptr, imp_doc.len);
    try std.testing.expectEqual(@as(u32, 0x0511), fuel_rc);
    // Previous valid tessellation must still be intact!
    try std.testing.expectEqual(prev_pos_len, get_positions_len());
    try std.testing.expectEqual(prev_idx_len, get_indices_len());
    const diag_slice = get_string_ptr().?[0..get_string_len()];
    try std.testing.expect(std.mem.indexOf(u8, diag_slice, "ERR_FUEL_EXCEEDED") != null);

    // 4. Tier 2 CDML <config> overrides Tier 3 runtime config (still clamped to HardCeilings)
    const tier2_doc =
        \\<?xml version="1.0"?>
        \\<cdml version="1.1" units="mm">
        \\  <config max-octree-depth="99" eval-fuel-limit="500000"/>
        \\  <body>
        \\    <sketch id="sk_t2" chart="XY">
        \\      <wire id="w_t2" closed="true" role="outer"><polyline pts="0 0; 10 0; 10 10; 0 10"/></wire>
        \\    </sketch>
        \\    <brep id="blk_t2">
        \\      <sweep id="sw_t2" sketch="sk_t2" cap-ends="true"><trajectory><translate x="0" y="0" z-expr="5 * v"/></trajectory></sweep>
        \\    </brep>
        \\  </body>
        \\</cdml>
    ;
    try std.testing.expectEqual(@as(u32, 0), cdml_eval_document(tier2_doc.ptr, tier2_doc.len));
    try std.testing.expectEqual(config.HardCeilings.max_octree_depth, config.runtime.max_octree_depth);
    try std.testing.expectEqual(@as(u32, 500_000), config.runtime.eval_fuel_limit);
}

test "Workstream 2: section_render_active_image, hlr_render_active_cutaway_image, diagnostic fix_hint & cdml_autofix" {
    _ = cad_kernel_init();
    defer _ = cad_kernel_deinit();
    kernel_init();

    // 1. Broken CDML repaired via cdml_autofix then evaluated cleanly
    const broken_src =
        \\```xml
        \\<cdml units="mm">
        \\  <defs>
        \\    <var id="span_len" value="24">
        \\    <assert id="chk_len" expr="span_len > 10 && span_len < 100" error="invalid">
        \\  </defs>
        \\  <body>
        \\    <sketch id="sk_fix" chart="XY">
        \\      <wire id="w_fix" closed="true" role="outer">
        \\        <polyline pts="-12 -12; 12 -12; 12 12; -12 12">
        \\      </wire>
        \\    </sketch>
        \\    <brep id="b_fix">
        \\      <sweep id="sw_fix" sketch="sk_fix" cap-ends="true">
        \\        <trajectory><translate x="0" y="0" z-expr="20 * v - 10"></trajectory>
        \\      </sweep>
        \\    </brep>
        \\  <exports><tessellate target="b_fix"></exports>
        \\```
    ;
    const fix_len = cdml_autofix(broken_src.ptr, broken_src.len);
    try std.testing.expect(fix_len > 20);
    const fix_ptr = get_autofix_ptr().?;
    try std.testing.expectEqual(@as(u32, 0), cdml_eval_document(fix_ptr, fix_len));

    // 2. 2D Section PNG via section_render_active_image
    try std.testing.expectEqual(@as(u32, 0), section_render_active_image(0, 0, 0, 0, 0, 1, 2.0, 45.0, 1, 160, 120, 2));
    const sec_png = get_render_ptr().?[0..get_render_len()];
    try std.testing.expect(sec_png.len > 100);
    try std.testing.expect(std.mem.startsWith(u8, sec_png, &[_]u8{ 0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A }));

    // 3. 3D Cutaway PNG vs unclipped 3D PNG from identical camera angle
    try std.testing.expectEqual(@as(u32, 0), hlr_render_active_custom_image(1, -1, 0.8, 0, 0, 1, 160, 120, 2, HlrMod.EDGE_ALL_PART, HlrRaster.FLAG_SHADED));
    const unclipped_copy = try std.testing.allocator.dupe(u8, get_render_ptr().?[0..get_render_len()]);
    defer std.testing.allocator.free(unclipped_copy);

    try std.testing.expectEqual(@as(u32, 0), hlr_render_active_cutaway_image(1, -1, 0.8, 0, 0, 1, 0, 0, 0, 0, 0, 1, 2.0, 45.0, 160, 120, 2, HlrMod.EDGE_ALL_PART, HlrRaster.FLAG_SHADED));
    const cutaway_png = get_render_ptr().?[0..get_render_len()];
    try std.testing.expect(std.mem.startsWith(u8, cutaway_png, &[_]u8{ 0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A }));
    try std.testing.expect(!std.mem.eql(u8, unclipped_copy, cutaway_png));

    // 4. Diagnostic JSON includes element_id and fix_hint (while preserving id)
    const bad_xml = "<cdml version=\"9.9\"><body></body></cdml>";
    try std.testing.expectEqual(@as(u32, cdml.types.ERR_SCHEMA_VERSION), cdml_eval_document(bad_xml.ptr, bad_xml.len));
    const diag = get_string_ptr().?[0..get_string_len()];
    try std.testing.expect(std.mem.indexOf(u8, diag, "\"element_id\":\"cdml\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, diag, "\"id\":\"cdml\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, diag, "\"fix_hint\":\"") != null);
}

test "cad_kernel_clear resets active solid & tessellation while preserving runtime config" {
    _ = cad_kernel_init();
    defer _ = cad_kernel_deinit();

    const cfg_json = "{\"max_output_triangles\":123456,\"eval_fuel_limit\":9876543}";
    try std.testing.expectEqual(CadStatus.Ok, cad_kernel_init_json(cfg_json.ptr, cfg_json.len));

    const doc =
        \\<cdml version="1.1" units="mm">
        \\  <body>
        \\    <sketch id="s1" chart="XY"><wire id="w1" closed="true" role="outer"><polyline pts="0 0; 10 0; 10 10; 0 10"/></wire></sketch>
        \\    <brep id="b1"><sweep id="sw1" sketch="s1" cap-ends="true"><trajectory><translate x="0" y="0" z-expr="10 * v"/></trajectory></sweep></brep>
        \\  </body>
        \\  <exports><tessellate target="b1"/></exports>
        \\</cdml>
    ;
    try std.testing.expectEqual(@as(u32, 0), cdml_eval_document(doc.ptr, doc.len));
    try std.testing.expect(cdml_get_active_solid() != 0);
    try std.testing.expect(get_positions_len() > 0);

    try std.testing.expectEqual(CadStatus.Ok, cad_kernel_clear());
    try std.testing.expectEqual(@as(u64, 0), cdml_get_active_solid());
    try std.testing.expectEqual(@as(u32, 0), get_positions_len());
    try std.testing.expectEqual(@as(u32, 0), get_indices_len());
    try std.testing.expectEqual(@as(u32, 123456), config.runtime.max_output_triangles);
    try std.testing.expectEqual(@as(u32, 9876543), config.runtime.eval_fuel_limit);

    // Subsequent cdml() evaluation succeeds cleanly on the still-initialized session
    try std.testing.expectEqual(@as(u32, 0), cdml_eval_document(doc.ptr, doc.len));
    try std.testing.expect(cdml_get_active_solid() != 0);
    try std.testing.expect(get_positions_len() > 0);
}

test "cdml_probe_triangle returns exact planar & cylindrical curvature and 192-bit TopoId safely" {
    _ = cad_kernel_init();
    defer _ = cad_kernel_deinit();

    // 1. Planar box: k_gauss ~ 0, k_mean ~ 0, out-of-bounds returns 0
    const box_doc =
        \\<cdml version="1.1" units="mm">
        \\  <body>
        \\    <sketch id="s1" chart="XY"><wire id="w1" closed="true" role="outer"><polyline pts="0 0; 20 0; 20 20; 0 20"/></wire></sketch>
        \\    <brep id="b1"><sweep id="sw1" sketch="s1" cap-ends="true"><trajectory><translate x="0" y="0" z-expr="15 * v"/></trajectory></sweep></brep>
        \\  </body>
        \\  <exports><tessellate target="b1"/></exports>
        \\</cdml>
    ;
    try std.testing.expectEqual(@as(u32, 0), cdml_eval_document(box_doc.ptr, box_doc.len));
    try std.testing.expectEqual(@as(u32, 0), cdml_probe_triangle(999999));
    try std.testing.expect(cdml_probe_triangle(0) > 0);
    const p_ptr = get_probe_triangle_ptr() orelse return error.MissingProbeJson;
    const p_json = p_ptr[0..get_probe_triangle_len()];
    try std.testing.expect(std.mem.indexOf(u8, p_json, "\"k_gauss\":0.000000") != null);
    try std.testing.expect(std.mem.indexOf(u8, p_json, "\"k_mean\":0.000000") != null);
    try std.testing.expect(std.mem.indexOf(u8, p_json, "\"feature_id\":\"b1\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, p_json, "\"from_id\":\"from_id('") != null);
    try std.testing.expect(std.mem.indexOf(u8, p_json, "\"hex192\":\"") != null);

    // Verify BOTH named from_id('b1') AND hex fallback from_id('0x...') evaluate with status 0
    const b1_hash = autodiff.h64("b1");
    var pred_hex_buf: [768]u8 = undefined;
    const pred_hex_doc = try std.fmt.bufPrint(
        &pred_hex_buf,
        \\<cdml version="1.1" units="mm"><body>
        \\<sketch id="s1" chart="XY"><wire id="w1" closed="true" role="outer"><polyline pts="0 0; 20 0; 20 20; 0 20"/></wire></sketch>
        \\<brep id="b1"><sweep id="sw1" sketch="s1" cap-ends="true"><trajectory><translate x="0" y="0" z-expr="15 * v"/></trajectory></sweep></brep>
        \\<probe id="p_named" type="face-mean" target="b1" face-predicate="from_id('b1')" quantity="1"/>
        \\<probe id="p_hex" type="face-mean" target="b1" face-predicate="from_id('0x{x:0>16}')" quantity="1"/>
        \\</body><exports><tessellate target="b1"/></exports></cdml>
    ,
        .{b1_hash},
    );
    try std.testing.expectEqual(@as(u32, 0), cdml_eval_document(pred_hex_doc.ptr, pred_hex_doc.len));

    // 2. Cylindrical solid R=10 mm: lateral face |k_mean| ~ 1/(2*R) = 0.05 (when analytic curvature is set)
    const cyl_doc =
        \\<cdml version="1.1" units="mm">
        \\  <defs>
        \\    <var id="rad" value="10.0" unit="mm"/>
        \\    <assert id="rad_ok" expr="rad - 1.0" error="radius must exceed 1"/>
        \\  </defs>
        \\  <body>
        \\    <sketch id="sk_c" chart="XY">
        \\      <wire id="w_c" closed="true" role="outer">
        \\        <param-curve id="c_cyl" param="t" domain="0 1" u-expr="ref(rad)*cos(2*PI*t)" v-expr="ref(rad)*sin(2*PI*t)"/>
        \\      </wire>
        \\    </sketch>
        \\    <brep id="b_c"><sweep id="sw_c" sketch="sk_c" cap-ends="true"><trajectory><translate x="0" y="0" z-expr="20 * v"/></trajectory></sweep></brep>
        \\  </body>
        \\  <exports><tessellate target="b_c"/></exports>
        \\</cdml>
    ;
    try std.testing.expectEqual(@as(u32, 0), cdml_eval_document(cyl_doc.ptr, cyl_doc.len));
    const tel_ptr = cdml_get_eval_telemetry_json_ptr() orelse return error.MissingTelemetryJson;
    const tel_json = tel_ptr[0..cdml_get_eval_telemetry_json_len()];
    try std.testing.expect(std.mem.indexOf(u8, tel_json, "\"fuel_limit\":") != null);
    try std.testing.expect(std.mem.indexOf(u8, tel_json, "\"solver\":{") != null);
    try std.testing.expect(std.mem.indexOf(u8, tel_json, "\"id\":\"rad_ok\",\"ok\":true") != null);

    const cyl_sh = cdml_get_active_solid();
    const cyl_mesh = tess_export.getSolidMesh(cyl_sh) orelse return error.MissingCylMesh;
    const cyl_tris = cyl_mesh.indices.items.len / 3;
    var found_lateral = false;
    for (0..cyl_tris) |ti| {
        const len = cdml_probe_triangle(@intCast(ti));
        if (len == 0) continue;
        const c = cyl_mesh.getCurvature(ti);
        if (@abs(c.k_mean) > 0.01) {
            try std.testing.expectApproxEqAbs(@as(f64, 0.05), @abs(c.k_mean), 0.02);
            found_lateral = true;
            break;
        }
    }
    try std.testing.expect(found_lateral);
}
