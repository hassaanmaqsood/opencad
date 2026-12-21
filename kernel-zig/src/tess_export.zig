const std = @import("std");
const builtin = @import("builtin");
const config = @import("config.zig");
const memory = @import("memory.zig");
const memory_map = @import("memory_map.zig");
const surface_brep = @import("surface_brep.zig");
const implicit_field = @import("implicit_field.zig");
const c_abi = @import("c_abi.zig");
const nurbs = @import("geom/nurbs.zig");

pub const Vec3d = nurbs.Vec3d;
pub const BRepSolid = surface_brep.BRepSolid;

// Reusable dynamic heap buffers for payloads exceeding inline scratch (> 1 MiB)
var dynamic_tess_buf: ?[]align(8) u8 = null;
var dynamic_step_buf: ?[]align(8) u8 = null;
var dynamic_stl_buf: ?[]align(8) u8 = null;
pub var active_tess_solid_h: u64 = 0;
pub var active_pack_headers: std.ArrayList(u32) = .empty;

pub fn freeDynamicTessBuffer() void {
    if (dynamic_tess_buf) |buf| {
        memory.persistent_allocator.free(buf);
        dynamic_tess_buf = null;
    }
    if (dynamic_step_buf) |buf| {
        memory.persistent_allocator.free(buf);
        dynamic_step_buf = null;
    }
    if (dynamic_stl_buf) |buf| {
        memory.persistent_allocator.free(buf);
        dynamic_stl_buf = null;
    }
    active_pack_headers.deinit(memory.persistent_allocator);
    active_pack_headers = .empty;
    active_tess_solid_h = 0;
    export_step_is_heap = false;
    export_stl_is_heap = false;
    export_step_len = 0;
    export_stl_len = 0;
}

pub fn freeDynamicExportBuffers() void {
    if (dynamic_step_buf) |buf| {
        memory.persistent_allocator.free(buf);
        dynamic_step_buf = null;
    }
    if (dynamic_stl_buf) |buf| {
        memory.persistent_allocator.free(buf);
        dynamic_stl_buf = null;
    }
    export_step_is_heap = false;
    export_stl_is_heap = false;
    export_step_len = 0;
    export_stl_len = 0;
}

// Shared memory scratch export storage + Tier-2 spillover state
pub var export_step_len: usize = 0;
pub var export_stl_len: usize = 0;
pub var export_step_is_heap: bool = false;
pub var export_stl_is_heap: bool = false;
pub var last_chord_tol: f32 = config.RuntimeConfig.defaults().default_chord_tol_mm;
pub var last_angle_tol: f32 = config.RuntimeConfig.defaults().default_angle_tol_rad;
pub const STEP_EXPORT_OFFSET: usize = 0x3F0000;
pub const STL_EXPORT_OFFSET: usize = 0x4F0000;
pub const STEP_MAX_SCRATCH_BYTES: usize = STL_EXPORT_OFFSET - STEP_EXPORT_OFFSET;
pub const STL_MAX_SCRATCH_BYTES: usize = 0x5A0000 - STL_EXPORT_OFFSET;

pub fn getStepPtr() [*]const u8 {
    if (export_step_is_heap) {
        if (dynamic_step_buf) |buf| return buf.ptr;
    }
    return memory_map.getMemorySlice(STEP_EXPORT_OFFSET, 64).ptr;
}

pub fn getStlPtr() [*]const u8 {
    if (export_stl_is_heap) {
        if (dynamic_stl_buf) |buf| return buf.ptr;
    }
    return memory_map.getMemorySlice(STL_EXPORT_OFFSET, 64).ptr;
}

pub fn getSolidMesh(solid_h: u64) ?*const BRepSolid {
    // Materialize lazy CSG handle on demand if not yet in solid_brep_store
    if ((solid_h >> 62) == 0b01 and !surface_brep.solid_brep_store.contains(solid_h)) {
        if (surface_brep.csg_store.get(solid_h)) |node| {
            surface_brep.materializeCsgNode(memory.persistent_allocator, solid_h, node) catch {};
        }
    }
    if (surface_brep.solid_brep_store.getPtr(solid_h)) |p| return p;

    // Fallback: search across all stores by lower 32 bits
    var it = surface_brep.solid_brep_store.iterator();
    while (it.next()) |entry| {
        if ((entry.key_ptr.* & 0xFFFFFFFF) == (solid_h & 0xFFFFFFFF)) {
            if (entry.value_ptr.indices.items.len > 0) {
                return entry.value_ptr;
            }
        }
    }
    return null;
}

/// Manifold-preserving obtuse-needle / sliver edge-flip cleaner.
/// Strictly preserves V, E, F counts (Euler-Poincaré invariant), 2-manifold edge incidence,
/// per-triangle 192-bit TopoIds, and enclosed volume.
pub fn cleanMeshSlivers(solid: *BRepSolid) void {
    if (!config.runtime.sliver_cleanup_enabled or config.runtime.sliver_cleanup_passes == 0) return;
    const tri_count = solid.indices.items.len / 3;
    if (tri_count < 2 or tri_count > 120_000 or solid.vertices.items.len < 4) return;

    const alloc = solid.allocator;
    const EdgeAdj = struct {
        t0: usize,
        e0: u8,
        t1: usize = std.math.maxInt(usize),
        e1: u8 = 0,
        count: u8 = 1,
    };

    var edge_adj = std.AutoHashMap(u64, EdgeAdj).init(alloc);
    defer edge_adj.deinit();

    // Build canonical 1e-5 mm quantized position IDs so sliver flips never collide with
    // existing edges living on different normal-split vertex IDs at identical 3D positions.
    const QPt = struct { x: i64, y: i64, z: i64 };
    const v_count = solid.vertices.items.len;
    const canon_vid = alloc.alloc(u32, v_count) catch return;
    defer alloc.free(canon_vid);
    var qmap = std.AutoHashMap(QPt, u32).init(alloc);
    defer qmap.deinit();
    qmap.ensureTotalCapacity(@intCast(@min(v_count, 200_000))) catch return;
    var next_canon: u32 = 0;
    for (solid.vertices.items, 0..) |vp, vi| {
        const qk = QPt{
            .x = @intFromFloat(@round(vp.x * 1e5)),
            .y = @intFromFloat(@round(vp.y * 1e5)),
            .z = @intFromFloat(@round(vp.z * 1e5)),
        };
        const gop = qmap.getOrPut(qk) catch return;
        if (!gop.found_existing) {
            gop.value_ptr.* = next_canon;
            next_canon += 1;
        }
        canon_vid[vi] = gop.value_ptr.*;
    }

    var pos_edges = std.AutoHashMap(u64, void).init(alloc);
    defer pos_edges.deinit();

    const is_implicit = (solid.feature_hash == ((@as(u64, solid.solid_id) << 32) | 1)) and (tri_count >= 16);

    var any_mutated = false;
    for (0..config.runtime.sliver_cleanup_passes) |_| {
        edge_adj.clearRetainingCapacity();
        pos_edges.clearRetainingCapacity();
        for (0..tri_count) |t| {
            const idx0 = solid.indices.items[t * 3 + 0];
            const idx1 = solid.indices.items[t * 3 + 1];
            const idx2 = solid.indices.items[t * 3 + 2];
            const tri = [3]u32{ idx0, idx1, idx2 };
            for (0..3) |ei| {
                const a_i = tri[ei];
                const b_i = tri[(ei + 1) % 3];
                const ek = surface_brep.makeEdgeKey(a_i, b_i);
                if (edge_adj.getPtr(ek)) |adj| {
                    if (adj.count == 1) {
                        adj.t1 = t;
                        adj.e1 = @intCast(ei);
                    }
                    adj.count +|= 1;
                } else {
                    edge_adj.put(ek, .{ .t0 = t, .e0 = @intCast(ei) }) catch return;
                }
                const c0 = canon_vid[a_i];
                const c1 = canon_vid[b_i];
                if (c0 != c1) {
                    pos_edges.put(surface_brep.makeEdgeKey(c0, c1), {}) catch return;
                }
            }
        }

        var tri_locked = alloc.alloc(bool, tri_count) catch return;
        defer alloc.free(tri_locked);
        @memset(tri_locked, false);

        var flipped_any = false;
        var it = edge_adj.iterator();
        while (it.next()) |entry| {
            const adj = entry.value_ptr.*;
            if (adj.count != 2) continue;
            if (tri_locked[adj.t0] or tri_locked[adj.t1]) continue;

            if (adj.t0 < solid.triangle_to_topo_id.items.len and adj.t1 < solid.triangle_to_topo_id.items.len) {
                if (!solid.triangle_to_topo_id.items[adj.t0].eql(solid.triangle_to_topo_id.items[adj.t1])) continue;
            }

            const t0 = [3]u32{
                solid.indices.items[adj.t0 * 3 + 0],
                solid.indices.items[adj.t0 * 3 + 1],
                solid.indices.items[adj.t0 * 3 + 2],
            };
            const t1 = [3]u32{
                solid.indices.items[adj.t1 * 3 + 0],
                solid.indices.items[adj.t1 * 3 + 1],
                solid.indices.items[adj.t1 * 3 + 2],
            };

            const u = t0[adj.e0];
            const v = t0[(adj.e0 + 1) % 3];
            const opp0 = t0[(adj.e0 + 2) % 3];

            const nb_u = t1[adj.e1];
            const nb_v = t1[(adj.e1 + 1) % 3];
            if (nb_u != v or nb_v != u) continue;
            const opp1 = t1[(adj.e1 + 2) % 3];
            if (opp0 == opp1 or opp0 == u or opp0 == v or opp1 == u or opp1 == v) continue;

            const new_ek = surface_brep.makeEdgeKey(opp0, opp1);
            if (edge_adj.contains(new_ek)) continue;
            const ca = canon_vid[opp0];
            const cb = canon_vid[opp1];
            if (ca == cb) continue;
            const new_pos_ek = surface_brep.makeEdgeKey(ca, cb);
            if (pos_edges.contains(new_pos_ek)) continue;

            const pu = solid.vertices.items[u];
            const pv = solid.vertices.items[v];
            const pa = solid.vertices.items[opp0];
            const pb = solid.vertices.items[opp1];

            const q_old = @min(
                surface_brep.triQuality3D(pu, pv, pa),
                surface_brep.triQuality3D(pv, pu, pb),
            );
            if (q_old >= config.runtime.sliver_flip_quality_threshold) continue;

            const n0_raw = pv.sub(pu).cross(pa.sub(pu));
            const n1_raw = pu.sub(pv).cross(pb.sub(pv));
            const len0 = n0_raw.length();
            const len1 = n1_raw.length();
            if (len0 < 1e-14 or len1 < 1e-14) continue;
            const n0 = n0_raw.scale(1.0 / len0);
            const n1 = n1_raw.scale(1.0 / len1);

            const n_dot = n0.dot(n1);
            const edge_len = pv.sub(pu).length();
            const plane_dist = @abs(pb.sub(pu).dot(n0));
            const max_plane_dist = if (is_implicit and q_old < 0.06) 0.006 * edge_len else 1e-6;
            const min_n_dot: f64 = if (is_implicit and q_old < 0.06) 0.94 else 0.99999;
            if (n_dot < min_n_dot or plane_dist > max_plane_dist) continue;

            // Candidate flipped triangles: (opp0, opp1, v) and (opp1, opp0, u)
            const nn0_raw = pb.sub(pa).cross(pv.sub(pa));
            const nn1_raw = pa.sub(pb).cross(pu.sub(pb));
            const nlen0 = nn0_raw.length();
            const nlen1 = nn1_raw.length();
            if (nlen0 < 1e-14 or nlen1 < 1e-14) continue;
            const n_avg = n0.add(n1).normalize();
            if (nn0_raw.scale(1.0 / nlen0).dot(n_avg) < 0.9 or nn1_raw.scale(1.0 / nlen1).dot(n_avg) < 0.9) continue;

            const q_new = @min(
                surface_brep.triQuality3D(pa, pb, pv),
                surface_brep.triQuality3D(pb, pa, pu),
            );
            if (q_new > @max(q_old * 1.5, q_old + 0.03)) {
                solid.indices.items[adj.t0 * 3 + 0] = opp0;
                solid.indices.items[adj.t0 * 3 + 1] = opp1;
                solid.indices.items[adj.t0 * 3 + 2] = v;

                solid.indices.items[adj.t1 * 3 + 0] = opp1;
                solid.indices.items[adj.t1 * 3 + 1] = opp0;
                solid.indices.items[adj.t1 * 3 + 2] = u;

                tri_locked[adj.t0] = true;
                tri_locked[adj.t1] = true;
                edge_adj.put(new_ek, .{ .t0 = adj.t0, .e0 = 0, .t1 = adj.t1, .e1 = 0, .count = 2 }) catch return;
                pos_edges.put(new_pos_ek, {}) catch return;
                flipped_any = true;
                any_mutated = true;
            }
        }
        if (!flipped_any) break;
    }
    if (any_mutated) solid.invalidateBvh();
}

/// Adaptively subdivides curved triangles of `solid` in-place with conformal edge-matched splitting
/// (zero T-junctions, preserves 2-manifold edge incidence and Euler-Poincaré invariant) when both
/// chord sagitta `L^2 * k_max / 8 > chord_tol` and vertex normal angle `acos(n0 . n1) > angle_tol`.
fn refineCurvedMeshToTolerance(solid: *BRepSolid, chord_tol: f32, angle_tol: f32) void {
    const c_tol: f64 = if (chord_tol > 1e-5) @floatCast(chord_tol) else 0.05;
    const a_tol: f64 = if (angle_tol > 1e-5) @floatCast(angle_tol) else 0.1;

    // Only subdivide when caller requests strict refinement and mesh fits comfortably in buffer
    if (c_tol >= 0.0199 and a_tol >= 0.0299) return;
    const orig_tri_count = solid.indices.items.len / 3;
    if (orig_tri_count == 0 or orig_tri_count > 2048) return;

    const alloc = solid.allocator;

    // Pass 1: identify every undirected edge needing subdivision and create one shared midpoint vertex per edge
    var split_edges = std.AutoHashMap(u64, u32).init(alloc);
    defer split_edges.deinit();

    for (0..orig_tri_count) |t| {
        const curv = solid.getCurvature(t);
        if (@abs(curv.k_max) < 1e-5) continue;

        const idx0 = solid.indices.items[t * 3 + 0];
        const idx1 = solid.indices.items[t * 3 + 1];
        const idx2 = solid.indices.items[t * 3 + 2];
        const p0 = solid.vertices.items[idx0];
        const p1 = solid.vertices.items[idx1];
        const p2 = solid.vertices.items[idx2];
        const n0 = solid.normals.items[idx0];
        const n1 = solid.normals.items[idx1];
        const n2 = solid.normals.items[idx2];

        const edges = [3][2]u32{ .{ idx0, idx1 }, .{ idx1, idx2 }, .{ idx2, idx0 } };
        const pts = [3][2]Vec3d{ .{ p0, p1 }, .{ p1, p2 }, .{ p2, p0 } };
        const nrms = [3][2]Vec3d{ .{ n0, n1 }, .{ n1, n2 }, .{ n2, n0 } };

        for (0..3) |ei| {
            const ea = edges[ei][0];
            const eb = edges[ei][1];
            const pa = pts[ei][0];
            const pb = pts[ei][1];
            const na = nrms[ei][0];
            const nb = nrms[ei][1];
            const edge_len = pb.sub(pa).length();
            const sagitta = 0.125 * edge_len * edge_len * @abs(curv.k_max);
            const ang = std.math.acos(std.math.clamp(na.dot(nb), -1.0, 1.0));
            if (sagitta <= c_tol and ang <= a_tol) continue;

            const ekey = surface_brep.makeEdgeKey(ea, eb);
            if (!split_edges.contains(ekey)) {
                const n_mid = na.add(nb).normalize();
                const sag = 0.125 * edge_len * edge_len * curv.k_max;
                const p_mid = pa.add(pb).scale(0.5).add(n_mid.scale(sag));
                const vm: u32 = @intCast(solid.vertices.items.len);
                solid.vertices.append(alloc, p_mid) catch return;
                solid.normals.append(alloc, n_mid) catch return;
                split_edges.put(ekey, vm) catch return;
            }
        }
    }

    if (split_edges.count() == 0) return;

    // Pass 2: conformally retriangulate every triangle using shared edge midpoints (1, 2, or 3 split edges)
    var new_indices: std.ArrayList(u32) = .empty;
    var new_tids: std.ArrayList(surface_brep.TopoId) = .empty;
    var new_curvs: std.ArrayList(surface_brep.FaceCurvature) = .empty;
    errdefer {
        new_indices.deinit(alloc);
        new_tids.deinit(alloc);
        new_curvs.deinit(alloc);
    }

    const emitTri = struct {
        fn add(
            a: std.mem.Allocator,
            inds: *std.ArrayList(u32),
            tids: *std.ArrayList(surface_brep.TopoId),
            curvs: *std.ArrayList(surface_brep.FaceCurvature),
            v0: u32,
            v1: u32,
            v2: u32,
            tid: surface_brep.TopoId,
            curv: surface_brep.FaceCurvature,
        ) !void {
            try inds.appendSlice(a, &[_]u32{ v0, v1, v2 });
            try tids.append(a, tid);
            try curvs.append(a, curv);
        }
    }.add;

    for (0..orig_tri_count) |t| {
        const idx0 = solid.indices.items[t * 3 + 0];
        const idx1 = solid.indices.items[t * 3 + 1];
        const idx2 = solid.indices.items[t * 3 + 2];
        const tid = if (t < solid.triangle_to_topo_id.items.len)
            solid.triangle_to_topo_id.items[t]
        else
            surface_brep.makeTopoId(solid.solid_id, surface_brep.SUBSHAPE_FACE, 1);
        const curv = solid.getCurvature(t);

        const m01 = split_edges.get(surface_brep.makeEdgeKey(idx0, idx1));
        const m12 = split_edges.get(surface_brep.makeEdgeKey(idx1, idx2));
        const m20 = split_edges.get(surface_brep.makeEdgeKey(idx2, idx0));

        const mask: u3 = (@as(u3, if (m01 != null) 1 else 0)) |
            (@as(u3, if (m12 != null) 2 else 0)) |
            (@as(u3, if (m20 != null) 4 else 0));

        switch (mask) {
            0b000 => emitTri(alloc, &new_indices, &new_tids, &new_curvs, idx0, idx1, idx2, tid, curv) catch return,
            0b001 => {
                emitTri(alloc, &new_indices, &new_tids, &new_curvs, idx0, m01.?, idx2, tid, curv) catch return;
                emitTri(alloc, &new_indices, &new_tids, &new_curvs, m01.?, idx1, idx2, tid, curv) catch return;
            },
            0b010 => {
                emitTri(alloc, &new_indices, &new_tids, &new_curvs, idx0, idx1, m12.?, tid, curv) catch return;
                emitTri(alloc, &new_indices, &new_tids, &new_curvs, idx0, m12.?, idx2, tid, curv) catch return;
            },
            0b100 => {
                emitTri(alloc, &new_indices, &new_tids, &new_curvs, idx0, idx1, m20.?, tid, curv) catch return;
                emitTri(alloc, &new_indices, &new_tids, &new_curvs, m20.?, idx1, idx2, tid, curv) catch return;
            },
            0b011 => {
                emitTri(alloc, &new_indices, &new_tids, &new_curvs, m01.?, idx1, m12.?, tid, curv) catch return;
                emitTri(alloc, &new_indices, &new_tids, &new_curvs, idx0, m01.?, m12.?, tid, curv) catch return;
                emitTri(alloc, &new_indices, &new_tids, &new_curvs, idx0, m12.?, idx2, tid, curv) catch return;
            },
            0b110 => {
                emitTri(alloc, &new_indices, &new_tids, &new_curvs, m12.?, idx2, m20.?, tid, curv) catch return;
                emitTri(alloc, &new_indices, &new_tids, &new_curvs, idx1, m12.?, m20.?, tid, curv) catch return;
                emitTri(alloc, &new_indices, &new_tids, &new_curvs, idx0, idx1, m20.?, tid, curv) catch return;
            },
            0b101 => {
                emitTri(alloc, &new_indices, &new_tids, &new_curvs, idx0, m01.?, m20.?, tid, curv) catch return;
                emitTri(alloc, &new_indices, &new_tids, &new_curvs, m01.?, idx1, idx2, tid, curv) catch return;
                emitTri(alloc, &new_indices, &new_tids, &new_curvs, m01.?, idx2, m20.?, tid, curv) catch return;
            },
            0b111 => {
                emitTri(alloc, &new_indices, &new_tids, &new_curvs, idx0, m01.?, m20.?, tid, curv) catch return;
                emitTri(alloc, &new_indices, &new_tids, &new_curvs, m01.?, idx1, m12.?, tid, curv) catch return;
                emitTri(alloc, &new_indices, &new_tids, &new_curvs, m20.?, m12.?, idx2, tid, curv) catch return;
                emitTri(alloc, &new_indices, &new_tids, &new_curvs, m01.?, m12.?, m20.?, tid, curv) catch return;
            },
        }
    }

    solid.indices.deinit(alloc);
    solid.triangle_to_topo_id.deinit(alloc);
    solid.triangle_curvatures.deinit(alloc);
    solid.indices = new_indices;
    solid.triangle_to_topo_id = new_tids;
    solid.triangle_curvatures = new_curvs;
    solid.invalidateBvh();
}

