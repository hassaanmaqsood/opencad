//! Arena-backed pure-Zig port of upgraded `a3drlib` (MIT) for OpenCAD:
//! - Spatial vertex welding + O(1) edge topology hash table
//! - 4-bit edge classification: BOUNDARY | CREASE | BREP_EXPLICIT (via 192-bit TopoId) | SILHOUETTE
//! - Exact double-precision object-space analytical HLR (Cyrus-Beck clipping + interval merge)
//! - Explicit edge_mask & include_hidden toggles
//! - Zero-dependency streaming SVG & DXF engineering drawing writers

const std = @import("std");
const topo_id = @import("../topo/topo_id.zig");
const TopoId = topo_id.TopoId;

pub const EDGE_BOUNDARY: u8 = 0x01;
pub const EDGE_CREASE: u8 = 0x02;
pub const EDGE_BREP_EXPLICIT: u8 = 0x04;
pub const EDGE_SILHOUETTE: u8 = 0x08;
pub const EDGE_ALL_PART: u8 = EDGE_BOUNDARY | EDGE_CREASE | EDGE_BREP_EXPLICIT | EDGE_SILHOUETTE;

pub const NONE_IDX: u32 = 0xFFFFFFFF;

pub const Vec3 = struct {
    x: f64,
    y: f64,
    z: f64,

    pub fn sub(a: Vec3, b: Vec3) Vec3 {
        return .{ .x = a.x - b.x, .y = a.y - b.y, .z = a.z - b.z };
    }
    pub fn cross(a: Vec3, b: Vec3) Vec3 {
        return .{
            .x = a.y * b.z - a.z * b.y,
            .y = a.z * b.x - a.x * b.z,
            .z = a.x * b.y - a.y * b.x,
        };
    }
    pub fn dot(a: Vec3, b: Vec3) f64 {
        return a.x * b.x + a.y * b.y + a.z * b.z;
    }
    pub fn normalize(a: Vec3) Vec3 {
        const len = @sqrt(a.x * a.x + a.y * a.y + a.z * a.z);
        if (len > 1e-12) return .{ .x = a.x / len, .y = a.y / len, .z = a.z / len };
        return .{ .x = 0, .y = 0, .z = 0 };
    }
};

pub const Tri = struct {
    i0: u32,
    i1: u32,
    i2: u32,
};

pub const Edge = struct {
    v0: u32,
    v1: u32,
    tri_a: u32,
    tri_b: u32,
    flags: u8,
};

pub const HlrViewPreset = enum(u32) {
    front = 0,
    top = 1,
    right = 2,
    iso = 3,
};

pub const ViewBasis = struct {
    right: Vec3,
    up: Vec3,
    dir: Vec3,

    pub fn fromDir(dir_in: Vec3) ViewBasis {
        const d = dir_in.normalize();
        var world_up = Vec3{ .x = 0, .y = 1, .z = 0 };
        if (@abs(d.dot(world_up)) > 0.999) {
            world_up = .{ .x = 0, .y = 0, .z = 1 };
        }
        const r = world_up.cross(d).normalize();
        const u = d.cross(r).normalize();
        return .{ .right = r, .up = u, .dir = d };
    }

    pub fn fromPreset(preset: HlrViewPreset) ViewBasis {
        return switch (preset) {
            .front => fromDir(.{ .x = 0, .y = 0, .z = 1 }),
            .top => fromDir(.{ .x = 0, .y = 1, .z = 0 }),
            .right => fromDir(.{ .x = 1, .y = 0, .z = 0 }),
            .iso => fromDir(.{ .x = 1, .y = 1, .z = 1 }),
        };
    }
};

pub const HlrSeg = struct {
    ax: f64,
    ay: f64,
    bx: f64,
    by: f64,
    visible: bool,
};

