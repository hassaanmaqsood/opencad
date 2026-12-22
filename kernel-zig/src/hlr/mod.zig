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
pub const EDGE_CENTERLINE: u8 = 0x10;
pub const EDGE_ALL_PART: u8 = EDGE_BOUNDARY | EDGE_CREASE | EDGE_BREP_EXPLICIT | EDGE_SILHOUETTE;
pub const EDGE_ALL_WITH_CENTERLINES: u8 = EDGE_ALL_PART | EDGE_CENTERLINE;

pub const HlrLayer = enum(u8) {
    visible = 0,
    hidden = 1,
    silhouette = 2,
    centerline = 3,
};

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
        // OpenCAD & Three.js Studio operate in canonical Z-up world coordinates
        var world_up = Vec3{ .x = 0, .y = 0, .z = 1 };
        if (@abs(d.dot(world_up)) > 0.999) {
            world_up = .{ .x = 0, .y = 1, .z = 0 };
        }
        const r = world_up.cross(d).normalize();
        const u = d.cross(r).normalize();
        return .{ .right = r, .up = u, .dir = d };
    }

    pub fn fromDirAndUp(dir_in: Vec3, up_in: Vec3) ViewBasis {
        const d = dir_in.normalize();
        const u_ref = up_in.normalize();
        const r_raw = u_ref.cross(d);
        if (@sqrt(r_raw.dot(r_raw)) <= 1e-6) {
            return fromDir(d);
        }
        const r = r_raw.normalize();
        const u = d.cross(r).normalize();
        return .{ .right = r, .up = u, .dir = d };
    }

    pub fn fromPreset(preset: HlrViewPreset) ViewBasis {
        return switch (preset) {
            .front => fromDir(.{ .x = 0, .y = -1, .z = 0 }),
            .top => fromDir(.{ .x = 0, .y = 0, .z = 1 }),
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
    layer: HlrLayer = .visible,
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

        // 1. Spatial vertex welding (quantized to 1e-5 mm with bin-boundary neighbor check
        //    so coincident seam vertices across u=0/u=2pi or boolean cuts always weld within 1e-5 mm)
        const QuantKey = struct { qx: i64, qy: i64, qz: i64 };
        var vmap = std.AutoHashMap(QuantKey, u32).init(allocator);
        defer vmap.deinit();
        try vmap.ensureTotalCapacity(@intCast(n_raw_verts));

        const remap = try allocator.alloc(u32, n_raw_verts);
        defer allocator.free(remap);

        const weld_eps: f64 = 1e-5;
        const weld_eps2: f64 = weld_eps * weld_eps;
        const weld_scale: f64 = 1e5;

        for (0..n_raw_verts) |i| {
            const x: f64 = positions[3 * i];
            const y: f64 = positions[3 * i + 1];
            const z: f64 = positions[3 * i + 2];
            const sx = x * weld_scale;
            const sy = y * weld_scale;
            const sz = z * weld_scale;
            const rx = @round(sx);
            const ry = @round(sy);
            const rz = @round(sz);
            const key = QuantKey{
                .qx = @intFromFloat(rx),
                .qy = @intFromFloat(ry),
                .qz = @intFromFloat(rz),
            };
            if (vmap.get(key)) |existing| {
                remap[i] = existing;
                continue;
            }
            // Check immediate adjacent quantization bins when near a 0.5-cell boundary to prevent
            // f32 seam ulp jitter (e.g. 5e-6 mm across u=0 / u=2pi) from splitting coincident vertices.
            const dx_alt: i64 = if (sx - rx > 0.25) 1 else if (sx - rx < -0.25) -1 else 0;
            const dy_alt: i64 = if (sy - ry > 0.25) 1 else if (sy - ry < -0.25) -1 else 0;
            const dz_alt: i64 = if (sz - rz > 0.25) 1 else if (sz - rz < -0.25) -1 else 0;
            var matched: ?u32 = null;
            if (dx_alt != 0 or dy_alt != 0 or dz_alt != 0) {
                const dxs = [2]i64{ 0, dx_alt };
                const dys = [2]i64{ 0, dy_alt };
                const dzs = [2]i64{ 0, dz_alt };
                outer: for (dxs) |ox| {
                    if (ox != 0 and dx_alt == 0) continue;
                    for (dys) |oy| {
                        if (oy != 0 and dy_alt == 0) continue;
                        for (dzs) |oz| {
                            if (oz != 0 and dz_alt == 0) continue;
                            if (ox == 0 and oy == 0 and oz == 0) continue;
                            if (vmap.get(.{ .qx = key.qx + ox, .qy = key.qy + oy, .qz = key.qz + oz })) |cand| {
                                const cv = mesh.verts.items[cand];
                                const ddx = cv.x - x;
                                const ddy = cv.y - y;
                                const ddz = cv.z - z;
                                if (ddx * ddx + ddy * ddy + ddz * ddz <= weld_eps2) {
                                    matched = cand;
                                    break :outer;
                                }
                            }
                        }
                    }
                }
            }
            if (matched) |m_idx| {
                remap[i] = m_idx;
            } else {
                const idx: u32 = @intCast(mesh.verts.items.len);
                try mesh.verts.append(allocator, .{ .x = x, .y = y, .z = z });
                try vmap.put(key, idx);
                remap[i] = idx;
            }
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

        // 2. O(1) undirected spatial edge adjacency hash map
        const EdgeKey = struct { lo: u32, hi: u32 };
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
                const ek = EdgeKey{ .lo = @min(p[0], p[1]), .hi = @max(p[0], p[1]) };
                if (emap.get(ek)) |ex_idx| {
                    if (mesh.edges.items[ex_idx].tri_b == NONE_IDX) {
                        mesh.edges.items[ex_idx].tri_b = t_idx;
                        mesh.edges.items[ex_idx].flags &= ~EDGE_BOUNDARY;
                    }
                } else {
                    const ei: u32 = @intCast(mesh.edges.items.len);
                    try mesh.edges.append(allocator, .{
                        .v0 = p[0],
                        .v1 = p[1],
                        .tri_a = t_idx,
                        .tri_b = NONE_IDX,
                        .flags = EDGE_BOUNDARY,
                    });
                    try emap.put(ek, ei);
                }
            }
        }

        // 3. Position-welded geometric dihedral classification:
        //    - Reject strictly coplanar edges (theta < 1.0 deg) even if TopoId differs
        //    - Reject smooth parametric seams (theta < crease_angle_deg)
        //    - Only classify EDGE_CREASE / EDGE_BREP_EXPLICIT on genuine geometric creases
        const coplanar_eps_rad: f64 = 1.0 * (std.math.pi / 180.0);
        const crease_rad: f64 = @max(crease_angle_deg, 1.0) * (std.math.pi / 180.0);
        const has_fids = kept_fids.items.len == mesh.tris.items.len;
        for (mesh.edges.items) |*e| {
            if ((e.flags & EDGE_BOUNDARY) != 0) continue;
            const na = mesh.normals.items[e.tri_a];
            const nb = mesh.normals.items[e.tri_b];
            if (na.dot(na) < 1e-12 or nb.dot(nb) < 1e-12) continue;
            const theta = std.math.acos(std.math.clamp(na.dot(nb), -1.0, 1.0));
            if (theta < coplanar_eps_rad) continue;
            if (theta >= crease_rad) {
                e.flags |= EDGE_CREASE;
                if (has_fids and !std.meta.eql(kept_fids.items[e.tri_a], kept_fids.items[e.tri_b])) {
                    e.flags |= EDGE_BREP_EXPLICIT;
                }
            }
        }

        return mesh;
    }

    pub fn classifySilhouettes(self: *PartEdgeMesh, view_dir: Vec3) void {
        const cos_coplanar = @cos(1.0 * (std.math.pi / 180.0));
        for (self.edges.items) |*e| {
            e.flags &= ~EDGE_SILHOUETTE;
            if ((e.flags & EDGE_BOUNDARY) != 0) continue;
            const na = self.normals.items[e.tri_a];
            const nb = self.normals.items[e.tri_b];
            // Strictly coplanar faces cannot form a geometric silhouette
            if (na.dot(nb) > cos_coplanar) continue;
            const da = na.dot(view_dir);
            const db = nb.dot(view_dir);
            if ((da > 1e-9 and db <= 1e-9) or (db > 1e-9 and da <= 1e-9)) {
                e.flags |= EDGE_SILHOUETTE;
            }
        }
    }

    pub fn countBoundaryEdges(self: *const PartEdgeMesh) u32 {
        var count: u32 = 0;
        for (self.edges.items) |e| {
            if ((e.flags & EDGE_BOUNDARY) != 0) count += 1;
        }
        return count;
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

        const active_flags = edg.flags & edge_mask;
        const is_sil_only = ((active_flags & EDGE_SILHOUETTE) != 0) and
            ((active_flags & (EDGE_BOUNDARY | EDGE_CREASE | EDGE_BREP_EXPLICIT)) == 0);
        const vis_layer: HlrLayer = if (is_sil_only) .silhouette else .visible;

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
                        .layer = vis_layer,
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
                .layer = if (vis) vis_layer else .hidden,
            });
        }
    }

    if ((edge_mask & EDGE_CENTERLINE) != 0) {
        try appendCenterlines(allocator, mesh, view, &out);
    }

    return out;
}