pub fn getTessSlice(offset: u32, len: usize, is_spillover: bool) []const u8 {
    if (is_spillover) {
        if (dynamic_tess_buf) |buf| {
            const base_off: usize = if (builtin.target.cpu.arch == .wasm32)
                @intFromPtr(buf.ptr)
            else
                memory_map.HEAP_BASE_OFFSET;
            const off_usize: usize = offset;
            if (off_usize >= base_off) {
                const rel = off_usize - base_off;
                if (rel + len <= buf.len) {
                    return buf[rel .. rel + len];
                }
            }
        }
    }
    return memory_map.getMemorySlice(offset, len);
}

/// Tessellates solid directly into Shared Memory Tessellation Buffer at 0x0F0000
/// and increments tess_generation_counter at 0x001C.
pub fn solid_tessellate(
    solid_h: u64,
    chord_tol: f32,
    angle_tol: f32,
) void {
    last_chord_tol = if (chord_tol > 0.0) chord_tol else 0.05;
    last_angle_tol = if (angle_tol > 0.0) angle_tol else 0.1;

    // Ensure lazy CSG handles are materialized before sliver cleanup & refinement
    _ = getSolidMesh(solid_h);

    active_tess_solid_h = solid_h;
    active_pack_headers.clearRetainingCapacity();
    if (builtin.target.cpu.arch == .wasm32) {
        if (implicit_field.periodic_pack_store.getPtr(solid_h)) |pack| {
            for (pack.templates.items) |tpl| {
                const inst_cnt: u32 = @intCast(tpl.instances.len / 4);
                if (inst_cnt == 0 or tpl.indices.len == 0 or tpl.positions.len == 0) continue;
                active_pack_headers.appendSlice(memory.persistent_allocator, &[_]u32{
                    @intCast(@intFromPtr(tpl.positions.ptr)),
                    @intCast(tpl.positions.len),
                    @intCast(@intFromPtr(tpl.normals.ptr)),
                    @intCast(tpl.normals.len),
                    @intCast(@intFromPtr(tpl.indices.ptr)),
                    @intCast(tpl.indices.len),
                    @intCast(@intFromPtr(tpl.instances.ptr)),
                    inst_cnt,
                }) catch {};
            }
        }
    }

    if (surface_brep.solid_brep_store.getPtr(solid_h)) |mut_mesh| {
        if (!mut_mesh.is_exact_medial_shell) {
            cleanMeshSlivers(mut_mesh);
            refineCurvedMeshToTolerance(mut_mesh, last_chord_tol, last_angle_tol);
            cleanMeshSlivers(mut_mesh);
        }
    }

    const mesh = getSolidMesh(solid_h) orelse return;
    const v_count: u32 = @intCast(mesh.vertices.items.len);
    const tri_count: u32 = @intCast(mesh.indices.items.len / 3);

    // Compute bounding box
    var min_x: f64 = 1e30;
    var min_y: f64 = 1e30;
    var min_z: f64 = 1e30;
    var max_x: f64 = -1e30;
    var max_y: f64 = -1e30;
    var max_z: f64 = -1e30;

    for (mesh.vertices.items) |v| {
        if (v.x < min_x) min_x = v.x;
        if (v.y < min_y) min_y = v.y;
        if (v.z < min_z) min_z = v.z;
        if (v.x > max_x) max_x = v.x;
        if (v.y > max_y) max_y = v.y;
        if (v.z > max_z) max_z = v.z;
    }

    if (v_count == 0) {
        min_x = 0;
        min_y = 0;
        min_z = 0;
        max_x = 0;
        max_y = 0;
        max_z = 0;
    }

    // Header layout pinned at 0x0F0000 (128 bytes aligned).
    // Tier 1 (<= 1 MiB): payload placed inline at 0x0F0080..0x1F0000.
    // Tier 2 (> 1 MiB): payload placed in reusable heap buffer (`dynamic_tess_buf`).
    const pos_bytes: usize = @as(usize, v_count) * 3 * 4;
    const nrm_bytes: usize = @as(usize, v_count) * 3 * 4;
    const idx_bytes: usize = @as(usize, tri_count) * 3 * 4;
    const face_bytes: usize = @as(usize, tri_count) * 24;
    const aligned_pre_face: usize = (pos_bytes + nrm_bytes + idx_bytes + 7) & ~@as(usize, 7);
    const total_payload_bytes: usize = aligned_pre_face + face_bytes;

    var base_offset: u32 = @intCast(memory_map.TESS_INLINE_PAYLOAD_OFFSET);
    var is_heap_spillover: u32 = 0;

    if (total_payload_bytes > memory_map.TESS_INLINE_MAX_BYTES) {
        is_heap_spillover = 1;
        const needed: usize = total_payload_bytes + 16;
        if (dynamic_tess_buf) |existing| {
            if (existing.len < needed) {
                memory.persistent_allocator.free(existing);
                dynamic_tess_buf = memory.persistent_allocator.alignedAlloc(u8, .@"8", needed) catch return;
            }
        } else {
            dynamic_tess_buf = memory.persistent_allocator.alignedAlloc(u8, .@"8", needed) catch return;
        }
        if (builtin.target.cpu.arch == .wasm32) {
            base_offset = @intCast(@intFromPtr(dynamic_tess_buf.?.ptr));
        } else {
            base_offset = @intCast(memory_map.HEAP_BASE_OFFSET);
        }
    }

    const pos_offset: u32 = base_offset;
    const nrm_offset: u32 = pos_offset + @as(u32, @intCast(pos_bytes));
    const idx_offset: u32 = nrm_offset + @as(u32, @intCast(nrm_bytes));
    const face_offset: u32 = (idx_offset + @as(u32, @intCast(idx_bytes)) + 7) & ~@as(u32, 7);
    const actual_payload_len: usize = (@as(usize, face_offset) + face_bytes) - @as(usize, base_offset);

    const hdr_slice = memory_map.getMemorySlice(memory_map.TESS_BUFFER_OFFSET, memory_map.TESS_HEADER_SIZE);

    // Write 128-byte header at 0x0F0000
    std.mem.writeInt(u32, hdr_slice[0x00..0x04], @intCast(solid_h & 0xFFFFFFFF), .little);
    std.mem.writeInt(u32, hdr_slice[0x04..0x08], v_count, .little);
    std.mem.writeInt(u32, hdr_slice[0x08..0x0C], tri_count, .little);
    std.mem.writeInt(u32, hdr_slice[0x0C..0x10], pos_offset, .little);
    std.mem.writeInt(u32, hdr_slice[0x10..0x14], nrm_offset, .little);
    std.mem.writeInt(u32, hdr_slice[0x14..0x18], idx_offset, .little);
    std.mem.writeInt(u32, hdr_slice[0x18..0x1C], face_offset, .little);
    std.mem.writeInt(u32, hdr_slice[0x1C..0x20], @as(u32, @intCast((solid_h >> 32) & 0xFFFFFFFF)), .little);

    // Bounding box at 0x20 (6 * 8 = 48 bytes)
    const bbox = [_]f64{ min_x, min_y, min_z, max_x, max_y, max_z };
    for (bbox, 0..) |b, i| {
        std.mem.writeInt(u64, hdr_slice[0x20 + i * 8 ..][0..8], @bitCast(b), .little);
    }
    // Hybrid spillover telemetry at 0x50..0x58
    std.mem.writeInt(u32, hdr_slice[0x50..0x54], is_heap_spillover, .little);
    std.mem.writeInt(u32, hdr_slice[0x54..0x58], @intCast(@min(actual_payload_len, std.math.maxInt(u32))), .little);

    const payload_slice = if (is_heap_spillover != 0)
        dynamic_tess_buf.?[0..actual_payload_len]
    else
        memory_map.getMemorySlice(base_offset, actual_payload_len);

    // Write positions (f32)
    var p_cur: usize = 0;
    for (mesh.vertices.items) |v| {
        const x_f32: f32 = @floatCast(v.x);
        const y_f32: f32 = @floatCast(v.y);
        const z_f32: f32 = @floatCast(v.z);
        std.mem.writeInt(u32, payload_slice[p_cur..][0..4], @bitCast(x_f32), .little);
        std.mem.writeInt(u32, payload_slice[p_cur + 4 ..][0..4], @bitCast(y_f32), .little);
        std.mem.writeInt(u32, payload_slice[p_cur + 8 ..][0..4], @bitCast(z_f32), .little);
        p_cur += 12;
    }

    // Write normals (f32)
    var n_cur: usize = nrm_offset - base_offset;
    for (mesh.normals.items) |n| {
        const x_f32: f32 = @floatCast(n.x);
        const y_f32: f32 = @floatCast(n.y);
        const z_f32: f32 = @floatCast(n.z);
        std.mem.writeInt(u32, payload_slice[n_cur..][0..4], @bitCast(x_f32), .little);
        std.mem.writeInt(u32, payload_slice[n_cur + 4 ..][0..4], @bitCast(y_f32), .little);
        std.mem.writeInt(u32, payload_slice[n_cur + 8 ..][0..4], @bitCast(z_f32), .little);
        n_cur += 12;
    }

    // Write indices (u32)
    var i_cur: usize = idx_offset - base_offset;
    for (mesh.indices.items) |idx| {
        std.mem.writeInt(u32, payload_slice[i_cur..][0..4], idx, .little);
        i_cur += 4;
    }

    // Write face IDs (192-bit / 3 * u64 TopoId per triangle)
    var f_cur: usize = face_offset - base_offset;
    for (mesh.triangle_to_topo_id.items) |fid| {
        std.mem.writeInt(u64, payload_slice[f_cur..][0..8], fid.words[0], .little);
        std.mem.writeInt(u64, payload_slice[f_cur + 8 ..][0..8], fid.words[1], .little);
        std.mem.writeInt(u64, payload_slice[f_cur + 16 ..][0..8], fid.words[2], .little);
        f_cur += 24;
    }

    // Increment tess_generation_counter at 0x001C
    memory_map.incTessGenCounter();
}

fn hashStepVertexPos(p: Vec3d) u64 {
    const qx: i64 = @intFromFloat(@round(p.x * 1e5));
    const qy: i64 = @intFromFloat(@round(p.y * 1e5));
    const qz: i64 = @intFromFloat(@round(p.z * 1e5));
    var buf: [24]u8 = undefined;
    std.mem.writeInt(i64, buf[0..8], qx, .little);
    std.mem.writeInt(i64, buf[8..16], qy, .little);
    std.mem.writeInt(i64, buf[16..24], qz, .little);
    return std.hash.Wyhash.hash(0, &buf);
}

fn hashStepPlane(nrm: Vec3d, dist: f64) u64 {
    const qnx: i64 = @intFromFloat(@round(nrm.x * 1e5));
    const qny: i64 = @intFromFloat(@round(nrm.y * 1e5));
    const qnz: i64 = @intFromFloat(@round(nrm.z * 1e5));
    const qd: i64 = @intFromFloat(@round(dist * 1e4));
    var buf: [32]u8 = undefined;
    std.mem.writeInt(i64, buf[0..8], qnx, .little);
    std.mem.writeInt(i64, buf[8..16], qny, .little);
    std.mem.writeInt(i64, buf[16..24], qnz, .little);
    std.mem.writeInt(i64, buf[24..32], qd, .little);
    return std.hash.Wyhash.hash(0, &buf);
}

fn hashTopoId(tid: surface_brep.TopoId) u64 {
    var buf: [24]u8 = undefined;
    std.mem.writeInt(u64, buf[0..8], tid.words[0], .little);
    std.mem.writeInt(u64, buf[8..16], tid.words[1], .little);
    std.mem.writeInt(u64, buf[16..24], tid.words[2], .little);
    return std.hash.Wyhash.hash(0, &buf);
}

const StepCylGroup = struct {
    axis_orig: Vec3d,
    axis_dir: Vec3d,
    ref_dir: Vec3d,
    radius: f64,
    same_sense: bool,
    step_surf_id: usize = 0,
};

const StepConeGroup = struct {
    axis_orig: Vec3d,
    axis_dir: Vec3d,
    ref_dir: Vec3d,
    base_radius: f64,
    semi_angle: f64,
    same_sense: bool,
    step_surf_id: usize = 0,
};

const StepSphereGroup = struct {
    center: Vec3d,
    radius: f64,
    same_sense: bool,
    step_surf_id: usize = 0,
};

const StepTorusGroup = struct {
    axis_orig: Vec3d,
    axis_dir: Vec3d,
    ref_dir: Vec3d,
    major_radius: f64,
    minor_radius: f64,
    same_sense: bool,
    step_surf_id: usize = 0,
};

const CircleArcSpec = struct {
    center: Vec3d,
    radius: f64,
};

const StepFaceSurface = union(enum) {
    plane: struct {
        origin_vert: u32,
        nrm: Vec3d,
        ref_dir: Vec3d,
    },
    cylinder: struct {
        cyl_group_idx: usize,
        same_sense: bool,
    },
    cone: struct {
        cone_group_idx: usize,
        same_sense: bool,
    },
    sphere: struct {
        sphere_group_idx: usize,
        same_sense: bool,
    },
    torus: struct {
        torus_group_idx: usize,
        same_sense: bool,
    },
    bspline_quad: struct {
        w00: u32,
        w10: u32,
        w11: u32,
        w01: u32,
    },
};

const StepFaceDef = struct {
    outer_loop: []u32,
    hole_loops: [][]u32,
    surface: StepFaceSurface,
};

fn orthoBasis(axis: Vec3d) struct { e1: Vec3d, e2: Vec3d } {
    const arb = if (@abs(axis.z) < 0.9) Vec3d.init(0.0, 0.0, 1.0) else Vec3d.init(1.0, 0.0, 0.0);
    const e1 = arb.sub(axis.scale(arb.dot(axis))).normalize();
    const e2 = axis.cross(e1).normalize();
    return .{ .e1 = e1, .e2 = e2 };
}

fn solveLinearSystem(comptime N: usize, a_in: [N][N]f64, b_in: [N]f64) ?[N]f64 {
    var A = a_in;
    var b = b_in;
    for (0..N) |col| {
        var piv_row = col;
        var max_abs = @abs(A[col][col]);
        for ((col + 1)..N) |r| {
            const v = @abs(A[r][col]);
            if (v > max_abs) {
                max_abs = v;
                piv_row = r;
            }
        }
        if (max_abs < 1e-12 or !std.math.isFinite(max_abs)) return null;
        if (piv_row != col) {
            const tmp_row = A[col];
            A[col] = A[piv_row];
            A[piv_row] = tmp_row;
            const tmp_b = b[col];
            b[col] = b[piv_row];
            b[piv_row] = tmp_b;
        }
        const inv_piv = 1.0 / A[col][col];
        for ((col + 1)..N) |r| {
            const factor = A[r][col] * inv_piv;
            if (factor == 0.0) continue;
            A[r][col] = 0.0;
            for ((col + 1)..N) |c| {
                A[r][c] -= factor * A[col][c];
            }
            b[r] -= factor * b[col];
        }
    }
    var x: [N]f64 = undefined;
    var idx: usize = N;
    while (idx > 0) {
        idx -= 1;
        var sum = b[idx];
        for ((idx + 1)..N) |c| {
            sum -= A[idx][c] * x[c];
        }
        x[idx] = sum / A[idx][idx];
        if (!std.math.isFinite(x[idx])) return null;
    }
    return x;
}

fn jacobiSmallestEigenvector6(mat_in: [6][6]f64) ?struct { val: f64, vec: [6]f64 } {
    var A = mat_in;
    var V: [6][6]f64 = std.mem.zeroes([6][6]f64);
    for (0..6) |i| V[i][i] = 1.0;

    for (0..64) |_| {
        var max_off: f64 = 0.0;
        var p_idx: usize = 0;
        var q_idx: usize = 1;
        for (0..6) |i| {
            for ((i + 1)..6) |j| {
                const av = @abs(A[i][j]);
                if (av > max_off) {
                    max_off = av;
                    p_idx = i;
                    q_idx = j;
                }
            }
        }
        if (max_off < 1e-13) break;

        const app = A[p_idx][p_idx];
        const aqq = A[q_idx][q_idx];
        const apq = A[p_idx][q_idx];
        const tau = (aqq - app) / (2.0 * apq);
        const t = if (tau >= 0.0)
            1.0 / (tau + @sqrt(1.0 + tau * tau))
        else
            -1.0 / (-tau + @sqrt(1.0 + tau * tau));
        const c = 1.0 / @sqrt(1.0 + t * t);
        const s = t * c;

        A[p_idx][p_idx] = app - t * apq;
        A[q_idx][q_idx] = aqq + t * apq;
        A[p_idx][q_idx] = 0.0;
        A[q_idx][p_idx] = 0.0;

        for (0..6) |k| {
            if (k == p_idx or k == q_idx) continue;
            const akp = A[k][p_idx];
            const akq = A[k][q_idx];
            A[k][p_idx] = c * akp - s * akq;
            A[p_idx][k] = A[k][p_idx];
            A[k][q_idx] = s * akp + c * akq;
            A[q_idx][k] = A[k][q_idx];
        }
        for (0..6) |k| {
            const vkp = V[k][p_idx];
            const vkq = V[k][q_idx];
            V[k][p_idx] = c * vkp - s * vkq;
            V[k][q_idx] = s * vkp + c * vkq;
        }
    }

    var min_i: usize = 0;
    var min_v = A[0][0];
    var max_v = A[0][0];
    for (1..6) |i| {
        if (A[i][i] < min_v) {
            min_v = A[i][i];
            min_i = i;
        }
        if (A[i][i] > max_v) max_v = A[i][i];
    }
    if (!std.math.isFinite(min_v) or max_v <= 1e-12) return null;
    if (@abs(min_v) > 0.05 * max_v) return null;

    var ev: [6]f64 = undefined;
    for (0..6) |k| ev[k] = V[k][min_i];
    return .{ .val = min_v, .vec = ev };
}