pub const PartEdgeMesh = struct {
    allocator: std.mem.Allocator,
    verts: std.ArrayList(Vec3) = .empty,
    tris: std.ArrayList(Tri) = .empty,
    normals: std.ArrayList(Vec3) = .empty,
    edges: std.ArrayList(Edge) = .empty,

    pub fn deinit(self: *PartEdgeMesh) void {
        self.verts.deinit(self.allocator);
        self.tris.deinit(self.allocator);
        self.normals.deinit(self.allocator);
        self.edges.deinit(self.allocator);
    }

    /// Build welded topology from flat OpenCAD tessellation buffers + optional 192-bit TopoId face tags.
    pub fn buildFromTessellation(
        allocator: std.mem.Allocator,
        positions: []const f32,
        indices: []const u32,
        face_ids: ?[]const TopoId,
        crease_angle_deg: f64,
    ) !PartEdgeMesh {
        var mesh = PartEdgeMesh{ .allocator = allocator };
        errdefer mesh.deinit();

        const n_raw_verts = positions.len / 3;
        const n_raw_tris = indices.len / 3;
        if (n_raw_verts == 0 or n_raw_tris == 0) return mesh;

        // 1. Spatial vertex welding (quantized to 1e-4 mm)
        const QuantKey = struct { qx: i32, qy: i32, qz: i32 };
        var vmap = std.AutoHashMap(QuantKey, u32).init(allocator);
        defer vmap.deinit();
        try vmap.ensureTotalCapacity(@intCast(n_raw_verts));

        const remap = try allocator.alloc(u32, n_raw_verts);
        defer allocator.free(remap);

        for (0..n_raw_verts) |i| {
            const x: f64 = positions[3 * i];
            const y: f64 = positions[3 * i + 1];
            const z: f64 = positions[3 * i + 2];
            const key = QuantKey{
                .qx = @intFromFloat(@round(x * 1e4)),
                .qy = @intFromFloat(@round(y * 1e4)),
                .qz = @intFromFloat(@round(z * 1e4)),
            };
            const gop = try vmap.getOrPut(key);
            if (!gop.found_existing) {
                const idx: u32 = @intCast(mesh.verts.items.len);
                try mesh.verts.append(allocator, .{ .x = x, .y = y, .z = z });
                gop.value_ptr.* = idx;
            }
            remap[i] = gop.value_ptr.*;
        }

        // Track kept triangle -> original face_id mapping
        var kept_fids: std.ArrayList(TopoId) = .empty;
        defer kept_fids.deinit(allocator);

        for (0..n_raw_tris) |t| {
            const idx0 = indices[3 * t];
            const idx1 = indices[3 * t + 1];
            const idx2 = indices[3 * t + 2];
            if (idx0 >= n_raw_verts or idx1 >= n_raw_verts or idx2 >= n_raw_verts) continue;
            const a = remap[idx0];
            const b = remap[idx1];
            const c = remap[idx2];
            if (a == b or b == c or c == a) continue;
            try mesh.tris.append(allocator, .{ .i0 = a, .i1 = b, .i2 = c });
            const va = mesh.verts.items[a];
            const vb = mesh.verts.items[b];
            const vc = mesh.verts.items[c];
            try mesh.normals.append(allocator, vb.sub(va).cross(vc.sub(va)).normalize());
            if (face_ids) |fids| {
                try kept_fids.append(allocator, if (t < fids.len) fids[t] else TopoId.INVALID);
            }
        }

        // 2. O(1) directed edge adjacency hash map
        const EdgeKey = struct { a: u32, b: u32 };
        var emap = std.AutoHashMap(EdgeKey, u32).init(allocator);
        defer emap.deinit();
        try emap.ensureTotalCapacity(@intCast(mesh.tris.items.len * 2));

        for (mesh.tris.items, 0..) |tri, ti| {
            const t_idx: u32 = @intCast(ti);
            const pairs = [3][2]u32{
                .{ tri.i0, tri.i1 },
                .{ tri.i1, tri.i2 },
                .{ tri.i2, tri.i0 },
            };
            for (pairs) |p| {
                if (emap.get(.{ .a = p[1], .b = p[0] })) |rev_idx| {
                    mesh.edges.items[rev_idx].tri_b = t_idx;
                    mesh.edges.items[rev_idx].flags &= ~EDGE_BOUNDARY;
                } else {
                    const ei: u32 = @intCast(mesh.edges.items.len);
                    try mesh.edges.append(allocator, .{
                        .v0 = p[0],
                        .v1 = p[1],
                        .tri_a = t_idx,
                        .tri_b = NONE_IDX,
                        .flags = EDGE_BOUNDARY,
                    });
                    try emap.put(.{ .a = p[0], .b = p[1] }, ei);
                }
            }
        }

        // 3. Crease & BREP_EXPLICIT classification
        const cos_thresh = @cos(crease_angle_deg * (std.math.pi / 180.0));
        const has_fids = kept_fids.items.len == mesh.tris.items.len;
        for (mesh.edges.items) |*e| {
            if ((e.flags & EDGE_BOUNDARY) != 0) continue;
            const na = mesh.normals.items[e.tri_a];
            const nb = mesh.normals.items[e.tri_b];
            if (na.dot(nb) < cos_thresh) {
                e.flags |= EDGE_CREASE;
            }
            if (has_fids and !std.meta.eql(kept_fids.items[e.tri_a], kept_fids.items[e.tri_b])) {
                e.flags |= EDGE_BREP_EXPLICIT;
            }
        }

        return mesh;
    }

    pub fn classifySilhouettes(self: *PartEdgeMesh, view_dir: Vec3) void {
        for (self.edges.items) |*e| {
            e.flags &= ~EDGE_SILHOUETTE;
            if ((e.flags & (EDGE_BOUNDARY | EDGE_CREASE)) != 0) continue;
            const front_a = self.normals.items[e.tri_a].dot(view_dir) > 0.0;
            const front_b = self.normals.items[e.tri_b].dot(view_dir) > 0.0;
            if (front_a != front_b) {
                e.flags |= EDGE_SILHOUETTE;
            }
        }
    }
};