const DetectedCircle = struct {
    center: Vec3,
    normal: Vec3,
    radius: f64,
};

/// Detect planar circular boundary/crease loops (holes, shafts, cylindrical bosses) and append
/// projected 2D crosshairs and coaxial cylinder axis centerlines onto `.centerline`.
pub fn appendCenterlines(
    allocator: std.mem.Allocator,
    mesh: *const PartEdgeMesh,
    view: ViewBasis,
    out: *std.ArrayList(HlrSeg),
) !void {
    const nv = mesh.verts.items.len;
    if (nv < 8 or mesh.edges.items.len < 8) return;

    // Collect feature adjacency over boundary & crease edges
    var feat_edges: std.ArrayList([2]u32) = .empty;
    defer feat_edges.deinit(allocator);
    for (mesh.edges.items) |e| {
        if ((e.flags & (EDGE_BOUNDARY | EDGE_CREASE)) != 0) {
            try feat_edges.append(allocator, .{ e.v0, e.v1 });
        }
    }
    if (feat_edges.items.len < 8) return;

    const deg = try allocator.alloc(u32, nv);
    defer allocator.free(deg);
    @memset(deg, 0);
    for (feat_edges.items) |fe| {
        deg[fe[0]] += 1;
        deg[fe[1]] += 1;
    }

    // Build simple-cycle lookup (only degree-2 feature chain vertices can form isolated circular rings)
    const n_adj = try allocator.alloc([2]u32, nv);
    defer allocator.free(n_adj);
    @memset(n_adj, .{ NONE_IDX, NONE_IDX });
    for (feat_edges.items) |fe| {
        if (deg[fe[0]] == 2 and deg[fe[1]] == 2) {
            if (n_adj[fe[0]][0] == NONE_IDX) n_adj[fe[0]][0] = fe[1] else n_adj[fe[0]][1] = fe[1];
            if (n_adj[fe[1]][0] == NONE_IDX) n_adj[fe[1]][0] = fe[0] else n_adj[fe[1]][1] = fe[0];
        }
    }

    const visited = try allocator.alloc(bool, nv);
    defer allocator.free(visited);
    @memset(visited, false);

    var loop_pts: std.ArrayList(Vec3) = .empty;
    defer loop_pts.deinit(allocator);
    var circles: std.ArrayList(DetectedCircle) = .empty;
    defer circles.deinit(allocator);

    for (0..nv) |start_i| {
        if (deg[start_i] != 2 or visited[start_i]) continue;
        loop_pts.clearRetainingCapacity();

        var prev: u32 = NONE_IDX;
        var cur: u32 = @intCast(start_i);
        var closed = false;
        while (cur != NONE_IDX and !visited[cur] and loop_pts.items.len < 2048) {
            visited[cur] = true;
            try loop_pts.append(allocator, mesh.verts.items[cur]);
            const nb = n_adj[cur];
            const next_v = if (nb[0] != prev) nb[0] else nb[1];
            if (next_v == @as(u32, @intCast(start_i)) and loop_pts.items.len >= 3) {
                closed = true;
                break;
            }
            prev = cur;
            cur = next_v;
        }
        if (!closed or loop_pts.items.len < 8) continue;

        const pts = loop_pts.items;
        var center = Vec3{ .x = 0, .y = 0, .z = 0 };
        for (pts) |p| {
            center.x += p.x;
            center.y += p.y;
            center.z += p.z;
        }
        const inv_k = 1.0 / @as(f64, @floatFromInt(pts.len));
        center.x *= inv_k;
        center.y *= inv_k;
        center.z *= inv_k;

        // Newell plane normal
        var n_acc = Vec3{ .x = 0, .y = 0, .z = 0 };
        for (0..pts.len) |idx| {
            const p0 = pts[idx].sub(center);
            const p1 = pts[(idx + 1) % pts.len].sub(center);
            const cr = p0.cross(p1);
            n_acc.x += cr.x;
            n_acc.y += cr.y;
            n_acc.z += cr.z;
        }
        const n = n_acc.normalize();
        if (n.dot(n) < 0.5) continue;

        var r_sum: f64 = 0;
        for (pts) |p| {
            const d = p.sub(center);
            r_sum += @sqrt(d.dot(d));
        }
        const radius = r_sum * inv_k;
        if (!(radius > 0.25)) continue;

        var is_circle = true;
        for (pts) |p| {
            const d = p.sub(center);
            const dist = @sqrt(d.dot(d));
            const plane_off = @abs(d.dot(n));
            if (@abs(dist - radius) > 0.03 * radius or plane_off > 0.03 * radius) {
                is_circle = false;
                break;
            }
        }
        if (!is_circle) continue;

        var dup_c = false;
        for (circles.items) |ex| {
            const dc = ex.center.sub(center);
            if (dc.dot(dc) < 0.01 and @abs(ex.radius - radius) < 0.05 and @abs(ex.normal.dot(n)) > 0.98) {
                dup_c = true;
                break;
            }
        }
        if (!dup_c) {
            try circles.append(allocator, .{ .center = center, .normal = n, .radius = radius });
        }
    }

    for (circles.items) |c| {
        const up_ref = if (@abs(c.normal.z) < 0.9) Vec3{ .x = 0, .y = 0, .z = 1 } else Vec3{ .x = 1, .y = 0, .z = 0 };
        const b1 = up_ref.cross(c.normal).normalize();
        const b2 = c.normal.cross(b1).normalize();
        const span = c.radius * 1.15;

        const a0 = projectPoint(view, .{ .x = c.center.x - b1.x * span, .y = c.center.y - b1.y * span, .z = c.center.z - b1.z * span });
        const a1 = projectPoint(view, .{ .x = c.center.x + b1.x * span, .y = c.center.y + b1.y * span, .z = c.center.z + b1.z * span });
        if (@abs(a1.x - a0.x) > 1e-6 or @abs(a1.y - a0.y) > 1e-6) {
            try out.append(allocator, .{ .ax = a0.x, .ay = a0.y, .bx = a1.x, .by = a1.y, .visible = true, .layer = .centerline });
        }

        const c0 = projectPoint(view, .{ .x = c.center.x - b2.x * span, .y = c.center.y - b2.y * span, .z = c.center.z - b2.z * span });
        const c1 = projectPoint(view, .{ .x = c.center.x + b2.x * span, .y = c.center.y + b2.y * span, .z = c.center.z + b2.z * span });
        if (@abs(c1.x - c0.x) > 1e-6 or @abs(c1.y - c0.y) > 1e-6) {
            try out.append(allocator, .{ .ax = c0.x, .ay = c0.y, .bx = c1.x, .by = c1.y, .visible = true, .layer = .centerline });
        }
    }

    // Emit coaxial shaft / hole axis lines connecting matching circular end-rings
    for (0..circles.items.len) |i| {
        for (i + 1..circles.items.len) |j| {
            const ci = circles.items[i];
            const cj = circles.items[j];
            if (@abs(ci.normal.dot(cj.normal)) < 0.99) continue;
            if (@abs(ci.radius - cj.radius) > 0.05 * @max(ci.radius, cj.radius)) continue;
            const delta = cj.center.sub(ci.center);
            const ax_dist = @abs(delta.dot(ci.normal));
            if (ax_dist < 0.2 * ci.radius) continue;
            const perp_vec = delta.sub(.{ .x = ci.normal.x * delta.dot(ci.normal), .y = ci.normal.y * delta.dot(ci.normal), .z = ci.normal.z * delta.dot(ci.normal) });
            if (@sqrt(perp_vec.dot(perp_vec)) > 0.05 * ci.radius) continue;
            const p0 = projectPoint(view, ci.center);
            const p1 = projectPoint(view, cj.center);
            if (@abs(p1.x - p0.x) > 1e-6 or @abs(p1.y - p0.y) > 1e-6) {
                try out.append(allocator, .{ .ax = p0.x, .ay = p0.y, .bx = p1.x, .by = p1.y, .visible = true, .layer = .centerline });
            }
        }
    }
}