fn fitRevolutionAxis(tris_slice: anytype, bucket: []const usize, welded_verts: []const Vec3d) ?struct { orig: Vec3d, dir: Vec3d } {
    if (bucket.len < 4) return null;
    var p_mean = Vec3d.zero();
    for (bucket) |ti| {
        const tv = tris_slice[ti].v;
        const cent = welded_verts[tv[0]].add(welded_verts[tv[1]]).add(welded_verts[tv[2]]).scale(1.0 / 3.0);
        p_mean = p_mean.add(cent);
    }
    p_mean = p_mean.scale(1.0 / @as(f64, @floatFromInt(bucket.len)));

    var p_scale: f64 = 0.0;
    for (bucket) |ti| {
        const tv = tris_slice[ti].v;
        const cent = welded_verts[tv[0]].add(welded_verts[tv[1]]).add(welded_verts[tv[2]]).scale(1.0 / 3.0);
        p_scale += cent.sub(p_mean).length();
    }
    p_scale = @max(1e-6, p_scale / @as(f64, @floatFromInt(bucket.len)));
    const inv_scale = 1.0 / p_scale;

    // Pottmann & Wallner Plücker line complex: (c x n) . a + n . q = 0 for all surface normals
    var M: [6][6]f64 = std.mem.zeroes([6][6]f64);
    for (bucket) |ti| {
        const tv = tris_slice[ti].v;
        const cent = welded_verts[tv[0]].add(welded_verts[tv[1]]).add(welded_verts[tv[2]]).scale(1.0 / 3.0).sub(p_mean).scale(inv_scale);
        const n = tris_slice[ti].nrm;
        const cxn = cent.cross(n);
        const vec6 = [6]f64{ cxn.x, cxn.y, cxn.z, n.x, n.y, n.z };
        for (0..6) |r| {
            for (0..6) |c| {
                M[r][c] += vec6[r] * vec6[c];
            }
        }
    }

    const eig = jacobiSmallestEigenvector6(M) orelse return null;
    const a_raw = Vec3d.init(eig.vec[0], eig.vec[1], eig.vec[2]);
    const a_len = a_raw.length();
    if (a_len < 1e-4) return null;

    const a_dir = a_raw.scale(1.0 / a_len);
    const q_vec = Vec3d.init(eig.vec[3] / a_len, eig.vec[4] / a_len, eig.vec[5] / a_len).scale(p_scale);
    const orig = p_mean.add(q_vec.cross(a_dir));
    return .{ .orig = orig, .dir = a_dir };
}

fn storeStepOutput(out_items: []const u8) u32 {
    const full_len = out_items.len;
    export_step_len = full_len;
    if (full_len <= STEP_MAX_SCRATCH_BYTES) {
        export_step_is_heap = false;
        const scratch = memory_map.getMemorySlice(STEP_EXPORT_OFFSET, full_len);
        @memcpy(scratch, out_items);
    } else {
        export_step_is_heap = true;
        // Also populate first 1 MiB at STEP_EXPORT_OFFSET so legacy header checks remain valid
        const prefix_s = memory_map.getMemorySlice(STEP_EXPORT_OFFSET, STEP_MAX_SCRATCH_BYTES);
        @memcpy(prefix_s, out_items[0..STEP_MAX_SCRATCH_BYTES]);

        const needed = full_len + 16;
        if (dynamic_step_buf) |existing| {
            if (existing.len < needed) {
                memory.persistent_allocator.free(existing);
                dynamic_step_buf = memory.persistent_allocator.alignedAlloc(u8, .@"8", needed) catch return 0;
            }
        } else {
            dynamic_step_buf = memory.persistent_allocator.alignedAlloc(u8, .@"8", needed) catch return 0;
        }
        @memcpy(dynamic_step_buf.?[0..full_len], out_items);
    }
    return @intCast(full_len);
}