const ProjTri = struct {
    px: [3]f64,
    py: [3]f64,
    pz: [3]f64,
    minx: f64,
    maxx: f64,
    miny: f64,
    maxy: f64,
    front: bool,
};

fn projectPoint(view: ViewBasis, p: Vec3) struct { x: f64, y: f64, z: f64 } {
    return .{
        .x = p.dot(view.right),
        .y = p.dot(view.up),
        .z = -p.dot(view.dir),
    };
}

fn clipSegmentToTri(ax: f64, ay: f64, bx: f64, by: f64, t: ProjTri, tlo_out: *f64, thi_out: *f64) bool {
    const v0x = t.px[0];
    const v0y = t.py[0];
    var v1x = t.px[1];
    var v1y = t.py[1];
    var v2x = t.px[2];
    var v2y = t.py[2];
    const area2 = (v1x - v0x) * (v2y - v0y) - (v1y - v0y) * (v2x - v0x);
    if (area2 < 0.0) {
        const tx = v1x;
        const ty = v1y;
        v1x = v2x;
        v1y = v2y;
        v2x = tx;
        v2y = ty;
    }
    const ex = [3]f64{ v1x - v0x, v2x - v1x, v0x - v2x };
    const ey = [3]f64{ v1y - v0y, v2y - v1y, v0y - v2y };
    const sx = [3]f64{ v0x, v1x, v2x };
    const sy = [3]f64{ v0y, v1y, v2y };

    var tlo: f64 = 0.0;
    var thi: f64 = 1.0;
    const dx = bx - ax;
    const dy = by - ay;

    for (0..3) |i| {
        const e_at = ex[i] * (ay - sy[i]) - ey[i] * (ax - sx[i]);
        const e_bt = ex[i] * (ay + dy - sy[i]) - ey[i] * (ax + dx - sx[i]);
        const slope = e_bt - e_at;
        if (@abs(slope) < 1e-12) {
            if (e_at < -1e-9) return false;
            continue;
        }
        const root = -e_at / slope;
        if (slope > 0.0) {
            if (root > tlo) tlo = root;
        } else {
            if (root < thi) thi = root;
        }
        if (tlo > thi) return false;
    }
    tlo_out.* = tlo;
    thi_out.* = thi;
    return (thi - tlo) > 1e-9;
}