/// Export HLR segments to 4-layer semantic engineering SVG (hidden, centerline, visible, silhouette).
pub fn exportSvg(allocator: std.mem.Allocator, segs: []const HlrSeg, scale: f64) ![]u8 {
    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(allocator);
    try buf.ensureTotalCapacity(allocator, 768 + segs.len * 76);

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
        if (s.layer != .hidden) continue;
        try buf.print(allocator, "    <line x1=\"{d:.4}\" y1=\"{d:.4}\" x2=\"{d:.4}\" y2=\"{d:.4}\"/>\n", .{
            s.ax * scale, -s.ay * scale, s.bx * scale, -s.by * scale,
        });
    }
    try buf.appendSlice(allocator, "  </g>\n  <g id=\"centerline\" stroke=\"#0C71E4\" stroke-width=\"0.22\" stroke-dasharray=\"4.0 1.2 1.0 1.2\" fill=\"none\" stroke-linecap=\"round\">\n");
    for (segs) |s| {
        if (s.layer != .centerline) continue;
        try buf.print(allocator, "    <line x1=\"{d:.4}\" y1=\"{d:.4}\" x2=\"{d:.4}\" y2=\"{d:.4}\"/>\n", .{
            s.ax * scale, -s.ay * scale, s.bx * scale, -s.by * scale,
        });
    }
    try buf.appendSlice(allocator, "  </g>\n  <g id=\"visible\" stroke=\"#18181B\" stroke-width=\"0.45\" fill=\"none\" stroke-linecap=\"round\">\n");
    for (segs) |s| {
        if (s.layer != .visible) continue;
        try buf.print(allocator, "    <line x1=\"{d:.4}\" y1=\"{d:.4}\" x2=\"{d:.4}\" y2=\"{d:.4}\"/>\n", .{
            s.ax * scale, -s.ay * scale, s.bx * scale, -s.by * scale,
        });
    }
    try buf.appendSlice(allocator, "  </g>\n  <g id=\"silhouette\" stroke=\"#09090B\" stroke-width=\"0.60\" fill=\"none\" stroke-linecap=\"round\">\n");
    for (segs) |s| {
        if (s.layer != .silhouette) continue;
        try buf.print(allocator, "    <line x1=\"{d:.4}\" y1=\"{d:.4}\" x2=\"{d:.4}\" y2=\"{d:.4}\"/>\n", .{
            s.ax * scale, -s.ay * scale, s.bx * scale, -s.by * scale,
        });
    }
    try buf.appendSlice(allocator, "  </g>\n</svg>\n");
    return buf.toOwnedSlice(allocator);
}