/// Generates non-truncating, topologically welded ISO-10303-21 STEP AP214 format with:
/// - Coplanar face merging + inner hole bounds (`FACE_OUTER_BOUND` + `FACE_BOUND`)
/// - Analytic `CYLINDRICAL_SURFACE` + exact `CIRCLE` rim `EDGE_CURVE`s on cylindrical features & fillets
/// - Exact bilinear `B_SPLINE_SURFACE_WITH_KNOTS` merging on smooth curved/Dual-Contouring quads
/// - Tier-2 dynamic heap spillover (> 1 MiB) so large STEP models never truncate
pub fn solid_export_step(solid_h: u64, out_buf: *std.ArrayList(u8)) u32 {
    _ = getSolidMesh(solid_h);
    if (surface_brep.solid_brep_store.getPtr(solid_h)) |mut_mesh| {
        cleanMeshSlivers(mut_mesh);
    }
    const mesh = getSolidMesh(solid_h) orelse return 0;
    const alloc = memory.getAllocator();

    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const tmp = arena.allocator();

    out_buf.clearRetainingCapacity();

    out_buf.appendSlice(alloc,
        \\ISO-10303-21;
        \\HEADER;
        \\FILE_DESCRIPTION(('OpenCAD Pure-Math B-Rep Model'),'2;1');
        \\FILE_NAME('model.step','2026-11-03',('OpenCAD'),('DeepMind'),'OpenCAD Math Kernel','OpenCAD','');
        \\FILE_SCHEMA(('AUTOMOTIVE_DESIGN { 1 0 10303 214 1 1 1 1 }'));
        \\ENDSEC;
        \\DATA;
        \\#1 = APPLICATION_CONTEXT('core data for automotive mechanical design processes');
        \\#2 = APPLICATION_PROTOCOL_DEFINITION('international standard','automotive_design',2000,#1);
        \\#3 = PRODUCT_DEFINITION_CONTEXT('part definition',#1,'design');
        \\#4 = PRODUCT_CONTEXT('',#1,'mechanical');
        \\#5 = PRODUCT('OpenCAD_Part','OpenCAD_Part','',(#4));
        \\#6 = PRODUCT_DEFINITION_FORMATION('','',#5);
        \\#7 = PRODUCT_DEFINITION('design','',#6,#3);
        \\#8 = PRODUCT_DEFINITION_SHAPE('','',#7);
        \\#9 = MANIFOLD_SOLID_BREP('Solid_1',#11);
        \\#10 = ( GEOMETRIC_REPRESENTATION_CONTEXT(3) GLOBAL_UNCERTAINTY_ASSIGNED_CONTEXT((#12)) GLOBAL_UNIT_ASSIGNED_CONTEXT((#13,#14,#15)) REPRESENTATION_CONTEXT('Context #1','3D Context with UNIT and UNCERTAINTY') );
        \\#12 = UNCERTAINTY_MEASURE_WITH_UNIT(LENGTH_MEASURE(1.E-05),#13,'distance_accuracy_value','confusion accuracy');
        \\#13 = ( LENGTH_UNIT() NAMED_UNIT(*) SI_UNIT(.MILLI.,.METRE.) );
        \\#14 = ( NAMED_UNIT(*) PLANE_ANGLE_UNIT() SI_UNIT($,.RADIAN.) );
        \\#15 = ( NAMED_UNIT(*) SI_UNIT($,.STERADIAN.) SOLID_ANGLE_UNIT() );
        \\#16 = CARTESIAN_POINT('',(0.0,0.0,0.0));
        \\#17 = DIRECTION('',(0.0,0.0,1.0));
        \\#18 = DIRECTION('',(1.0,0.0,0.0));
        \\#19 = AXIS2_PLACEMENT_3D('',#16,#17,#18);
        \\#20 = ADVANCED_BREP_SHAPE_REPRESENTATION('OpenCAD_Rep',(#19,#9),#10);
        \\#21 = SHAPE_DEFINITION_REPRESENTATION(#8,#20);
        \\#22 = PRODUCT_RELATED_PRODUCT_CATEGORY('part',$,(#5));
        \\
    ) catch return 0;

    // 1. Weld coincident 3D vertices (1e-5 mm grid)
    const raw_v_count = mesh.vertices.items.len;
    if (raw_v_count == 0 or mesh.indices.items.len < 3) return 0;

    const raw_to_welded = tmp.alloc(u32, raw_v_count) catch return 0;
    var welded_verts: std.ArrayList(Vec3d) = .empty;
    var vert_map = std.AutoHashMap(u64, u32).init(tmp);

    for (mesh.vertices.items, 0..) |v, i| {
        const key = hashStepVertexPos(v);
        if (vert_map.get(key)) |w_idx| {
            raw_to_welded[i] = w_idx;
        } else {
            const w_idx: u32 = @intCast(welded_verts.items.len);
            welded_verts.append(tmp, v) catch return 0;
            vert_map.put(key, w_idx) catch return 0;
            raw_to_welded[i] = w_idx;
        }
    }

    // 2. Collect non-degenerate welded triangles
    const ValidTri = struct {
        v: [3]u32,
        nrm: Vec3d,
        tid: surface_brep.TopoId,
        tid_hash: u64,
        curv: surface_brep.FaceCurvature,
        is_planar: bool,
        cyl_group: ?usize = null,
        cone_group: ?usize = null,
        sphere_group: ?usize = null,
        torus_group: ?usize = null,
        consumed: bool = false,
    };

    const raw_tri_count = mesh.indices.items.len / 3;
    var tris: std.ArrayList(ValidTri) = .empty;
    tris.ensureTotalCapacity(tmp, raw_tri_count) catch return 0;

    for (0..raw_tri_count) |t| {
        const r0: usize = mesh.indices.items[t * 3 + 0];
        const r1: usize = mesh.indices.items[t * 3 + 1];
        const r2: usize = mesh.indices.items[t * 3 + 2];
        if (r0 >= raw_v_count or r1 >= raw_v_count or r2 >= raw_v_count) continue;

        const w0 = raw_to_welded[r0];
        const w1 = raw_to_welded[r1];
        const w2 = raw_to_welded[r2];
        if (w0 == w1 or w1 == w2 or w2 == w0) continue;

        const p0 = welded_verts.items[w0];
        const p1 = welded_verts.items[w1];
        const p2 = welded_verts.items[w2];
        const e01 = p1.sub(p0);
        const e12 = p2.sub(p1);
        const e20 = p0.sub(p2);
        if (e01.length() < 1e-9 or e12.length() < 1e-9 or e20.length() < 1e-9) continue;

        const cr = e01.cross(p2.sub(p0));
        if (cr.length() < 1e-12) continue;
        const nrm = cr.normalize();

        const tid = if (t < mesh.triangle_to_topo_id.items.len)
            mesh.triangle_to_topo_id.items[t]
        else
            surface_brep.makeTopoId(mesh.solid_id, surface_brep.SUBSHAPE_FACE, 1);
        const curv = mesh.getCurvature(t);

        // Parametric B-Rep solids store exact analytic curvatures in `triangle_curvatures` (while sharing vertex indices
        // between side walls and caps); implicit Dual Contouring meshes omit `triangle_curvatures` and encode smoothness
        // in per-vertex normals.
        const has_explicit_curv = (mesh.triangle_curvatures.items.len > 0);
        var v_nrm_flat = true;
        if (!has_explicit_curv and r0 < mesh.normals.items.len and r1 < mesh.normals.items.len and r2 < mesh.normals.items.len) {
            const vn0 = mesh.normals.items[r0];
            const vn1 = mesh.normals.items[r1];
            const vn2 = mesh.normals.items[r2];
            if (vn0.length() > 0.5 and vn1.length() > 0.5 and vn2.length() > 0.5) {
                if (vn0.dot(vn1) < 0.9995 or vn1.dot(vn2) < 0.9995 or vn2.dot(vn0) < 0.9995) {
                    v_nrm_flat = false;
                }
            }
        }
        const is_planar = (@abs(curv.k_max) < 1e-4 and @abs(curv.k_min) < 1e-4) and v_nrm_flat;

        tris.append(tmp, .{
            .v = .{ w0, w1, w2 },
            .nrm = nrm,
            .tid = tid,
            .tid_hash = hashTopoId(tid),
            .curv = curv,
            .is_planar = is_planar,
        }) catch return 0;
    }

    const n_tris = tris.items.len;
    if (n_tris == 0) return 0;

    // 3. Build undirected edge -> incident triangles adjacency
    const TriEdgeRef = struct {
        t0: usize,
        t1: usize = std.math.maxInt(usize),
        count: u8 = 1,
    };
    var tri_edge_map = std.AutoHashMap(u64, TriEdgeRef).init(tmp);
    for (tris.items, 0..) |tr, ti| {
        for (0..3) |ei| {
            const ek = surface_brep.makeEdgeKey(tr.v[ei], tr.v[(ei + 1) % 3]);
            if (tri_edge_map.getPtr(ek)) |ref| {
                if (ref.count == 1) ref.t1 = ti;
                ref.count +|= 1;
            } else {
                tri_edge_map.put(ek, .{ .t0 = ti }) catch return 0;
            }
        }
    }

    // 4. Identify curved tid_hash buckets & fit exact analytic CYLINDRICAL / SPHERICAL / CONICAL / TOROIDAL groups
    var smooth_curved_tid = std.AutoHashMap(u64, void).init(tmp);
    var it_em = tri_edge_map.iterator();
    while (it_em.next()) |entry| {
        const ref = entry.value_ptr.*;
        if (ref.count != 2) continue;
        const ta = tris.items[ref.t0];
        const tb = tris.items[ref.t1];
        if (ta.tid_hash != tb.tid_hash) continue;
        const ndot = ta.nrm.dot(tb.nrm);
        if (ndot > 0.5 and ndot < 0.9998) {
            smooth_curved_tid.put(ta.tid_hash, {}) catch return 0;
        }
    }

    var cyl_groups: std.ArrayList(StepCylGroup) = .empty;
    var sphere_groups: std.ArrayList(StepSphereGroup) = .empty;
    var cone_groups: std.ArrayList(StepConeGroup) = .empty;
    var torus_groups: std.ArrayList(StepTorusGroup) = .empty;

    var topo_buckets = std.AutoHashMap(u64, std.ArrayList(usize)).init(tmp);
    for (tris.items, 0..) |tr, ti| {
        if (tr.is_planar and !smooth_curved_tid.contains(tr.tid_hash)) continue;
        const gop = topo_buckets.getOrPut(tr.tid_hash) catch return 0;
        if (!gop.found_existing) gop.value_ptr.* = .empty;
        gop.value_ptr.append(tmp, ti) catch return 0;
    }

    var it_tb = topo_buckets.iterator();
    while (it_tb.next()) |entry| {
        const bucket = entry.value_ptr.items;
        if (bucket.len < 2) continue;

        // 4A. Try exact CYLINDRICAL_SURFACE fit (requires Gaussian curvature K ~ 0 when explicit curvatures exist)
        const tr0 = tris.items[bucket[0]];
        const kc0 = @max(@abs(tr0.curv.k_min), @abs(tr0.curv.k_max));
        var fitted_cyl = false;
        if (@abs(tr0.curv.k_gauss) <= 1e-3 * @max(1.0, kc0 * kc0)) cyl_blk: {
            const n0 = tr0.nrm;
            var best_cross = Vec3d.zero();
            var best_cross_len: f64 = 0.0;
            for (bucket[1..]) |ti| {
                const cr = n0.cross(tris.items[ti].nrm);
                const cl = cr.length();
                if (cl > best_cross_len) {
                    best_cross_len = cl;
                    best_cross = cr;
                }
            }
            if (best_cross_len < 0.05) break :cyl_blk;
            const axis_dir = best_cross.scale(1.0 / best_cross_len);

            for (bucket) |ti| {
                if (@abs(tris.items[ti].nrm.dot(axis_dir)) > 1e-3) break :cyl_blk;
            }

            const basis = orthoBasis(axis_dir);
            var uniq_verts = std.AutoHashMap(u32, void).init(tmp);
            var pts_2d: std.ArrayList([2]f64) = .empty;
            var z_sum: f64 = 0.0;
            for (bucket) |ti| {
                for (tris.items[ti].v) |wv| {
                    if (!uniq_verts.contains(wv)) {
                        uniq_verts.put(wv, {}) catch return 0;
                        const p = welded_verts.items[wv];
                        pts_2d.append(tmp, .{ p.dot(basis.e1), p.dot(basis.e2) }) catch return 0;
                        z_sum += p.dot(axis_dir);
                    }
                }
            }
            if (pts_2d.items.len < 3) break :cyl_blk;

            const q0 = pts_2d.items[0];
            var idx1: usize = 1;
            var max_d01: f64 = 0.0;
            for (pts_2d.items, 0..) |q, qi| {
                const d2 = (q[0] - q0[0]) * (q[0] - q0[0]) + (q[1] - q0[1]) * (q[1] - q0[1]);
                if (d2 > max_d01) {
                    max_d01 = d2;
                    idx1 = qi;
                }
            }
            const q1 = pts_2d.items[idx1];
            var idx2: usize = 0;
            var max_area2: f64 = 0.0;
            for (pts_2d.items, 0..) |q, qi| {
                const a2 = @abs((q1[0] - q0[0]) * (q[1] - q0[1]) - (q1[1] - q0[1]) * (q[0] - q0[0]));
                if (a2 > max_area2) {
                    max_area2 = a2;
                    idx2 = qi;
                }
            }
            if (max_area2 < 1e-8) break :cyl_blk;
            const q2 = pts_2d.items[idx2];

            const ax = q0[0];
            const ay = q0[1];
            const bx = q1[0];
            const by = q1[1];
            const cx = q2[0];
            const cy = q2[1];
            const denom_c = 2.0 * (ax * (by - cy) + bx * (cy - ay) + cx * (ay - by));
            if (@abs(denom_c) < 1e-10) break :cyl_blk;

            const a_sq = ax * ax + ay * ay;
            const b_sq = bx * bx + by * by;
            const c_sq = cx * cx + cy * cy;
            const cu = (a_sq * (by - cy) + b_sq * (cy - ay) + c_sq * (ay - by)) / denom_c;
            const cv = (a_sq * (cx - bx) + b_sq * (ax - cx) + c_sq * (bx - ax)) / denom_c;
            const rad = @sqrt((ax - cu) * (ax - cu) + (ay - cv) * (ay - cv));
            if (rad < 1e-4 or rad > 1e6 or !std.math.isFinite(rad)) break :cyl_blk;

            for (pts_2d.items) |q| {
                const r_i = @sqrt((q[0] - cu) * (q[0] - cu) + (q[1] - cv) * (q[1] - cv));
                if (@abs(r_i - rad) > config.runtime.step_cylinder_fit_tol_mm) break :cyl_blk;
            }

            const z_mean = z_sum / @as(f64, @floatFromInt(pts_2d.items.len));
            const axis_orig = basis.e1.scale(cu).add(basis.e2.scale(cv)).add(axis_dir.scale(z_mean));

            const p_cent = welded_verts.items[tr0.v[0]]
                .add(welded_verts.items[tr0.v[1]])
                .add(welded_verts.items[tr0.v[2]])
                .scale(1.0 / 3.0);
            const rel = p_cent.sub(axis_orig);
            const radial_out = rel.sub(axis_dir.scale(rel.dot(axis_dir)));
            const same_sense = (tr0.nrm.dot(radial_out) >= 0.0);

            const cg_idx = cyl_groups.items.len;
            cyl_groups.append(tmp, .{
                .axis_orig = axis_orig,
                .axis_dir = axis_dir,
                .ref_dir = basis.e1,
                .radius = rad,
                .same_sense = same_sense,
            }) catch return 0;

            for (bucket) |ti| {
                tris.items[ti].cyl_group = cg_idx;
                tris.items[ti].is_planar = false;
            }
            fitted_cyl = true;
        }
        if (fitted_cyl) continue;

        // Collect unique 3D vertices of this bucket for sphere/cone/torus fitting
        var uniq_v_map = std.AutoHashMap(u32, void).init(tmp);
        var uniq_pts: std.ArrayList(Vec3d) = .empty;
        for (bucket) |ti| {
            for (tris.items[ti].v) |wv| {
                if (!uniq_v_map.contains(wv)) {
                    uniq_v_map.put(wv, {}) catch return 0;
                    uniq_pts.append(tmp, welded_verts.items[wv]) catch return 0;
                }
            }
        }
        if (uniq_pts.items.len < 4) continue;

        // 4B. Try exact SPHERICAL_SURFACE fit (centered 4x4 algebraic sphere fit)
        var fitted_sphere = false;
        if (bucket.len >= 8 and uniq_pts.items.len >= 6) sph_blk: {
            var p_bar = Vec3d.zero();
            for (uniq_pts.items) |p| p_bar = p_bar.add(p);
            p_bar = p_bar.scale(1.0 / @as(f64, @floatFromInt(uniq_pts.items.len)));

            var A4: [4][4]f64 = std.mem.zeroes([4][4]f64);
            var b4: [4]f64 = std.mem.zeroes([4]f64);
            for (uniq_pts.items) |p_raw| {
                const p = p_raw.sub(p_bar);
                const r2 = p.normSq();
                const row = [4]f64{ 2.0 * p.x, 2.0 * p.y, 2.0 * p.z, 1.0 };
                for (0..4) |ri| {
                    b4[ri] += row[ri] * r2;
                    for (0..4) |ci| {
                        A4[ri][ci] += row[ri] * row[ci];
                    }
                }
            }
            const sol4 = solveLinearSystem(4, A4, b4) orelse break :sph_blk;
            const c_rel = Vec3d.init(sol4[0], sol4[1], sol4[2]);
            const rad_sq = c_rel.normSq() + sol4[3];
            if (rad_sq <= 1e-8 or !std.math.isFinite(rad_sq)) break :sph_blk;
            const rad = @sqrt(rad_sq);
            if (rad < 1e-4 or rad > 1e6) break :sph_blk;
            const center = p_bar.add(c_rel);

            // Check radial residual across every vertex
            for (uniq_pts.items) |p| {
                const err_r = @abs(p.sub(center).length() - rad);
                if (err_r > config.runtime.step_cylinder_fit_tol_mm) break :sph_blk;
            }

            // Ensure normals span 3D directions and match radial normal with consistent sign
            var min_c = Vec3d.init(1.0, 1.0, 1.0);
            var max_c = Vec3d.init(-1.0, -1.0, -1.0);
            var pos_cnt: usize = 0;
            var neg_cnt: usize = 0;
            for (bucket) |ti| {
                const tr = tris.items[ti];
                if (tr.nrm.x < min_c.x) min_c.x = tr.nrm.x;
                if (tr.nrm.y < min_c.y) min_c.y = tr.nrm.y;
                if (tr.nrm.z < min_c.z) min_c.z = tr.nrm.z;
                if (tr.nrm.x > max_c.x) max_c.x = tr.nrm.x;
                if (tr.nrm.y > max_c.y) max_c.y = tr.nrm.y;
                if (tr.nrm.z > max_c.z) max_c.z = tr.nrm.z;

                const p_cent = welded_verts.items[tr.v[0]]
                    .add(welded_verts.items[tr.v[1]])
                    .add(welded_verts.items[tr.v[2]])
                    .scale(1.0 / 3.0);
                const u_rad = p_cent.sub(center).normalize();
                const d_rad = tr.nrm.dot(u_rad);
                if (@abs(d_rad) < 0.85) break :sph_blk;
                if (d_rad >= 0.0) pos_cnt += 1 else neg_cnt += 1;
            }
            if (pos_cnt > 0 and neg_cnt > 0) break :sph_blk;
            if ((max_c.x - min_c.x) < 0.05 or (max_c.y - min_c.y) < 0.05 or (max_c.z - min_c.z) < 0.05) break :sph_blk;

            const sg_idx = sphere_groups.items.len;
            sphere_groups.append(tmp, .{
                .center = center,
                .radius = rad,
                .same_sense = (pos_cnt >= neg_cnt),
            }) catch return 0;

            for (bucket) |ti| {
                tris.items[ti].sphere_group = sg_idx;
                tris.items[ti].is_planar = false;
            }
            fitted_sphere = true;
        }
        if (fitted_sphere) continue;

        // Recover surface-of-revolution axis via Plücker linear complex for CONICAL / TOROIDAL fits
        const rev_axis = fitRevolutionAxis(tris.items, bucket, welded_verts.items) orelse continue;

        // 4C. Try exact CONICAL_SURFACE fit: r(z) = r0 + s * z along rev_axis
        var fitted_cone = false;
        if (bucket.len >= 4) cone_blk: {
            var dir = rev_axis.dir;
            var sum_z: f64 = 0.0;
            var sum_r: f64 = 0.0;
            var sum_zz: f64 = 0.0;
            var sum_zr: f64 = 0.0;
            const n_pts_f = @as(f64, @floatFromInt(uniq_pts.items.len));
            for (uniq_pts.items) |p| {
                const rel = p.sub(rev_axis.orig);
                const z = rel.dot(dir);
                const r = rel.sub(dir.scale(z)).length();
                sum_z += z;
                sum_r += r;
                sum_zz += z * z;
                sum_zr += z * r;
            }
            const denom = n_pts_f * sum_zz - sum_z * sum_z;
            if (@abs(denom) < 1e-10) break :cone_blk;
            var slope = (n_pts_f * sum_zr - sum_z * sum_r) / denom;
            var r0 = (sum_r - slope * sum_z) / n_pts_f;
            if (!std.math.isFinite(slope) or !std.math.isFinite(r0)) break :cone_blk;
            if (@abs(slope) <= 1e-3 or @abs(slope) >= 1e3) break :cone_blk;

            // STEP CONICAL_SURFACE requires axis_dir pointing toward INCREASING radius (slope > 0)
            if (slope < 0.0) {
                dir = dir.scale(-1.0);
                slope = -slope;
            }

            var z_min: f64 = 1e30;
            for (uniq_pts.items) |p| {
                const rel = p.sub(rev_axis.orig);
                const z = rel.dot(dir);
                if (z < z_min) z_min = z;
            }
            // Refit r0 with positive slope & canonical dir to eliminate sign ambiguity
            sum_z = 0.0;
            sum_r = 0.0;
            for (uniq_pts.items) |p| {
                const rel = p.sub(rev_axis.orig);
                const z = rel.dot(dir);
                const r = rel.sub(dir.scale(z)).length();
                sum_z += z;
                sum_r += r;
            }
            r0 = (sum_r - slope * sum_z) / n_pts_f;

            const base_r = @max(0.0, r0 + slope * z_min);
            const semi_angle = std.math.atan(slope);
            if (semi_angle <= 1e-4 or semi_angle >= 0.5 * std.math.pi - 1e-4) break :cone_blk;

            for (uniq_pts.items) |p| {
                const rel = p.sub(rev_axis.orig);
                const z = rel.dot(dir);
                const r = rel.sub(dir.scale(z)).length();
                const r_pred = base_r + slope * (z - z_min);
                if (@abs(r - r_pred) > config.runtime.step_cylinder_fit_tol_mm) break :cone_blk;
            }

            // Verify every triangle normal aligns consistently with analytic cone outward normal
            const cos_a = @cos(semi_angle);
            const sin_a = @sin(semi_angle);
            var pos_cnt: usize = 0;
            var neg_cnt: usize = 0;
            for (bucket) |ti| {
                const tr = tris.items[ti];
                const p_cent = welded_verts.items[tr.v[0]]
                    .add(welded_verts.items[tr.v[1]])
                    .add(welded_verts.items[tr.v[2]])
                    .scale(1.0 / 3.0);
                const rel = p_cent.sub(rev_axis.orig);
                const z = rel.dot(dir);
                const r_vec = rel.sub(dir.scale(z));
                if (r_vec.length() < 1e-7) continue;
                const u_rad = r_vec.normalize();
                const cone_n = u_rad.scale(cos_a).sub(dir.scale(sin_a));
                const d_c = tr.nrm.dot(cone_n);
                if (@abs(d_c) < 0.85) break :cone_blk;
                if (d_c >= 0.0) pos_cnt += 1 else neg_cnt += 1;
            }
            if ((pos_cnt == 0 and neg_cnt == 0) or (pos_cnt > 0 and neg_cnt > 0)) break :cone_blk;

            const basis = orthoBasis(dir);
            const cg_idx = cone_groups.items.len;
            cone_groups.append(tmp, .{
                .axis_orig = rev_axis.orig.add(dir.scale(z_min)),
                .axis_dir = dir,
                .ref_dir = basis.e1,
                .base_radius = base_r,
                .semi_angle = semi_angle,
                .same_sense = (pos_cnt >= neg_cnt),
            }) catch return 0;

            for (bucket) |ti| {
                tris.items[ti].cone_group = cg_idx;
                tris.items[ti].is_planar = false;
            }
            fitted_cone = true;
        }
        if (fitted_cone) continue;

        // 4D. Try exact TOROIDAL_SURFACE fit: (rho - R)^2 + (z - zc)^2 = r^2
        if (bucket.len >= 12 and uniq_pts.items.len >= 9) tor_blk: {
            const dir = rev_axis.dir;
            var A3: [3][3]f64 = std.mem.zeroes([3][3]f64);
            var b3: [3]f64 = std.mem.zeroes([3]f64);
            var min_rho: f64 = 1e30;
            var max_rho: f64 = -1e30;
            var min_z: f64 = 1e30;
            var max_z: f64 = -1e30;

            for (uniq_pts.items) |p| {
                const rel = p.sub(rev_axis.orig);
                const z = rel.dot(dir);
                const rho = rel.sub(dir.scale(z)).length();
                if (rho < min_rho) min_rho = rho;
                if (rho > max_rho) max_rho = rho;
                if (z < min_z) min_z = z;
                if (z > max_z) max_z = z;
                const rhs = rho * rho + z * z;
                const row = [3]f64{ 2.0 * rho, 2.0 * z, 1.0 };
                for (0..3) |ri| {
                    b3[ri] += row[ri] * rhs;
                    for (0..3) |ci| {
                        A3[ri][ci] += row[ri] * row[ci];
                    }
                }
            }
            const sol3 = solveLinearSystem(3, A3, b3) orelse break :tor_blk;
            const maj_r = sol3[0];
            const zc = sol3[1];
            const min_r_sq = maj_r * maj_r + zc * zc + sol3[2];
            if (min_r_sq <= 1e-8 or !std.math.isFinite(min_r_sq)) break :tor_blk;
            const min_r = @sqrt(min_r_sq);
            if (maj_r <= min_r + 1e-3 or min_r < 1e-4 or maj_r > 1e6) break :tor_blk;
            if ((max_rho - min_rho) < 0.1 * min_r or (max_z - min_z) < 0.1 * min_r) break :tor_blk;

            const axis_orig = rev_axis.orig.add(dir.scale(zc));
            for (uniq_pts.items) |p| {
                const rel = p.sub(axis_orig);
                const z = rel.dot(dir);
                const rho = rel.sub(dir.scale(z)).length();
                const tube_d = @sqrt((rho - maj_r) * (rho - maj_r) + z * z);
                if (@abs(tube_d - min_r) > config.runtime.step_cylinder_fit_tol_mm) break :tor_blk;
            }

            var pos_cnt: usize = 0;
            var neg_cnt: usize = 0;
            for (bucket) |ti| {
                const tr = tris.items[ti];
                const p_cent = welded_verts.items[tr.v[0]]
                    .add(welded_verts.items[tr.v[1]])
                    .add(welded_verts.items[tr.v[2]])
                    .scale(1.0 / 3.0);
                const rel = p_cent.sub(axis_orig);
                const z = rel.dot(dir);
                const r_vec = rel.sub(dir.scale(z));
                if (r_vec.length() < 1e-7) continue;
                const spine_pt = axis_orig.add(r_vec.normalize().scale(maj_r));
                const tube_n = p_cent.sub(spine_pt).normalize();
                const d_t = tr.nrm.dot(tube_n);
                if (@abs(d_t) < 0.85) break :tor_blk;
                if (d_t >= 0.0) pos_cnt += 1 else neg_cnt += 1;
            }
            if ((pos_cnt == 0 and neg_cnt == 0) or (pos_cnt > 0 and neg_cnt > 0)) break :tor_blk;

            const basis = orthoBasis(dir);
            const tg_idx = torus_groups.items.len;
            torus_groups.append(tmp, .{
                .axis_orig = axis_orig,
                .axis_dir = dir,
                .ref_dir = basis.e1,
                .major_radius = maj_r,
                .minor_radius = min_r,
                .same_sense = (pos_cnt >= neg_cnt),
            }) catch return 0;

            for (bucket) |ti| {
                tris.items[ti].torus_group = tg_idx;
                tris.items[ti].is_planar = false;
            }
        }
    }

    // 5. Identify exact analytic CIRCLE edges on CylGroups, ConeGroups, SphereGroups, and TorusGroups
    var circle_edges = std.AutoHashMap(u64, CircleArcSpec).init(tmp);
    if (cyl_groups.items.len > 0 or cone_groups.items.len > 0 or sphere_groups.items.len > 0 or torus_groups.items.len > 0) {
        var it_ce = tri_edge_map.iterator();
        while (it_ce.next()) |entry| {
            const ek = entry.key_ptr.*;
            const ref = entry.value_ptr.*;
            if (ref.count != 2) continue;

            const ta = tris.items[ref.t0];
            const tb = tris.items[ref.t1];
            const u_min: u32 = @intCast(ek >> 32);
            const u_max: u32 = @intCast(ek & 0xFFFFFFFF);
            const pa = welded_verts.items[u_min];
            const pb = welded_verts.items[u_max];

            // 5A. Cylinder circumferential edges
            var cg_opt: ?usize = null;
            if (ta.cyl_group != null and tb.is_planar) {
                const cg = cyl_groups.items[ta.cyl_group.?];
                if (@abs(tb.nrm.dot(cg.axis_dir)) >= 0.99999) cg_opt = ta.cyl_group;
            } else if (tb.cyl_group != null and ta.is_planar) {
                const cg = cyl_groups.items[tb.cyl_group.?];
                if (@abs(ta.nrm.dot(cg.axis_dir)) >= 0.99999) cg_opt = tb.cyl_group;
            } else if (ta.cyl_group != null and tb.cyl_group != null and ta.cyl_group.? == tb.cyl_group.?) {
                cg_opt = ta.cyl_group;
            }
            if (cg_opt) |cg_idx| {
                const cg = cyl_groups.items[cg_idx];
                if (@abs(pb.sub(pa).dot(cg.axis_dir)) <= 1e-4) {
                    const z_arc = 0.5 * (pa.dot(cg.axis_dir) + pb.dot(cg.axis_dir));
                    const center = cg.axis_orig.add(cg.axis_dir.scale(z_arc - cg.axis_orig.dot(cg.axis_dir)));
                    const r1 = pa.sub(center);
                    const r2 = pb.sub(center);
                    const sin_ang = r1.cross(r2).length() / (cg.radius * cg.radius);
                    if (sin_ang > 1e-5) {
                        circle_edges.put(ek, .{ .center = center, .radius = cg.radius }) catch return 0;
                        continue;
                    }
                }
            }

            // 5B. Cone circumferential constant-z rim/station circles
            var cone_opt: ?usize = null;
            if (ta.cone_group != null and tb.is_planar) {
                const cn = cone_groups.items[ta.cone_group.?];
                if (@abs(tb.nrm.dot(cn.axis_dir)) >= 0.99999) cone_opt = ta.cone_group;
            } else if (tb.cone_group != null and ta.is_planar) {
                const cn = cone_groups.items[tb.cone_group.?];
                if (@abs(ta.nrm.dot(cn.axis_dir)) >= 0.99999) cone_opt = tb.cone_group;
            } else if (ta.cone_group != null and tb.cone_group != null and ta.cone_group.? == tb.cone_group.?) {
                cone_opt = ta.cone_group;
            }
            if (cone_opt) |cn_idx| {
                const cn = cone_groups.items[cn_idx];
                if (@abs(pb.sub(pa).dot(cn.axis_dir)) <= 1e-4) {
                    const za = pa.sub(cn.axis_orig).dot(cn.axis_dir);
                    const zb = pb.sub(cn.axis_orig).dot(cn.axis_dir);
                    const z_arc = 0.5 * (za + zb);
                    const center = cn.axis_orig.add(cn.axis_dir.scale(z_arc));
                    const rad = cn.base_radius + z_arc * std.math.tan(cn.semi_angle);
                    if (rad > 1e-4) {
                        const r1 = pa.sub(center);
                        const r2 = pb.sub(center);
                        const sin_ang = r1.cross(r2).length() / (rad * rad);
                        if (sin_ang > 1e-5) {
                            circle_edges.put(ek, .{ .center = center, .radius = rad }) catch return 0;
                            continue;
                        }
                    }
                }
            }

            // 5C. Sphere small circles (cap border) and great circles (interior sphere edges)
            if (ta.sphere_group != null and tb.is_planar) {
                const sg = sphere_groups.items[ta.sphere_group.?];
                const d_pl = pb.sub(pa).dot(tb.nrm);
                if (@abs(d_pl) <= 1e-4) {
                    const signed_h = pa.sub(sg.center).dot(tb.nrm);
                    const r2 = sg.radius * sg.radius - signed_h * signed_h;
                    if (r2 > 1e-8) {
                        const rad = @sqrt(r2);
                        const center = sg.center.add(tb.nrm.scale(signed_h));
                        const sin_ang = pa.sub(center).cross(pb.sub(center)).length() / (rad * rad);
                        if (sin_ang > 1e-5) {
                            circle_edges.put(ek, .{ .center = center, .radius = rad }) catch return 0;
                            continue;
                        }
                    }
                }
            } else if (tb.sphere_group != null and ta.is_planar) {
                const sg = sphere_groups.items[tb.sphere_group.?];
                const d_pl = pb.sub(pa).dot(ta.nrm);
                if (@abs(d_pl) <= 1e-4) {
                    const signed_h = pa.sub(sg.center).dot(ta.nrm);
                    const r2 = sg.radius * sg.radius - signed_h * signed_h;
                    if (r2 > 1e-8) {
                        const rad = @sqrt(r2);
                        const center = sg.center.add(ta.nrm.scale(signed_h));
                        const sin_ang = pa.sub(center).cross(pb.sub(center)).length() / (rad * rad);
                        if (sin_ang > 1e-5) {
                            circle_edges.put(ek, .{ .center = center, .radius = rad }) catch return 0;
                            continue;
                        }
                    }
                }
            } else if (ta.sphere_group != null and tb.sphere_group != null and ta.sphere_group.? == tb.sphere_group.?) {
                const sg = sphere_groups.items[ta.sphere_group.?];
                const r1 = pa.sub(sg.center);
                const r2 = pb.sub(sg.center);
                const sin_ang = r1.cross(r2).length() / (sg.radius * sg.radius);
                if (sin_ang > 1e-5) {
                    circle_edges.put(ek, .{ .center = sg.center, .radius = sg.radius }) catch return 0;
                    continue;
                }
            }

            // 5D. Torus toroidal (constant-z parallel) and poloidal (constant-azimuth meridian) circles
            if (ta.torus_group != null and tb.torus_group != null and ta.torus_group.? == tb.torus_group.?) {
                const tg = torus_groups.items[ta.torus_group.?];
                const rel_a = pa.sub(tg.axis_orig);
                const rel_b = pb.sub(tg.axis_orig);
                const za = rel_a.dot(tg.axis_dir);
                const zb = rel_b.dot(tg.axis_dir);
                const ra_vec = rel_a.sub(tg.axis_dir.scale(za));
                const rb_vec = rel_b.sub(tg.axis_dir.scale(zb));
                const rho_a = ra_vec.length();
                const rho_b = rb_vec.length();

                if (@abs(zb - za) <= 1e-4 and @abs(rho_b - rho_a) <= 1e-4 and rho_a > 1e-4) {
                    // Toroidal constant-z circle
                    const z_mid = 0.5 * (za + zb);
                    const rho_mid = 0.5 * (rho_a + rho_b);
                    const center = tg.axis_orig.add(tg.axis_dir.scale(z_mid));
                    const sin_ang = pa.sub(center).cross(pb.sub(center)).length() / (rho_mid * rho_mid);
                    if (sin_ang > 1e-5) {
                        circle_edges.put(ek, .{ .center = center, .radius = rho_mid }) catch return 0;
                        continue;
                    }
                } else if (rho_a > 1e-4 and rho_b > 1e-4) {
                    const ua = ra_vec.scale(1.0 / rho_a);
                    const ub = rb_vec.scale(1.0 / rho_b);
                    if (ua.cross(ub).length() <= 1e-3 and ua.dot(ub) > 0.0) {
                        // Poloidal constant-azimuth circle centered on major spine
                        const u_az = ua.add(ub).normalize();
                        const spine_c = tg.axis_orig.add(u_az.scale(tg.major_radius));
                        const sin_ang = pa.sub(spine_c).cross(pb.sub(spine_c)).length() / (tg.minor_radius * tg.minor_radius);
                        if (sin_ang > 1e-5) {
                            circle_edges.put(ek, .{ .center = spine_c, .radius = tg.minor_radius }) catch return 0;
                            continue;
                        }
                    }
                }
            }
        }
    }

    // 6. Build merged StepFaceDefs
    var step_faces: std.ArrayList(StepFaceDef) = .empty;

    // 6A. Merge connected coplanar planar triangle patches into polygonal ADVANCED_FACEs (with inner hole bounds!)
    var bfs_queue: std.ArrayList(usize) = .empty;
    var patch_tris: std.ArrayList(usize) = .empty;

    for (0..n_tris) |seed_t| {
        if (tris.items[seed_t].consumed or !tris.items[seed_t].is_planar) continue;

        bfs_queue.clearRetainingCapacity();
        patch_tris.clearRetainingCapacity();

        const seed_nrm = tris.items[seed_t].nrm;
        const seed_p0 = welded_verts.items[tris.items[seed_t].v[0]];
        tris.items[seed_t].consumed = true;
        bfs_queue.append(tmp, seed_t) catch return 0;
        patch_tris.append(tmp, seed_t) catch return 0;

        var q_head: usize = 0;
        while (q_head < bfs_queue.items.len) : (q_head += 1) {
            const cur_t = bfs_queue.items[q_head];
            const cv = tris.items[cur_t].v;
            for (0..3) |ei| {
                const ek = surface_brep.makeEdgeKey(cv[ei], cv[(ei + 1) % 3]);
                if (tri_edge_map.get(ek)) |ref| {
                    if (ref.count != 2) continue;
                    const nb_t = if (ref.t0 == cur_t) ref.t1 else ref.t0;
                    if (nb_t >= n_tris or tris.items[nb_t].consumed or !tris.items[nb_t].is_planar) continue;

                    const nb = tris.items[nb_t];
                    if (nb.nrm.dot(seed_nrm) < config.runtime.step_planar_normal_dot_tol) continue;
                    if (@abs(seed_nrm.dot(welded_verts.items[nb.v[0]].sub(seed_p0))) > config.runtime.step_coplanar_dist_tol_mm) continue;

                    tris.items[nb_t].consumed = true;
                    bfs_queue.append(tmp, nb_t) catch return 0;
                    patch_tris.append(tmp, nb_t) catch return 0;
                }
            }
        }

        // Single triangle fast path
        if (patch_tris.items.len == 1) {
            const tr = tris.items[seed_t];
            const loop = tmp.dupe(u32, &tr.v) catch return 0;
            const ref_d = welded_verts.items[tr.v[1]].sub(welded_verts.items[tr.v[0]]).normalize();
            step_faces.append(tmp, .{
                .outer_loop = loop,
                .hole_loops = &[_][]u32{},
                .surface = .{ .plane = .{ .origin_vert = tr.v[0], .nrm = tr.nrm, .ref_dir = ref_d } },
            }) catch return 0;
            continue;
        }

        // Multi-triangle coplanar patch: cancel interior opposite half-edges (u -> v) & (v -> u)
        var dir_edges = std.AutoHashMap(u64, void).init(tmp);
        for (patch_tris.items) |pti| {
            const tv = tris.items[pti].v;
            for (0..3) |ei| {
                const a = tv[ei];
                const b = tv[(ei + 1) % 3];
                const rev_key = (@as(u64, b) << 32) | @as(u64, a);
                if (dir_edges.remove(rev_key)) {
                    // Cancelled interior shared diagonal!
                } else {
                    const fwd_key = (@as(u64, a) << 32) | @as(u64, b);
                    dir_edges.put(fwd_key, {}) catch return 0;
                }
            }
        }

        // Verify simple disjoint boundary cycles (every boundary vertex has out_degree == 1 and in_degree == 1)
        var next_v_map = std.AutoHashMap(u32, u32).init(tmp);
        var in_deg_map = std.AutoHashMap(u32, u8).init(tmp);
        var manifold_loops = (dir_edges.count() >= 3);

        var it_de = dir_edges.keyIterator();
        while (it_de.next()) |dk_ptr| {
            const dk = dk_ptr.*;
            const a: u32 = @intCast(dk >> 32);
            const b: u32 = @intCast(dk & 0xFFFFFFFF);
            if (next_v_map.contains(a)) {
                manifold_loops = false;
                break;
            }
            next_v_map.put(a, b) catch return 0;
            const prev_in = in_deg_map.get(b) orelse 0;
            if (prev_in >= 1) {
                manifold_loops = false;
                break;
            }
            in_deg_map.put(b, prev_in + 1) catch return 0;
        }

        var outer_loop_opt: ?[]u32 = null;
        var hole_loops_list: std.ArrayList([]u32) = .empty;

        if (manifold_loops) {
            var visited_v = std.AutoHashMap(u32, void).init(tmp);
            var it_nv = next_v_map.keyIterator();
            while (it_nv.next()) |start_ptr| {
                const start_v = start_ptr.*;
                if (visited_v.contains(start_v)) continue;

                var cycle: std.ArrayList(u32) = .empty;
                var cur = start_v;
                var guard: usize = 0;
                const max_g = next_v_map.count() + 2;
                while (guard < max_g) : (guard += 1) {
                    visited_v.put(cur, {}) catch return 0;
                    cycle.append(tmp, cur) catch return 0;
                    const nxt = next_v_map.get(cur) orelse {
                        manifold_loops = false;
                        break;
                    };
                    if (nxt == start_v) break;
                    if (visited_v.contains(nxt)) {
                        manifold_loops = false;
                        break;
                    }
                    cur = nxt;
                }
                if (!manifold_loops or cycle.items.len < 3) {
                    manifold_loops = false;
                    break;
                }

                // Signed 2D area with respect to seed_nrm
                var area_vec = Vec3d.zero();
                const ref_p = welded_verts.items[cycle.items[0]];
                for (0..cycle.items.len) |ci| {
                    const pa = welded_verts.items[cycle.items[ci]].sub(ref_p);
                    const pb = welded_verts.items[cycle.items[(ci + 1) % cycle.items.len]].sub(ref_p);
                    area_vec = area_vec.add(pa.cross(pb));
                }
                const signed_area2 = area_vec.dot(seed_nrm);

                if (signed_area2 > 1e-9) {
                    if (outer_loop_opt != null) {
                        // Multiple disjoint outer islands in one flood-fill should not happen, fallback if so
                        manifold_loops = false;
                        break;
                    }
                    outer_loop_opt = cycle.toOwnedSlice(tmp) catch return 0;
                } else if (signed_area2 < -1e-9) {
                    hole_loops_list.append(tmp, cycle.toOwnedSlice(tmp) catch return 0) catch return 0;
                } else {
                    manifold_loops = false;
                    break;
                }
            }
        }

        if (manifold_loops and outer_loop_opt != null) {
            const ol = outer_loop_opt.?;
            const ref_d = welded_verts.items[ol[1]].sub(welded_verts.items[ol[0]]).normalize();
            step_faces.append(tmp, .{
                .outer_loop = ol,
                .hole_loops = hole_loops_list.toOwnedSlice(tmp) catch return 0,
                .surface = .{ .plane = .{ .origin_vert = ol[0], .nrm = seed_nrm, .ref_dir = ref_d } },
            }) catch return 0;
        } else {
            // Safe fallback: emit individual triangles of patch
            for (patch_tris.items) |pti| {
                const tr = tris.items[pti];
                const loop = tmp.dupe(u32, &tr.v) catch return 0;
                const ref_d = welded_verts.items[tr.v[1]].sub(welded_verts.items[tr.v[0]]).normalize();
                step_faces.append(tmp, .{
                    .outer_loop = loop,
                    .hole_loops = &[_][]u32{},
                    .surface = .{ .plane = .{ .origin_vert = tr.v[0], .nrm = tr.nrm, .ref_dir = ref_d } },
                }) catch return 0;
            }
        }
    }

    // 6B. Pair cylindrical triangles into exact axial quads on CYLINDRICAL_SURFACE
    for (0..n_tris) |ti| {
        if (tris.items[ti].consumed) continue;
        const cg_idx = tris.items[ti].cyl_group orelse continue;
        const cg = cyl_groups.items[cg_idx];
        const tv = tris.items[ti].v;

        // Look for an oblique shared diagonal edge inside the same CylGroup
        for (0..3) |ei| {
            const u = tv[ei];
            const v = tv[(ei + 1) % 3];
            const opp0 = tv[(ei + 2) % 3];
            const duv = welded_verts.items[v].sub(welded_verts.items[u]);
            const axial_comp = @abs(duv.dot(cg.axis_dir));
            const perp_comp = duv.cross(cg.axis_dir).length();
            // Diagonal edge has both non-zero axial and non-zero circumferential components
            if (axial_comp < 1e-4 or perp_comp < 1e-4) continue;

            const ek = surface_brep.makeEdgeKey(u, v);
            const ref = tri_edge_map.get(ek) orelse continue;
            if (ref.count != 2) continue;
            const nb_t = if (ref.t0 == ti) ref.t1 else ref.t0;
            if (nb_t >= n_tris or tris.items[nb_t].consumed) continue;
            if (tris.items[nb_t].cyl_group != cg_idx) continue;

            const nv = tris.items[nb_t].v;
            // Find opposite vertex opp1 in nb_t where edge is (v -> u)
            var opp1_opt: ?u32 = null;
            for (0..3) |nei| {
                if (nv[nei] == v and nv[(nei + 1) % 3] == u) {
                    opp1_opt = nv[(nei + 2) % 3];
                    break;
                }
            }
            const opp1 = opp1_opt orelse continue;
            if (opp1 == opp0) continue;

            // Quad loop (opp0 -> u -> opp1 -> v) replaces (u, v, opp0) + (v, u, opp1)
            const quad = [4]u32{ opp0, u, opp1, v };
            var valid_cyl_quad = true;
            for (0..4) |qi| {
                const qa = quad[qi];
                const qb = quad[(qi + 1) % 4];
                const q_ek = surface_brep.makeEdgeKey(qa, qb);
                const d_edge = welded_verts.items[qb].sub(welded_verts.items[qa]);
                const is_axial_line = (d_edge.cross(cg.axis_dir).length() <= 1e-3);
                const is_circ_arc = circle_edges.contains(q_ek);
                if (!is_axial_line and !is_circ_arc) {
                    valid_cyl_quad = false;
                    break;
                }
            }

            if (valid_cyl_quad) {
                tris.items[ti].consumed = true;
                tris.items[nb_t].consumed = true;
                const loop = tmp.dupe(u32, &quad) catch return 0;
                step_faces.append(tmp, .{
                    .outer_loop = loop,
                    .hole_loops = &[_][]u32{},
                    .surface = .{ .cylinder = .{ .cyl_group_idx = cg_idx, .same_sense = cg.same_sense } },
                }) catch return 0;
                break;
            }
        }
    }

    // 6B-Cone. Pair conical frustum triangles into quads (2 CIRCLE + 2 generator LINEs), or apex cone triangles
    for (0..n_tris) |ti| {
        if (tris.items[ti].consumed) continue;
        const cn_idx = tris.items[ti].cone_group orelse continue;
        const cn = cone_groups.items[cn_idx];
        const tv = tris.items[ti].v;

        const isConeGenEdge = struct {
            fn ok(c_grp: StepConeGroup, p_a: Vec3d, p_b: Vec3d) bool {
                const ra = p_a.sub(c_grp.axis_orig);
                const rb = p_b.sub(c_grp.axis_orig);
                const va = ra.sub(c_grp.axis_dir.scale(ra.dot(c_grp.axis_dir)));
                const vb = rb.sub(c_grp.axis_dir.scale(rb.dot(c_grp.axis_dir)));
                const la = va.length();
                const lb = vb.length();
                if (la < 1e-5 or lb < 1e-5) return true; // connects to apex on cone axis
                const sin_az = va.cross(vb).length() / (la * lb);
                return sin_az <= 1e-3 and va.dot(vb) > 0.0;
            }
        }.ok;

        var paired = false;
        for (0..3) |ei| {
            const u = tv[ei];
            const v = tv[(ei + 1) % 3];
            const opp0 = tv[(ei + 2) % 3];
            const ek = surface_brep.makeEdgeKey(u, v);
            if (circle_edges.contains(ek)) continue;

            const pa_d = welded_verts.items[u];
            const pb_d = welded_verts.items[v];
            if (@abs(pb_d.sub(pa_d).dot(cn.axis_dir)) < 1e-4) continue;
            if (isConeGenEdge(cn, pa_d, pb_d)) continue; // diagonal must NOT be a generator edge

            const ref = tri_edge_map.get(ek) orelse continue;
            if (ref.count != 2) continue;
            const nb_t = if (ref.t0 == ti) ref.t1 else ref.t0;
            if (nb_t >= n_tris or tris.items[nb_t].consumed) continue;
            if (tris.items[nb_t].cone_group != cn_idx) continue;

            const nv = tris.items[nb_t].v;
            var opp1_opt: ?u32 = null;
            for (0..3) |nei| {
                if (nv[nei] == v and nv[(nei + 1) % 3] == u) {
                    opp1_opt = nv[(nei + 2) % 3];
                    break;
                }
            }
            const opp1 = opp1_opt orelse continue;
            if (opp1 == opp0) continue;

            const quad = [4]u32{ opp0, u, opp1, v };
            var valid_quad = true;
            for (0..4) |qi| {
                const qa = quad[qi];
                const qb = quad[(qi + 1) % 4];
                const q_ek = surface_brep.makeEdgeKey(qa, qb);
                if (!circle_edges.contains(q_ek) and !isConeGenEdge(cn, welded_verts.items[qa], welded_verts.items[qb])) {
                    valid_quad = false;
                    break;
                }
            }
            if (valid_quad) {
                tris.items[ti].consumed = true;
                tris.items[nb_t].consumed = true;
                const loop = tmp.dupe(u32, &quad) catch return 0;
                step_faces.append(tmp, .{
                    .outer_loop = loop,
                    .hole_loops = &[_][]u32{},
                    .surface = .{ .cone = .{ .cone_group_idx = cn_idx, .same_sense = cn.same_sense } },
                }) catch return 0;
                paired = true;
                break;
            }
        }
        if (!paired) {
            // Check if all 3 edges of apex triangle are exact CIRCLE or generator LINE edges
            var valid_tri = true;
            var circ_cnt: usize = 0;
            for (0..3) |ei| {
                const qa = tv[ei];
                const qb = tv[(ei + 1) % 3];
                const q_ek = surface_brep.makeEdgeKey(qa, qb);
                if (circle_edges.contains(q_ek)) {
                    circ_cnt += 1;
                } else if (!isConeGenEdge(cn, welded_verts.items[qa], welded_verts.items[qb])) {
                    valid_tri = false;
                    break;
                }
            }
            if (valid_tri and circ_cnt == 1) {
                tris.items[ti].consumed = true;
                const loop = tmp.dupe(u32, &tv) catch return 0;
                step_faces.append(tmp, .{
                    .outer_loop = loop,
                    .hole_loops = &[_][]u32{},
                    .surface = .{ .cone = .{ .cone_group_idx = cn_idx, .same_sense = cn.same_sense } },
                }) catch return 0;
            }
        }
    }

    // 6B-Sphere. Pair spherical quads or emit spherical triangles when all boundary edges are verified CIRCLE arcs
    for (0..n_tris) |ti| {
        if (tris.items[ti].consumed) continue;
        const sg_idx = tris.items[ti].sphere_group orelse continue;
        const sg = sphere_groups.items[sg_idx];
        const tv = tris.items[ti].v;

        var paired = false;
        for (0..3) |ei| {
            const u = tv[ei];
            const v = tv[(ei + 1) % 3];
            const opp0 = tv[(ei + 2) % 3];
            const ek = surface_brep.makeEdgeKey(u, v);
            const ref = tri_edge_map.get(ek) orelse continue;
            if (ref.count != 2) continue;
            const nb_t = if (ref.t0 == ti) ref.t1 else ref.t0;
            if (nb_t >= n_tris or tris.items[nb_t].consumed) continue;
            if (tris.items[nb_t].sphere_group != sg_idx) continue;

            const nv = tris.items[nb_t].v;
            var opp1_opt: ?u32 = null;
            for (0..3) |nei| {
                if (nv[nei] == v and nv[(nei + 1) % 3] == u) {
                    opp1_opt = nv[(nei + 2) % 3];
                    break;
                }
            }
            const opp1 = opp1_opt orelse continue;
            if (opp1 == opp0) continue;

            const quad = [4]u32{ opp0, u, opp1, v };
            var all_circ = true;
            for (0..4) |qi| {
                if (!circle_edges.contains(surface_brep.makeEdgeKey(quad[qi], quad[(qi + 1) % 4]))) {
                    all_circ = false;
                    break;
                }
            }
            // Prefer pairing along oblique/meridian-diagonal chord when all 4 perimeter edges are circles
            const duv_z = @abs(welded_verts.items[v].z - welded_verts.items[u].z);
            const duv_xy = @sqrt(
                (welded_verts.items[v].x - welded_verts.items[u].x) * (welded_verts.items[v].x - welded_verts.items[u].x) +
                    (welded_verts.items[v].y - welded_verts.items[u].y) * (welded_verts.items[v].y - welded_verts.items[u].y),
            );
            if (all_circ and duv_z > 1e-4 and duv_xy > 1e-4) {
                tris.items[ti].consumed = true;
                tris.items[nb_t].consumed = true;
                const loop = tmp.dupe(u32, &quad) catch return 0;
                step_faces.append(tmp, .{
                    .outer_loop = loop,
                    .hole_loops = &[_][]u32{},
                    .surface = .{ .sphere = .{ .sphere_group_idx = sg_idx, .same_sense = sg.same_sense } },
                }) catch return 0;
                paired = true;
                break;
            }
        }
        if (!paired) {
            if (circle_edges.contains(surface_brep.makeEdgeKey(tv[0], tv[1])) and
                circle_edges.contains(surface_brep.makeEdgeKey(tv[1], tv[2])) and
                circle_edges.contains(surface_brep.makeEdgeKey(tv[2], tv[0])))
            {
                tris.items[ti].consumed = true;
                const loop = tmp.dupe(u32, &tv) catch return 0;
                step_faces.append(tmp, .{
                    .outer_loop = loop,
                    .hole_loops = &[_][]u32{},
                    .surface = .{ .sphere = .{ .sphere_group_idx = sg_idx, .same_sense = sg.same_sense } },
                }) catch return 0;
            }
        }
    }

    // 6B-Torus. Pair toroidal triangles across diagonal edge into quads whose 4 edges are exact CIRCLEs
    for (0..n_tris) |ti| {
        if (tris.items[ti].consumed) continue;
        const tg_idx = tris.items[ti].torus_group orelse continue;
        const tg = torus_groups.items[tg_idx];
        const tv = tris.items[ti].v;

        for (0..3) |ei| {
            const u = tv[ei];
            const v = tv[(ei + 1) % 3];
            const opp0 = tv[(ei + 2) % 3];
            const ek = surface_brep.makeEdgeKey(u, v);
            // Diagonal chord is NOT in circle_edges
            if (circle_edges.contains(ek)) continue;

            const ref = tri_edge_map.get(ek) orelse continue;
            if (ref.count != 2) continue;
            const nb_t = if (ref.t0 == ti) ref.t1 else ref.t0;
            if (nb_t >= n_tris or tris.items[nb_t].consumed) continue;
            if (tris.items[nb_t].torus_group != tg_idx) continue;

            const nv = tris.items[nb_t].v;
            var opp1_opt: ?u32 = null;
            for (0..3) |nei| {
                if (nv[nei] == v and nv[(nei + 1) % 3] == u) {
                    opp1_opt = nv[(nei + 2) % 3];
                    break;
                }
            }
            const opp1 = opp1_opt orelse continue;
            if (opp1 == opp0) continue;

            const quad = [4]u32{ opp0, u, opp1, v };
            var valid_t_quad = true;
            for (0..4) |qi| {
                if (!circle_edges.contains(surface_brep.makeEdgeKey(quad[qi], quad[(qi + 1) % 4]))) {
                    valid_t_quad = false;
                    break;
                }
            }
            if (valid_t_quad) {
                tris.items[ti].consumed = true;
                tris.items[nb_t].consumed = true;
                const loop = tmp.dupe(u32, &quad) catch return 0;
                step_faces.append(tmp, .{
                    .outer_loop = loop,
                    .hole_loops = &[_][]u32{},
                    .surface = .{ .torus = .{ .torus_group_idx = tg_idx, .same_sense = tg.same_sense } },
                }) catch return 0;
                break;
            }
        }
    }

    // 6C. Pair remaining smooth curved triangles into exact degree-(1,1) B_SPLINE_SURFACE_WITH_KNOTS quads,
    //     and emit any unpaired/clipped triangles as exact PLANE faces.
    for (0..n_tris) |ti| {
        if (tris.items[ti].consumed) continue;
        const tr = tris.items[ti];
        const tv = tr.v;

        // Try pairing along longest shared same-TopoId edge into a regular bilinear B-spline quad
        var best_ei: ?usize = null;
        var best_nb: usize = 0;
        var best_opp1: u32 = 0;
        var best_len_sq: f64 = 0.0;

        if (tr.cyl_group == null and tr.cone_group == null and tr.sphere_group == null and tr.torus_group == null) {
            for (0..3) |ei| {
                const u = tv[ei];
                const v = tv[(ei + 1) % 3];
                const opp0 = tv[(ei + 2) % 3];
                const ek = surface_brep.makeEdgeKey(u, v);
                if (circle_edges.contains(ek)) continue;

                const ref = tri_edge_map.get(ek) orelse continue;
                if (ref.count != 2) continue;
                const nb_t = if (ref.t0 == ti) ref.t1 else ref.t0;
                if (nb_t >= n_tris or tris.items[nb_t].consumed) continue;
                if (tris.items[nb_t].is_planar or tris.items[nb_t].cyl_group != null or tris.items[nb_t].cone_group != null or tris.items[nb_t].sphere_group != null or tris.items[nb_t].torus_group != null) continue;
                if (tris.items[nb_t].tid_hash != tr.tid_hash) continue;

                const nv = tris.items[nb_t].v;
                var opp1_opt: ?u32 = null;
                for (0..3) |nei| {
                    if (nv[nei] == v and nv[(nei + 1) % 3] == u) {
                        opp1_opt = nv[(nei + 2) % 3];
                        break;
                    }
                }
                const opp1 = opp1_opt orelse continue;
                if (opp1 == opp0) continue;

                // Quad loop: w0=opp0 -> w1=u -> w2=opp1 -> w3=v
                // Check regularity of bilinear patch S(u,v) at all 4 corners
                const p0 = welded_verts.items[opp0];
                const p1 = welded_verts.items[u];
                const p2 = welded_verts.items[opp1];
                const p3 = welded_verts.items[v];

                // Ensure none of the 4 boundary edges is a CIRCLE edge (B-spline linear boundary is exact LINE)
                if (circle_edges.contains(surface_brep.makeEdgeKey(opp0, u)) or
                    circle_edges.contains(surface_brep.makeEdgeKey(u, opp1)) or
                    circle_edges.contains(surface_brep.makeEdgeKey(opp1, v)) or
                    circle_edges.contains(surface_brep.makeEdgeKey(v, opp0)))
                {
                    continue;
                }

                const n_avg = tr.nrm.add(tris.items[nb_t].nrm).normalize();
                const c00 = p1.sub(p0).cross(p3.sub(p0));
                const c10 = p1.sub(p0).cross(p2.sub(p1));
                const c11 = p2.sub(p3).cross(p2.sub(p1));
                const c01 = p2.sub(p3).cross(p3.sub(p0));
                if (c00.length() < 1e-10 or c10.length() < 1e-10 or c11.length() < 1e-10 or c01.length() < 1e-10) continue;
                if (c00.normalize().dot(n_avg) < 0.45 or
                    c10.normalize().dot(n_avg) < 0.45 or
                    c11.normalize().dot(n_avg) < 0.45 or
                    c01.normalize().dot(n_avg) < 0.45)
                {
                    continue;
                }

                const lsq = p1.sub(p3).normSq();
                if (lsq > best_len_sq) {
                    best_len_sq = lsq;
                    best_ei = ei;
                    best_nb = nb_t;
                    best_opp1 = opp1;
                }
            }
        }

        if (best_ei) |ei| {
            const u = tv[ei];
            const v = tv[(ei + 1) % 3];
            const opp0 = tv[(ei + 2) % 3];
            tris.items[ti].consumed = true;
            tris.items[best_nb].consumed = true;

            const quad = [4]u32{ opp0, u, best_opp1, v };
            const loop = tmp.dupe(u32, &quad) catch return 0;
            step_faces.append(tmp, .{
                .outer_loop = loop,
                .hole_loops = &[_][]u32{},
                .surface = .{ .bspline_quad = .{ .w00 = opp0, .w10 = u, .w11 = best_opp1, .w01 = v } },
            }) catch return 0;
        } else {
            tris.items[ti].consumed = true;
            const loop = tmp.dupe(u32, &tv) catch return 0;
            const ref_d = welded_verts.items[tv[1]].sub(welded_verts.items[tv[0]]).normalize();
            step_faces.append(tmp, .{
                .outer_loop = loop,
                .hole_loops = &[_][]u32{},
                .surface = .{ .plane = .{ .origin_vert = tv[0], .nrm = tr.nrm, .ref_dir = ref_d } },
            }) catch return 0;
        }
    }

    // 7. Emit CARTESIAN_POINT & VERTEX_POINT only for welded vertices actually referenced by StepFaceDefs
    const w_count = welded_verts.items.len;
    const used_vert = tmp.alloc(bool, w_count) catch return 0;
    @memset(used_vert, false);
    for (step_faces.items) |sf| {
        for (sf.outer_loop) |wv| used_vert[wv] = true;
        for (sf.hole_loops) |hl| {
            for (hl) |wv| used_vert[wv] = true;
        }
    }

    const cp_ids = tmp.alloc(usize, w_count) catch return 0;
    const vp_ids = tmp.alloc(usize, w_count) catch return 0;
    @memset(cp_ids, 0);
    @memset(vp_ids, 0);

    var next_ent: usize = 30;
    for (welded_verts.items, 0..) |v, idx| {
        if (!used_vert[idx]) continue;
        const cp_id = next_ent;
        const vp_id = next_ent + 1;
        next_ent += 2;
        cp_ids[idx] = cp_id;
        vp_ids[idx] = vp_id;
        out_buf.print(alloc, "#{d} = CARTESIAN_POINT('',({d:.6},{d:.6},{d:.6}));\n", .{ cp_id, v.x, v.y, v.z }) catch return 0;
        out_buf.print(alloc, "#{d} = VERTEX_POINT('',#{d});\n", .{ vp_id, cp_id }) catch return 0;
    }

    // 8. Emit shared analytic surface entities (CYLINDRICAL / CONICAL / SPHERICAL / TOROIDAL)
    for (step_faces.items) |sf| {
        switch (sf.surface) {
            .cylinder => |cy| {
                if (cyl_groups.items[cy.cyl_group_idx].step_surf_id == 0) {
                    const cg = cyl_groups.items[cy.cyl_group_idx];
                    const id_pt = next_ent + 0;
                    const id_dn = next_ent + 1;
                    const id_dr = next_ent + 2;
                    const id_ax = next_ent + 3;
                    const id_cy = next_ent + 4;
                    next_ent += 5;
                    out_buf.print(alloc, "#{d} = CARTESIAN_POINT('',({d:.6},{d:.6},{d:.6}));\n", .{ id_pt, cg.axis_orig.x, cg.axis_orig.y, cg.axis_orig.z }) catch return 0;
                    out_buf.print(alloc, "#{d} = DIRECTION('',({d:.6},{d:.6},{d:.6}));\n", .{ id_dn, cg.axis_dir.x, cg.axis_dir.y, cg.axis_dir.z }) catch return 0;
                    out_buf.print(alloc, "#{d} = DIRECTION('',({d:.6},{d:.6},{d:.6}));\n", .{ id_dr, cg.ref_dir.x, cg.ref_dir.y, cg.ref_dir.z }) catch return 0;
                    out_buf.print(alloc, "#{d} = AXIS2_PLACEMENT_3D('',#{d},#{d},#{d});\n", .{ id_ax, id_pt, id_dn, id_dr }) catch return 0;
                    out_buf.print(alloc, "#{d} = CYLINDRICAL_SURFACE('',#{d},{d:.6});\n", .{ id_cy, id_ax, cg.radius }) catch return 0;
                    cyl_groups.items[cy.cyl_group_idx].step_surf_id = id_cy;
                }
            },
            .cone => |cn_s| {
                if (cone_groups.items[cn_s.cone_group_idx].step_surf_id == 0) {
                    const cn = cone_groups.items[cn_s.cone_group_idx];
                    const id_pt = next_ent + 0;
                    const id_dn = next_ent + 1;
                    const id_dr = next_ent + 2;
                    const id_ax = next_ent + 3;
                    const id_cn = next_ent + 4;
                    next_ent += 5;
                    out_buf.print(alloc, "#{d} = CARTESIAN_POINT('',({d:.6},{d:.6},{d:.6}));\n", .{ id_pt, cn.axis_orig.x, cn.axis_orig.y, cn.axis_orig.z }) catch return 0;
                    out_buf.print(alloc, "#{d} = DIRECTION('',({d:.6},{d:.6},{d:.6}));\n", .{ id_dn, cn.axis_dir.x, cn.axis_dir.y, cn.axis_dir.z }) catch return 0;
                    out_buf.print(alloc, "#{d} = DIRECTION('',({d:.6},{d:.6},{d:.6}));\n", .{ id_dr, cn.ref_dir.x, cn.ref_dir.y, cn.ref_dir.z }) catch return 0;
                    out_buf.print(alloc, "#{d} = AXIS2_PLACEMENT_3D('',#{d},#{d},#{d});\n", .{ id_ax, id_pt, id_dn, id_dr }) catch return 0;
                    out_buf.print(alloc, "#{d} = CONICAL_SURFACE('',#{d},{d:.6},{d:.8});\n", .{ id_cn, id_ax, cn.base_radius, cn.semi_angle }) catch return 0;
                    cone_groups.items[cn_s.cone_group_idx].step_surf_id = id_cn;
                }
            },
            .sphere => |sp_s| {
                if (sphere_groups.items[sp_s.sphere_group_idx].step_surf_id == 0) {
                    const sg = sphere_groups.items[sp_s.sphere_group_idx];
                    const id_pt = next_ent + 0;
                    const id_dn = next_ent + 1;
                    const id_dr = next_ent + 2;
                    const id_ax = next_ent + 3;
                    const id_sp = next_ent + 4;
                    next_ent += 5;
                    out_buf.print(alloc, "#{d} = CARTESIAN_POINT('',({d:.6},{d:.6},{d:.6}));\n", .{ id_pt, sg.center.x, sg.center.y, sg.center.z }) catch return 0;
                    out_buf.print(alloc, "#{d} = DIRECTION('',(0.0,0.0,1.0));\n", .{id_dn}) catch return 0;
                    out_buf.print(alloc, "#{d} = DIRECTION('',(1.0,0.0,0.0));\n", .{id_dr}) catch return 0;
                    out_buf.print(alloc, "#{d} = AXIS2_PLACEMENT_3D('',#{d},#{d},#{d});\n", .{ id_ax, id_pt, id_dn, id_dr }) catch return 0;
                    out_buf.print(alloc, "#{d} = SPHERICAL_SURFACE('',#{d},{d:.6});\n", .{ id_sp, id_ax, sg.radius }) catch return 0;
                    sphere_groups.items[sp_s.sphere_group_idx].step_surf_id = id_sp;
                }
            },
            .torus => |to_s| {
                if (torus_groups.items[to_s.torus_group_idx].step_surf_id == 0) {
                    const tg = torus_groups.items[to_s.torus_group_idx];
                    const id_pt = next_ent + 0;
                    const id_dn = next_ent + 1;
                    const id_dr = next_ent + 2;
                    const id_ax = next_ent + 3;
                    const id_tr = next_ent + 4;
                    next_ent += 5;
                    out_buf.print(alloc, "#{d} = CARTESIAN_POINT('',({d:.6},{d:.6},{d:.6}));\n", .{ id_pt, tg.axis_orig.x, tg.axis_orig.y, tg.axis_orig.z }) catch return 0;
                    out_buf.print(alloc, "#{d} = DIRECTION('',({d:.6},{d:.6},{d:.6}));\n", .{ id_dn, tg.axis_dir.x, tg.axis_dir.y, tg.axis_dir.z }) catch return 0;
                    out_buf.print(alloc, "#{d} = DIRECTION('',({d:.6},{d:.6},{d:.6}));\n", .{ id_dr, tg.ref_dir.x, tg.ref_dir.y, tg.ref_dir.z }) catch return 0;
                    out_buf.print(alloc, "#{d} = AXIS2_PLACEMENT_3D('',#{d},#{d},#{d});\n", .{ id_ax, id_pt, id_dn, id_dr }) catch return 0;
                    out_buf.print(alloc, "#{d} = TOROIDAL_SURFACE('',#{d},{d:.6},{d:.6});\n", .{ id_tr, id_ax, tg.major_radius, tg.minor_radius }) catch return 0;
                    torus_groups.items[to_s.torus_group_idx].step_surf_id = id_tr;
                }
            },
            else => {},
        }
    }

    // 9. Emit shared EDGE_CURVE (LINE or exact CIRCLE), shared PLANE / CYLINDRICAL_SURFACE / B_SPLINE_SURFACE_WITH_KNOTS, and ADVANCED_FACEs
    var edge_map = std.AutoHashMap(u64, usize).init(tmp);
    var plane_map = std.AutoHashMap(u64, usize).init(tmp);
    var face_ids: std.ArrayList(usize) = .empty;

    const getOrEmitEdgeCurve = struct {
        fn call(
            a_alloc: std.mem.Allocator,
            buf: *std.ArrayList(u8),
            emap: *std.AutoHashMap(u64, usize),
            circ_map: *const std.AutoHashMap(u64, CircleArcSpec),
            wverts: []const Vec3d,
            c_ids: []const usize,
            v_ids: []const usize,
            n_ent: *usize,
            u: u32,
            v: u32,
        ) !usize {
            const u_min = @min(u, v);
            const u_max = @max(u, v);
            const key = (@as(u64, u_min) << 32) | @as(u64, u_max);
            if (emap.get(key)) |existing_ec| return existing_ec;

            const p_start = wverts[u_min];
            const p_end = wverts[u_max];

            if (circ_map.get(key)) |arc| {
                const r1 = p_start.sub(arc.center).normalize();
                const r2 = p_end.sub(arc.center).normalize();
                const cr_z = r1.cross(r2);
                if (cr_z.length() > 1e-6) {
                    const z_dir = cr_z.normalize();
                    const id_cpt = n_ent.* + 0;
                    const id_dz = n_ent.* + 1;
                    const id_dx = n_ent.* + 2;
                    const id_ax = n_ent.* + 3;
                    const id_ci = n_ent.* + 4;
                    const id_ec = n_ent.* + 5;
                    n_ent.* += 6;

                    try buf.print(a_alloc, "#{d} = CARTESIAN_POINT('',({d:.6},{d:.6},{d:.6}));\n", .{ id_cpt, arc.center.x, arc.center.y, arc.center.z });
                    try buf.print(a_alloc, "#{d} = DIRECTION('',({d:.6},{d:.6},{d:.6}));\n", .{ id_dz, z_dir.x, z_dir.y, z_dir.z });
                    try buf.print(a_alloc, "#{d} = DIRECTION('',({d:.6},{d:.6},{d:.6}));\n", .{ id_dx, r1.x, r1.y, r1.z });
                    try buf.print(a_alloc, "#{d} = AXIS2_PLACEMENT_3D('',#{d},#{d},#{d});\n", .{ id_ax, id_cpt, id_dz, id_dx });
                    try buf.print(a_alloc, "#{d} = CIRCLE('',#{d},{d:.6});\n", .{ id_ci, id_ax, arc.radius });
                    try buf.print(a_alloc, "#{d} = EDGE_CURVE('',#{d},#{d},#{d},.T.);\n", .{ id_ec, v_ids[u_min], v_ids[u_max], id_ci });
                    try emap.put(key, id_ec);
                    return id_ec;
                }
            }

            const d = p_end.sub(p_start).normalize();
            const id_dir = n_ent.* + 0;
            const id_vec = n_ent.* + 1;
            const id_ln = n_ent.* + 2;
            const id_ec = n_ent.* + 3;
            n_ent.* += 4;

            try buf.print(a_alloc, "#{d} = DIRECTION('',({d:.6},{d:.6},{d:.6}));\n", .{ id_dir, d.x, d.y, d.z });
            try buf.print(a_alloc, "#{d} = VECTOR('',#{d},1.0);\n", .{ id_vec, id_dir });
            try buf.print(a_alloc, "#{d} = LINE('',#{d},#{d});\n", .{ id_ln, c_ids[u_min], id_vec });
            try buf.print(a_alloc, "#{d} = EDGE_CURVE('',#{d},#{d},#{d},.T.);\n", .{ id_ec, v_ids[u_min], v_ids[u_max], id_ln });

            try emap.put(key, id_ec);
            return id_ec;
        }
    }.call;

    const emitLoopBound = struct {
        fn call(
            a_alloc: std.mem.Allocator,
            t_alloc: std.mem.Allocator,
            buf: *std.ArrayList(u8),
            emap: *std.AutoHashMap(u64, usize),
            circ_map: *const std.AutoHashMap(u64, CircleArcSpec),
            wverts: []const Vec3d,
            c_ids: []const usize,
            v_ids: []const usize,
            n_ent: *usize,
            loop_verts: []const u32,
            is_outer: bool,
        ) !usize {
            var oe_ids: std.ArrayList(usize) = .empty;
            try oe_ids.ensureTotalCapacity(t_alloc, loop_verts.len);

            for (0..loop_verts.len) |li| {
                const va = loop_verts[li];
                const vb = loop_verts[(li + 1) % loop_verts.len];
                const ec = try getOrEmitEdgeCurve(a_alloc, buf, emap, circ_map, wverts, c_ids, v_ids, n_ent, va, vb);
                const sense = if (va < vb) ".T." else ".F.";
                const id_oe = n_ent.*;
                n_ent.* += 1;
                try buf.print(a_alloc, "#{d} = ORIENTED_EDGE('',*,*,#{d},{s});\n", .{ id_oe, ec, sense });
                try oe_ids.append(t_alloc, id_oe);
            }

            const id_loop = n_ent.*;
            const id_bound = n_ent.* + 1;
            n_ent.* += 2;

            try buf.print(a_alloc, "#{d} = EDGE_LOOP('',(", .{id_loop});
            for (oe_ids.items, 0..) |oe, idx| {
                if (idx > 0) try buf.appendSlice(a_alloc, ",");
                try buf.print(a_alloc, "#{d}", .{oe});
            }
            try buf.appendSlice(a_alloc, "));\n");

            const b_name = if (is_outer) "FACE_OUTER_BOUND" else "FACE_BOUND";
            try buf.print(a_alloc, "#{d} = {s}('',#{d},.T.);\n", .{ id_bound, b_name, id_loop });
            return id_bound;
        }
    }.call;

    for (step_faces.items) |sf| {
        const id_outer_b = emitLoopBound(alloc, tmp, out_buf, &edge_map, &circle_edges, welded_verts.items, cp_ids, vp_ids, &next_ent, sf.outer_loop, true) catch return 0;

        var hole_b_ids: std.ArrayList(usize) = .empty;
        for (sf.hole_loops) |hl| {
            const hb = emitLoopBound(alloc, tmp, out_buf, &edge_map, &circle_edges, welded_verts.items, cp_ids, vp_ids, &next_ent, hl, false) catch return 0;
            hole_b_ids.append(tmp, hb) catch return 0;
        }

        var id_surf: usize = 0;
        var same_sense_str: []const u8 = ".T.";

        switch (sf.surface) {
            .plane => |pl| {
                const p0 = welded_verts.items[pl.origin_vert];
                const p_key = hashStepPlane(pl.nrm, pl.nrm.dot(p0));
                id_surf = if (plane_map.get(p_key)) |existing_pln| existing_pln else blk: {
                    const id_dir_n = next_ent + 0;
                    const id_dir_r = next_ent + 1;
                    const id_ax2 = next_ent + 2;
                    const id_p = next_ent + 3;
                    next_ent += 4;
                    out_buf.print(alloc, "#{d} = DIRECTION('',({d:.6},{d:.6},{d:.6}));\n", .{ id_dir_n, pl.nrm.x, pl.nrm.y, pl.nrm.z }) catch return 0;
                    out_buf.print(alloc, "#{d} = DIRECTION('',({d:.6},{d:.6},{d:.6}));\n", .{ id_dir_r, pl.ref_dir.x, pl.ref_dir.y, pl.ref_dir.z }) catch return 0;
                    out_buf.print(alloc, "#{d} = AXIS2_PLACEMENT_3D('',#{d},#{d},#{d});\n", .{ id_ax2, cp_ids[pl.origin_vert], id_dir_n, id_dir_r }) catch return 0;
                    out_buf.print(alloc, "#{d} = PLANE('',#{d});\n", .{ id_p, id_ax2 }) catch return 0;
                    plane_map.put(p_key, id_p) catch return 0;
                    break :blk id_p;
                };
            },
            .cylinder => |cy| {
                id_surf = cyl_groups.items[cy.cyl_group_idx].step_surf_id;
                same_sense_str = if (cy.same_sense) ".T." else ".F.";
            },
            .cone => |cn_s| {
                id_surf = cone_groups.items[cn_s.cone_group_idx].step_surf_id;
                same_sense_str = if (cn_s.same_sense) ".T." else ".F.";
            },
            .sphere => |sp_s| {
                id_surf = sphere_groups.items[sp_s.sphere_group_idx].step_surf_id;
                same_sense_str = if (sp_s.same_sense) ".T." else ".F.";
            },
            .torus => |to_s| {
                id_surf = torus_groups.items[to_s.torus_group_idx].step_surf_id;
                same_sense_str = if (to_s.same_sense) ".T." else ".F.";
            },
            .bspline_quad => |bq| {
                id_surf = next_ent;
                next_ent += 1;
                out_buf.print(
                    alloc,
                    "#{d} = B_SPLINE_SURFACE_WITH_KNOTS('',1,1,((#{d},#{d}),(#{d},#{d})),.UNSPECIFIED.,.F.,.F.,.F.,(2,2),(2,2),(0.0,1.0),(0.0,1.0),.UNSPECIFIED.);\n",
                    .{ id_surf, cp_ids[bq.w00], cp_ids[bq.w01], cp_ids[bq.w10], cp_ids[bq.w11] },
                ) catch return 0;
            },
        }

        const id_face = next_ent;
        next_ent += 1;
        out_buf.print(alloc, "#{d} = ADVANCED_FACE('',(#{d}", .{ id_face, id_outer_b }) catch return 0;
        for (hole_b_ids.items) |hb| {
            out_buf.print(alloc, ",#{d}", .{hb}) catch return 0;
        }
        out_buf.print(alloc, "),#{d},{s});\n", .{ id_surf, same_sense_str }) catch return 0;

        face_ids.append(tmp, id_face) catch return 0;
    }

    // 10. Emit #11 = CLOSED_SHELL('Shell_1', (#...)) referencing all emitted ADVANCED_FACE entities
    out_buf.appendSlice(alloc, "#11 = CLOSED_SHELL('Shell_1',(") catch return 0;
    for (face_ids.items, 0..) |fid, idx| {
        if (idx > 0) out_buf.appendSlice(alloc, ",") catch return 0;
        out_buf.print(alloc, "#{d}", .{fid}) catch return 0;
    }
    out_buf.appendSlice(alloc, "));\n") catch return 0;
    out_buf.appendSlice(alloc, "ENDSEC;\nEND-ISO-10303-21;\n") catch return 0;

    return storeStepOutput(out_buf.items);
}