fn triDepthAt(t: ProjTri, px: f64, py: f64) f64 {
    const area2 = (t.px[1] - t.px[0]) * (t.py[2] - t.py[0]) - (t.py[1] - t.py[0]) * (t.px[2] - t.px[0]);
    if (@abs(area2) < 1e-12) return t.pz[0];
    const w0 = ((t.px[1] - px) * (t.py[2] - py) - (t.py[1] - py) * (t.px[2] - px)) / area2;
    const w1 = ((t.px[2] - px) * (t.py[0] - py) - (t.py[2] - py) * (t.px[0] - px)) / area2;
    const w2 = 1.0 - w0 - w1;
    return w0 * t.pz[0] + w1 * t.pz[1] + w2 * t.pz[2];
}

/// Analytical object-space HLR over a PartEdgeMesh with explicit edge_mask & include_hidden toggles.
pub fn computeHlr(
    allocator: std.mem.Allocator,
    mesh: *PartEdgeMesh,
    view: ViewBasis,
    edge_mask: u8,
    include_hidden: bool,
) !std.ArrayList(HlrSeg) {
    if ((edge_mask & EDGE_SILHOUETTE) != 0) {
        mesh.classifySilhouettes(view.dir);
    }

    const ptri = try allocator.alloc(ProjTri, mesh.tris.items.len);
    defer allocator.free(ptri);

    var g_minx: f64 = 1e300;
    var g_maxx: f64 = -1e300;
    var g_miny: f64 = 1e300;
    var g_maxy: f64 = -1e300;

    for (mesh.tris.items, 0..) |tri, t| {
        const idx = [3]u32{ tri.i0, tri.i1, tri.i2 };
        var minx: f64 = 1e300;
        var maxx: f64 = -1e300;
        var miny: f64 = 1e300;
        var maxy: f64 = -1e300;
        var pt: ProjTri = undefined;
        for (0..3) |k| {
            const p2 = projectPoint(view, mesh.verts.items[idx[k]]);
            pt.px[k] = p2.x;
            pt.py[k] = p2.y;
            pt.pz[k] = p2.z;
            if (p2.x < minx) minx = p2.x;
            if (p2.x > maxx) maxx = p2.x;
            if (p2.y < miny) miny = p2.y;
            if (p2.y > maxy) maxy = p2.y;
        }
        pt.minx = minx;
        pt.maxx = maxx;
        pt.miny = miny;
        pt.maxy = maxy;
        pt.front = mesh.normals.items[t].dot(view.dir) > 0.0;
        ptri[t] = pt;
        if (pt.front) {
            if (minx < g_minx) g_minx = minx;
            if (maxx > g_maxx) g_maxx = maxx;
            if (miny < g_miny) g_miny = miny;
            if (maxy > g_maxy) g_maxy = maxy;
        }
    }

    // 32x32 2D screen-space uniform grid over front-facing triangles for O(1) occlusion lookup
    const GRID_N: usize = 32;
    const GRID_CELLS: usize = GRID_N * GRID_N;
    var cell_counts: [GRID_CELLS]u32 = @splat(0);
    const span_x = @max(1e-6, g_maxx - g_minx);
    const span_y = @max(1e-6, g_maxy - g_miny);
    const inv_dx = @as(f64, @floatFromInt(GRID_N)) / span_x;
    const inv_dy = @as(f64, @floatFromInt(GRID_N)) / span_y;

    for (ptri) |pt| {
        if (!pt.front) continue;
        const cx0: usize = @intFromFloat(std.math.clamp(@floor((pt.minx - g_minx) * inv_dx), 0.0, @as(f64, @floatFromInt(GRID_N - 1))));
        const cx1: usize = @intFromFloat(std.math.clamp(@floor((pt.maxx - g_minx) * inv_dx), 0.0, @as(f64, @floatFromInt(GRID_N - 1))));
        const cy0: usize = @intFromFloat(std.math.clamp(@floor((pt.miny - g_miny) * inv_dy), 0.0, @as(f64, @floatFromInt(GRID_N - 1))));
        const cy1: usize = @intFromFloat(std.math.clamp(@floor((pt.maxy - g_miny) * inv_dy), 0.0, @as(f64, @floatFromInt(GRID_N - 1))));
        var cy = cy0;
        while (cy <= cy1) : (cy += 1) {
            var cx = cx0;
            while (cx <= cx1) : (cx += 1) {
                cell_counts[cy * GRID_N + cx] += 1;
            }
        }
    }

    var cell_offsets: [GRID_CELLS + 1]u32 = undefined;
    var total_refs: u32 = 0;
    for (0..GRID_CELLS) |c| {
        cell_offsets[c] = total_refs;
        total_refs += cell_counts[c];
        cell_counts[c] = 0;
    }
    cell_offsets[GRID_CELLS] = total_refs;

    const grid_tris = try allocator.alloc(u32, total_refs);
    defer allocator.free(grid_tris);

    for (ptri, 0..) |pt, ti| {
        if (!pt.front) continue;
        const cx0: usize = @intFromFloat(std.math.clamp(@floor((pt.minx - g_minx) * inv_dx), 0.0, @as(f64, @floatFromInt(GRID_N - 1))));
        const cx1: usize = @intFromFloat(std.math.clamp(@floor((pt.maxx - g_minx) * inv_dx), 0.0, @as(f64, @floatFromInt(GRID_N - 1))));
        const cy0: usize = @intFromFloat(std.math.clamp(@floor((pt.miny - g_miny) * inv_dy), 0.0, @as(f64, @floatFromInt(GRID_N - 1))));
        const cy1: usize = @intFromFloat(std.math.clamp(@floor((pt.maxy - g_miny) * inv_dy), 0.0, @as(f64, @floatFromInt(GRID_N - 1))));
        var cy = cy0;
        while (cy <= cy1) : (cy += 1) {
            var cx = cx0;
            while (cx <= cx1) : (cx += 1) {
                const cell = cy * GRID_N + cx;
                grid_tris[cell_offsets[cell] + cell_counts[cell]] = @intCast(ti);
                cell_counts[cell] += 1;
            }
        }
    }

    const tri_stamp = try allocator.alloc(u32, ptri.len);
    defer allocator.free(tri_stamp);
    @memset(tri_stamp, 0);
    var cur_stamp: u32 = 0;

    var out: std.ArrayList(HlrSeg) = .empty;
    errdefer out.deinit(allocator);

    const depth_eps: f64 = 1e-6;
    const merge_eps: f64 = 1e-6;

    for (mesh.edges.items) |edg| {
        if ((edg.flags & edge_mask) == 0) continue;
        const pa = projectPoint(view, mesh.verts.items[edg.v0]);
        const pb = projectPoint(view, mesh.verts.items[edg.v1]);
        if (@abs(pb.x - pa.x) < 1e-9 and @abs(pb.y - pa.y) < 1e-9) continue;

        const ebminx = @min(pa.x, pb.x);
        const ebmaxx = @max(pa.x, pb.x);
        const ebminy = @min(pa.y, pb.y);
        const ebmaxy = @max(pa.y, pb.y);

        var occ_lo: [128]f64 = undefined;
        var occ_hi: [128]f64 = undefined;
        var n_occ: usize = 0;

        cur_stamp +%= 1;
        if (cur_stamp == 0) {
            @memset(tri_stamp, 0);
            cur_stamp = 1;
        }

        if (total_refs > 0 and ebmaxx >= g_minx - 1e-9 and ebminx <= g_maxx + 1e-9 and ebmaxy >= g_miny - 1e-9 and ebminy <= g_maxy + 1e-9) {
            const cx0: usize = @intFromFloat(std.math.clamp(@floor((ebminx - g_minx) * inv_dx), 0.0, @as(f64, @floatFromInt(GRID_N - 1))));
            const cx1: usize = @intFromFloat(std.math.clamp(@floor((ebmaxx - g_minx) * inv_dx), 0.0, @as(f64, @floatFromInt(GRID_N - 1))));
            const cy0: usize = @intFromFloat(std.math.clamp(@floor((ebminy - g_miny) * inv_dy), 0.0, @as(f64, @floatFromInt(GRID_N - 1))));
            const cy1: usize = @intFromFloat(std.math.clamp(@floor((ebmaxy - g_miny) * inv_dy), 0.0, @as(f64, @floatFromInt(GRID_N - 1))));

            var cy = cy0;
            while (cy <= cy1) : (cy += 1) {
                var cx = cx0;
                while (cx <= cx1) : (cx += 1) {
                    const cell = cy * GRID_N + cx;
                    const start = cell_offsets[cell];
                    const end = cell_offsets[cell + 1];
                    for (grid_tris[start..end]) |t_idx| {
                        if (tri_stamp[t_idx] == cur_stamp) continue;
                        tri_stamp[t_idx] = cur_stamp;
                        if (t_idx == edg.tri_a or t_idx == edg.tri_b) continue;
                        const pt = ptri[t_idx];
                        if (pt.maxx < ebminx - 1e-9 or pt.minx > ebmaxx + 1e-9) continue;
                        if (pt.maxy < ebminy - 1e-9 or pt.miny > ebmaxy + 1e-9) continue;

                        var tlo: f64 = 0;
                        var thi: f64 = 0;
                        if (!clipSegmentToTri(pa.x, pa.y, pb.x, pb.y, pt, &tlo, &thi)) continue;

                        const tmid = 0.5 * (tlo + thi);
                        const mx = pa.x + tmid * (pb.x - pa.x);
                        const my = pa.y + tmid * (pb.y - pa.y);
                        const edge_z = pa.z + tmid * (pb.z - pa.z);
                        const tri_z = triDepthAt(pt, mx, my);
                        if (edge_z > tri_z + depth_eps and n_occ < 128) {
                            occ_lo[n_occ] = tlo;
                            occ_hi[n_occ] = thi;
                            n_occ += 1;
                        }
                    }
                }
            }
        }

        // Insertion sort intervals
        var i: usize = 1;
        while (i < n_occ) : (i += 1) {
            const lo = occ_lo[i];
            const hi = occ_hi[i];
            var j = i;
            while (j > 0 and occ_lo[j - 1] > lo) : (j -= 1) {
                occ_lo[j] = occ_lo[j - 1];
                occ_hi[j] = occ_hi[j - 1];
            }
            occ_lo[j] = lo;
            occ_hi[j] = hi;
        }

        var merged_lo: [128]f64 = undefined;
        var merged_hi: [128]f64 = undefined;
        var n_merged: usize = 0;
        for (0..n_occ) |idx| {
            if (n_merged > 0 and occ_lo[idx] <= merged_hi[n_merged - 1] + merge_eps) {
                if (occ_hi[idx] > merged_hi[n_merged - 1]) merged_hi[n_merged - 1] = occ_hi[idx];
            } else {
                merged_lo[n_merged] = occ_lo[idx];
                merged_hi[n_merged] = occ_hi[idx];
                n_merged += 1;
            }
        }

        var cursor: f64 = 0.0;
        for (0..n_merged + 1) |mi| {
            var seg_lo: f64 = 0;
            var seg_hi: f64 = 0;
            var vis: bool = true;
            if (mi < n_merged) {
                if (merged_lo[mi] > cursor + merge_eps) {
                    const s_lo = cursor;
                    const s_hi = merged_lo[mi];
                    try out.append(allocator, .{
                        .ax = pa.x + s_lo * (pb.x - pa.x),
                        .ay = pa.y + s_lo * (pb.y - pa.y),
                        .bx = pa.x + s_hi * (pb.x - pa.x),
                        .by = pa.y + s_hi * (pb.y - pa.y),
                        .visible = true,
                    });
                }
                seg_lo = merged_lo[mi];
                seg_hi = merged_hi[mi];
                vis = false;
                cursor = merged_hi[mi];
            } else {
                if (cursor >= 1.0 - merge_eps) break;
                seg_lo = cursor;
                seg_hi = 1.0;
                vis = true;
            }
            if (!vis and !include_hidden) continue;
            try out.append(allocator, .{
                .ax = pa.x + seg_lo * (pb.x - pa.x),
                .ay = pa.y + seg_lo * (pb.y - pa.y),
                .bx = pa.x + seg_hi * (pb.x - pa.x),
                .by = pa.y + seg_hi * (pb.y - pa.y),
                .visible = vis,
            });
        }
    }

    return out;
}