/// Export HLR segments to AutoCAD R12 ASCII DXF with semantic VISIBLE, HIDDEN, SILHOUETTE, and CENTERLINE layers.
pub fn exportDxf(allocator: std.mem.Allocator, segs: []const HlrSeg, scale: f64) ![]u8 {
    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(allocator);
    try buf.ensureTotalCapacity(allocator, 512 + segs.len * 96);

    try buf.appendSlice(allocator,
        \\0
        \\SECTION
        \\2
        \\TABLES
        \\0
        \\TABLE
        \\2
        \\LTYPE
        \\70
        \\3
        \\0
        \\LTYPE
        \\2
        \\CONTINUOUS
        \\70
        \\0
        \\3
        \\Solid line
        \\72
        \\65
        \\73
        \\0
        \\40
        \\0.0
        \\0
        \\LTYPE
        \\2
        \\DASHED
        \\70
        \\0
        \\3
        \\Dashed line
        \\72
        \\65
        \\73
        \\2
        \\40
        \\2.5
        \\49
        \\1.5
        \\49
        \\-1.0
        \\0
        \\LTYPE
        \\2
        \\CENTER
        \\70
        \\0
        \\3
        \\Centerline
        \\72
        \\65
        \\73
        \\4
        \\40
        \\6.2
        \\49
        \\3.0
        \\49
        \\-1.0
        \\49
        \\1.2
        \\49
        \\-1.0
        \\0
        \\ENDTAB
        \\0
        \\TABLE
        \\2
        \\LAYER
        \\70
        \\4
        \\0
        \\LAYER
        \\2
        \\VISIBLE
        \\70
        \\0
        \\62
        \\7
        \\6
        \\CONTINUOUS
        \\0
        \\LAYER
        \\2
        \\HIDDEN
        \\70
        \\0
        \\62
        \\8
        \\6
        \\DASHED
        \\0
        \\LAYER
        \\2
        \\SILHOUETTE
        \\70
        \\0
        \\62
        \\7
        \\6
        \\CONTINUOUS
        \\0
        \\LAYER
        \\2
        \\CENTERLINE
        \\70
        \\0
        \\62
        \\5
        \\6
        \\CENTER
        \\0
        \\ENDTAB
        \\0
        \\ENDSEC
        \\0
        \\SECTION
        \\2
        \\ENTITIES
        \\
    );
    for (segs) |s| {
        const layer = switch (s.layer) {
            .visible => "VISIBLE",
            .hidden => "HIDDEN",
            .silhouette => "SILHOUETTE",
            .centerline => "CENTERLINE",
        };
        const ltype = switch (s.layer) {
            .visible, .silhouette => "CONTINUOUS",
            .hidden => "DASHED",
            .centerline => "CENTER",
        };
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

test "a3drlib Zig port: 4-layer SVG/DXF emits VISIBLE, HIDDEN, SILHOUETTE, and CENTERLINE for cylindrical loops" {
    const alloc = std.testing.allocator;
    // Build a 16-sided closed hexagonal/16-gon cylinder along Z
    const N: usize = 16;
    const R: f64 = 10.0;
    const H: f64 = 20.0;
    var pos_list: std.ArrayList(f32) = .empty;
    defer pos_list.deinit(alloc);
    var idx_list: std.ArrayList(u32) = .empty;
    defer idx_list.deinit(alloc);

    // bottom center 0, top center 1, bottom ring 2..2+N-1, top ring 2+N..2+2N-1
    try pos_list.appendSlice(alloc, &[_]f32{ 0, 0, 0, 0, 0, @floatCast(H) });
    for (0..N) |i| {
        const th = (2.0 * std.math.pi * @as(f64, @floatFromInt(i))) / @as(f64, @floatFromInt(N));
        try pos_list.appendSlice(alloc, &[_]f32{ @floatCast(R * @cos(th)), @floatCast(R * @sin(th)), 0 });
    }
    for (0..N) |i| {
        const th = (2.0 * std.math.pi * @as(f64, @floatFromInt(i))) / @as(f64, @floatFromInt(N));
        try pos_list.appendSlice(alloc, &[_]f32{ @floatCast(R * @cos(th)), @floatCast(R * @sin(th)), @floatCast(H) });
    }
    for (0..N) |i| {
        const b0: u32 = @intCast(2 + i);
        const b1: u32 = @intCast(2 + (i + 1) % N);
        const t0: u32 = @intCast(2 + N + i);
        const t1: u32 = @intCast(2 + N + (i + 1) % N);
        try idx_list.appendSlice(alloc, &[_]u32{ 0, b1, b0 });
        try idx_list.appendSlice(alloc, &[_]u32{ 1, t0, t1 });
        try idx_list.appendSlice(alloc, &[_]u32{ b0, b1, t1 });
        try idx_list.appendSlice(alloc, &[_]u32{ b0, t1, t0 });
    }

    var mesh = try PartEdgeMesh.buildFromTessellation(alloc, pos_list.items, idx_list.items, null, 25.0);
    defer mesh.deinit();

    const view = ViewBasis.fromPreset(.iso);
    var segs = try computeHlr(alloc, &mesh, view, EDGE_ALL_WITH_CENTERLINES, true);
    defer segs.deinit(alloc);

    var n_vis: usize = 0;
    var n_hid: usize = 0;
    var n_sil: usize = 0;
    var n_cl: usize = 0;
    for (segs.items) |s| {
        switch (s.layer) {
            .visible => n_vis += 1,
            .hidden => n_hid += 1,
            .silhouette => n_sil += 1,
            .centerline => n_cl += 1,
        }
    }
    try std.testing.expect(n_vis > 0);
    try std.testing.expect(n_hid > 0);
    try std.testing.expect(n_sil > 0);
    try std.testing.expect(n_cl >= 4);

    const svg = try exportSvg(alloc, segs.items, 1.0);
    defer alloc.free(svg);
    try std.testing.expect(std.mem.indexOf(u8, svg, "id=\"silhouette\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, svg, "id=\"centerline\"") != null);

    const dxf = try exportDxf(alloc, segs.items, 1.0);
    defer alloc.free(dxf);
    try std.testing.expect(std.mem.indexOf(u8, dxf, "SILHOUETTE") != null);
    try std.testing.expect(std.mem.indexOf(u8, dxf, "CENTERLINE") != null);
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

test "a3drlib Zig port: Z-up ViewBasis presets and custom camera match Three.js Studio" {
    const front = ViewBasis.fromPreset(.front);
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), front.right.x, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), front.up.z, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, -1.0), front.dir.y, 1e-9);

    const top = ViewBasis.fromPreset(.top);
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), top.right.x, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), top.up.y, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), top.dir.z, 1e-9);

    const right = ViewBasis.fromPreset(.right);
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), right.right.y, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), right.up.z, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), right.dir.x, 1e-9);

    const custom = ViewBasis.fromDirAndUp(.{ .x = 0, .y = -1, .z = 0 }, .{ .x = 0, .y = 0, .z = 1 });
    try std.testing.expectApproxEqAbs(front.right.x, custom.right.x, 1e-9);
    try std.testing.expectApproxEqAbs(front.up.z, custom.up.z, 1e-9);
}