fn storeStlOutput(out_items: []const u8) u32 {
    const full_len = out_items.len;
    if (full_len <= STL_MAX_SCRATCH_BYTES) {
        export_stl_is_heap = false;
        const scratch = memory_map.getMemorySlice(STL_EXPORT_OFFSET, full_len);
        @memcpy(scratch, out_items);
    } else {
        const needed = full_len + 16;
        if (dynamic_stl_buf) |existing| {
            if (existing.len < needed) {
                memory.persistent_allocator.free(existing);
                dynamic_stl_buf = null;
                dynamic_stl_buf = memory.persistent_allocator.alignedAlloc(u8, .@"8", needed) catch {
                    export_stl_is_heap = false;
                    export_stl_len = 0;
                    return 0;
                };
            }
        } else {
            dynamic_stl_buf = memory.persistent_allocator.alignedAlloc(u8, .@"8", needed) catch {
                export_stl_is_heap = false;
                export_stl_len = 0;
                return 0;
            };
        }
        export_stl_is_heap = true;
        const prefix_s = memory_map.getMemorySlice(STL_EXPORT_OFFSET, STL_MAX_SCRATCH_BYTES);
        @memcpy(prefix_s, out_items[0..STL_MAX_SCRATCH_BYTES]);
        @memcpy(dynamic_stl_buf.?[0..full_len], out_items);
    }
    export_stl_len = full_len;
    return @intCast(full_len);
}