/// Export HLR segments to clean engineering SVG (semantic visible/hidden layers).
pub fn exportSvg(allocator: std.mem.Allocator, segs: []const HlrSeg, scale: f64) ![]u8 {
    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(allocator);
    try buf.ensureTotalCapacity(allocator, 512 + segs.len * 76);

    var minx: f64 = 1e300;
    var maxx: f64 = -1e300;
    var miny: f64 = 1e300;
    var maxy: f64 = -1e300;
    for (segs) |s| {
        minx = @min(minx, @min(s.ax, s.bx) * scale);
        maxx = @max(maxx, @max(s.ax, s.bx) * scale);
        miny = @min(miny, @min(s.ay, s.by) * scale);
        maxy = @max(maxy, @max(s.ay, s.by) * scale);
    }
    if (segs.len == 0) {
        minx = 0;
        maxx = 100;
        miny = 0;
        maxy = 100;
    }
    const pad: f64 = @max(2.0, 0.08 * @max(maxx - minx, maxy - miny));
    const vx = minx - pad;
    const vy = -maxy - pad;
    const vw = (maxx - minx) + 2.0 * pad;
    const vh = (maxy - miny) + 2.0 * pad;

    try buf.print(allocator,
        \\<?xml version="1.0" encoding="UTF-8"?>
        \\<svg xmlns="http://www.w3.org/2000/svg" viewBox="{d:.3} {d:.3} {d:.3} {d:.3}" width="{d:.2}mm" height="{d:.2}mm">
        \\  <g id="hidden" stroke="#71717A" stroke-width="0.25" stroke-dasharray="1.5 1.0" fill="none" stroke-linecap="round">
        \\
    , .{ vx, vy, vw, vh, vw, vh });
    for (segs) |s| {
        if (s.visible) continue;
        try buf.print(allocator, "    <line x1=\"{d:.4}\" y1=\"{d:.4}\" x2=\"{d:.4}\" y2=\"{d:.4}\"/>\n", .{
            s.ax * scale, -s.ay * scale, s.bx * scale, -s.by * scale,
        });
    }
    try buf.appendSlice(allocator, "  </g>\n  <g id=\"visible\" stroke=\"#18181B\" stroke-width=\"0.45\" fill=\"none\" stroke-linecap=\"round\">\n");
    for (segs) |s| {
        if (!s.visible) continue;
        try buf.print(allocator, "    <line x1=\"{d:.4}\" y1=\"{d:.4}\" x2=\"{d:.4}\" y2=\"{d:.4}\"/>\n", .{
            s.ax * scale, -s.ay * scale, s.bx * scale, -s.by * scale,
        });
    }
    try buf.appendSlice(allocator, "  </g>\n</svg>\n");
    return buf.toOwnedSlice(allocator);
}