test "a3drlib Zig port: EDGE_SILHOUETTE emits 6 silhouette segments on cube contour" {
    const alloc = std.testing.allocator;
    const pos = [_]f32{
        0, 0, 0,  10, 0, 0,  10, 10, 0,  0, 10, 0,
        0, 0, 10, 10, 0, 10, 10, 10, 10, 0, 10, 10,
    };
    const idx = [_]u32{
        0, 2, 1, 0, 3, 2,
        4, 5, 6, 4, 6, 7,
        0, 1, 5, 0, 5, 4,
        2, 3, 7, 2, 7, 6,
        1, 2, 6, 1, 6, 5,
        3, 0, 4, 3, 4, 7,
    };
    var mesh = try PartEdgeMesh.buildFromTessellation(alloc, &pos, &idx, null, 25.0);
    defer mesh.deinit();

    const view = ViewBasis.fromPreset(.iso);
    var segs = try computeHlr(alloc, &mesh, view, EDGE_SILHOUETTE, false);
    defer segs.deinit(alloc);

    try std.testing.expectEqual(@as(usize, 6), segs.items.len);
    for (segs.items) |s| {
        try std.testing.expect(s.visible);
        try std.testing.expectEqual(HlrLayer.silhouette, s.layer);
    }
}

test "test_hlr_no_coplanar_or_seam_edges" {
    const alloc = std.testing.allocator;
    const section_mod = @import("section.zig");
    const raster_mod = @import("raster.zig");

    // 1. Planar square plate ([-20, 20] x [-20, 20] x [0, 10]) with circular through-hole (r=8, N=24)
    //    Deliberately assign DIFFERENT TopoIds to adjacent coplanar top/bottom triangles AND
    //    duplicate vertices with 3e-6 mm jitter along the u=0/u=2pi bore seam.
    {
        const N: usize = 24;
        const R: f64 = 8.0;
        const H: f64 = 10.0;
        var pos: std.ArrayList(f32) = .empty;
        defer pos.deinit(alloc);
        var idx: std.ArrayList(u32) = .empty;
        defer idx.deinit(alloc);
        var fids: std.ArrayList(TopoId) = .empty;
        defer fids.deinit(alloc);

        const pushTri = struct {
            fn f(
                a: std.mem.Allocator,
                p: *std.ArrayList(f32),
                ix: *std.ArrayList(u32),
                fd: *std.ArrayList(TopoId),
                v0: [3]f64,
                v1: [3]f64,
                v2: [3]f64,
                fid_idx: u32,
            ) !void {
                const base: u32 = @intCast(p.items.len / 3);
                try p.appendSlice(a, &[_]f32{
                    @floatCast(v0[0]), @floatCast(v0[1]), @floatCast(v0[2]),
                    @floatCast(v1[0]), @floatCast(v1[1]), @floatCast(v1[2]),
                    @floatCast(v2[0]), @floatCast(v2[1]), @floatCast(v2[2]),
                });
                try ix.appendSlice(a, &[_]u32{ base, base + 1, base + 2 });
                try fd.append(a, TopoId.init(1, 1, @intFromEnum(topo_id.SubshapeType.Face), 0, fid_idx));
            }
        }.f;

        // Outer boundary ring mapped onto square [-20, 20]^2 with N segments matching the hole ring
        var outer_pts: [N][2]f64 = undefined;
        var inner_pts: [N][2]f64 = undefined;
        for (0..N) |i| {
            const th = (2.0 * std.math.pi * @as(f64, @floatFromInt(i))) / @as(f64, @floatFromInt(N));
            const c = @cos(th);
            const s = @sin(th);
            inner_pts[i] = .{ R * c, R * s };
            const m = @max(@abs(c), @abs(s));
            outer_pts[i] = .{ 20.0 * (c / m), 20.0 * (s / m) };
        }

        for (0..N) |i| {
            const ni = (i + 1) % N;
            const o0 = outer_pts[i];
            const o1 = outer_pts[ni];
            const h0 = inner_pts[i];
            const h1 = inner_pts[ni];
            // Simulate UV seam vertex duplication + tiny 3e-6 mm f32 jitter on last segment
            const jitter: f64 = if (ni == 0) 3e-6 else 0.0;

            // Top flat face (z = H) with DISTINCT TopoIds per triangle (simulating boolean splits)
            try pushTri(alloc, &pos, &idx, &fids, .{ o0[0], o0[1], H }, .{ o1[0], o1[1], H }, .{ h1[0] + jitter, h1[1], H }, @intCast(100 + 2 * i));
            try pushTri(alloc, &pos, &idx, &fids, .{ o0[0], o0[1], H }, .{ h1[0] + jitter, h1[1], H }, .{ h0[0], h0[1], H }, @intCast(101 + 2 * i));

            // Bottom flat face (z = 0) with DISTINCT TopoIds per triangle
            try pushTri(alloc, &pos, &idx, &fids, .{ o0[0], o0[1], 0 }, .{ h1[0] + jitter, h1[1], 0 }, .{ o1[0], o1[1], 0 }, @intCast(200 + 2 * i));
            try pushTri(alloc, &pos, &idx, &fids, .{ o0[0], o0[1], 0 }, .{ h0[0], h0[1], 0 }, .{ h1[0] + jitter, h1[1], 0 }, @intCast(201 + 2 * i));

            // Outer side wall
            try pushTri(alloc, &pos, &idx, &fids, .{ o0[0], o0[1], 0 }, .{ o1[0], o1[1], 0 }, .{ o1[0], o1[1], H }, @intCast(300 + i));
            try pushTri(alloc, &pos, &idx, &fids, .{ o0[0], o0[1], 0 }, .{ o1[0], o1[1], H }, .{ o0[0], o0[1], H }, @intCast(300 + i));

            // Inner circular bore wall (with distinct TopoId across seam i==0 vs i==N-1)
            const bore_fid: u32 = if (i < N / 2) 400 else 401;
            try pushTri(alloc, &pos, &idx, &fids, .{ h0[0], h0[1], 0 }, .{ h1[0] + jitter, h1[1], H }, .{ h1[0] + jitter, h1[1], 0 }, bore_fid);
            try pushTri(alloc, &pos, &idx, &fids, .{ h0[0], h0[1], 0 }, .{ h0[0], h0[1], H }, .{ h1[0] + jitter, h1[1], H }, bore_fid);
        }

        var mesh = try PartEdgeMesh.buildFromTessellation(alloc, pos.items, idx.items, fids.items, 35.0);
        defer mesh.deinit();
        mesh.classifySilhouettes(ViewBasis.fromPreset(.iso).dir);

        // Must be completely watertight (0 open boundary edges across UV seam!)
        try std.testing.expectEqual(@as(u32, 0), mesh.countBoundaryEdges());

        var stray_top_bot_coplanar: usize = 0;
        var stray_bore_seam_crease: usize = 0;
        for (mesh.edges.items) |e| {
            const va = mesh.verts.items[e.v0];
            const vb = mesh.verts.items[e.v1];
            const na = mesh.normals.items[e.tri_a];
            const nb = mesh.normals.items[e.tri_b];
            const dot_ab = std.math.clamp(na.dot(nb), -1.0, 1.0);
            const theta_deg = std.math.acos(dot_ab) * (180.0 / std.math.pi);

            // Any edge strictly inside top/bottom flat faces (coplanar) must have ZERO flags
            const on_top = @abs(va.z - H) < 1e-3 and @abs(vb.z - H) < 1e-3;
            const on_bot = @abs(va.z) < 1e-3 and @abs(vb.z) < 1e-3;
            if ((on_top or on_bot) and theta_deg < 1.0) {
                if ((e.flags & EDGE_ALL_PART) != 0) stray_top_bot_coplanar += 1;
            }

            // Longitudinal bore wall edges (radius ~ R, spanning Z) must have ZERO crease/explicit/boundary flags
            const ra = @sqrt(va.x * va.x + va.y * va.y);
            const rb = @sqrt(vb.x * vb.x + vb.y * vb.y);
            if (@abs(ra - R) < 0.05 and @abs(rb - R) < 0.05 and @abs(va.z - vb.z) > 1.0) {
                if ((e.flags & (EDGE_BOUNDARY | EDGE_CREASE | EDGE_BREP_EXPLICIT)) != 0) {
                    stray_bore_seam_crease += 1;
                }
            }
        }
        try std.testing.expectEqual(@as(usize, 0), stray_top_bot_coplanar);
        try std.testing.expectEqual(@as(usize, 0), stray_bore_seam_crease);

        // 3. 3D cutaway cap at Z = 5.0 mm must emit ZERO internal triangulation diagonals
        var sliced = try section_mod.sliceMeshByPlane(alloc, pos.items, idx.items, .{ 0, 0, 5.0 }, .{ 0, 0, 1 });
        defer sliced.outline.deinit(alloc);
        var stray_cap_diag: usize = 0;
        for (sliced.outline.items) |seg| {
            const r0 = @sqrt(seg.u0 * seg.u0 + seg.v0 * seg.v0);
            const r1 = @sqrt(seg.u1 * seg.u1 + seg.v1 * seg.v1);
            const on_outer = (@abs(@max(@abs(seg.u0), @abs(seg.v0)) - 20.0) < 0.05) and
                (@abs(@max(@abs(seg.u1), @abs(seg.v1)) - 20.0) < 0.05);
            const on_hole = (@abs(r0 - R) < 0.1) and (@abs(r1 - R) < 0.1);
            if (!on_outer and !on_hole) stray_cap_diag += 1;
        }
        try std.testing.expectEqual(@as(usize, 0), stray_cap_diag);

        const cut_png = try raster_mod.renderCutawayToImage(
            alloc,
            &mesh,
            pos.items,
            idx.items,
            ViewBasis.fromPreset(.iso),
            .{ 0, 0, 5.0 },
            .{ 0, 0, 1 },
            2.0,
            45.0,
            160,
            120,
            .png,
            EDGE_ALL_PART,
            raster_mod.FLAG_SHADED,
        );
        defer alloc.free(cut_png);
        try std.testing.expect(cut_png.len > 64);
    }

    // 2. Smooth helical coil tube (with duplicated u=0/u=2pi seam vertices & distinct TopoIds)
    //    must have ZERO longitudinal seam crease/explicit/boundary edges along the tube wall.
    {
        const NU: usize = 24;
        const NV: usize = 48;
        const R_coil: f64 = 12.0;
        const r_wire: f64 = 1.5;
        const pitch: f64 = 8.0;
        var pos: std.ArrayList(f32) = .empty;
        defer pos.deinit(alloc);
        var idx: std.ArrayList(u32) = .empty;
        defer idx.deinit(alloc);
        var fids: std.ArrayList(TopoId) = .empty;
        defer fids.deinit(alloc);

        const coilPt = struct {
            fn f(iu: usize, iv: usize) [3]f64 {
                const u = (2.0 * std.math.pi * @as(f64, @floatFromInt(iu))) / @as(f64, @floatFromInt(NU));
                const v = @as(f64, @floatFromInt(iv)) / @as(f64, @floatFromInt(NV));
                const phi = 2.0 * std.math.pi * 2.0 * v;
                const rad = R_coil + r_wire * @cos(u);
                const z = pitch * 2.0 * v + r_wire * @sin(u);
                return .{ rad * @cos(phi), rad * @sin(phi), z };
            }
        }.f;

        // Emit tube strips with duplicated vertices at iu==NU (u=2pi) to explicitly test UV seam welding
        for (0..NV) |iv| {
            for (0..NU) |iu| {
                const p00 = coilPt(iu, iv);
                const p10 = coilPt(iu + 1, iv);
                const p11 = coilPt(iu + 1, iv + 1);
                const p01 = coilPt(iu, iv + 1);
                const base: u32 = @intCast(pos.items.len / 3);
                try pos.appendSlice(alloc, &[_]f32{
                    @floatCast(p00[0]), @floatCast(p00[1]), @floatCast(p00[2]),
                    @floatCast(p10[0]), @floatCast(p10[1]), @floatCast(p10[2]),
                    @floatCast(p11[0]), @floatCast(p11[1]), @floatCast(p11[2]),
                    @floatCast(p01[0]), @floatCast(p01[1]), @floatCast(p01[2]),
                });
                try idx.appendSlice(alloc, &[_]u32{ base, base + 1, base + 2, base, base + 2, base + 3 });
                const tid = TopoId.init(2, 2, @intFromEnum(topo_id.SubshapeType.Face), 0, if (iu < NU / 2) 1 else 2);
                try fids.append(alloc, tid);
                try fids.append(alloc, tid);
            }
        }
        // Cap ends so tube is closed
        for ([2]usize{ 0, NV }) |iv_cap| {
            const v = @as(f64, @floatFromInt(iv_cap)) / @as(f64, @floatFromInt(NV));
            const phi = 2.0 * std.math.pi * 2.0 * v;
            const ctr = [3]f64{ R_coil * @cos(phi), R_coil * @sin(phi), pitch * 2.0 * v };
            for (0..NU) |iu| {
                const pa = coilPt(iu, iv_cap);
                const pb = coilPt(iu + 1, iv_cap);
                const base: u32 = @intCast(pos.items.len / 3);
                try pos.appendSlice(alloc, &[_]f32{
                    @floatCast(ctr[0]), @floatCast(ctr[1]), @floatCast(ctr[2]),
                    @floatCast(pa[0]),  @floatCast(pa[1]),  @floatCast(pa[2]),
                    @floatCast(pb[0]),  @floatCast(pb[1]),  @floatCast(pb[2]),
                });
                if (iv_cap == 0) {
                    try idx.appendSlice(alloc, &[_]u32{ base, base + 2, base + 1 });
                } else {
                    try idx.appendSlice(alloc, &[_]u32{ base, base + 1, base + 2 });
                }
                try fids.append(alloc, TopoId.init(2, 2, @intFromEnum(topo_id.SubshapeType.Face), 0, if (iv_cap == 0) 10 else 11));
            }
        }

        var coil_mesh = try PartEdgeMesh.buildFromTessellation(alloc, pos.items, idx.items, fids.items, 35.0);
        defer coil_mesh.deinit();

        try std.testing.expectEqual(@as(u32, 0), coil_mesh.countBoundaryEdges());

        // Every EDGE_CREASE / EDGE_BREP_EXPLICIT on the coil must lie strictly on the two end caps (not along the smooth tube wall!)
        var wall_seam_creases: usize = 0;
        for (coil_mesh.edges.items) |e| {
            if ((e.flags & (EDGE_BOUNDARY | EDGE_CREASE | EDGE_BREP_EXPLICIT)) == 0) continue;
            const va = coil_mesh.verts.items[e.v0];
            const vb = coil_mesh.verts.items[e.v1];
            const near_start = va.z < r_wire + 0.5 and vb.z < r_wire + 0.5;
            const near_end = va.z > pitch * 2.0 - r_wire - 0.5 and vb.z > pitch * 2.0 - r_wire - 0.5;
            if (!near_start and !near_end) wall_seam_creases += 1;
        }
        try std.testing.expectEqual(@as(usize, 0), wall_seam_creases);
    }
}