/// Generates Watertight Binary or ASCII STL format into Shared Memory scratch buffer at 0x4F0000
/// (with Tier-2 heap spillover when > 1 MiB).
pub fn solid_export_stl(solid_h: u64, binary: bool, out_buf: *std.ArrayList(u8)) u32 {
    _ = getSolidMesh(solid_h);
    if (surface_brep.solid_brep_store.getPtr(solid_h)) |mut_mesh| {
        if (!mut_mesh.is_exact_medial_shell) {
            cleanMeshSlivers(mut_mesh);
        }
    }
    const mesh = getSolidMesh(solid_h) orelse return 0;
    const alloc = memory.getAllocator();

    out_buf.clearRetainingCapacity();

    const base_tri_count = mesh.indices.items.len / 3;
    const pack_opt = implicit_field.periodic_pack_store.getPtr(solid_h);
    const include_pack = if (pack_opt) |pk| pk.total_tris <= 400_000 else false;
    const tri_count = base_tri_count + if (include_pack) @as(usize, @intCast(pack_opt.?.total_tris)) else 0;
    if (tri_count == 0) return 0;

    if (binary) {
        // Release any prior ASCII buffer capacity before allocating/reusing the single binary destination
        out_buf.clearAndFree(alloc);

        // Standard Binary STL: 80-byte header + u32 tri_count + 50 * tri_count bytes
        const total_size = 84 + tri_count * 50;
        var dest: []u8 = undefined;
        if (total_size <= STL_MAX_SCRATCH_BYTES) {
            export_stl_is_heap = false;
            dest = memory_map.getMemorySlice(STL_EXPORT_OFFSET, total_size);
        } else {
            const needed = total_size + 16;
            if (dynamic_stl_buf) |existing| {
                if (existing.len < needed) {
                    memory.persistent_allocator.free(existing);
                    dynamic_stl_buf = null;
                    dynamic_stl_buf = memory.persistent_allocator.alignedAlloc(u8, .@"8", needed) catch {
                        export_stl_is_heap = false;
                        export_stl_len = 0;
                        return 0;
                    };
                }
            } else {
                dynamic_stl_buf = memory.persistent_allocator.alignedAlloc(u8, .@"8", needed) catch {
                    export_stl_is_heap = false;
                    export_stl_len = 0;
                    return 0;
                };
            }
            export_stl_is_heap = true;
            dest = dynamic_stl_buf.?[0..total_size];
        }

        var header = std.mem.zeroes([80]u8);
        const msg = "OpenCAD Watertight Binary STL Export (Pure-Math Kernel)";
        @memcpy(header[0..msg.len], msg);
        @memcpy(dest[0..80], &header);

        std.mem.writeInt(u32, dest[80..][0..4], @intCast(tri_count), .little);

        var cur: usize = 84;
        const writeBinTri = struct {
            fn put(buf: []u8, c_ptr: *usize, p0: Vec3d, p1: Vec3d, p2: Vec3d) void {
                const n = p1.sub(p0).cross(p2.sub(p0)).normalize();
                const vals = [12]f32{
                    @floatCast(n.x), @floatCast(n.y), @floatCast(n.z),
                    @floatCast(p0.x), @floatCast(p0.y), @floatCast(p0.z),
                    @floatCast(p1.x), @floatCast(p1.y), @floatCast(p1.z),
                    @floatCast(p2.x), @floatCast(p2.y), @floatCast(p2.z),
                };
                for (vals, 0..) |v, k| {
                    std.mem.writeInt(u32, buf[c_ptr.* + k * 4 ..][0..4], @bitCast(v), .little);
                }
                std.mem.writeInt(u16, buf[c_ptr.* + 48 ..][0..2], 0, .little);
                c_ptr.* += 50;
            }
        }.put;

        for (0..base_tri_count) |t| {
            const idx0 = mesh.indices.items[t * 3];
            const idx1 = mesh.indices.items[t * 3 + 1];
            const idx2 = mesh.indices.items[t * 3 + 2];
            writeBinTri(dest, &cur, mesh.vertices.items[idx0], mesh.vertices.items[idx1], mesh.vertices.items[idx2]);
        }
        if (include_pack) {
            for (pack_opt.?.templates.items) |tpl| {
                const inst_cnt = tpl.instances.len / 4;
                const tpl_tris = tpl.indices.len / 3;
                for (0..inst_cnt) |ii| {
                    const use_f64 = tpl.positions_f64.len == tpl.positions.len and tpl.instances_f64.len == tpl.instances.len;
                    const tx: f64 = if (use_f64) tpl.instances_f64[ii * 4 + 0] else tpl.instances[ii * 4 + 0];
                    const ty: f64 = if (use_f64) tpl.instances_f64[ii * 4 + 1] else tpl.instances[ii * 4 + 1];
                    const tz: f64 = if (use_f64) tpl.instances_f64[ii * 4 + 2] else tpl.instances[ii * 4 + 2];
                    const shift = Vec3d.init(tx, ty, tz);
                    for (0..tpl_tris) |t| {
                        const a = tpl.indices[t * 3 + 0];
                        const b = tpl.indices[t * 3 + 1];
                        const c = tpl.indices[t * 3 + 2];
                        const p0 = (if (use_f64) Vec3d.init(tpl.positions_f64[a * 3 + 0], tpl.positions_f64[a * 3 + 1], tpl.positions_f64[a * 3 + 2]) else Vec3d.init(tpl.positions[a * 3 + 0], tpl.positions[a * 3 + 1], tpl.positions[a * 3 + 2])).add(shift);
                        const p1 = (if (use_f64) Vec3d.init(tpl.positions_f64[b * 3 + 0], tpl.positions_f64[b * 3 + 1], tpl.positions_f64[b * 3 + 2]) else Vec3d.init(tpl.positions[b * 3 + 0], tpl.positions[b * 3 + 1], tpl.positions[b * 3 + 2])).add(shift);
                        const p2 = (if (use_f64) Vec3d.init(tpl.positions_f64[c * 3 + 0], tpl.positions_f64[c * 3 + 1], tpl.positions_f64[c * 3 + 2]) else Vec3d.init(tpl.positions[c * 3 + 0], tpl.positions[c * 3 + 1], tpl.positions[c * 3 + 2])).add(shift);
                        writeBinTri(dest, &cur, p0, p1, p2);
                    }
                }
            }
        }
        if (total_size > STL_MAX_SCRATCH_BYTES) {
            const prefix_s = memory_map.getMemorySlice(STL_EXPORT_OFFSET, STL_MAX_SCRATCH_BYTES);
            @memcpy(prefix_s, dest[0..STL_MAX_SCRATCH_BYTES]);
        }
        export_stl_len = total_size;
        return @intCast(total_size);
    } else {
        // Standard ASCII STL
        out_buf.appendSlice(alloc, "solid OpenCAD_Model\n") catch return 0;

        for (0..base_tri_count) |t| {
            const idx0 = mesh.indices.items[t * 3];
            const idx1 = mesh.indices.items[t * 3 + 1];
            const idx2 = mesh.indices.items[t * 3 + 2];

            const p0 = mesh.vertices.items[idx0];
            const p1 = mesh.vertices.items[idx1];
            const p2 = mesh.vertices.items[idx2];

            const e1 = p1.sub(p0);
            const e2 = p2.sub(p0);
            const n = e1.cross(e2).normalize();

            out_buf.print(alloc, "  facet normal {d:.6} {d:.6} {d:.6}\n", .{ n.x, n.y, n.z }) catch return 0;
            out_buf.appendSlice(alloc, "    outer loop\n") catch return 0;
            out_buf.print(alloc, "      vertex {d:.6} {d:.6} {d:.6}\n", .{ p0.x, p0.y, p0.z }) catch return 0;
            out_buf.print(alloc, "      vertex {d:.6} {d:.6} {d:.6}\n", .{ p1.x, p1.y, p1.z }) catch return 0;
            out_buf.print(alloc, "      vertex {d:.6} {d:.6} {d:.6}\n", .{ p2.x, p2.y, p2.z }) catch return 0;
            out_buf.appendSlice(alloc, "    endloop\n  endfacet\n") catch return 0;
        }
        if (include_pack) {
            for (pack_opt.?.templates.items) |tpl| {
                const inst_cnt = tpl.instances.len / 4;
                const tpl_tris = tpl.indices.len / 3;
                for (0..inst_cnt) |ii| {
                    const use_f64 = tpl.positions_f64.len == tpl.positions.len and tpl.instances_f64.len == tpl.instances.len;
                    const tx: f64 = if (use_f64) tpl.instances_f64[ii * 4 + 0] else tpl.instances[ii * 4 + 0];
                    const ty: f64 = if (use_f64) tpl.instances_f64[ii * 4 + 1] else tpl.instances[ii * 4 + 1];
                    const tz: f64 = if (use_f64) tpl.instances_f64[ii * 4 + 2] else tpl.instances[ii * 4 + 2];
                    const shift = Vec3d.init(tx, ty, tz);
                    for (0..tpl_tris) |t| {
                        const a = tpl.indices[t * 3 + 0];
                        const b = tpl.indices[t * 3 + 1];
                        const c = tpl.indices[t * 3 + 2];
                        const p0 = (if (use_f64) Vec3d.init(tpl.positions_f64[a * 3 + 0], tpl.positions_f64[a * 3 + 1], tpl.positions_f64[a * 3 + 2]) else Vec3d.init(tpl.positions[a * 3 + 0], tpl.positions[a * 3 + 1], tpl.positions[a * 3 + 2])).add(shift);
                        const p1 = (if (use_f64) Vec3d.init(tpl.positions_f64[b * 3 + 0], tpl.positions_f64[b * 3 + 1], tpl.positions_f64[b * 3 + 2]) else Vec3d.init(tpl.positions[b * 3 + 0], tpl.positions[b * 3 + 1], tpl.positions[b * 3 + 2])).add(shift);
                        const p2 = (if (use_f64) Vec3d.init(tpl.positions_f64[c * 3 + 0], tpl.positions_f64[c * 3 + 1], tpl.positions_f64[c * 3 + 2]) else Vec3d.init(tpl.positions[c * 3 + 0], tpl.positions[c * 3 + 1], tpl.positions[c * 3 + 2])).add(shift);
                        const n = p1.sub(p0).cross(p2.sub(p0)).normalize();
                        out_buf.print(alloc, "  facet normal {d:.6} {d:.6} {d:.6}\n", .{ n.x, n.y, n.z }) catch return 0;
                        out_buf.appendSlice(alloc, "    outer loop\n") catch return 0;
                        out_buf.print(alloc, "      vertex {d:.6} {d:.6} {d:.6}\n", .{ p0.x, p0.y, p0.z }) catch return 0;
                        out_buf.print(alloc, "      vertex {d:.6} {d:.6} {d:.6}\n", .{ p1.x, p1.y, p1.z }) catch return 0;
                        out_buf.print(alloc, "      vertex {d:.6} {d:.6} {d:.6}\n", .{ p2.x, p2.y, p2.z }) catch return 0;
                        out_buf.appendSlice(alloc, "    endloop\n  endfacet\n") catch return 0;
                    }
                }
            }
        }

        out_buf.appendSlice(alloc, "endsolid OpenCAD_Model\n") catch return 0;
    }

    return storeStlOutput(out_buf.items);
}