/// Export HLR segments to AutoCAD R12 ASCII DXF (VISIBLE & HIDDEN layers).
pub fn exportDxf(allocator: std.mem.Allocator, segs: []const HlrSeg, scale: f64) ![]u8 {
    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(allocator);
    try buf.ensureTotalCapacity(allocator, 128 + segs.len * 96);

    try buf.appendSlice(allocator,
        \\0
        \\SECTION
        \\2
        \\ENTITIES
        \\
    );
    for (segs) |s| {
        const layer = if (s.visible) "VISIBLE" else "HIDDEN";
        const ltype = if (s.visible) "CONTINUOUS" else "DASHED";
        try buf.print(allocator,
            \\0
            \\LINE
            \\8
            \\{s}
            \\6
            \\{s}
            \\10
            \\{d:.5}
            \\20
            \\{d:.5}
            \\30
            \\0.0
            \\11
            \\{d:.5}
            \\21
            \\{d:.5}
            \\31
            \\0.0
            \\
        , .{ layer, ltype, s.ax * scale, s.ay * scale, s.bx * scale, s.by * scale });
    }
    try buf.appendSlice(allocator, "0\nENDSEC\n0\nEOF\n");
    return buf.toOwnedSlice(allocator);
}

test "a3drlib Zig port: cube HLR suppresses 6 diagonals and separates visible vs hidden edges" {
    const alloc = std.testing.allocator;
    const pos = [_]f32{
        0, 0, 0,  10, 0, 0,  10, 10, 0,  0, 10, 0,
        0, 0, 10, 10, 0, 10, 10, 10, 10, 0, 10, 10,
    };
    const idx = [_]u32{
        0, 2, 1, 0, 3, 2, // bottom
        4, 5, 6, 4, 6, 7, // top
        0, 1, 5, 0, 5, 4, // front
        2, 3, 7, 2, 7, 6, // back
        1, 2, 6, 1, 6, 5, // right
        3, 0, 4, 3, 4, 7, // left
    };
    var mesh = try PartEdgeMesh.buildFromTessellation(alloc, &pos, &idx, null, 25.0);
    defer mesh.deinit();

    // Cube has 18 total edges: 12 sharp creases + 6 planar face diagonals (flags == 0)
    try std.testing.expectEqual(@as(usize, 18), mesh.edges.items.len);
    var n_crease: usize = 0;
    var n_diag: usize = 0;
    for (mesh.edges.items) |e| {
        if ((e.flags & EDGE_CREASE) != 0) n_crease += 1;
        if (e.flags == 0) n_diag += 1;
    }
    try std.testing.expectEqual(@as(usize, 12), n_crease);
    try std.testing.expectEqual(@as(usize, 6), n_diag);

    const view = ViewBasis.fromPreset(.iso);
    var segs = try computeHlr(alloc, &mesh, view, EDGE_ALL_PART, true);
    defer segs.deinit(alloc);
    try std.testing.expectEqual(@as(usize, 12), segs.items.len);

    var vis: usize = 0;
    var hid: usize = 0;
    for (segs.items) |s| {
        if (s.visible) vis += 1 else hid += 1;
    }
    try std.testing.expectEqual(@as(usize, 9), vis);
    try std.testing.expectEqual(@as(usize, 3), hid);

    // Verify hidden_off toggle emits only 9 visible segments
    var segs_vis = try computeHlr(alloc, &mesh, view, EDGE_ALL_PART, false);
    defer segs_vis.deinit(alloc);
    try std.testing.expectEqual(@as(usize, 9), segs_vis.items.len);

    const svg = try exportSvg(alloc, segs.items, 1.0);
    defer alloc.free(svg);
    try std.testing.expect(std.mem.indexOf(u8, svg, "id=\"visible\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, svg, "id=\"hidden\"") != null);

    const dxf = try exportDxf(alloc, segs.items, 1.0);
    defer alloc.free(dxf);
    try std.testing.expect(std.mem.indexOf(u8, dxf, "VISIBLE") != null);
    try std.testing.expect(std.mem.indexOf(u8, dxf, "HIDDEN") != null);
}