test "Hybrid fixed/dynamic tessellation buffer spillover (> 1 MiB)" {
    const alloc = std.testing.allocator;
    memory_map.initControlBlock();
    defer freeDynamicTessBuffer();

    // Sentinel at FIELD_BUFFER_OFFSET (0x1F0000) must remain completely untouched
    const sentinel: u32 = 0xCAFEBABE;
    const field_slice = memory_map.getMemorySlice(memory_map.FIELD_BUFFER_OFFSET, 4);
    std.mem.writeInt(u32, field_slice[0..4], sentinel, .little);

    // 1. Tier 1 small mesh (<= 1 MiB) -> inline at 0x0F0080
    var small = BRepSolid.init(alloc, 9001);
    defer small.deinit();
    try small.vertices.append(alloc, Vec3d.init(1.0, 2.0, 3.0));
    try small.vertices.append(alloc, Vec3d.init(4.0, 5.0, 6.0));
    try small.vertices.append(alloc, Vec3d.init(7.0, 8.0, 9.0));
    try small.normals.append(alloc, Vec3d.init(0.0, 0.0, 1.0));
    try small.normals.append(alloc, Vec3d.init(0.0, 0.0, 1.0));
    try small.normals.append(alloc, Vec3d.init(0.0, 0.0, 1.0));
    try small.addTriangle(0, 1, 2, surface_brep.makeTopoId(9001, surface_brep.SUBSHAPE_FACE, 1), .{});

    const h_small: u64 = 9001;
    try surface_brep.solid_brep_store.put(h_small, small);
    defer _ = surface_brep.solid_brep_store.fetchRemove(h_small);

    solid_tessellate(h_small, 0.05, 0.1);
    const hdr1 = memory_map.getMemorySlice(memory_map.TESS_BUFFER_OFFSET, memory_map.TESS_HEADER_SIZE);
    try std.testing.expectEqual(@as(u32, 0x0F0080), std.mem.readInt(u32, hdr1[0x0C..0x10], .little));
    try std.testing.expectEqual(@as(u32, 0), std.mem.readInt(u32, hdr1[0x50..0x54], .little));

    // 2. Tier 2 large mesh (> 1 MiB: 30,000 triangles = 1,080,072 bytes) -> heap spillover (>= 0x600000)
    var large = BRepSolid.init(alloc, 9002);
    defer large.deinit();
    for (0..3) |vi| {
        try large.vertices.append(alloc, Vec3d.init(@floatFromInt(vi), 1.0, 2.0));
        try large.normals.append(alloc, Vec3d.init(0.0, 1.0, 0.0));
    }
    for (0..30000) |_| {
        try large.addTriangle(0, 1, 2, surface_brep.makeTopoId(9002, surface_brep.SUBSHAPE_FACE, 1), .{});
    }

    const h_large: u64 = 9002;
    try surface_brep.solid_brep_store.put(h_large, large);
    defer _ = surface_brep.solid_brep_store.fetchRemove(h_large);

    solid_tessellate(h_large, 0.05, 0.1);
    const hdr2 = memory_map.getMemorySlice(memory_map.TESS_BUFFER_OFFSET, memory_map.TESS_HEADER_SIZE);
    const pos_off2 = std.mem.readInt(u32, hdr2[0x0C..0x10], .little);
    const face_off2 = std.mem.readInt(u32, hdr2[0x18..0x1C], .little);
    try std.testing.expectEqual(@as(u32, 30000), std.mem.readInt(u32, hdr2[0x08..0x0C], .little));
    try std.testing.expect(pos_off2 >= memory_map.HEAP_BASE_OFFSET);
    try std.testing.expectEqual(@as(u32, 0), face_off2 & 7);
    try std.testing.expectEqual(@as(u32, 1), std.mem.readInt(u32, hdr2[0x50..0x54], .little));
    try std.testing.expectEqual(sentinel, std.mem.readInt(u32, memory_map.getMemorySlice(memory_map.FIELD_BUFFER_OFFSET, 4)[0..4], .little));
}

test "Merged-face, analytic CYLINDRICAL_SURFACE + CIRCLE, and non-truncating >1MiB STEP export" {
    const alloc = std.testing.allocator;
    memory_map.initControlBlock();
    defer freeDynamicTessBuffer();

    // 1. 12-triangle box must merge into exactly 6 planar ADVANCED_FACEs (4 edges each, 0 internal diagonals)
    var box = BRepSolid.init(alloc, 9101);
    defer box.deinit();
    const b_pts = [8]Vec3d{
        Vec3d.init(0, 0, 0), Vec3d.init(10, 0, 0), Vec3d.init(10, 20, 0), Vec3d.init(0, 20, 0),
        Vec3d.init(0, 0, 30), Vec3d.init(10, 0, 30), Vec3d.init(10, 20, 30), Vec3d.init(0, 20, 30),
    };
    for (b_pts) |p| {
        try box.vertices.append(alloc, p);
        try box.normals.append(alloc, Vec3d.init(0, 0, 1));
    }
    const faces6 = [6][4]u32{
        .{ 0, 3, 2, 1 }, // -Z
        .{ 4, 5, 6, 7 }, // +Z
        .{ 0, 1, 5, 4 }, // -Y
        .{ 2, 3, 7, 6 }, // +Y
        .{ 0, 4, 7, 3 }, // -X
        .{ 1, 2, 6, 5 }, // +X
    };
    for (faces6, 0..) |q, fi| {
        const tid = surface_brep.makeTopoId(9101, surface_brep.SUBSHAPE_FACE, @intCast(fi + 1));
        try box.addTriangle(q[0], q[1], q[2], tid, .{});
        try box.addTriangle(q[0], q[2], q[3], tid, .{});
    }

    const h_box: u64 = 9101;
    try surface_brep.solid_brep_store.put(h_box, box);
    defer _ = surface_brep.solid_brep_store.fetchRemove(h_box);

    var step_buf: std.ArrayList(u8) = .empty;
    defer step_buf.deinit(alloc);
    const box_step_len = solid_export_step(h_box, &step_buf);
    try std.testing.expect(box_step_len > 200);
    try std.testing.expect(!export_step_is_heap);

    var adv_face_count: usize = 0;
    var scan_pos: usize = 0;
    while (std.mem.indexOfPos(u8, step_buf.items, scan_pos, " = ADVANCED_FACE(")) |found| {
        adv_face_count += 1;
        scan_pos = found + 17;
    }
    try std.testing.expectEqual(@as(usize, 6), adv_face_count);

    // 2. Dense curved mesh whose STEP representation exceeds 1 MiB must spill to dynamic_step_buf without truncation
    var dense = BRepSolid.init(alloc, 9102);
    defer dense.deinit();
    const grid_n: usize = 68; // 68 * 68 = 4,624 curved cells -> > 1.3 MiB STEP text
    for (0..(grid_n + 1)) |gy| {
        for (0..(grid_n + 1)) |gx| {
            const x = @as(f64, @floatFromInt(gx)) * 0.5;
            const y = @as(f64, @floatFromInt(gy)) * 0.5;
            const z = @sin(x * 0.3) * @cos(y * 0.3) * 4.0;
            try dense.vertices.append(alloc, Vec3d.init(x, y, z));
            try dense.normals.append(alloc, Vec3d.init(-0.3 * @cos(x * 0.3), 0.3 * @sin(y * 0.3), 1.0).normalize());
        }
    }
    for (0..grid_n) |gy| {
        for (0..grid_n) |gx| {
            const v00: u32 = @intCast(gy * (grid_n + 1) + gx);
            const v10: u32 = v00 + 1;
            const v01: u32 = @intCast((gy + 1) * (grid_n + 1) + gx);
            const v11: u32 = v01 + 1;
            // Alternate TopoId per cell so quads don't merge into 1 giant flat patch and exceed 1 MiB
            const tid = surface_brep.makeTopoId(9102, surface_brep.SUBSHAPE_FACE, @intCast(gy * grid_n + gx + 1));
            const curv = surface_brep.FaceCurvature{ .k_min = -0.1, .k_max = 0.2, .k_gauss = -0.02, .k_mean = 0.05 };
            try dense.addTriangle(v00, v10, v11, tid, curv);
            try dense.addTriangle(v00, v11, v01, tid, curv);
        }
    }

    const h_dense: u64 = 9102;
    try surface_brep.solid_brep_store.put(h_dense, dense);
    defer _ = surface_brep.solid_brep_store.fetchRemove(h_dense);

    const dense_step_len = solid_export_step(h_dense, &step_buf);
    try std.testing.expect(dense_step_len > STEP_MAX_SCRATCH_BYTES);
    try std.testing.expect(export_step_is_heap);
    const exported_slice = getStepPtr()[0..dense_step_len];
    try std.testing.expect(std.mem.endsWith(u8, exported_slice, "ENDSEC;\nEND-ISO-10303-21;\n"));
    try std.testing.expect(std.mem.indexOf(u8, exported_slice, "B_SPLINE_SURFACE_WITH_KNOTS(") != null);
}

test "Analytic STEP AP214 emission for CONICAL_SURFACE, SPHERICAL_SURFACE, and TOROIDAL_SURFACE" {
    const alloc = std.testing.allocator;
    memory_map.initControlBlock();
    defer freeDynamicTessBuffer();

    const frame_p0 = Vec3d.zero();
    const frame_e1 = Vec3d.init(1.0, 0.0, 0.0);
    const frame_e2 = Vec3d.init(0.0, 0.0, 1.0);
    const ax_orig = Vec3d.zero();
    const ax_dir = Vec3d.init(0.0, 0.0, 1.0);

    var step_buf: std.ArrayList(u8) = .empty;
    defer step_buf.deinit(alloc);

    // 1. Cone frustum via revolveProfileLoops -> must emit CONICAL_SURFACE + CIRCLE + PLANE
    {
        const cone_pts = [_]surface_brep.ProfileEdgeSample2D{
            .{ .u = 0.0, .v = 0.0, .curve_hash = 101 },
            .{ .u = 12.0, .v = 0.0, .curve_hash = 102 },
            .{ .u = 6.0, .v = 18.0, .curve_hash = 103 },
            .{ .u = 0.0, .v = 18.0, .curve_hash = 104 },
        };
        const h_cone = try surface_brep.revolveProfileLoops(
            alloc,
            9201,
            9201,
            frame_p0,
            frame_e1,
            frame_e2,
            .{ .wire_id = "cone", .is_hole = false, .points = &cone_pts },
            ax_orig,
            ax_dir,
            2.0 * std.math.pi,
            24,
        );
        defer surface_brep.solid_free(h_cone);

        const len_c = solid_export_step(h_cone, &step_buf);
        try std.testing.expect(len_c > 200);
        try std.testing.expect(std.mem.indexOf(u8, step_buf.items, "CONICAL_SURFACE(") != null);
        try std.testing.expect(std.mem.indexOf(u8, step_buf.items, "CIRCLE(") != null);
    }

    // 2. Sphere via semicircular revolveProfileLoops -> must emit SPHERICAL_SURFACE + CIRCLE
    {
        const n_lat: usize = 16;
        var sph_pts: [n_lat + 1]surface_brep.ProfileEdgeSample2D = undefined;
        for (0..(n_lat + 1)) |i| {
            const phi = -0.5 * std.math.pi + (std.math.pi * @as(f64, @floatFromInt(i))) / @as(f64, @floatFromInt(n_lat));
            const r_xy = 10.0 * @cos(phi);
            const z_v = 10.0 * @sin(phi);
            sph_pts[i] = .{ .u = @max(0.0, r_xy), .v = z_v, .curve_hash = 201 };
        }
        const h_sph = try surface_brep.revolveProfileLoops(
            alloc,
            9202,
            9202,
            frame_p0,
            frame_e1,
            frame_e2,
            .{ .wire_id = "sphere", .is_hole = false, .points = &sph_pts },
            ax_orig,
            ax_dir,
            2.0 * std.math.pi,
            24,
        );
        defer surface_brep.solid_free(h_sph);

        const len_s = solid_export_step(h_sph, &step_buf);
        try std.testing.expect(len_s > 200);
        try std.testing.expect(std.mem.indexOf(u8, step_buf.items, "SPHERICAL_SURFACE(") != null);
        try std.testing.expect(std.mem.indexOf(u8, step_buf.items, "CIRCLE(") != null);
    }

    // 3. Torus via circular revolveProfileLoops -> must emit TOROIDAL_SURFACE + CIRCLE
    {
        const n_tube: usize = 16;
        var tor_pts: [n_tube]surface_brep.ProfileEdgeSample2D = undefined;
        for (0..n_tube) |i| {
            const th = (2.0 * std.math.pi * @as(f64, @floatFromInt(i))) / @as(f64, @floatFromInt(n_tube));
            tor_pts[i] = .{
                .u = 18.0 + 4.0 * @cos(th),
                .v = 4.0 * @sin(th),
                .curve_hash = 301,
            };
        }
        const h_tor = try surface_brep.revolveProfileLoops(
            alloc,
            9203,
            9203,
            frame_p0,
            frame_e1,
            frame_e2,
            .{ .wire_id = "torus", .is_hole = false, .points = &tor_pts },
            ax_orig,
            ax_dir,
            2.0 * std.math.pi,
            24,
        );
        defer surface_brep.solid_free(h_tor);

        const len_t = solid_export_step(h_tor, &step_buf);
        try std.testing.expect(len_t > 200);
        try std.testing.expect(std.mem.indexOf(u8, step_buf.items, "TOROIDAL_SURFACE(") != null);
        try std.testing.expect(std.mem.indexOf(u8, step_buf.items, "CIRCLE(") != null);
    }
}

test "cleanMeshSlivers prevents flipping onto an existing edge on a different normal-split vertex ID" {
    const alloc = std.testing.allocator;
    var solid = BRepSolid.init(alloc, 9301);
    defer solid.deinit();

    // Flat diamond (0, 1, 2) + (1, 0, 3) with very thin shared edge (0, 1) -> normally flips to (2, 3)
    try solid.vertices.append(alloc, Vec3d.init(-1.0, 0.0, 0.0)); // 0 (u)
    try solid.vertices.append(alloc, Vec3d.init(1.0, 0.0, 0.0)); // 1 (v)
    try solid.vertices.append(alloc, Vec3d.init(0.0, 0.05, 0.0)); // 2 (opp0)
    try solid.vertices.append(alloc, Vec3d.init(0.0, -0.05, 0.0)); // 3 (opp1)
    // Duplicate normal-split vertices at identical 3D positions to (2, 3), forming an existing vertical edge (4, 5)
    try solid.vertices.append(alloc, Vec3d.init(0.0, 0.05, 0.0)); // 4 == pos(2)
    try solid.vertices.append(alloc, Vec3d.init(0.0, -0.05, 0.0)); // 5 == pos(3)
    try solid.vertices.append(alloc, Vec3d.init(0.0, 0.0, 1.0)); // 6
    const n_up = Vec3d.init(0, 0, 1);
    for (0..7) |_| try solid.normals.append(alloc, n_up);

    const tid = surface_brep.makeTopoId(9301, surface_brep.SUBSHAPE_FACE, 1);
    try solid.addTriangle(0, 1, 2, tid, .{});
    try solid.addTriangle(1, 0, 3, tid, .{});
    try solid.addTriangle(4, 5, 6, tid, .{});

    cleanMeshSlivers(&solid);

    // Must NOT flip (0, 1) onto (2, 3) because canonical position edge (pos(2), pos(3)) already exists via (4, 5)
    try std.testing.expectEqual(@as(u32, 0), solid.indices.items[0]);
    try std.testing.expectEqual(@as(u32, 1), solid.indices.items[1]);
    try std.testing.expectEqual(@as(u32, 2), solid.indices.items[2]);
    try std.testing.expectEqual(@as(u32, 1), solid.indices.items[3]);
    try std.testing.expectEqual(@as(u32, 0), solid.indices.items[4]);
    try std.testing.expectEqual(@as(u32, 3), solid.indices.items[5]);
}
