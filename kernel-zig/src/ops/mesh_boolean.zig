const std = @import("std");
const config = @import("../config.zig");
const nurbs = @import("../geom/nurbs.zig");
const topo_id = @import("../topo/topo_id.zig");
const predicates = @import("../math/predicates.zig");
const surface_brep = @import("../surface_brep.zig");
const implicit_field = @import("../implicit_field.zig");
const autodiff = @import("../autodiff.zig");

const Vec3d = nurbs.Vec3d;
const TopoId = topo_id.TopoId;
const BRepSolid = surface_brep.BRepSolid;
const FaceCurvature = surface_brep.FaceCurvature;
const IndirectPoint = predicates.IndirectPoint;

inline fn makeEdgeKey(a: u32, b: u32) u64 {
    const lo = @min(a, b);
    const hi = @max(a, b);
    return (@as(u64, lo) << 32) | @as(u64, hi);
}

inline fn normZero(x: f64) f64 {
    return if (x == 0.0) 0.0 else x;
}

inline fn exactPosKey(p: Vec3d) [3]u64 {
    return .{
        @bitCast(normZero(p.x)),
        @bitCast(normZero(p.y)),
        @bitCast(normZero(p.z)),
    };
}

const WorkTri = struct {
    v: [3]u32,
    src_tri: u32,
    operand: u1, // 0 = A, 1 = B
};

const ConstraintSeg = struct {
    v0: u32,
    v1: u32,
    other_tri: u32,
    is_coplanar: bool = false,
};

const LpiKey = struct {
    e_lo: u32,
    e_hi: u32,
    tri: u32,
};

const EdgeEdgeKey = struct {
    ea_lo: u32,
    ea_hi: u32,
    eb_lo: u32,
    eb_hi: u32,
};

const TpiKey = struct {
    t0: u32,
    t1: u32,
    t2: u32,
};

const BvhNode = struct {
    min: [3]f32,
    max: [3]f32,
    left_or_start: u32,
    count: u32,
};

const FlatBvh = struct {
    tri_indices: []u32,
    nodes: std.ArrayList(BvhNode),

    fn build(alloc: std.mem.Allocator, tris: []const WorkTri, coords: []const [3]f64, start_tri: u32, count: u32) !FlatBvh {
        if (count == 0) return .{ .tri_indices = &.{}, .nodes = .empty };
        const tri_indices = try alloc.alloc(u32, count);
        errdefer alloc.free(tri_indices);
        for (0..count) |i| {
            tri_indices[i] = start_tri + @as(u32, @intCast(i));
        }
        var nodes: std.ArrayList(BvhNode) = .empty;
        errdefer nodes.deinit(alloc);
        try nodes.ensureTotalCapacity(alloc, count / 3 + 16);
        try nodes.append(alloc, undefined);
        try buildRec(alloc, tri_indices, tris, coords, &nodes, 0, 0, count);
        return .{
            .tri_indices = tri_indices,
            .nodes = nodes,
        };
    }

    fn deinit(self: *FlatBvh, alloc: std.mem.Allocator) void {
        if (self.tri_indices.len > 0) alloc.free(self.tri_indices);
        self.nodes.deinit(alloc);
        self.tri_indices = &.{};
        self.nodes = .empty;
    }

    fn buildRec(alloc: std.mem.Allocator, tri_indices: []u32, tris: []const WorkTri, coords: []const [3]f64, nodes: *std.ArrayList(BvhNode), node_idx: u32, start: u32, count: u32) !void {
        var bmin = [3]f32{ 1e30, 1e30, 1e30 };
        var bmax = [3]f32{ -1e30, -1e30, -1e30 };
        var cmin = [3]f32{ 1e30, 1e30, 1e30 };
        var cmax = [3]f32{ -1e30, -1e30, -1e30 };
        const pad: f64 = 1e-4;
        for (tri_indices[start .. start + count]) |idx| {
            const tr = tris[idx];
            const p0 = coords[tr.v[0]];
            const p1 = coords[tr.v[1]];
            const p2 = coords[tr.v[2]];
            inline for (0..3) |k| {
                const lo: f32 = @floatCast(@min(p0[k], @min(p1[k], p2[k])) - pad);
                const hi: f32 = @floatCast(@max(p0[k], @max(p1[k], p2[k])) + pad);
                bmin[k] = @min(bmin[k], lo);
                bmax[k] = @max(bmax[k], hi);
                const c = 0.5 * (lo + hi);
                cmin[k] = @min(cmin[k], c);
                cmax[k] = @max(cmax[k], c);
            }
        }

        if (count <= 8) {
            nodes.items[node_idx] = .{ .min = bmin, .max = bmax, .left_or_start = start, .count = count };
            return;
        }

        const ex = cmax[0] - cmin[0];
        const ey = cmax[1] - cmin[1];
        const ez = cmax[2] - cmin[2];
        const axis: usize = if (ex >= ey and ex >= ez) 0 else if (ey >= ez) 1 else 2;
        const mid_val: f32 = 0.5 * (cmin[axis] + cmax[axis]);
        var left: u32 = start;
        var right: u32 = start + count;
        while (left < right) {
            const tr = tris[tri_indices[left]];
            const p0 = coords[tr.v[0]][axis];
            const p1 = coords[tr.v[1]][axis];
            const p2 = coords[tr.v[2]][axis];
            const c: f32 = @floatCast(0.5 * (@min(p0, @min(p1, p2)) + @max(p0, @max(p1, p2))));
            if (c < mid_val) {
                left += 1;
            } else {
                right -= 1;
                std.mem.swap(u32, &tri_indices[left], &tri_indices[right]);
            }
        }
        var l_cnt = left - start;
        if (l_cnt == 0 or l_cnt == count) l_cnt = count / 2;

        const left_idx: u32 = @intCast(nodes.items.len);
        try nodes.append(alloc, undefined);
        try nodes.append(alloc, undefined);
        nodes.items[node_idx] = .{ .min = bmin, .max = bmax, .left_or_start = left_idx, .count = 0 };
        try buildRec(alloc, tri_indices, tris, coords, nodes, left_idx, start, l_cnt);
        try buildRec(alloc, tri_indices, tris, coords, nodes, left_idx + 1, start + l_cnt, count - l_cnt);
    }
};

inline fn boxesOverlapF32(amin: [3]f32, amax: [3]f32, bmin: [3]f32, bmax: [3]f32) bool {
    return amax[0] >= bmin[0] and amin[0] <= bmax[0] and
        amax[1] >= bmin[1] and amin[1] <= bmax[1] and
        amax[2] >= bmin[2] and amin[2] <= bmax[2];
}

inline fn boxesOverlap(amin: Vec3d, amax: Vec3d, bmin: Vec3d, bmax: Vec3d, pad: f64) bool {
    return amax.x + pad >= bmin.x and amin.x - pad <= bmax.x and
        amax.y + pad >= bmin.y and amin.y - pad <= bmax.y and
        amax.z + pad >= bmin.z and amin.z - pad <= bmax.z;
}

inline fn dominantDropAxis(a: [3]f64, b: [3]f64, c: [3]f64) u2 {
    const ux = b[0] - a[0];
    const uy = b[1] - a[1];
    const uz = b[2] - a[2];
    const vx = c[0] - a[0];
    const vy = c[1] - a[1];
    const vz = c[2] - a[2];
    const nx = @abs(uy * vz - uz * vy);
    const ny = @abs(uz * vx - ux * vz);
    const nz = @abs(ux * vy - uy * vx);
    if (nx >= ny and nx >= nz) return 0;
    if (ny >= nz) return 1;
    return 2;
}

inline fn proj2d(p: [3]f64, drop_axis: u2) [2]f64 {
    return switch (drop_axis) {
        0 => .{ p[1], p[2] },
        1 => .{ p[2], p[0] },
        else => .{ p[0], p[1] },
    };
}

inline fn signF64(v: f64) i8 {
    if (v > 0.0) return 1;
    if (v < 0.0) return -1;
    return 0;
}

fn canonicalPointBetween2D(a: [2]f64, b: [2]f64, p: [2]f64) bool {
    const dx = @abs(b[0] - a[0]);
    const dy = @abs(b[1] - a[1]);
    if (dx >= dy) {
        const lo = @min(a[0], b[0]);
        const hi = @max(a[0], b[0]);
        return p[0] > lo and p[0] < hi;
    } else {
        const lo = @min(a[1], b[1]);
        const hi = @max(a[1], b[1]);
        return p[1] > lo and p[1] < hi;
    }
}

fn indirectBetweenOnAxis(st: *const ArrangementState, a: u32, b: u32, x: u32, axis: u2) bool {
    const c_ab = st.compareCoord(a, b, axis);
    if (c_ab == 0) return false;
    const c_ax = st.compareCoord(a, x, axis);
    const c_xb = st.compareCoord(x, b, axis);
    return (c_ab > 0 and c_ax > 0 and c_xb > 0) or (c_ab < 0 and c_ax < 0 and c_xb < 0);
}

fn dominantLineAxis(a: [3]f64, b: [3]f64) u2 {
    const dx = @abs(b[0] - a[0]);
    const dy = @abs(b[1] - a[1]);
    const dz = @abs(b[2] - a[2]);
    if (dx >= dy and dx >= dz) return 0;
    if (dy >= dz) return 1;
    return 2;
}

const PtRef = struct {
    kind: enum(u8) { explicit, lpi, tpi },
    idx: u32,
};

const ArrangementState = struct {
    alloc: std.mem.Allocator,
    pt_refs: std.ArrayList(PtRef) = .empty,
    lpi_pool: std.ArrayList(@FieldType(IndirectPoint, "lpi")) = .empty,
    tpi_pool: std.ArrayList(@FieldType(IndirectPoint, "tpi")) = .empty,
    coords_f64: std.ArrayList([3]f64) = .empty,
    explicit_map: std.AutoHashMap(u64, u32),
    tris: std.ArrayList(WorkTri) = .empty,

    // Canonical split & intersection maps
    lpi_map: std.AutoHashMap(LpiKey, u32),
    edge_edge_map: std.AutoHashMap(EdgeEdgeKey, u32),
    tpi_map: std.AutoHashMap(TpiKey, u32),
    edge_splits: std.AutoHashMap(u64, std.ArrayList(u32)),
    tri_interiors: std.AutoHashMap(u32, std.ArrayList(u32)),
    tri_constraints: std.AutoHashMap(u32, std.ArrayList(ConstraintSeg)),

    fn init(alloc: std.mem.Allocator) ArrangementState {
        return .{
            .alloc = alloc,
            .explicit_map = std.AutoHashMap(u64, u32).init(alloc),
            .lpi_map = std.AutoHashMap(LpiKey, u32).init(alloc),
            .edge_edge_map = std.AutoHashMap(EdgeEdgeKey, u32).init(alloc),
            .tpi_map = std.AutoHashMap(TpiKey, u32).init(alloc),
            .edge_splits = std.AutoHashMap(u64, std.ArrayList(u32)).init(alloc),
            .tri_interiors = std.AutoHashMap(u32, std.ArrayList(u32)).init(alloc),
            .tri_constraints = std.AutoHashMap(u32, std.ArrayList(ConstraintSeg)).init(alloc),
        };
    }

    fn releaseArrangementMaps(self: *ArrangementState) void {
        self.pt_refs.deinit(self.alloc);
        self.pt_refs = .empty;
        self.lpi_pool.deinit(self.alloc);
        self.lpi_pool = .empty;
        self.tpi_pool.deinit(self.alloc);
        self.tpi_pool = .empty;
        self.explicit_map.deinit();
        self.explicit_map = std.AutoHashMap(u64, u32).init(self.alloc);
        self.lpi_map.deinit();
        self.lpi_map = std.AutoHashMap(LpiKey, u32).init(self.alloc);
        self.edge_edge_map.deinit();
        self.edge_edge_map = std.AutoHashMap(EdgeEdgeKey, u32).init(self.alloc);
        self.tpi_map.deinit();
        self.tpi_map = std.AutoHashMap(TpiKey, u32).init(self.alloc);
        var es_it = self.edge_splits.valueIterator();
        while (es_it.next()) |list| list.deinit(self.alloc);
        self.edge_splits.deinit();
        self.edge_splits = std.AutoHashMap(u64, std.ArrayList(u32)).init(self.alloc);
        var ti_it = self.tri_interiors.valueIterator();
        while (ti_it.next()) |list| list.deinit(self.alloc);
        self.tri_interiors.deinit();
        self.tri_interiors = std.AutoHashMap(u32, std.ArrayList(u32)).init(self.alloc);
        var tc_it = self.tri_constraints.valueIterator();
        while (tc_it.next()) |list| list.deinit(self.alloc);
        self.tri_constraints.deinit();
        self.tri_constraints = std.AutoHashMap(u32, std.ArrayList(ConstraintSeg)).init(self.alloc);
    }

    fn deinit(self: *ArrangementState) void {
        self.releaseArrangementMaps();
        self.coords_f64.deinit(self.alloc);
        self.tris.deinit(self.alloc);
        self.explicit_map.deinit();
        self.lpi_map.deinit();
        self.edge_edge_map.deinit();
        self.tpi_map.deinit();
        self.edge_splits.deinit();
        self.tri_interiors.deinit();
        self.tri_constraints.deinit();
    }

    inline fn getPoint(self: *const ArrangementState, vid: u32) IndirectPoint {
        const ref = self.pt_refs.items[vid];
        return switch (ref.kind) {
            .explicit => .{ .explicit = self.coords_f64.items[vid] },
            .lpi => .{ .lpi = self.lpi_pool.items[ref.idx] },
            .tpi => .{ .tpi = self.tpi_pool.items[ref.idx] },
        };
    }

    inline fn orient2dVids(self: *const ArrangementState, a: u32, b: u32, c: u32, da: u2) i8 {
        const pa = self.getPoint(a);
        const pb = self.getPoint(b);
        const pc = self.getPoint(c);
        return predicates.orient2d_indirect(&pa, &pb, &pc, da);
    }

    inline fn compareCoord(self: *const ArrangementState, a: u32, b: u32, axis: u2) i8 {
        const pa = self.getPoint(a);
        const pb = self.getPoint(b);
        return predicates.comparePointCoord(&pa, &pb, axis);
    }

    fn getOrAddExplicit(self: *ArrangementState, pos: Vec3d) !u32 {
        const key = exactPosKey(pos);
        var h = std.hash.Wyhash.hash(0, std.mem.asBytes(&key));
        while (self.explicit_map.get(h)) |id| {
            const c = self.coords_f64.items[id];
            if (@as(u64, @bitCast(c[0])) == key[0] and
                @as(u64, @bitCast(c[1])) == key[1] and
                @as(u64, @bitCast(c[2])) == key[2])
            {
                return id;
            }
            h +%= 0x9E3779B97F4A7C15;
        }
        const p3 = [3]f64{ normZero(pos.x), normZero(pos.y), normZero(pos.z) };
        const id: u32 = @intCast(self.pt_refs.items.len);
        try self.pt_refs.append(self.alloc, .{ .kind = .explicit, .idx = id });
        try self.coords_f64.append(self.alloc, p3);
        try self.explicit_map.put(h, id);
        return id;
    }

    fn addIndirectPoint(self: *ArrangementState, pt: IndirectPoint) !u32 {
        const id: u32 = @intCast(self.pt_refs.items.len);
        const c = predicates.materializePoint(&pt);
        switch (pt) {
            .explicit => try self.pt_refs.append(self.alloc, .{ .kind = .explicit, .idx = id }),
            .lpi => |lp| {
                const pi: u32 = @intCast(self.lpi_pool.items.len);
                try self.lpi_pool.append(self.alloc, lp);
                try self.pt_refs.append(self.alloc, .{ .kind = .lpi, .idx = pi });
            },
            .tpi => |tp| {
                const pi: u32 = @intCast(self.tpi_pool.items.len);
                try self.tpi_pool.append(self.alloc, tp);
                try self.pt_refs.append(self.alloc, .{ .kind = .tpi, .idx = pi });
            },
        }
        try self.coords_f64.append(self.alloc, c);
        return id;
    }

    fn addEdgeSplit(self: *ArrangementState, u: u32, v: u32, vid: u32) !void {
        if (vid == u or vid == v) return;
        const ek = makeEdgeKey(u, v);
        const gop = try self.edge_splits.getOrPut(ek);
        if (!gop.found_existing) {
            gop.value_ptr.* = .empty;
        }
        for (gop.value_ptr.items) |existing| {
            if (existing == vid) return;
        }
        try gop.value_ptr.append(self.alloc, vid);
    }

    fn addTriInterior(self: *ArrangementState, tri_idx: u32, vid: u32) !void {
        const tv = self.tris.items[tri_idx].v;
        if (vid == tv[0] or vid == tv[1] or vid == tv[2]) return;
        const gop = try self.tri_interiors.getOrPut(tri_idx);
        if (!gop.found_existing) gop.value_ptr.* = .empty;
        for (gop.value_ptr.items) |existing| {
            if (existing == vid) return;
        }
        try gop.value_ptr.append(self.alloc, vid);
    }

    fn addTriConstraint(self: *ArrangementState, tri_idx: u32, v0: u32, v1: u32, other_tri: u32, is_coplanar: bool) !void {
        if (v0 == v1) return;
        const tv = self.tris.items[tri_idx].v;
        // Skip if (v0, v1) is already a full edge of this triangle
        inline for (0..3) |ei| {
            const a = tv[ei];
            const b = tv[(ei + 1) % 3];
            if ((a == v0 and b == v1) or (a == v1 and b == v0)) return;
        }
        const gop = try self.tri_constraints.getOrPut(tri_idx);
        if (!gop.found_existing) gop.value_ptr.* = .empty;
        for (gop.value_ptr.items) |*seg| {
            if ((seg.v0 == v0 and seg.v1 == v1) or (seg.v0 == v1 and seg.v1 == v0)) {
                if (is_coplanar) seg.is_coplanar = true;
                return;
            }
        }
        try gop.value_ptr.append(self.alloc, .{ .v0 = v0, .v1 = v1, .other_tri = other_tri, .is_coplanar = is_coplanar });
    }

    fn getOrCreateLpi(self: *ArrangementState, u: u32, v: u32, tri_idx: u32) !u32 {
        const lo = @min(u, v);
        const hi = @max(u, v);
        const key = LpiKey{ .e_lo = lo, .e_hi = hi, .tri = tri_idx };
        if (self.lpi_map.get(key)) |vid| return vid;
        const tv = self.tris.items[tri_idx].v;
        const pt = IndirectPoint{ .lpi = .{
            .p = self.coords_f64.items[lo],
            .q = self.coords_f64.items[hi],
            .r = self.coords_f64.items[tv[0]],
            .s = self.coords_f64.items[tv[1]],
            .t = self.coords_f64.items[tv[2]],
        } };
        const vid = try self.addIndirectPoint(pt);
        try self.lpi_map.put(key, vid);
        return vid;
    }

    fn getOrCreateEdgeEdge(self: *ArrangementState, ea0: u32, ea1: u32, eb0: u32, eb1: u32, pt: IndirectPoint) !u32 {
        var alo = @min(ea0, ea1);
        var ahi = @max(ea0, ea1);
        var blo = @min(eb0, eb1);
        var bhi = @max(eb0, eb1);
        if (blo < alo or (blo == alo and bhi < ahi)) {
            std.mem.swap(u32, &alo, &blo);
            std.mem.swap(u32, &ahi, &bhi);
        }
        const key = EdgeEdgeKey{ .ea_lo = alo, .ea_hi = ahi, .eb_lo = blo, .eb_hi = bhi };
        if (self.edge_edge_map.get(key)) |vid| return vid;
        const vid = try self.addIndirectPoint(pt);
        try self.edge_edge_map.put(key, vid);
        return vid;
    }

    fn getOrCreateTpi(self: *ArrangementState, t_a: u32, t_b: u32, t_c: u32) !u32 {
        var arr = [3]u32{ t_a, t_b, t_c };
        if (arr[0] > arr[1]) std.mem.swap(u32, &arr[0], &arr[1]);
        if (arr[1] > arr[2]) std.mem.swap(u32, &arr[1], &arr[2]);
        if (arr[0] > arr[1]) std.mem.swap(u32, &arr[0], &arr[1]);
        const key = TpiKey{ .t0 = arr[0], .t1 = arr[1], .t2 = arr[2] };
        if (self.tpi_map.get(key)) |vid| return vid;

        const ta = self.tris.items[arr[0]].v;
        const tb = self.tris.items[arr[1]].v;
        const tc = self.tris.items[arr[2]].v;
        const pt = IndirectPoint{ .tpi = .{
            .p1 = self.coords_f64.items[ta[0]],
            .p2 = self.coords_f64.items[ta[1]],
            .p3 = self.coords_f64.items[ta[2]],
            .q1 = self.coords_f64.items[tb[0]],
            .q2 = self.coords_f64.items[tb[1]],
            .q3 = self.coords_f64.items[tb[2]],
            .r1 = self.coords_f64.items[tc[0]],
            .r2 = self.coords_f64.items[tc[1]],
            .r3 = self.coords_f64.items[tc[2]],
        } };
        const vid = try self.addIndirectPoint(pt);
        try self.tpi_map.put(key, vid);
        return vid;
    }
};

/// Loads `src` into `st`, sealing any tiny open boundary seam vertices within `1e-9` before arrangement.
fn ingestOperand(
    st: *ArrangementState,
    alloc: std.mem.Allocator,
    src: *const BRepSolid,
    op_id: u1,
    clip_min: ?Vec3d,
    clip_max: ?Vec3d,
) !u32 {
    const tri_count = src.indices.items.len / 3;
    const v_len = src.vertices.items.len;
    if (tri_count == 0 or v_len == 0) return 0;

    // First map vertices by exact f64 coordinates
    const v_to_canon = try alloc.alloc(u32, v_len);
    defer alloc.free(v_to_canon);
    const INVALID_V: u32 = std.math.maxInt(u32);
    @memset(v_to_canon, INVALID_V);

    if (clip_min == null) {
        for (src.vertices.items, 0..) |vp, vi| {
            v_to_canon[vi] = try st.getOrAddExplicit(vp);
        }
    } else {
        const cmin = clip_min.?;
        const cmax = clip_max.?;
        for (0..tri_count) |t| {
            const vi0 = src.indices.items[t * 3 + 0];
            const vi1 = src.indices.items[t * 3 + 1];
            const vi2 = src.indices.items[t * 3 + 2];
            const p0 = src.vertices.items[vi0];
            const p1 = src.vertices.items[vi1];
            const p2 = src.vertices.items[vi2];
            const tmin = Vec3d.init(@min(p0.x, @min(p1.x, p2.x)), @min(p0.y, @min(p1.y, p2.y)), @min(p0.z, @min(p1.z, p2.z)));
            const tmax = Vec3d.init(@max(p0.x, @max(p1.x, p2.x)), @max(p0.y, @max(p1.y, p2.y)), @max(p0.z, @max(p1.z, p2.z)));
            if (!boxesOverlap(tmin, tmax, cmin, cmax, 1e-4)) continue;
            if (v_to_canon[vi0] == INVALID_V) v_to_canon[vi0] = try st.getOrAddExplicit(p0);
            if (v_to_canon[vi1] == INVALID_V) v_to_canon[vi1] = try st.getOrAddExplicit(p1);
            if (v_to_canon[vi2] == INVALID_V) v_to_canon[vi2] = try st.getOrAddExplicit(p2);
        }
    }

    // Check if this operand alone has any open edges under exact-bit matching using a compact sorted edge list;
    // if so, merge open-edge vertices within 1e-9 so trig/float seam drift never breaks manifoldness.
    if (clip_min == null) {
        const edges_buf = try alloc.alloc(u64, tri_count * 3);
        var edges_freed = false;
        defer if (!edges_freed) alloc.free(edges_buf);
        var edge_n: usize = 0;
        for (0..tri_count) |t| {
            const a = v_to_canon[src.indices.items[t * 3 + 0]];
            const b = v_to_canon[src.indices.items[t * 3 + 1]];
            const c = v_to_canon[src.indices.items[t * 3 + 2]];
            if (a == INVALID_V or b == INVALID_V or c == INVALID_V or a == b or b == c or c == a) continue;
            edges_buf[edge_n] = makeEdgeKey(a, b);
            edges_buf[edge_n + 1] = makeEdgeKey(b, c);
            edges_buf[edge_n + 2] = makeEdgeKey(c, a);
            edge_n += 3;
        }
        std.mem.sort(u64, edges_buf[0..edge_n], {}, std.sort.asc(u64));
        var open_verts = std.AutoHashMap(u32, void).init(alloc);
        defer open_verts.deinit();
        var ei_scan: usize = 0;
        while (ei_scan < edge_n) {
            const ek = edges_buf[ei_scan];
            var run_end = ei_scan + 1;
            while (run_end < edge_n and edges_buf[run_end] == ek) : (run_end += 1) {}
            if (run_end - ei_scan == 1) {
                try open_verts.put(@intCast(ek >> 32), {});
                try open_verts.put(@intCast(ek & 0xFFFFFFFF), {});
            }
            ei_scan = run_end;
        }
        alloc.free(edges_buf);
        edges_freed = true;
        if (open_verts.count() > 0) {
            var open_list: std.ArrayList(u32) = .empty;
            defer open_list.deinit(alloc);
            var ov_it = open_verts.keyIterator();
            while (ov_it.next()) |k| try open_list.append(alloc, k.*);

            var remap = std.AutoHashMap(u32, u32).init(alloc);
            defer remap.deinit();
            for (open_list.items, 0..) |va, idx_a| {
                if (remap.contains(va)) continue;
                const pa = st.coords_f64.items[va];
                for (open_list.items[idx_a + 1 ..]) |vb| {
                    if (remap.contains(vb)) continue;
                    const pb = st.coords_f64.items[vb];
                    const dx = pa[0] - pb[0];
                    const dy = pa[1] - pb[1];
                    const dz = pa[2] - pb[2];
                    if (dx * dx + dy * dy + dz * dz < 1e-18) {
                        try remap.put(vb, va);
                    }
                }
            }
            if (remap.count() > 0) {
                for (v_to_canon) |*vc| {
                    if (vc.* != INVALID_V) {
                        if (remap.get(vc.*)) |dst| vc.* = dst;
                    }
                }
            }
        }
    }

    const start_idx: u32 = @intCast(st.tris.items.len);
    for (0..tri_count) |t| {
        const idx0 = src.indices.items[t * 3 + 0];
        const idx1 = src.indices.items[t * 3 + 1];
        const idx2 = src.indices.items[t * 3 + 2];
        const c0 = v_to_canon[idx0];
        const c1 = v_to_canon[idx1];
        const c2 = v_to_canon[idx2];
        if (c0 == INVALID_V or c1 == INVALID_V or c2 == INVALID_V or c0 == c1 or c1 == c2 or c2 == c0) continue;

        const p0 = st.coords_f64.items[c0];
        const p1 = st.coords_f64.items[c1];
        const p2 = st.coords_f64.items[c2];
        const v0 = Vec3d.init(p0[0], p0[1], p0[2]);
        const v1 = Vec3d.init(p1[0], p1[1], p1[2]);
        const v2 = Vec3d.init(p2[0], p2[1], p2[2]);
        const face_cr = v1.sub(v0).cross(v2.sub(v0));
        if (face_cr.dot(face_cr) <= 1e-24) continue;

        try st.tris.append(alloc, .{
            .v = .{ c0, c1, c2 },
            .src_tri = @intCast(t),
            .operand = op_id,
        });
    }
    return @as(u32, @intCast(st.tris.items.len)) - start_idx;
}

/// Tests whether an IndirectPoint lies inside or on the boundary of triangle `tri` in `drop_axis` projection.
/// `tri_sign` must equal `orient2d_indirect(tv0, tv1, tv2, drop_axis)` (`+1` or `-1`).
/// Outputs: `.outside`, `.inside` (strictly interior), `.on_edge(ei)` (strictly on edge `ei`), `.on_vert(vi)` (coincident with vertex `vi`).
const PointInTriLoc = union(enum) {
    outside: void,
    inside: void,
    on_edge: u8,
    on_vert: u8,
};

fn locatePointInTri2D(
    st: *const ArrangementState,
    pt: *const IndirectPoint,
    tri_vids: [3]u32,
    drop_axis: u2,
    tri_sign: i8,
) PointInTriLoc {
    const p0 = st.getPoint(tri_vids[0]);
    const p1 = st.getPoint(tri_vids[1]);
    const p2 = st.getPoint(tri_vids[2]);

    const s0 = predicates.orient2d_indirect(&p0, &p1, pt, drop_axis) * tri_sign;
    if (s0 < 0) return .outside;
    const s1 = predicates.orient2d_indirect(&p1, &p2, pt, drop_axis) * tri_sign;
    if (s1 < 0) return .outside;
    const s2 = predicates.orient2d_indirect(&p2, &p0, pt, drop_axis) * tri_sign;
    if (s2 < 0) return .outside;

    const z0 = (s0 == 0);
    const z1 = (s1 == 0);
    const z2 = (s2 == 0);
    if (z0 and z2) return .{ .on_vert = 0 };
    if (z0 and z1) return .{ .on_vert = 1 };
    if (z1 and z2) return .{ .on_vert = 2 };
    if (z0) return .{ .on_edge = 0 };
    if (z1) return .{ .on_edge = 1 };
    if (z2) return .{ .on_edge = 2 };
    return .inside;
}

fn appendUniqueVert(buf: *[8]u32, len: *usize, vid: u32) void {
    for (buf[0..len.*]) |x| {
        if (x == vid) return;
    }
    if (len.* < buf.len) {
        buf[len.*] = vid;
        len.* += 1;
    }
}

/// Inserts vertex `vid` (whose 3D point is known on triangle `tri_idx`'s plane) into `tri_idx` if inside/on boundary.
/// Returns canonical vertex ID if on vertex (`tri_vids[vi]`) else `vid`, or null if outside.
fn classifyExistingVertInTri(
    st: *ArrangementState,
    vid: u32,
    tri_idx: u32,
    drop_axis: u2,
    tri_sign: i8,
) !?u32 {
    const tv = st.tris.items[tri_idx].v;
    if (vid == tv[0] or vid == tv[1] or vid == tv[2]) return vid;
    const vp = st.getPoint(vid);
    const loc = locatePointInTri2D(st, &vp, tv, drop_axis, tri_sign);
    switch (loc) {
        .outside => return null,
        .inside => {
            try st.addTriInterior(tri_idx, vid);
            return vid;
        },
        .on_edge => |ei| {
            try st.addEdgeSplit(tv[ei], tv[(ei + 1) % 3], vid);
            return vid;
        },
        .on_vert => |vi| return tv[vi],
    }
}

fn sortAndEmitSegmentChain(
    st: *ArrangementState,
    ta: u32,
    tb: u32,
    pts: *[8]u32,
    n_pts: usize,
) !void {
    if (n_pts < 2) return;
    // Find two farthest points to pick a non-degenerate coordinate axis
    var best_d2: f64 = -1.0;
    var best_a: usize = 0;
    var best_b: usize = 1;
    for (0..n_pts) |i| {
        const pi = st.coords_f64.items[pts[i]];
        for (i + 1..n_pts) |j| {
            const pj = st.coords_f64.items[pts[j]];
            const dx = pi[0] - pj[0];
            const dy = pi[1] - pj[1];
            const dz = pi[2] - pj[2];
            const d2 = dx * dx + dy * dy + dz * dz;
            if (d2 > best_d2) {
                best_d2 = d2;
                best_a = i;
                best_b = j;
            }
        }
    }
    const axis = dominantLineAxis(st.coords_f64.items[pts[best_a]], st.coords_f64.items[pts[best_b]]);
    for (1..n_pts) |i| {
        var j = i;
        while (j > 0) : (j -= 1) {
            const cmp = st.compareCoord(pts[j - 1], pts[j], axis);
            if (cmp <= 0) break;
            std.mem.swap(u32, &pts[j - 1], &pts[j]);
        }
    }
    for (0..n_pts - 1) |i| {
        try st.addTriConstraint(ta, pts[i], pts[i + 1], tb, false);
        try st.addTriConstraint(tb, pts[i], pts[i + 1], ta, false);
    }
}

fn intersectCoplanarTris(
    st: *ArrangementState,
    ta: u32,
    tb: u32,
    va: [3]u32,
    vb: [3]u32,
    drop_axis: u2,
    sa_2d: i8,
    sb_2d: i8,
) !void {
    // Scale normal perturbation offset near triangle scale so LPI has zero conditioning loss
    const pa0 = st.coords_f64.items[va[0]];
    const pa1 = st.coords_f64.items[va[1]];
    const span = @max(1.0, @abs(pa1[0] - pa0[0]) + @abs(pa1[1] - pa0[1]) + @abs(pa1[2] - pa0[2]));
    const ortho_step: f64 = std.math.pow(f64, 2.0, @floor(std.math.log2(span)));
    const drop_vec: [3]f64 = switch (drop_axis) {
        0 => .{ ortho_step, 0.0, 0.0 },
        1 => .{ 0.0, ortho_step, 0.0 },
        else => .{ 0.0, 0.0, ortho_step },
    };

    var eb_pts: [3][8]u32 = undefined;
    var eb_lens = [3]usize{ 0, 0, 0 };
    var ea_pts: [3][8]u32 = undefined;
    var ea_lens = [3]usize{ 0, 0, 0 };

    // 1. Vertices of B inside/on A
    for (0..3) |k| {
        if (try classifyExistingVertInTri(st, vb[k], ta, drop_axis, sa_2d)) |matched_vid| {
            appendUniqueVert(&eb_pts[k], &eb_lens[k], matched_vid);
            appendUniqueVert(&eb_pts[(k + 2) % 3], &eb_lens[(k + 2) % 3], matched_vid);
        }
    }
    // 2. Vertices of A inside/on B
    for (0..3) |k| {
        if (try classifyExistingVertInTri(st, va[k], tb, drop_axis, sb_2d)) |matched_vid| {
            appendUniqueVert(&ea_pts[k], &ea_lens[k], matched_vid);
            appendUniqueVert(&ea_pts[(k + 2) % 3], &ea_lens[(k + 2) % 3], matched_vid);
        }
    }

    // 3. Proper 2D edge-edge crossings
    for (0..3) |i| {
        const ea0 = va[i];
        const ea1 = va[(i + 1) % 3];
        for (0..3) |j| {
            const eb0 = vb[j];
            const eb1 = vb[(j + 1) % 3];
            if (ea0 == eb0 or ea0 == eb1 or ea1 == eb0 or ea1 == eb1) continue;
            const pa = st.getPoint(ea0);
            const pb = st.getPoint(ea1);
            const pc = st.getPoint(eb0);
            const pd = st.getPoint(eb1);

            const d1 = predicates.orient2d_indirect(&pa, &pb, &pc, drop_axis);
            const d2 = predicates.orient2d_indirect(&pa, &pb, &pd, drop_axis);
            if (d1 * d2 >= 0) continue; // strictly opposite required (endpoints already handled above)
            const d3 = predicates.orient2d_indirect(&pc, &pd, &pa, drop_axis);
            const d4 = predicates.orient2d_indirect(&pc, &pd, &pb, drop_axis);
            if (d3 * d4 >= 0) continue;

            // Construct exact symbolic crossing point via vertical plane through (eb0, eb1)
            const c0 = st.coords_f64.items[eb0];
            const c1 = st.coords_f64.items[eb1];
            const c2 = [3]f64{ c0[0] + drop_vec[0], c0[1] + drop_vec[1], c0[2] + drop_vec[2] };
            const lo_a = @min(ea0, ea1);
            const hi_a = @max(ea0, ea1);
            const pt = IndirectPoint{ .lpi = .{
                .p = st.coords_f64.items[lo_a],
                .q = st.coords_f64.items[hi_a],
                .r = c0,
                .s = c1,
                .t = c2,
            } };
            const vid = try st.getOrCreateEdgeEdge(ea0, ea1, eb0, eb1, pt);
            try st.addEdgeSplit(ea0, ea1, vid);
            try st.addEdgeSplit(eb0, eb1, vid);
            appendUniqueVert(&ea_pts[i], &ea_lens[i], vid);
            appendUniqueVert(&eb_pts[j], &eb_lens[j], vid);
        }
    }

    // 4. Insert constraint sub-segments of B overlapping A into A, and of A overlapping B into B
    const addOrderedEdgeConstraints = struct {
        fn run(s: *ArrangementState, target_tri: u32, other_tri: u32, arr: *[8]u32, n: usize, tv: [3]u32, da: u2, ts: i8) !void {
            if (n < 2) return;
            const ax = dominantLineAxis(s.coords_f64.items[arr[0]], s.coords_f64.items[arr[n - 1]]);
            for (1..n) |i| {
                var j = i;
                while (j > 0) : (j -= 1) {
                    if (s.compareCoord(arr[j - 1], arr[j], ax) <= 0) break;
                    std.mem.swap(u32, &arr[j - 1], &arr[j]);
                }
            }
            for (0..n - 1) |i| {
                const u = arr[i];
                const v = arr[i + 1];
                if (u == v) continue;
                const pu = s.getPoint(u);
                const pv = s.getPoint(v);
                if (locatePointInTri2D(s, &pu, tv, da, ts) != .outside and
                    locatePointInTri2D(s, &pv, tv, da, ts) != .outside)
                {
                    try s.addTriConstraint(target_tri, u, v, other_tri, true);
                }
            }
        }
    }.run;

    for (0..3) |j| {
        try addOrderedEdgeConstraints(st, ta, tb, &eb_pts[j], eb_lens[j], va, drop_axis, sa_2d);
    }
    for (0..3) |i| {
        try addOrderedEdgeConstraints(st, tb, ta, &ea_pts[i], ea_lens[i], vb, drop_axis, sb_2d);
    }
}

fn intersectTriTri(st: *ArrangementState, ta: u32, tb: u32) !void {
    const tri_a = st.tris.items[ta];
    const tri_b = st.tris.items[tb];
    const va = tri_a.v;
    const vb = tri_b.v;

    const a0 = st.coords_f64.items[va[0]];
    const a1 = st.coords_f64.items[va[1]];
    const a2 = st.coords_f64.items[va[2]];
    const b0 = st.coords_f64.items[vb[0]];
    const b1 = st.coords_f64.items[vb[1]];
    const b2 = st.coords_f64.items[vb[2]];

    const sb = [3]i8{
        signF64(predicates.orient3d(a0, a1, a2, b0)),
        signF64(predicates.orient3d(a0, a1, a2, b1)),
        signF64(predicates.orient3d(a0, a1, a2, b2)),
    };
    if ((sb[0] > 0 and sb[1] > 0 and sb[2] > 0) or (sb[0] < 0 and sb[1] < 0 and sb[2] < 0)) return;

    const sa = [3]i8{
        signF64(predicates.orient3d(b0, b1, b2, a0)),
        signF64(predicates.orient3d(b0, b1, b2, a1)),
        signF64(predicates.orient3d(b0, b1, b2, a2)),
    };
    if ((sa[0] > 0 and sa[1] > 0 and sa[2] > 0) or (sa[0] < 0 and sa[1] < 0 and sa[2] < 0)) return;

    const da_a = dominantDropAxis(a0, a1, a2);
    const sa_2d = signF64(predicates.orient2d(proj2d(a0, da_a), proj2d(a1, da_a), proj2d(a2, da_a)));
    if (sa_2d == 0) return;

    const da_b = dominantDropAxis(b0, b1, b2);
    const sb_2d = signF64(predicates.orient2d(proj2d(b0, da_b), proj2d(b1, da_b), proj2d(b2, da_b)));
    if (sb_2d == 0) return;

    // Coplanar pair
    if (sb[0] == 0 and sb[1] == 0 and sb[2] == 0) {
        const sb_2d_in_a = signF64(predicates.orient2d(proj2d(b0, da_a), proj2d(b1, da_a), proj2d(b2, da_a)));
        if (sb_2d_in_a == 0) return;
        try intersectCoplanarTris(st, ta, tb, va, vb, da_a, sa_2d, sb_2d_in_a);
        return;
    }

    var pts: [8]u32 = undefined;
    var n_pts: usize = 0;

    // 1. Vertices of B lying on plane of A
    for (0..3) |k| {
        if (sb[k] == 0) {
            if (try classifyExistingVertInTri(st, vb[k], ta, da_a, sa_2d)) |matched| {
                appendUniqueVert(&pts, &n_pts, matched);
            }
        }
    }
    // 2. Vertices of A lying on plane of B
    for (0..3) |k| {
        if (sa[k] == 0) {
            if (try classifyExistingVertInTri(st, va[k], tb, da_b, sb_2d)) |matched| {
                appendUniqueVert(&pts, &n_pts, matched);
            }
        }
    }

    // 3. Edges of B strictly crossing plane of A
    for (0..3) |j| {
        const j1 = (j + 1) % 3;
        if (sb[j] * sb[j1] >= 0) continue;
        const eb0 = vb[j];
        const eb1 = vb[j1];
        const lo = @min(eb0, eb1);
        const hi = @max(eb0, eb1);
        const lpi_pt = IndirectPoint{ .lpi = .{
            .p = st.coords_f64.items[lo],
            .q = st.coords_f64.items[hi],
            .r = a0,
            .s = a1,
            .t = a2,
        } };
        const loc = locatePointInTri2D(st, &lpi_pt, va, da_a, sa_2d);
        switch (loc) {
            .outside => {},
            .on_vert => |vi| {
                const vid = va[vi];
                try st.addEdgeSplit(eb0, eb1, vid);
                appendUniqueVert(&pts, &n_pts, vid);
            },
            .on_edge => |ei| {
                const ea0 = va[ei];
                const ea1 = va[(ei + 1) % 3];
                const vid = try st.getOrCreateEdgeEdge(ea0, ea1, eb0, eb1, lpi_pt);
                try st.addEdgeSplit(ea0, ea1, vid);
                try st.addEdgeSplit(eb0, eb1, vid);
                appendUniqueVert(&pts, &n_pts, vid);
            },
            .inside => {
                const vid = try st.getOrCreateLpi(eb0, eb1, ta);
                try st.addEdgeSplit(eb0, eb1, vid);
                try st.addTriInterior(ta, vid);
                appendUniqueVert(&pts, &n_pts, vid);
            },
        }
    }

    // 4. Edges of A strictly crossing plane of B
    for (0..3) |i| {
        const next_i = (i + 1) % 3;
        if (sa[i] * sa[next_i] >= 0) continue;
        const ea0 = va[i];
        const ea1 = va[next_i];
        const lo = @min(ea0, ea1);
        const hi = @max(ea0, ea1);
        const lpi_pt = IndirectPoint{ .lpi = .{
            .p = st.coords_f64.items[lo],
            .q = st.coords_f64.items[hi],
            .r = b0,
            .s = b1,
            .t = b2,
        } };
        const loc = locatePointInTri2D(st, &lpi_pt, vb, da_b, sb_2d);
        switch (loc) {
            .outside => {},
            .on_vert => |vi| {
                const vid = vb[vi];
                try st.addEdgeSplit(ea0, ea1, vid);
                appendUniqueVert(&pts, &n_pts, vid);
            },
            .on_edge => |ej| {
                const eb0 = vb[ej];
                const eb1 = vb[(ej + 1) % 3];
                const vid = try st.getOrCreateEdgeEdge(ea0, ea1, eb0, eb1, lpi_pt);
                try st.addEdgeSplit(ea0, ea1, vid);
                try st.addEdgeSplit(eb0, eb1, vid);
                appendUniqueVert(&pts, &n_pts, vid);
            },
            .inside => {
                const vid = try st.getOrCreateLpi(ea0, ea1, tb);
                try st.addEdgeSplit(ea0, ea1, vid);
                try st.addTriInterior(tb, vid);
                appendUniqueVert(&pts, &n_pts, vid);
            },
        }
    }

    // 5. Handle edge-on-plane boundary crossings (e.g., orthogonal box corner meeting face plane)
    for (0..3) |i| {
        const next_i = (i + 1) % 3;
        if (sa[i] == 0 and sa[next_i] == 0) {
            const ea0 = va[i];
            const ea1 = va[next_i];
            for (0..3) |j| {
                const eb0 = vb[j];
                const eb1 = vb[(j + 1) % 3];
                if (ea0 == eb0 or ea0 == eb1 or ea1 == eb0 or ea1 == eb1) continue;
                const pa = st.getPoint(ea0);
                const pb = st.getPoint(ea1);
                const pc = st.getPoint(eb0);
                const pd = st.getPoint(eb1);
                const d1 = predicates.orient2d_indirect(&pa, &pb, &pc, da_b);
                const d2 = predicates.orient2d_indirect(&pa, &pb, &pd, da_b);
                if (d1 * d2 >= 0) continue;
                const d3 = predicates.orient2d_indirect(&pc, &pd, &pa, da_b);
                const d4 = predicates.orient2d_indirect(&pc, &pd, &pb, da_b);
                if (d3 * d4 >= 0) continue;
                const span = @max(1.0, @abs(b1[0] - b0[0]) + @abs(b1[1] - b0[1]) + @abs(b1[2] - b0[2]));
                const ostep = std.math.pow(f64, 2.0, @floor(std.math.log2(span)));
                const dvec: [3]f64 = switch (da_b) {
                    0 => .{ ostep, 0.0, 0.0 },
                    1 => .{ 0.0, ostep, 0.0 },
                    else => .{ 0.0, 0.0, ostep },
                };
                const c0 = st.coords_f64.items[eb0];
                const c1 = st.coords_f64.items[eb1];
                const pt = IndirectPoint{ .lpi = .{
                    .p = st.coords_f64.items[@min(ea0, ea1)],
                    .q = st.coords_f64.items[@max(ea0, ea1)],
                    .r = c0,
                    .s = c1,
                    .t = .{ c0[0] + dvec[0], c0[1] + dvec[1], c0[2] + dvec[2] },
                } };
                const vid = try st.getOrCreateEdgeEdge(ea0, ea1, eb0, eb1, pt);
                try st.addEdgeSplit(ea0, ea1, vid);
                try st.addEdgeSplit(eb0, eb1, vid);
                appendUniqueVert(&pts, &n_pts, vid);
            }
        }
    }
    for (0..3) |j| {
        const j1 = (j + 1) % 3;
        if (sb[j] == 0 and sb[j1] == 0) {
            const eb0 = vb[j];
            const eb1 = vb[j1];
            for (0..3) |i| {
                const ea0 = va[i];
                const ea1 = va[(i + 1) % 3];
                if (ea0 == eb0 or ea0 == eb1 or ea1 == eb0 or ea1 == eb1) continue;
                const pa = st.getPoint(ea0);
                const pb = st.getPoint(ea1);
                const pc = st.getPoint(eb0);
                const pd = st.getPoint(eb1);
                const d1 = predicates.orient2d_indirect(&pa, &pb, &pc, da_a);
                const d2 = predicates.orient2d_indirect(&pa, &pb, &pd, da_a);
                if (d1 * d2 >= 0) continue;
                const d3 = predicates.orient2d_indirect(&pc, &pd, &pa, da_a);
                const d4 = predicates.orient2d_indirect(&pc, &pd, &pb, da_a);
                if (d3 * d4 >= 0) continue;
                const span = @max(1.0, @abs(a1[0] - a0[0]) + @abs(a1[1] - a0[1]) + @abs(a1[2] - a0[2]));
                const ostep = std.math.pow(f64, 2.0, @floor(std.math.log2(span)));
                const dvec: [3]f64 = switch (da_a) {
                    0 => .{ ostep, 0.0, 0.0 },
                    1 => .{ 0.0, ostep, 0.0 },
                    else => .{ 0.0, 0.0, ostep },
                };
                const c0 = st.coords_f64.items[eb0];
                const c1 = st.coords_f64.items[eb1];
                const pt = IndirectPoint{ .lpi = .{
                    .p = st.coords_f64.items[@min(ea0, ea1)],
                    .q = st.coords_f64.items[@max(ea0, ea1)],
                    .r = c0,
                    .s = c1,
                    .t = .{ c0[0] + dvec[0], c0[1] + dvec[1], c0[2] + dvec[2] },
                } };
                const vid = try st.getOrCreateEdgeEdge(ea0, ea1, eb0, eb1, pt);
                try st.addEdgeSplit(ea0, ea1, vid);
                try st.addEdgeSplit(eb0, eb1, vid);
                appendUniqueVert(&pts, &n_pts, vid);
            }
        }
    }

    try sortAndEmitSegmentChain(st, ta, tb, &pts, n_pts);
}

// ============================================================================
// Exact Per-Triangle 2D CDT (Sloan Edge Recovery + Exact Indirect Orient2D)
// ============================================================================

const CdtTri = struct {
    v: [3]u32,
    alive: bool = true,
};

inline fn dirEdgeKey(a: u32, b: u32) u64 {
    return (@as(u64, a) << 32) | @as(u64, b);
}

const CdtMesh = struct {
    alloc: std.mem.Allocator,
    tris: std.ArrayList(CdtTri) = .empty,
    dir_edges: std.AutoHashMap(u64, usize),
    vert_tris: std.AutoHashMap(u32, std.ArrayList(usize)),

    fn init(alloc: std.mem.Allocator) CdtMesh {
        return .{
            .alloc = alloc,
            .dir_edges = std.AutoHashMap(u64, usize).init(alloc),
            .vert_tris = std.AutoHashMap(u32, std.ArrayList(usize)).init(alloc),
        };
    }

    fn deinit(self: *CdtMesh) void {
        self.tris.deinit(self.alloc);
        self.dir_edges.deinit();
        var it = self.vert_tris.valueIterator();
        while (it.next()) |l| l.deinit(self.alloc);
        self.vert_tris.deinit();
    }

    fn addTri(self: *CdtMesh, v: [3]u32) !usize {
        const ti = self.tris.items.len;
        try self.tris.append(self.alloc, .{ .v = v, .alive = true });
        try self.dir_edges.put(dirEdgeKey(v[0], v[1]), ti);
        try self.dir_edges.put(dirEdgeKey(v[1], v[2]), ti);
        try self.dir_edges.put(dirEdgeKey(v[2], v[0]), ti);
        for (v) |vi| {
            const gop = try self.vert_tris.getOrPut(vi);
            if (!gop.found_existing) gop.value_ptr.* = .empty;
            try gop.value_ptr.append(self.alloc, ti);
        }
        return ti;
    }

    fn removeTri(self: *CdtMesh, ti: usize) void {
        const t = &self.tris.items[ti];
        if (!t.alive) return;
        t.alive = false;
        inline for (0..3) |ei| {
            const k = dirEdgeKey(t.v[ei], t.v[(ei + 1) % 3]);
            if (self.dir_edges.get(k)) |owner| {
                if (owner == ti) _ = self.dir_edges.remove(k);
            }
        }
    }

    fn reviveTri(self: *CdtMesh, ti: usize) !void {
        const t = &self.tris.items[ti];
        if (t.alive) return;
        t.alive = true;
        try self.dir_edges.put(dirEdgeKey(t.v[0], t.v[1]), ti);
        try self.dir_edges.put(dirEdgeKey(t.v[1], t.v[2]), ti);
        try self.dir_edges.put(dirEdgeKey(t.v[2], t.v[0]), ti);
    }

    inline fn hasEdge(self: *const CdtMesh, u: u32, v: u32) bool {
        return self.dir_edges.contains(dirEdgeKey(u, v)) or self.dir_edges.contains(dirEdgeKey(v, u));
    }
};

fn ccw2d(st: *const ArrangementState, a: u32, b: u32, c: u32, da: u2, tri_sign: i8) i8 {
    return st.orient2dVids(a, b, c, da) * tri_sign;
}

const CdtDiagStats = struct {
    first_null: usize = 0,
    walk_abort: usize = 0,
    ear_fail: usize = 0,
    guard_hit: usize = 0,
};

fn earClipSimplePoly(
    st: *const ArrangementState,
    alloc: std.mem.Allocator,
    poly_in: []const u32,
    da: u2,
    tri_sign: i8,
    mesh: *CdtMesh,
    diag: *CdtDiagStats,
) !void {
    var poly: std.ArrayList(u32) = .empty;
    defer poly.deinit(alloc);
    for (poly_in) |v| {
        if (poly.items.len == 0 or poly.items[poly.items.len - 1] != v) {
            try poly.append(alloc, v);
        }
    }
    if (poly.items.len >= 2 and poly.items[0] == poly.items[poly.items.len - 1]) {
        _ = poly.pop();
    }
    if (poly.items.len < 3) return;

    while (poly.items.len > 3) {
        const n = poly.items.len;
        var clipped = false;
        // Prefer strictly positive ears first; fall back to collinear zero-area bridge only if forced
        var pass: u8 = 0;
        while (pass < 2 and !clipped) : (pass += 1) {
            for (0..n) |i| {
                const ip = (i + n - 1) % n;
                const in = (i + 1) % n;
                const a = poly.items[ip];
                const b = poly.items[i];
                const c = poly.items[in];
                if (a == b or b == c or c == a) continue;
                const o = ccw2d(st, a, b, c, da, tri_sign);
                if (pass == 0 and o <= 0) continue;
                if (pass == 1 and o < 0) continue;

                var has_inside = false;
                if (o > 0) {
                    for (0..n) |j| {
                        if (j == ip or j == i or j == in) continue;
                        const w = poly.items[j];
                        if (w == a or w == b or w == c) continue;
                        if (ccw2d(st, a, b, w, da, tri_sign) >= 0 and
                            ccw2d(st, b, c, w, da, tri_sign) >= 0 and
                            ccw2d(st, c, a, w, da, tri_sign) >= 0)
                        {
                            has_inside = true;
                            break;
                        }
                    }
                }
                if (!has_inside) {
                    if (o > 0) {
                        _ = try mesh.addTri(.{ a, b, c });
                    }
                    _ = poly.orderedRemove(i);
                    clipped = true;
                    break;
                }
            }
        }
        if (!clipped) {
            diag.ear_fail += 1;
            break;
        }
    }
    if (poly.items.len == 3) {
        const a = poly.items[0];
        const b = poly.items[1];
        const c = poly.items[2];
        if (a != b and b != c and c != a and ccw2d(st, a, b, c, da, tri_sign) > 0) {
            _ = try mesh.addTri(.{ a, b, c });
        }
    }
}

fn enforceConstraintCavity(
    st: *const ArrangementState,
    alloc: std.mem.Allocator,
    mesh: *CdtMesh,
    p_start: u32,
    q_end: u32,
    da: u2,
    tri_sign: i8,
    diag: *CdtDiagStats,
) !void {
    var stack: std.ArrayList([2]u32) = .empty;
    defer stack.deinit(alloc);
    try stack.append(alloc, .{ p_start, q_end });

    var guard: usize = 0;
    while (stack.items.len > 0 and guard < 2048) {
        guard += 1;
        const seg = stack.pop().?;
        const p = seg[0];
        const q = seg[1];
        if (p == q or mesh.hasEdge(p, q)) continue;

        // Locate starting triangle around p whose opposite edge (l, r) straddles ray p -> q
        var first_t: ?usize = null;
        var curr_l: u32 = 0;
        var curr_r: u32 = 0;
        var hit_collinear: ?u32 = null;

        if (mesh.vert_tris.get(p)) |ptris| {
            for (ptris.items) |ti| {
                const t = mesh.tris.items[ti];
                if (!t.alive) continue;
                var pi: ?usize = null;
                inline for (0..3) |k| {
                    if (t.v[k] == p) {
                        pi = k;
                        break;
                    }
                }
                if (pi == null) continue;
                const l = t.v[(pi.? + 2) % 3];
                const r = t.v[(pi.? + 1) % 3];
                const sl = ccw2d(st, p, q, l, da, tri_sign);
                const sr = ccw2d(st, p, q, r, da, tri_sign);

                const dom = dominantLineAxis(st.coords_f64.items[p], st.coords_f64.items[q]);
                if (sr == 0 and indirectBetweenOnAxis(st, p, q, r, dom)) {
                    hit_collinear = r;
                    break;
                }
                if (sl == 0 and indirectBetweenOnAxis(st, p, q, l, dom)) {
                    hit_collinear = l;
                    break;
                }
                if (sl > 0 and sr < 0) {
                    first_t = ti;
                    curr_l = l;
                    curr_r = r;
                    break;
                }
            }
        }

        if (hit_collinear) |mid_v| {
            try stack.append(alloc, .{ mid_v, q });
            try stack.append(alloc, .{ p, mid_v });
            continue;
        }
        if (first_t == null) {
            diag.first_null += 1;
            continue;
        }

        var upper_chain: std.ArrayList(u32) = .empty;
        defer upper_chain.deinit(alloc);
        var lower_chain: std.ArrayList(u32) = .empty;
        defer lower_chain.deinit(alloc);
        try upper_chain.append(alloc, p);
        try lower_chain.append(alloc, p);
        try upper_chain.append(alloc, curr_l);
        try lower_chain.append(alloc, curr_r);

        var deleted_tris: std.ArrayList(usize) = .empty;
        defer deleted_tris.deinit(alloc);
        mesh.removeTri(first_t.?);
        try deleted_tris.append(alloc, first_t.?);
        var target_end: u32 = q;
        var walk_steps: usize = 0;
        var walk_aborted = false;

        while (walk_steps < mesh.tris.items.len + 4) {
            walk_steps += 1;
            const next_ti = mesh.dir_edges.get(dirEdgeKey(curr_l, curr_r)) orelse {
                walk_aborted = true;
                break;
            };
            const nt = mesh.tris.items[next_ti];
            if (!nt.alive) {
                walk_aborted = true;
                break;
            }
            const opp: u32 = if (nt.v[0] == curr_l and nt.v[1] == curr_r)
                nt.v[2]
            else if (nt.v[1] == curr_l and nt.v[2] == curr_r)
                nt.v[0]
            else
                nt.v[1];
            mesh.removeTri(next_ti);
            try deleted_tris.append(alloc, next_ti);

            if (opp == q) {
                target_end = q;
                break;
            }
            const s = ccw2d(st, p, q, opp, da, tri_sign);
            if (s == 0) {
                target_end = opp;
                break;
            } else if (s > 0) {
                try upper_chain.append(alloc, opp);
                curr_l = opp;
            } else {
                try lower_chain.append(alloc, opp);
                curr_r = opp;
            }
        }
        if (walk_aborted) {
            diag.walk_abort += 1;
            for (deleted_tris.items) |dti| try mesh.reviveTri(dti);
            continue;
        }

        // Upper CCW loop: [p, target_end, u_last, ..., u_1]
        var up_poly: std.ArrayList(u32) = .empty;
        defer up_poly.deinit(alloc);
        try up_poly.append(alloc, p);
        try up_poly.append(alloc, target_end);
        var ui = upper_chain.items.len;
        while (ui > 1) {
            ui -= 1;
            try up_poly.append(alloc, upper_chain.items[ui]);
        }
        try earClipSimplePoly(st, alloc, up_poly.items, da, tri_sign, mesh, diag);

        // Lower CCW loop: [p, r_1, ..., r_last, target_end]
        try lower_chain.append(alloc, target_end);
        try earClipSimplePoly(st, alloc, lower_chain.items, da, tri_sign, mesh, diag);

        if (target_end != q) {
            try stack.append(alloc, .{ target_end, q });
        }
    }
    if (guard >= 2048) diag.guard_hit += 1;
}

fn triangulateArrangedTriangle(
    st: *ArrangementState,
    out_alloc: std.mem.Allocator,
    alloc: std.mem.Allocator,
    tri_idx: u32,
    out_sub: *std.ArrayList([3]u32),
    diag: *CdtDiagStats,
) !void {
    const tr = st.tris.items[tri_idx];
    const tv = tr.v;

    // Collect boundary edge splits on all 3 edges
    var e_splits: [3]std.ArrayList(u32) = .{ .empty, .empty, .empty };
    defer for (&e_splits) |*l| l.deinit(alloc);

    var any_split = false;
    inline for (0..3) |ei| {
        const u = tv[ei];
        const v = tv[(ei + 1) % 3];
        if (st.edge_splits.get(makeEdgeKey(u, v))) |sp| {
            if (sp.items.len > 0) {
                any_split = true;
                try e_splits[ei].appendSlice(alloc, sp.items);
                const axis = dominantLineAxis(st.coords_f64.items[u], st.coords_f64.items[v]);
                const dir_sign = st.compareCoord(u, v, axis);
                const items = e_splits[ei].items;
                for (1..items.len) |i| {
                    var j = i;
                    while (j > 0) : (j -= 1) {
                        const c = st.compareCoord(items[j - 1], items[j], axis) * (-dir_sign);
                        if (c <= 0) break;
                        std.mem.swap(u32, &items[j - 1], &items[j]);
                    }
                }
            }
        }
    }

    const ints: []const u32 = if (st.tri_interiors.get(tri_idx)) |l| l.items else &.{};
    const cons: []const ConstraintSeg = if (st.tri_constraints.get(tri_idx)) |l| l.items else &.{};

    // Fast path: untouched triangle!
    if (!any_split and ints.len == 0 and cons.len == 0) {
        try out_sub.append(out_alloc, tv);
        return;
    }

    const p0 = st.coords_f64.items[tv[0]];
    const p1 = st.coords_f64.items[tv[1]];
    const p2 = st.coords_f64.items[tv[2]];
    const da = dominantDropAxis(p0, p1, p2);
    const tri_sign = st.orient2dVids(tv[0], tv[1], tv[2], da);
    if (tri_sign == 0) return;

    // Split crossing constraint segments in 2D via exact TPI (or LPI when coplanar/singular)
    var extra_ints: std.ArrayList(u32) = .empty;
    defer extra_ints.deinit(alloc);
    try extra_ints.appendSlice(alloc, ints);

    const SegBox = struct {
        seg: ConstraintSeg,
        min_u: f64,
        max_u: f64,
        min_v: f64,
        max_v: f64,
    };
    const makeSegBox = struct {
        fn f(s: *const ArrangementState, c: ConstraintSeg, d_ax: u2) SegBox {
            const c0 = proj2d(s.coords_f64.items[c.v0], d_ax);
            const c1 = proj2d(s.coords_f64.items[c.v1], d_ax);
            return .{
                .seg = c,
                .min_u = @min(c0[0], c1[0]) - 1e-7,
                .max_u = @max(c0[0], c1[0]) + 1e-7,
                .min_v = @min(c0[1], c1[1]) - 1e-7,
                .max_v = @max(c0[1], c1[1]) + 1e-7,
            };
        }
    }.f;

    var seg_list: std.ArrayList(SegBox) = .empty;
    defer seg_list.deinit(alloc);
    var seen_segs = std.AutoHashMap(u64, void).init(alloc);
    defer seen_segs.deinit();
    for (cons) |c| {
        if (c.v0 == c.v1) continue;
        const ek = makeEdgeKey(c.v0, c.v1);
        if ((try seen_segs.getOrPut(ek)).found_existing) continue;
        try seg_list.append(alloc, makeSegBox(st, c, da));
    }

    const triCoplanarWith = struct {
        fn f(s: *const ArrangementState, a_idx: u32, b_idx: u32) bool {
            const va = s.tris.items[a_idx].v;
            const vb = s.tris.items[b_idx].v;
            const a0 = s.coords_f64.items[va[0]];
            const a1 = s.coords_f64.items[va[1]];
            const a2 = s.coords_f64.items[va[2]];
            return predicates.orient3d(a0, a1, a2, s.coords_f64.items[vb[0]]) == 0.0 and
                predicates.orient3d(a0, a1, a2, s.coords_f64.items[vb[1]]) == 0.0 and
                predicates.orient3d(a0, a1, a2, s.coords_f64.items[vb[2]]) == 0.0;
        }
    }.f;

    const span = @max(1.0, @abs(p1[0] - p0[0]) + @abs(p1[1] - p0[1]) + @abs(p1[2] - p0[2]));
    const ortho_step: f64 = std.math.pow(f64, 2.0, @floor(std.math.log2(span)));
    const drop_vec: [3]f64 = switch (da) {
        0 => .{ ortho_step, 0.0, 0.0 },
        1 => .{ 0.0, ortho_step, 0.0 },
        else => .{ 0.0, 0.0, ortho_step },
    };

    var ci: usize = 0;
    while (ci < seg_list.items.len and seg_list.items.len < 4096) : (ci += 1) {
        var cj: usize = ci + 1;
        while (cj < seg_list.items.len) : (cj += 1) {
            const sb1 = seg_list.items[ci];
            const sb2 = seg_list.items[cj];
            if (sb1.max_u < sb2.min_u or sb2.max_u < sb1.min_u or
                sb1.max_v < sb2.min_v or sb2.max_v < sb1.min_v) continue;
            const s1 = sb1.seg;
            const s2 = sb2.seg;
            if (s1.v0 == s2.v0 or s1.v0 == s2.v1 or s1.v1 == s2.v0 or s1.v1 == s2.v1) continue;
            if (s1.other_tri == s2.other_tri) continue;

            // Fast f64 pre-filter: reject clearly same-side segments before indirect predicates
            {
                const fa = proj2d(st.coords_f64.items[s1.v0], da);
                const fb = proj2d(st.coords_f64.items[s1.v1], da);
                const fc = proj2d(st.coords_f64.items[s2.v0], da);
                const fd = proj2d(st.coords_f64.items[s2.v1], da);
                const d1 = predicates.orient2d(fa, fb, fc);
                const d2 = predicates.orient2d(fa, fb, fd);
                const ab_scale = (@abs(fb[0] - fa[0]) + @abs(fb[1] - fa[1]) + 1.0);
                const eps_f = 1e-8 * ab_scale * ab_scale;
                if ((d1 > eps_f and d2 > eps_f) or (d1 < -eps_f and d2 < -eps_f)) continue;
                const d3 = predicates.orient2d(fc, fd, fa);
                const d4 = predicates.orient2d(fc, fd, fb);
                const cd_scale = (@abs(fd[0] - fc[0]) + @abs(fd[1] - fc[1]) + 1.0);
                const eps_cd = 1e-8 * cd_scale * cd_scale;
                if ((d3 > eps_cd and d4 > eps_cd) or (d3 < -eps_cd and d4 < -eps_cd)) continue;
            }

            const pa = st.getPoint(s1.v0);
            const pb = st.getPoint(s1.v1);
            const pc = st.getPoint(s2.v0);
            const pd = st.getPoint(s2.v1);
            const o1 = predicates.orient2d_indirect(&pa, &pb, &pc, da);
            const o2 = predicates.orient2d_indirect(&pa, &pb, &pd, da);
            if (o1 * o2 >= 0) continue;
            const o3 = predicates.orient2d_indirect(&pc, &pd, &pa, da);
            const o4 = predicates.orient2d_indirect(&pc, &pd, &pb, da);
            if (o3 * o4 >= 0) continue;

            var split_vid: ?u32 = null;
            const s1_cop = s1.is_coplanar or triCoplanarWith(st, tri_idx, s1.other_tri);
            const s2_cop = s2.is_coplanar or triCoplanarWith(st, tri_idx, s2.other_tri);
            if (!s1_cop and !s2_cop and !triCoplanarWith(st, s1.other_tri, s2.other_tri)) {
                const ta = st.tris.items[tri_idx].v;
                const tb = st.tris.items[s1.other_tri].v;
                const tc = st.tris.items[s2.other_tri].v;
                const cand = IndirectPoint{ .tpi = .{
                    .p1 = st.coords_f64.items[ta[0]],
                    .p2 = st.coords_f64.items[ta[1]],
                    .p3 = st.coords_f64.items[ta[2]],
                    .q1 = st.coords_f64.items[tb[0]],
                    .q2 = st.coords_f64.items[tb[1]],
                    .q3 = st.coords_f64.items[tb[2]],
                    .r1 = st.coords_f64.items[tc[0]],
                    .r2 = st.coords_f64.items[tc[1]],
                    .r3 = st.coords_f64.items[tc[2]],
                } };
                if (predicates.isIndirectPointNonSingular(&cand) and
                    locatePointInTri2D(st, &cand, tv, da, tri_sign) != .outside)
                {
                    split_vid = try st.getOrCreateTpi(tri_idx, s1.other_tri, s2.other_tri);
                }
            }
            if (split_vid == null and (s1_cop != s2_cop)) {
                const cop_seg = if (s1_cop) s1 else s2;
                const trans_tri = if (s1_cop) s2.other_tri else s1.other_tri;
                const tt = st.tris.items[trans_tri].v;
                const cand = IndirectPoint{ .lpi = .{
                    .p = st.coords_f64.items[cop_seg.v0],
                    .q = st.coords_f64.items[cop_seg.v1],
                    .r = st.coords_f64.items[tt[0]],
                    .s = st.coords_f64.items[tt[1]],
                    .t = st.coords_f64.items[tt[2]],
                } };
                if (predicates.isIndirectPointNonSingular(&cand) and
                    locatePointInTri2D(st, &cand, tv, da, tri_sign) != .outside)
                {
                    split_vid = try st.addIndirectPoint(cand);
                }
            }
            if (split_vid == null) {
                const c0 = st.coords_f64.items[s2.v0];
                const c1 = st.coords_f64.items[s2.v1];
                const c2 = [3]f64{ c0[0] + drop_vec[0], c0[1] + drop_vec[1], c0[2] + drop_vec[2] };
                const cand = IndirectPoint{ .lpi = .{
                    .p = st.coords_f64.items[s1.v0],
                    .q = st.coords_f64.items[s1.v1],
                    .r = c0,
                    .s = c1,
                    .t = c2,
                } };
                if (predicates.isIndirectPointNonSingular(&cand) and
                    locatePointInTri2D(st, &cand, tv, da, tri_sign) != .outside)
                {
                    split_vid = try st.getOrCreateEdgeEdge(s1.v0, s1.v1, s2.v0, s2.v1, cand);
                }
            }
            if (split_vid == null) continue;
            const tpi_vid = split_vid.?;
            if (tpi_vid == s1.v0 or tpi_vid == s1.v1 or tpi_vid == s2.v0 or tpi_vid == s2.v1) continue;

            try extra_ints.append(alloc, tpi_vid);
            seg_list.items[ci] = makeSegBox(st, .{ .v0 = s1.v0, .v1 = tpi_vid, .other_tri = s1.other_tri, .is_coplanar = s1.is_coplanar }, da);
            seg_list.items[cj] = makeSegBox(st, .{ .v0 = s2.v0, .v1 = tpi_vid, .other_tri = s2.other_tri, .is_coplanar = s2.is_coplanar }, da);
            if (!(try seen_segs.getOrPut(makeEdgeKey(tpi_vid, s1.v1))).found_existing) {
                try seg_list.append(alloc, makeSegBox(st, .{ .v0 = tpi_vid, .v1 = s1.v1, .other_tri = s1.other_tri, .is_coplanar = s1.is_coplanar }, da));
            }
            if (!(try seen_segs.getOrPut(makeEdgeKey(tpi_vid, s2.v1))).found_existing) {
                try seg_list.append(alloc, makeSegBox(st, .{ .v0 = tpi_vid, .v1 = s2.v1, .other_tri = s2.other_tri, .is_coplanar = s2.is_coplanar }, da));
            }
        }
    }

    var resolved_cons: std.ArrayList([2]u32) = .empty;
    defer resolved_cons.deinit(alloc);
    for (seg_list.items) |sb_item| {
        const c = sb_item.seg;
        if (c.v0 != c.v1) try resolved_cons.append(alloc, .{ c.v0, c.v1 });
    }

    var mesh = CdtMesh.init(alloc);
    defer mesh.deinit();
    _ = try mesh.addTri(tv);

    // 1. Insert boundary edge split vertices cleanly on their directed edges (O(1) lookup)
    inline for (0..3) |ei| {
        const u_start = tv[ei];
        const v_end = tv[(ei + 1) % 3];
        var prev_u = u_start;
        for (e_splits[ei].items) |w| {
            if (mesh.dir_edges.get(dirEdgeKey(prev_u, v_end))) |ti| {
                const ct = mesh.tris.items[ti];
                if (ct.alive) {
                    const opp = if (ct.v[0] == prev_u and ct.v[1] == v_end)
                        ct.v[2]
                    else if (ct.v[1] == prev_u and ct.v[2] == v_end)
                        ct.v[0]
                    else
                        ct.v[1];
                    mesh.removeTri(ti);
                    _ = try mesh.addTri(.{ prev_u, w, opp });
                    _ = try mesh.addTri(.{ w, v_end, opp });
                    prev_u = w;
                }
            }
        }
    }

    // 2. Insert interior vertices incrementally via O(sqrt(T)) visibility walk
    var last_walk_ti: usize = 0;
    for (extra_ints.items) |iv| {
        if (mesh.vert_tris.contains(iv)) continue;

        const pt = st.getPoint(iv);
        var loc_ti: ?usize = null;
        var on_edge: ?u8 = null;

        // Try visibility walk starting from an alive triangle
        var cur_ti: ?usize = null;
        if (last_walk_ti < mesh.tris.items.len and mesh.tris.items[last_walk_ti].alive) {
            cur_ti = last_walk_ti;
        } else {
            var rev_i = mesh.tris.items.len;
            while (rev_i > 0) {
                rev_i -= 1;
                if (mesh.tris.items[rev_i].alive) {
                    cur_ti = rev_i;
                    break;
                }
            }
        }

        var already = false;
        var steps: usize = 0;
        const max_walk = mesh.tris.items.len + 4;
        while (cur_ti != null and steps < max_walk) : (steps += 1) {
            const cti = cur_ti.?;
            const ct = mesh.tris.items[cti];
            if (!ct.alive) {
                cur_ti = null;
                break;
            }
            const loc = locatePointInTri2D(st, &pt, ct.v, da, tri_sign);
            switch (loc) {
                .inside => {
                    loc_ti = cti;
                    on_edge = null;
                    last_walk_ti = cti;
                    break;
                },
                .on_edge => |ei| {
                    loc_ti = cti;
                    on_edge = ei;
                    last_walk_ti = cti;
                    break;
                },
                .on_vert => {
                    already = true;
                    last_walk_ti = cti;
                    break;
                },
                .outside => {
                    var stepped: ?usize = null;
                    const t0 = st.getPoint(ct.v[0]);
                    const t1 = st.getPoint(ct.v[1]);
                    const t2 = st.getPoint(ct.v[2]);
                    const pts_tri = [3]IndirectPoint{ t0, t1, t2 };
                    inline for (0..3) |ei| {
                        if (stepped == null) {
                            const s = predicates.orient2d_indirect(&pts_tri[ei], &pts_tri[(ei + 1) % 3], &pt, da) * tri_sign;
                            if (s < 0) {
                                stepped = mesh.dir_edges.get(dirEdgeKey(ct.v[(ei + 1) % 3], ct.v[ei]));
                            }
                        }
                    }
                    cur_ti = stepped;
                },
            }
        }

        if (already) continue;
        if (loc_ti == null) {
            for (mesh.tris.items, 0..) |ct, ti| {
                if (!ct.alive) continue;
                const loc = locatePointInTri2D(st, &pt, ct.v, da, tri_sign);
                switch (loc) {
                    .outside => {},
                    .on_vert => {
                        already = true;
                        break;
                    },
                    .on_edge => |ei| {
                        loc_ti = ti;
                        on_edge = ei;
                        break;
                    },
                    .inside => {
                        loc_ti = ti;
                        on_edge = null;
                        break;
                    },
                }
            }
        }
        if (already or loc_ti == null) continue;

        const target = mesh.tris.items[loc_ti.?];
        if (on_edge) |ei| {
            const ea = target.v[ei];
            const eb = target.v[(ei + 1) % 3];
            const opp_a = target.v[(ei + 2) % 3];
            const adj_ti_opt = mesh.dir_edges.get(dirEdgeKey(eb, ea));
            mesh.removeTri(loc_ti.?);
            last_walk_ti = try mesh.addTri(.{ ea, iv, opp_a });
            _ = try mesh.addTri(.{ iv, eb, opp_a });

            if (adj_ti_opt) |oti| {
                const oct = mesh.tris.items[oti];
                if (oct.alive) {
                    const ob = if (oct.v[0] == eb and oct.v[1] == ea)
                        oct.v[2]
                    else if (oct.v[1] == eb and oct.v[2] == ea)
                        oct.v[0]
                    else
                        oct.v[1];
                    mesh.removeTri(oti);
                    _ = try mesh.addTri(.{ eb, iv, ob });
                    _ = try mesh.addTri(.{ iv, ea, ob });
                }
            }
        } else {
            mesh.removeTri(loc_ti.?);
            last_walk_ti = try mesh.addTri(.{ target.v[0], target.v[1], iv });
            _ = try mesh.addTri(.{ target.v[1], target.v[2], iv });
            _ = try mesh.addTri(.{ target.v[2], target.v[0], iv });
        }
    }

    // 3. Enforce all constraint segments via exact Sloan cavity walk + ear clipping
    for (resolved_cons.items) |seg| {
        try enforceConstraintCavity(st, alloc, &mesh, seg[0], seg[1], da, tri_sign, diag);
    }

    // 4. Canonical Parabolic-Lift Constrained Delaunay Flip via O(T log T) Lawson edge queue
    if (resolved_cons.items.len > 0 or extra_ints.items.len > 0) {
        var con_edge_set = std.AutoHashMap(u64, void).init(alloc);
        defer con_edge_set.deinit();
        for (resolved_cons.items) |seg| {
            try con_edge_set.put(makeEdgeKey(seg[0], seg[1]), {});
        }

        var flip_queue: std.ArrayList([2]u32) = .empty;
        defer flip_queue.deinit(alloc);
        var in_queue = std.AutoHashMap(u64, void).init(alloc);
        defer in_queue.deinit();

        const pushEdge = struct {
            fn f(
                q: *std.ArrayList([2]u32),
                iq: *std.AutoHashMap(u64, void),
                con: *const std.AutoHashMap(u64, void),
                a_v: u32,
                b_v: u32,
                all: std.mem.Allocator,
            ) !void {
                const ek = makeEdgeKey(a_v, b_v);
                if (con.contains(ek) or iq.contains(ek)) return;
                try iq.put(ek, {});
                try q.append(all, .{ a_v, b_v });
            }
        }.f;

        for (mesh.tris.items) |t1| {
            if (!t1.alive) continue;
            inline for (0..3) |ei| {
                const a = t1.v[ei];
                const b = t1.v[(ei + 1) % 3];
                if (a < b and mesh.dir_edges.contains(dirEdgeKey(b, a))) {
                    try pushEdge(&flip_queue, &in_queue, &con_edge_set, a, b, alloc);
                }
            }
        }

        const max_flips = mesh.tris.items.len * 8 + 16;
        var flips: usize = 0;
        while (flip_queue.items.len > 0 and flips < max_flips) {
            const edge = flip_queue.pop().?;
            const a = edge[0];
            const b = edge[1];
            const ek = makeEdgeKey(a, b);
            _ = in_queue.remove(ek);
            if (con_edge_set.contains(ek)) continue;

            const t1_i = mesh.dir_edges.get(dirEdgeKey(a, b)) orelse continue;
            const t2_i = mesh.dir_edges.get(dirEdgeKey(b, a)) orelse continue;
            const t1 = mesh.tris.items[t1_i];
            const t2 = mesh.tris.items[t2_i];
            if (!t1.alive or !t2.alive) continue;

            const c = if (t1.v[0] == a and t1.v[1] == b)
                t1.v[2]
            else if (t1.v[1] == a and t1.v[2] == b)
                t1.v[0]
            else
                t1.v[1];
            const d = if (t2.v[0] == b and t2.v[1] == a)
                t2.v[2]
            else if (t2.v[1] == b and t2.v[2] == a)
                t2.v[0]
            else
                t2.v[1];
            if (c == d) continue;

            // Require strict convexity of quad (a, d, b, c) under exact indirect ccw2d
            if (ccw2d(st, c, d, a, da, tri_sign) >= 0) continue;
            if (ccw2d(st, c, d, b, da, tri_sign) <= 0) continue;

            const ua = proj2d(st.coords_f64.items[a], da);
            const ub = proj2d(st.coords_f64.items[b], da);
            const uc = proj2d(st.coords_f64.items[c], da);
            const ud = proj2d(st.coords_f64.items[d], da);
            const s_raw = signF64(predicates.orient2d(ua, ub, uc));
            if (s_raw == 0) continue;
            if (signF64(predicates.orient2d(ud, uc, ua)) * s_raw <= 0) continue;
            if (signF64(predicates.orient2d(uc, ud, ub)) * s_raw <= 0) continue;

            const lift = struct {
                fn f(p: [2]f64) [3]f64 {
                    return .{ p[0], p[1], p[0] * p[0] + p[1] * p[1] };
                }
            }.f;
            const det_lift = predicates.orient3d(lift(ua), lift(ub), lift(uc), lift(ud)) * @as(f64, @floatFromInt(s_raw));
            const do_flip = (det_lift > 0.0) or (det_lift == 0.0 and makeEdgeKey(c, d) < ek);
            if (!do_flip) continue;

            mesh.removeTri(t1_i);
            mesh.removeTri(t2_i);
            _ = try mesh.addTri(.{ d, c, a });
            _ = try mesh.addTri(.{ c, d, b });
            flips += 1;

            try pushEdge(&flip_queue, &in_queue, &con_edge_set, a, d, alloc);
            try pushEdge(&flip_queue, &in_queue, &con_edge_set, d, b, alloc);
            try pushEdge(&flip_queue, &in_queue, &con_edge_set, b, c, alloc);
            try pushEdge(&flip_queue, &in_queue, &con_edge_set, c, a, alloc);
        }
    }

    for (mesh.tris.items) |ct| {
        if (ct.alive and ct.v[0] != ct.v[1] and ct.v[1] != ct.v[2] and ct.v[2] != ct.v[0]) {
            try out_sub.append(out_alloc, ct.v);
        }
    }
}

// ============================================================================
// Exact Topology-Safe Ray Parity Classifier (Plucker + Orient3D SoS)
// ============================================================================

const PatchClass = enum { outside, inside, coplanar_same, coplanar_opp };

const CompactRayNode = struct {
    min: [3]f32,
    max: [3]f32,
    left_or_start: u32,
    count: u32,
};

const CompactRayBvh = struct {
    tri_indices: []u32,
    nodes: std.ArrayList(CompactRayNode),

    fn build(alloc: std.mem.Allocator, brep: *const BRepSolid) !CompactRayBvh {
        const tri_count: u32 = @intCast(brep.indices.items.len / 3);
        if (tri_count == 0) return .{ .tri_indices = &.{}, .nodes = .empty };
        const tri_indices = try alloc.alloc(u32, tri_count);
        errdefer alloc.free(tri_indices);
        for (0..tri_count) |t| tri_indices[t] = @intCast(t);
        var nodes: std.ArrayList(CompactRayNode) = .empty;
        errdefer nodes.deinit(alloc);
        try nodes.ensureTotalCapacity(alloc, tri_count / 3 + 16);
        try nodes.append(alloc, undefined);
        try buildRec(alloc, tri_indices, brep, &nodes, 0, 0, tri_count);
        return .{
            .tri_indices = tri_indices,
            .nodes = nodes,
        };
    }

    fn deinit(self: *CompactRayBvh, alloc: std.mem.Allocator) void {
        if (self.tri_indices.len > 0) alloc.free(self.tri_indices);
        self.nodes.deinit(alloc);
        self.tri_indices = &.{};
        self.nodes = .empty;
    }

    fn buildRec(alloc: std.mem.Allocator, tri_indices: []u32, brep: *const BRepSolid, nodes: *std.ArrayList(CompactRayNode), node_idx: u32, start: u32, count: u32) !void {
        var bmin = [3]f32{ 1e30, 1e30, 1e30 };
        var bmax = [3]f32{ -1e30, -1e30, -1e30 };
        var cmin = [3]f32{ 1e30, 1e30, 1e30 };
        var cmax = [3]f32{ -1e30, -1e30, -1e30 };
        const pad: f64 = 1e-4;
        for (tri_indices[start .. start + count]) |t| {
            const p0 = brep.vertices.items[brep.indices.items[t * 3 + 0]];
            const p1 = brep.vertices.items[brep.indices.items[t * 3 + 1]];
            const p2 = brep.vertices.items[brep.indices.items[t * 3 + 2]];
            const mins = [3]f64{ @min(p0.x, @min(p1.x, p2.x)), @min(p0.y, @min(p1.y, p2.y)), @min(p0.z, @min(p1.z, p2.z)) };
            const maxs = [3]f64{ @max(p0.x, @max(p1.x, p2.x)), @max(p0.y, @max(p1.y, p2.y)), @max(p0.z, @max(p1.z, p2.z)) };
            inline for (0..3) |k| {
                const lo: f32 = @floatCast(mins[k] - pad);
                const hi: f32 = @floatCast(maxs[k] + pad);
                bmin[k] = @min(bmin[k], lo);
                bmax[k] = @max(bmax[k], hi);
                const c = 0.5 * (lo + hi);
                cmin[k] = @min(cmin[k], c);
                cmax[k] = @max(cmax[k], c);
            }
        }
        if (count <= 8) {
            nodes.items[node_idx] = .{ .min = bmin, .max = bmax, .left_or_start = start, .count = count };
            return;
        }
        const ex = cmax[0] - cmin[0];
        const ey = cmax[1] - cmin[1];
        const ez = cmax[2] - cmin[2];
        const axis: usize = if (ex >= ey and ex >= ez) 0 else if (ey >= ez) 1 else 2;
        const mid_val: f32 = 0.5 * (cmin[axis] + cmax[axis]);
        var left: u32 = start;
        var right: u32 = start + count;
        while (left < right) {
            const t = tri_indices[left];
            const p0 = brep.vertices.items[brep.indices.items[t * 3 + 0]];
            const p1 = brep.vertices.items[brep.indices.items[t * 3 + 1]];
            const p2 = brep.vertices.items[brep.indices.items[t * 3 + 2]];
            const c: f32 = switch (axis) {
                0 => @floatCast(0.5 * (@min(p0.x, @min(p1.x, p2.x)) + @max(p0.x, @max(p1.x, p2.x)))),
                1 => @floatCast(0.5 * (@min(p0.y, @min(p1.y, p2.y)) + @max(p0.y, @max(p1.y, p2.y)))),
                else => @floatCast(0.5 * (@min(p0.z, @min(p1.z, p2.z)) + @max(p0.z, @max(p1.z, p2.z)))),
            };
            if (c < mid_val) {
                left += 1;
            } else {
                right -= 1;
                std.mem.swap(u32, &tri_indices[left], &tri_indices[right]);
            }
        }
        var l_cnt = left - start;
        if (l_cnt == 0 or l_cnt == count) l_cnt = count / 2;
        const left_idx: u32 = @intCast(nodes.items.len);
        try nodes.append(alloc, undefined);
        try nodes.append(alloc, undefined);
        nodes.items[node_idx] = .{ .min = bmin, .max = bmax, .left_or_start = left_idx, .count = 0 };
        try buildRec(alloc, tri_indices, brep, nodes, left_idx, start, l_cnt);
        try buildRec(alloc, tri_indices, brep, nodes, left_idx + 1, start + l_cnt, count - l_cnt);
    }

    inline fn overlaps(a_min: [3]f32, a_max: [3]f32, b_min: Vec3d, b_max: Vec3d) bool {
        return @as(f64, a_max[0]) >= b_min.x and @as(f64, a_min[0]) <= b_max.x and
            @as(f64, a_max[1]) >= b_min.y and @as(f64, a_min[1]) <= b_max.y and
            @as(f64, a_max[2]) >= b_min.z and @as(f64, a_min[2]) <= b_max.z;
    }

    inline fn rayHitsBox(bmin: [3]f64, bmax: [3]f64, orig: [3]f64, inv_dir: [3]f64) bool {
        var tmin: f64 = 0.0;
        var tmax: f64 = 1.0;
        inline for (0..3) |k| {
            const t0 = (bmin[k] - orig[k]) * inv_dir[k];
            const t1 = (bmax[k] - orig[k]) * inv_dir[k];
            const t_lo = @min(t0, t1);
            const t_hi = @max(t0, t1);
            tmin = @max(tmin, t_lo);
            tmax = @min(tmax, t_hi);
        }
        return tmin <= tmax + 1e-9;
    }
};

fn classifyPatchAgainstBrep(
    work_alloc: std.mem.Allocator,
    bvh: ?*const CompactRayBvh,
    brep: *const BRepSolid,
    tri_pts: [3][3]f64,
    orig_pts: [3][3]f64,
    tri_n: Vec3d,
    pt: Vec3d,
) PatchClass {
    const checkCoplanarTri = struct {
        fn hit(a: Vec3d, b: Vec3d, c: Vec3d, t_pts: [3][3]f64, o_pts: [3][3]f64, pt_c: Vec3d, pt_n: Vec3d) ?PatchClass {
            const aa = [3]f64{ a.x, a.y, a.z };
            const ba = [3]f64{ b.x, b.y, b.z };
            const ca = [3]f64{ c.x, c.y, c.z };
            const pts_cop = predicates.orient3d(aa, ba, ca, t_pts[0]) == 0.0 and
                predicates.orient3d(aa, ba, ca, t_pts[1]) == 0.0 and
                predicates.orient3d(aa, ba, ca, t_pts[2]) == 0.0;
            const orig_cop = predicates.orient3d(aa, ba, ca, o_pts[0]) == 0.0 and
                predicates.orient3d(aa, ba, ca, o_pts[1]) == 0.0 and
                predicates.orient3d(aa, ba, ca, o_pts[2]) == 0.0;
            if (!pts_cop and !orig_cop) {
                return null;
            }
            const da = dominantDropAxis(aa, ba, ca);
            const a2 = proj2d(aa, da);
            const b2 = proj2d(ba, da);
            const c2 = proj2d(ca, da);
            const s_tr = signF64(predicates.orient2d(a2, b2, c2));
            if (s_tr == 0) return null;
            const p2 = proj2d(.{ pt_c.x, pt_c.y, pt_c.z }, da);
            if (signF64(predicates.orient2d(a2, b2, p2)) * s_tr < 0) return null;
            if (signF64(predicates.orient2d(b2, c2, p2)) * s_tr < 0) return null;
            if (signF64(predicates.orient2d(c2, a2, p2)) * s_tr < 0) return null;
            const tr_n = b.sub(a).cross(c.sub(a));
            return if (pt_n.dot(tr_n) >= 0.0) .coplanar_same else .coplanar_opp;
        }
    }.hit;

    const pt_arr = [3]f64{ pt.x, pt.y, pt.z };
    _ = pt_arr;
    if (bvh) |b| {
        if (b.nodes.items.len > 0) {
            var stack: [128]u32 = undefined;
            var sp: usize = 0;
            stack[sp] = 0;
            sp += 1;
            while (sp > 0) {
                sp -= 1;
                const node = b.nodes.items[stack[sp]];
                if (!CompactRayBvh.overlaps(node.min, node.max, pt, pt)) continue;
                if (node.count > 0) {
                    for (b.tri_indices[node.left_or_start .. node.left_or_start + node.count]) |t| {
                        const p0 = brep.vertices.items[brep.indices.items[t * 3 + 0]];
                        const p1 = brep.vertices.items[brep.indices.items[t * 3 + 1]];
                        const p2 = brep.vertices.items[brep.indices.items[t * 3 + 2]];
                        const tmin = Vec3d.init(@min(p0.x, @min(p1.x, p2.x)), @min(p0.y, @min(p1.y, p2.y)), @min(p0.z, @min(p1.z, p2.z)));
                        const tmax = Vec3d.init(@max(p0.x, @max(p1.x, p2.x)), @max(p0.y, @max(p1.y, p2.y)), @max(p0.z, @max(p1.z, p2.z)));
                        if (!boxesOverlap(tmin, tmax, pt, pt, 1e-6)) continue;
                        if (checkCoplanarTri(p0, p1, p2, tri_pts, orig_pts, pt, tri_n)) |cls| return cls;
                    }
                } else if (sp + 2 <= stack.len) {
                    stack[sp] = node.left_or_start;
                    stack[sp + 1] = node.left_or_start + 1;
                    sp += 2;
                }
            }
        }
    } else {
        const tri_count = brep.indices.items.len / 3;
        for (0..tri_count) |t| {
            const p0 = brep.vertices.items[brep.indices.items[t * 3 + 0]];
            const p1 = brep.vertices.items[brep.indices.items[t * 3 + 1]];
            const p2 = brep.vertices.items[brep.indices.items[t * 3 + 2]];
            const tmin = Vec3d.init(@min(p0.x, @min(p1.x, p2.x)), @min(p0.y, @min(p1.y, p2.y)), @min(p0.z, @min(p1.z, p2.z)));
            const tmax = Vec3d.init(@max(p0.x, @max(p1.x, p2.x)), @max(p0.y, @max(p1.y, p2.y)), @max(p0.z, @max(p1.z, p2.z)));
            if (!boxesOverlap(tmin, tmax, pt, pt, 1e-6)) continue;
            if (checkCoplanarTri(p0, p1, p2, tri_pts, orig_pts, pt, tri_n)) |cls| return cls;
        }
    }

    return if (exactPointInBrepSoS(work_alloc, bvh, brep, pt, tri_pts)) .inside else .outside;
}

fn exactPointInBrepSoS(work_alloc: std.mem.Allocator, bvh: ?*const CompactRayBvh, brep: *const BRepSolid, pt: Vec3d, tri_pts: ?[3][3]f64) bool {
    // Choose a deterministic non-axis ray from pt outside brep AABB
    var bmin = Vec3d.init(1e30, 1e30, 1e30);
    var bmax = Vec3d.init(-1e30, -1e30, -1e30);
    if (bvh) |b| {
        if (b.nodes.items.len > 0) {
            bmin = Vec3d.init(b.nodes.items[0].min[0], b.nodes.items[0].min[1], b.nodes.items[0].min[2]);
            bmax = Vec3d.init(b.nodes.items[0].max[0], b.nodes.items[0].max[1], b.nodes.items[0].max[2]);
        }
    } else {
        for (brep.vertices.items) |v| {
            bmin.x = @min(bmin.x, v.x);
            bmin.y = @min(bmin.y, v.y);
            bmin.z = @min(bmin.z, v.z);
            bmax.x = @max(bmax.x, v.x);
            bmax.y = @max(bmax.y, v.y);
            bmax.z = @max(bmax.z, v.z);
        }
    }
    if (pt.x < bmin.x - 1e-6 or pt.x > bmax.x + 1e-6 or
        pt.y < bmin.y - 1e-6 or pt.y > bmax.y + 1e-6 or
        pt.z < bmin.z - 1e-6 or pt.z > bmax.z + 1e-6)
    {
        return false;
    }

    const diag = bmax.sub(bmin).length() + 10.0;
    const dir = Vec3d.init(1.0, 0.13729, 0.29317).normalize();
    const p_arr = [3]f64{ pt.x, pt.y, pt.z };
    const q_pt = pt.add(dir.scale(2.0 * diag));
    const q_arr = [3]f64{ q_pt.x, q_pt.y, q_pt.z };
    const ray_vec = [3]f64{ q_arr[0] - p_arr[0], q_arr[1] - p_arr[1], q_arr[2] - p_arr[2] };
    const inv_dir = [3]f64{ 1.0 / ray_vec[0], 1.0 / ray_vec[1], 1.0 / ray_vec[2] };

    const testTri = struct {
        fn hit(a: Vec3d, b: Vec3d, c: Vec3d, ia: u32, ib: u32, ic: u32, pa: [3]f64, qa: [3]f64, tpts: ?[3][3]f64) bool {
            const aa = [3]f64{ a.x, a.y, a.z };
            const ba = [3]f64{ b.x, b.y, b.z };
            const ca = [3]f64{ c.x, c.y, c.z };
            const s0 = predicates.orient3d_sos(pa, 0, qa, 1, aa, ia + 2, ba, ib + 2);
            const s1 = predicates.orient3d_sos(pa, 0, qa, 1, ba, ib + 2, ca, ic + 2);
            if (s0 != s1) return false;
            const s2 = predicates.orient3d_sos(pa, 0, qa, 1, ca, ic + 2, aa, ia + 2);
            if (s0 != s2) return false;
            const ta: i8 = blk: {
                if (tpts) |tp| {
                    const o0 = predicates.orient3d(aa, ba, ca, tp[0]);
                    const o1 = predicates.orient3d(aa, ba, ca, tp[1]);
                    const o2 = predicates.orient3d(aa, ba, ca, tp[2]);
                    if (o0 >= 0.0 and o1 >= 0.0 and o2 >= 0.0 and (o0 > 0.0 or o1 > 0.0 or o2 > 0.0)) break :blk 1;
                    if (o0 <= 0.0 and o1 <= 0.0 and o2 <= 0.0 and (o0 < 0.0 or o1 < 0.0 or o2 < 0.0)) break :blk -1;
                    const osum = o0 + o1 + o2;
                    if (osum > 0.0) break :blk 1;
                    if (osum < 0.0) break :blk -1;
                }
                break :blk predicates.orient3d_sos(aa, ia + 2, ba, ib + 2, ca, ic + 2, pa, 0);
            };
            const tb = predicates.orient3d_sos(aa, ia + 2, ba, ib + 2, ca, ic + 2, qa, 1);
            return ta != tb;
        }
    }.hit;

    // Canonical vertex IDs per position so shared edges/vertices have identical IDs in SoS
    // (Use quantized 1e7 integer hash mapped via indices? Better: use exact bit hash on stack or fast AABB filter + small map? Actually vertex index *is* okay ONLY if vertices aren't split! Since BRepSolid CAN split crease vertices, we map hit triangle vertices via exact position hash to unique IDs >= 2.)
    var pos_ids = std.AutoHashMap([3]u64, u32).init(work_alloc);
    defer pos_ids.deinit();
    var next_vid: u32 = 2;
    const getVid = struct {
        fn f(map: *std.AutoHashMap([3]u64, u32), nv: *u32, v: Vec3d) u32 {
            const k = exactPosKey(v);
            if (map.get(k)) |id| return id;
            const id = nv.*;
            nv.* += 1;
            map.put(k, id) catch {};
            return id;
        }
    }.f;

    var hits: usize = 0;
    if (bvh) |b| {
        if (b.nodes.items.len > 0) {
            var stack: [128]u32 = undefined;
            var sp: usize = 0;
            stack[sp] = 0;
            sp += 1;
            while (sp > 0) {
                sp -= 1;
                const node = b.nodes.items[stack[sp]];
                if (!CompactRayBvh.rayHitsBox(.{ @as(f64, node.min[0]) - 1e-5, @as(f64, node.min[1]) - 1e-5, @as(f64, node.min[2]) - 1e-5 }, .{ @as(f64, node.max[0]) + 1e-5, @as(f64, node.max[1]) + 1e-5, @as(f64, node.max[2]) + 1e-5 }, p_arr, inv_dir)) continue;
                if (node.count > 0) {
                    for (b.tri_indices[node.left_or_start .. node.left_or_start + node.count]) |t| {
                        const p0 = brep.vertices.items[brep.indices.items[t * 3 + 0]];
                        const p1 = brep.vertices.items[brep.indices.items[t * 3 + 1]];
                        const p2 = brep.vertices.items[brep.indices.items[t * 3 + 2]];
                        const tmin = [3]f64{ @min(p0.x, @min(p1.x, p2.x)) - 1e-5, @min(p0.y, @min(p1.y, p2.y)) - 1e-5, @min(p0.z, @min(p1.z, p2.z)) - 1e-5 };
                        const tmax = [3]f64{ @max(p0.x, @max(p1.x, p2.x)) + 1e-5, @max(p0.y, @max(p1.y, p2.y)) + 1e-5, @max(p0.z, @max(p1.z, p2.z)) + 1e-5 };
                        if (!CompactRayBvh.rayHitsBox(tmin, tmax, p_arr, inv_dir)) continue;
                        const ia = getVid(&pos_ids, &next_vid, p0);
                        const ib = getVid(&pos_ids, &next_vid, p1);
                        const ic = getVid(&pos_ids, &next_vid, p2);
                        if (testTri(p0, p1, p2, ia, ib, ic, p_arr, q_arr, tri_pts)) hits += 1;
                    }
                } else if (sp + 2 <= stack.len) {
                    stack[sp] = node.left_or_start;
                    stack[sp + 1] = node.left_or_start + 1;
                    sp += 2;
                }
            }
            return (hits & 1) == 1;
        }
    }

    const tri_count = brep.indices.items.len / 3;
    for (0..tri_count) |t| {
        const p0 = brep.vertices.items[brep.indices.items[t * 3 + 0]];
        const p1 = brep.vertices.items[brep.indices.items[t * 3 + 1]];
        const p2 = brep.vertices.items[brep.indices.items[t * 3 + 2]];
        const tmin = [3]f64{ @min(p0.x, @min(p1.x, p2.x)) - 1e-5, @min(p0.y, @min(p1.y, p2.y)) - 1e-5, @min(p0.z, @min(p1.z, p2.z)) - 1e-5 };
        const tmax = [3]f64{ @max(p0.x, @max(p1.x, p2.x)) + 1e-5, @max(p0.y, @max(p1.y, p2.y)) + 1e-5, @max(p0.z, @max(p1.z, p2.z)) + 1e-5 };
        if (!CompactRayBvh.rayHitsBox(tmin, tmax, p_arr, inv_dir)) continue;
        const ia = getVid(&pos_ids, &next_vid, p0);
        const ib = getVid(&pos_ids, &next_vid, p1);
        const ic = getVid(&pos_ids, &next_vid, p2);
        if (testTri(p0, p1, p2, ia, ib, ic, p_arr, q_arr, tri_pts)) hits += 1;
    }
    return (hits & 1) == 1;
}

const ArrangedTri = extern struct {
    v: [3]u32,
    meta: u32, // bits 0..28: orig_tri, bit 29: operand, bit 30: flipped, bit 31: alive

    comptime {
        std.debug.assert(@sizeOf(ArrangedTri) == 16);
    }

    inline fn init(v: [3]u32, orig_tri: u32, op_id: u1, flipped: bool, alive_val: bool) ArrangedTri {
        const m: u32 = (orig_tri & 0x1FFF_FFFF) |
            (@as(u32, op_id) << 29) |
            (@as(u32, @intFromBool(flipped)) << 30) |
            (@as(u32, @intFromBool(alive_val)) << 31);
        return .{ .v = v, .meta = m };
    }
    inline fn origTri(self: ArrangedTri) u32 {
        return self.meta & 0x1FFF_FFFF;
    }
    inline fn operand(self: ArrangedTri) u1 {
        return @intCast((self.meta >> 29) & 1);
    }
    inline fn isFlipped(self: ArrangedTri) bool {
        return ((self.meta >> 30) & 1) != 0;
    }
    inline fn isAlive(self: ArrangedTri) bool {
        return (self.meta >> 31) != 0;
    }
    inline fn setAlive(self: *ArrangedTri, val: bool) void {
        if (val) {
            self.meta |= (@as(u32, 1) << 31);
        } else {
            self.meta &= ~(@as(u32, 1) << 31);
        }
    }
};

fn sortedTriKey(v: [3]u32) [3]u32 {
    var s = v;
    if (s[0] > s[1]) std.mem.swap(u32, &s[0], &s[1]);
    if (s[1] > s[2]) std.mem.swap(u32, &s[1], &s[2]);
    if (s[0] > s[1]) std.mem.swap(u32, &s[0], &s[1]);
    return s;
}

fn triHasSameSense(a: [3]u32, b: [3]u32) bool {
    return (a[0] == b[0] and a[1] == b[1] and a[2] == b[2]) or
        (a[0] == b[1] and a[1] == b[2] and a[2] == b[0]) or
        (a[0] == b[2] and a[1] == b[0] and a[2] == b[1]);
}

/// Stage 4: Projects shared seam vertices onto smooth implicit field `f_imp = 0` along incident B-Rep tangent plane(s).
fn projectSeamVerticesToImplicit(
    alloc: std.mem.Allocator,
    coords: [][3]f64,
    kept_tris: []const ArrangedTri,
    other_a_h: u64,
    other_b_h: u64,
) !void {
    const imp_a = if ((other_a_h >> 62) == 0b10) implicit_field.implicit_store.get(other_a_h) else null;
    const imp_b = if ((other_b_h >> 62) == 0b10) implicit_field.implicit_store.get(other_b_h) else null;
    if ((imp_a == null and imp_b == null) or (imp_a != null and imp_b != null)) return;

    const n_v = coords.len;
    const mask = try alloc.alloc(u8, n_v);
    defer alloc.free(mask);
    @memset(mask, 0);

    for (kept_tris) |tr| {
        if (!tr.isAlive()) continue;
        const bit: u8 = if (tr.operand() == 0) 1 else 2;
        for (tr.v) |vi| mask[vi] |= bit;
    }

    // Build incident triangle adjacency per seam vertex
    var seam_adj = std.AutoHashMap(u32, std.ArrayList(usize)).init(alloc);
    defer {
        var it = seam_adj.valueIterator();
        while (it.next()) |l| l.deinit(alloc);
        seam_adj.deinit();
    }
    for (kept_tris, 0..) |tr, ti| {
        if (!tr.isAlive()) continue;
        for (tr.v) |vi| {
            if (mask[vi] == 3) {
                const gop = try seam_adj.getOrPut(vi);
                if (!gop.found_existing) gop.value_ptr.* = .empty;
                try gop.value_ptr.append(alloc, ti);
            }
        }
    }

    var it = seam_adj.iterator();
    while (it.next()) |entry| {
        const vi = entry.key_ptr.*;
        const adj_tris = entry.value_ptr.items;
        if (adj_tris.len < 3) continue;

        var nrms_a: [3]Vec3d = undefined;
        var nd_a: usize = 0;
        var nrms_b: [3]Vec3d = undefined;
        var nd_b: usize = 0;
        var min_edge_sq: f64 = 1e30;
        var max_edge_sq: f64 = 0.0;

        for (adj_tris) |ti| {
            const tr = kept_tris[ti];
            const p0 = Vec3d.init(coords[tr.v[0]][0], coords[tr.v[0]][1], coords[tr.v[0]][2]);
            const p1 = Vec3d.init(coords[tr.v[1]][0], coords[tr.v[1]][1], coords[tr.v[1]][2]);
            const p2 = Vec3d.init(coords[tr.v[2]][0], coords[tr.v[2]][1], coords[tr.v[2]][2]);
            const d01 = p1.sub(p0).dot(p1.sub(p0));
            const d12 = p2.sub(p1).dot(p2.sub(p1));
            const d20 = p0.sub(p2).dot(p0.sub(p2));
            min_edge_sq = @min(min_edge_sq, @min(d01, @min(d12, d20)));
            max_edge_sq = @max(max_edge_sq, @max(d01, @max(d12, d20)));

            const cr = p1.sub(p0).cross(p2.sub(p0));
            const cr_len = cr.length();
            if (cr_len < 1e-12) continue;
            const fnrm = cr.scale(1.0 / cr_len);
            if (tr.operand() == 0) {
                var dup = false;
                for (nrms_a[0..nd_a]) |bn| {
                    if (@abs(bn.dot(fnrm)) > 0.995) {
                        dup = true;
                        break;
                    }
                }
                if (!dup and nd_a < 3) {
                    nrms_a[nd_a] = fnrm;
                    nd_a += 1;
                }
            } else {
                var dup = false;
                for (nrms_b[0..nd_b]) |bn| {
                    if (@abs(bn.dot(fnrm)) > 0.995) {
                        dup = true;
                        break;
                    }
                }
                if (!dup and nd_b < 3) {
                    nrms_b[nd_b] = fnrm;
                    nd_b += 1;
                }
            }
        }
        if (min_edge_sq < 1e-8) continue;

        var p_cur = Vec3d.init(coords[vi][0], coords[vi][1], coords[vi][2]);
        const p_orig = p_cur;

        if (imp_a != null and imp_b != null) {
            const ea = autodiff.getExpressionPtr(imp_a.?.scalar_expr_h);
            const eb = autodiff.getExpressionPtr(imp_b.?.scalar_expr_h);
            const max_step = @min(0.25, @max(0.2 * @sqrt(min_edge_sq), 0.35 * @sqrt(max_edge_sq)));
            const alignWithOp = struct {
                fn ok(nlist: []const Vec3d, ghat: Vec3d) bool {
                    for (nlist) |n| {
                        if (n.dot(ghat) > 0.70) return true;
                    }
                    return false;
                }
            }.ok;
            for (0..4) |_| {
                var ga_arr: [3]f64 = undefined;
                var gb_arr: [3]f64 = undefined;
                var fa: f64 = 0.0;
                var ga = Vec3d.zero();
                var act_a = false;
                if (ea) |ex_a| {
                    fa = ex_a.evalGrad3(p_cur.x, p_cur.y, p_cur.z, &ga_arr);
                    ga = Vec3d.init(ga_arr[0], ga_arr[1], ga_arr[2]);
                    const gl = ga.length();
                    if (gl > 1e-12 and @abs(fa) <= max_step and alignWithOp(nrms_a[0..nd_a], ga.scale(1.0 / gl))) {
                        act_a = true;
                    }
                }
                var fb: f64 = 0.0;
                var gb = Vec3d.zero();
                var act_b = false;
                if (eb) |ex_b| {
                    fb = ex_b.evalGrad3(p_cur.x, p_cur.y, p_cur.z, &gb_arr);
                    gb = Vec3d.init(gb_arr[0], gb_arr[1], gb_arr[2]);
                    const gl = gb.length();
                    if (gl > 1e-12 and @abs(fb) <= max_step and alignWithOp(nrms_b[0..nd_b], gb.scale(1.0 / gl))) {
                        act_b = true;
                    }
                }
                if (!act_a and !act_b) break;
                var dp = Vec3d.zero();
                if (act_a and act_b) {
                    const a00 = ga.dot(ga);
                    const a01 = ga.dot(gb);
                    const a11 = gb.dot(gb);
                    const det = a00 * a11 - a01 * a01;
                    if (det > 1e-12) {
                        const la = (-fa * a11 + fb * a01) / det;
                        const lb = (fa * a01 - fb * a00) / det;
                        dp = ga.scale(la).add(gb.scale(lb));
                    } else break;
                } else if (act_a) {
                    // Project onto f_a = 0 constrained to B's tangent plane(s)
                    if (nd_b == 0 or nd_b >= 3) break;
                    var dir = ga;
                    if (nd_b == 1) {
                        dir = dir.sub(nrms_b[0].scale(dir.dot(nrms_b[0])));
                    } else {
                        const ct_v = nrms_b[0].cross(nrms_b[1]);
                        const cl = ct_v.length();
                        if (cl < 1e-8) break;
                        const th = ct_v.scale(1.0 / cl);
                        dir = th.scale(dir.dot(th));
                    }
                    const denom = dir.dot(ga);
                    if (@abs(denom) < 1e-10) break;
                    dp = dir.scale(-fa / denom);
                } else {
                    if (nd_a == 0 or nd_a >= 3) break;
                    var dir = gb;
                    if (nd_a == 1) {
                        dir = dir.sub(nrms_a[0].scale(dir.dot(nrms_a[0])));
                    } else {
                        const ct_v = nrms_a[0].cross(nrms_a[1]);
                        const cl = ct_v.length();
                        if (cl < 1e-8) break;
                        const th = ct_v.scale(1.0 / cl);
                        dir = th.scale(dir.dot(th));
                    }
                    const denom = dir.dot(gb);
                    if (@abs(denom) < 1e-10) break;
                    dp = dir.scale(-fb / denom);
                }
                const p_next = Vec3d.init(
                    std.math.clamp(p_cur.x + dp.x, @max(imp_a.?.bbox_min.x, imp_b.?.bbox_min.x), @min(imp_a.?.bbox_max.x, imp_b.?.bbox_max.x)),
                    std.math.clamp(p_cur.y + dp.y, @max(imp_a.?.bbox_min.y, imp_b.?.bbox_min.y), @min(imp_a.?.bbox_max.y, imp_b.?.bbox_max.y)),
                    std.math.clamp(p_cur.z + dp.z, @max(imp_a.?.bbox_min.z, imp_b.?.bbox_min.z), @min(imp_a.?.bbox_max.z, imp_b.?.bbox_max.z)),
                );
                if (p_next.sub(p_orig).length() > max_step) break;
                if (p_next.sub(p_cur).dot(p_next.sub(p_cur)) < 1e-24) {
                    p_cur = p_next;
                    break;
                }
                p_cur = p_next;
            }
        } else {
            const imp = imp_b orelse imp_a.?;
            const brep_nrms = if (imp_b != null) nrms_a else nrms_b;
            const n_distinct = if (imp_b != null) nd_a else nd_b;
            if (n_distinct == 0 or n_distinct >= 3) continue;

            const expr_opt = autodiff.getExpressionPtr(imp.scalar_expr_h) orelse continue;
            const max_step = 0.2 * @sqrt(min_edge_sq);

            for (0..3) |_| {
                var grad_arr: [3]f64 = undefined;
                const f_val = expr_opt.evalGrad3(p_cur.x, p_cur.y, p_cur.z, &grad_arr);
                if (@abs(f_val) < 1e-9 or @abs(f_val) > max_step) break;
                var dir = Vec3d.init(grad_arr[0], grad_arr[1], grad_arr[2]);
                if (n_distinct == 1) {
                    dir = dir.sub(brep_nrms[0].scale(dir.dot(brep_nrms[0])));
                } else {
                    const crease_t = brep_nrms[0].cross(brep_nrms[1]);
                    const cl = crease_t.length();
                    if (cl < 1e-8) break;
                    const t_hat = crease_t.scale(1.0 / cl);
                    dir = t_hat.scale(dir.dot(t_hat));
                }
                const g_orig = Vec3d.init(grad_arr[0], grad_arr[1], grad_arr[2]);
                const denom = dir.dot(g_orig);
                if (@abs(denom) < 1e-10) break;
                const p_next = p_cur.sub(dir.scale(f_val / denom));
                if (p_next.sub(p_orig).length() > max_step) break;
                p_cur = p_next;
            }
        }

        if (p_cur.sub(p_orig).dot(p_cur.sub(p_orig)) <= 1e-24) continue;

        // Verify all incident triangles maintain positive area and orientation
        var safe = true;
        for (adj_tris) |ti| {
            const tr = kept_tris[ti];
            var tp: [3]Vec3d = undefined;
            var tp_new: [3]Vec3d = undefined;
            for (0..3) |k| {
                const idx = tr.v[k];
                const v_old = Vec3d.init(coords[idx][0], coords[idx][1], coords[idx][2]);
                tp[k] = v_old;
                tp_new[k] = if (idx == vi) p_cur else v_old;
            }
            const n_old = tp[1].sub(tp[0]).cross(tp[2].sub(tp[0]));
            const n_new = tp_new[1].sub(tp_new[0]).cross(tp_new[2].sub(tp_new[0]));
            const lo = n_old.length();
            const ln = n_new.length();
            if (ln < 1e-11 or n_old.dot(n_new) <= 0.25 * lo * ln) {
                safe = false;
                break;
            }
        }
        if (safe) {
            coords[vi] = .{ p_cur.x, p_cur.y, p_cur.z };
        }
    }
}

/// Flips coplanar diagonal edges across ultra-thin or zero-area flat-face slivers so 1e5 quantization never drops them.
fn flipCoplanarSlivers(
    alloc: std.mem.Allocator,
    coords: [][3]f64,
    tris: []ArrangedTri,
    seam_vert_flags: []const u8,
) !void {
    if (tris.len < 4) return;
    const EdgeAdj = struct { t0: u32 = 0, e0: u8 = 0, t1: u32 = 0, e1: u8 = 0, count: u8 = 0 };
    var emap = std.AutoHashMap(u64, EdgeAdj).init(alloc);
    defer emap.deinit();
    var diag_set = std.AutoHashMap(u64, bool).init(alloc);
    defer diag_set.deinit();
    var touched_verts = std.AutoHashMap(u32, void).init(alloc);
    defer touched_verts.deinit();

    var has_seam_verts = false;
    for (seam_vert_flags) |sf| {
        if (sf == 3) {
            has_seam_verts = true;
            break;
        }
    }
    const allow_ar_flips = tris.len <= 100_000 and has_seam_verts;
    const max_passes: usize = if (allow_ar_flips) 6 else 4;
    var pass: usize = 0;
    while (pass < max_passes) : (pass += 1) {
        emap.clearRetainingCapacity();
        diag_set.clearRetainingCapacity();
        touched_verts.clearRetainingCapacity();

        // Seed emap with edges of near-zero-area triangles or high-AR sliver triangles (`AR > 15` on <=100K-tri intersecting meshes)
        for (tris) |tr| {
            if (!tr.isAlive()) continue;
            const p0 = Vec3d.init(coords[tr.v[0]][0], coords[tr.v[0]][1], coords[tr.v[0]][2]);
            const p1 = Vec3d.init(coords[tr.v[1]][0], coords[tr.v[1]][1], coords[tr.v[1]][2]);
            const p2 = Vec3d.init(coords[tr.v[2]][0], coords[tr.v[2]][1], coords[tr.v[2]][2]);
            if (p1.sub(p0).cross(p2.sub(p0)).length() < 2e-11 or (allow_ar_flips and surface_brep.triAspectRatio(p0, p1, p2) > 15.0)) {
                inline for (0..3) |ei| {
                    try emap.put(makeEdgeKey(tr.v[ei], tr.v[(ei + 1) % 3]), .{});
                }
            }
        }
        if (emap.count() == 0) break;

        for (tris, 0..) |tr, ti| {
            if (!tr.isAlive()) continue;
            inline for (0..3) |ei| {
                const ek = makeEdgeKey(tr.v[ei], tr.v[(ei + 1) % 3]);
                if (emap.getPtr(ek)) |adj| {
                    if (adj.count == 0) {
                        adj.t0 = @intCast(ti);
                        adj.e0 = @intCast(ei);
                    } else if (adj.count == 1) {
                        adj.t1 = @intCast(ti);
                        adj.e1 = @intCast(ei);
                    }
                    adj.count +|= 1;
                }
            }
        }

        // Pre-populate candidate new diagonal edges (a, b) so we avoid duplicate edges in O(N) without a full-mesh HashMap
        var it0 = emap.valueIterator();
        while (it0.next()) |adj| {
            if (adj.count != 2) continue;
            const t0 = tris[adj.t0];
            const t1 = tris[adj.t1];
            const u = t0.v[adj.e0];
            const v = t0.v[(adj.e0 + 1) % 3];
            const a = t0.v[(adj.e0 + 2) % 3];
            if (t1.v[adj.e1] != v or t1.v[(adj.e1 + 1) % 3] != u) continue;
            const b = t1.v[(adj.e1 + 2) % 3];
            if (a != b) try diag_set.put(makeEdgeKey(a, b), false);
        }
        if (diag_set.count() > 0) {
            for (tris) |tr| {
                if (!tr.isAlive()) continue;
                inline for (0..3) |ei| {
                    if (diag_set.getPtr(makeEdgeKey(tr.v[ei], tr.v[(ei + 1) % 3]))) |exists| {
                        exists.* = true;
                    }
                }
            }
        }

        var flipped = false;
        var it = emap.valueIterator();
        while (it.next()) |adj| {
            if (adj.count != 2) continue;
            const t0 = tris[adj.t0];
            const t1 = tris[adj.t1];
            const same_operand = t0.operand() == t1.operand();
            const u = t0.v[adj.e0];
            const v = t0.v[(adj.e0 + 1) % 3];
            const a = t0.v[(adj.e0 + 2) % 3];
            if (t1.v[adj.e1] != v or t1.v[(adj.e1 + 1) % 3] != u) continue;
            const b = t1.v[(adj.e1 + 2) % 3];
            if (a == b or a == u or a == v or b == u or b == v) continue;
            if (diag_set.get(makeEdgeKey(a, b)) orelse false) continue;
            if (touched_verts.contains(u) or touched_verts.contains(v) or touched_verts.contains(a) or touched_verts.contains(b)) continue;

            const pu = Vec3d.init(coords[u][0], coords[u][1], coords[u][2]);
            const pv = Vec3d.init(coords[v][0], coords[v][1], coords[v][2]);
            const pa = Vec3d.init(coords[a][0], coords[a][1], coords[a][2]);
            const pb = Vec3d.init(coords[b][0], coords[b][1], coords[b][2]);

            const qa_x: i64 = @intFromFloat(@round(pa.x * 1e5));
            const qa_y: i64 = @intFromFloat(@round(pa.y * 1e5));
            const qa_z: i64 = @intFromFloat(@round(pa.z * 1e5));
            const qb_x: i64 = @intFromFloat(@round(pb.x * 1e5));
            const qb_y: i64 = @intFromFloat(@round(pb.y * 1e5));
            const qb_z: i64 = @intFromFloat(@round(pb.z * 1e5));
            const diag_distinct_q = !(qa_x == qb_x and qa_y == qb_y and qa_z == qb_z);

            const n0 = pv.sub(pu).cross(pa.sub(pu));
            const n1 = pu.sub(pv).cross(pb.sub(pv));
            const l0 = n0.length();
            const l1 = n1.length();
            const na = pb.sub(pa).cross(pv.sub(pa));
            const nb = pa.sub(pb).cross(pu.sub(pb));
            const la = na.length();
            const lb = nb.length();
            if (la < 2e-11 or lb < 2e-11) continue;

            const ref_n = if (l0 >= l1) n0 else n1;
            const ref_l = @max(l0, l1);
            if (ref_l < 1e-12) continue;

            const before_min_a = @min(l0, l1);
            const after_min_a = @min(la, lb);
            const coplanar_zero_fix = (before_min_a < 2e-11 and after_min_a > before_min_a * 2.0 and
                !(l0 > 1e-11 and l1 > 1e-11 and n0.dot(n1) < 0.995 * l0 * l1) and
                na.dot(ref_n) > 0.05 * la * ref_l and nb.dot(ref_n) > 0.05 * lb * ref_l);

            const uv_len = pv.sub(pu).length();
            const max_t0 = @max(uv_len, @max(pa.sub(pv).length(), pu.sub(pa).length()));
            const max_t1 = @max(uv_len, @max(pb.sub(pu).length(), pv.sub(pb).length()));
            const uv_is_longest = uv_len >= 0.90 * @min(max_t0, max_t1);

            const ar_old = @max(surface_brep.triAspectRatio(pu, pv, pa), surface_brep.triAspectRatio(pv, pu, pb));
            const ar_new = @max(surface_brep.triAspectRatio(pa, pb, pv), surface_brep.triAspectRatio(pb, pa, pu));
            const is_coplanar = (l0 > 1e-11 and l1 > 1e-11 and
                n0.dot(n1) >= 0.9999 * l0 * l1 and
                na.dot(nb) >= 0.9999 * la * lb);
            const uv_has_seam = (u < seam_vert_flags.len and seam_vert_flags[u] == 3) or
                (v < seam_vert_flags.len and seam_vert_flags[v] == 3);
            const ab_len = pb.sub(pa).length();
            const plane_dist = if (l0 > 1e-12) @abs(pb.sub(pu).dot(n0)) / l0 else 1e9;
            const sliver_geom_ok = is_coplanar or (uv_has_seam and
                n0.dot(n1) >= 0.95 * l0 * l1 and
                na.dot(nb) >= 0.95 * la * lb and
                plane_dist <= 0.005 * @min(uv_len, ab_len));
            const obtuse_geom_ok = is_coplanar or (uv_has_seam and
                n0.dot(n1) >= 0.80 * l0 * l1 and
                na.dot(nb) >= 0.90 * la * lb and
                plane_dist <= 0.01 * @min(uv_len, ab_len));
            const sliver_ar_fix = (allow_ar_flips and same_operand and diag_distinct_q and !coplanar_zero_fix and ar_old > 15.0 and l0 > 1e-11 and l1 > 1e-11 and
                sliver_geom_ok and
                na.dot(ref_n) > 0.25 * la * ref_l and nb.dot(ref_n) > 0.25 * lb * ref_l and
                ar_new < ar_old * 0.72);
            const obtuse_cap_fix = (allow_ar_flips and same_operand and diag_distinct_q and !coplanar_zero_fix and ar_old > 25.0 and uv_is_longest and l0 > 1e-11 and l1 > 1e-11 and
                obtuse_geom_ok and
                na.dot(ref_n) > 0.25 * la * ref_l and nb.dot(ref_n) > 0.25 * lb * ref_l and
                ar_new < ar_old * 0.65);

            if (coplanar_zero_fix or sliver_ar_fix or obtuse_cap_fix) {
                tris[adj.t0].v = .{ a, b, v };
                tris[adj.t1].v = .{ b, a, u };
                try diag_set.put(makeEdgeKey(a, b), true);
                try touched_verts.put(u, {});
                try touched_verts.put(v, {});
                try touched_verts.put(a, {});
                try touched_verts.put(b, {});
                flipped = true;
            }
        }
        if (!flipped) break;
    }
}

/// Eliminates collinear zero-area bridge triangles `(a, b, mid)` where `mid` lies strictly along longest edge `(a, b)`
/// by splitting the unique neighbor triangle across `(b, a)` at `mid` and deleting the bridge triangle.
fn eliminateZeroAreaBridges(
    alloc: std.mem.Allocator,
    coords: [][3]f64,
    tris: *std.ArrayList(ArrangedTri),
) !void {
    if (tris.items.len < 2) return;
    const EdgeInfo = struct { t0: u32 = 0, t1: u32 = 0, cnt: u8 = 0 };
    const Cand = struct { ti: u32, a: u32, b: u32, mid: u32 };
    var edge_map = std.AutoHashMap(u64, EdgeInfo).init(alloc);
    defer edge_map.deinit();
    var dup_check = std.AutoHashMap(u64, bool).init(alloc);
    defer dup_check.deinit();
    var touched = std.AutoHashMap(u32, void).init(alloc);
    defer touched.deinit();
    var cands: std.ArrayList(Cand) = .empty;
    defer cands.deinit(alloc);

    var pass: usize = 0;
    while (pass < 64) : (pass += 1) {
        edge_map.clearRetainingCapacity();
        dup_check.clearRetainingCapacity();
        touched.clearRetainingCapacity();
        cands.clearRetainingCapacity();

        const n_cur = tris.items.len;
        for (0..n_cur) |ti| {
            const tr = tris.items[ti];
            if (!tr.isAlive()) continue;
            const p0 = Vec3d.init(coords[tr.v[0]][0], coords[tr.v[0]][1], coords[tr.v[0]][2]);
            const p1 = Vec3d.init(coords[tr.v[1]][0], coords[tr.v[1]][1], coords[tr.v[1]][2]);
            const p2 = Vec3d.init(coords[tr.v[2]][0], coords[tr.v[2]][1], coords[tr.v[2]][2]);
            const area2 = p1.sub(p0).cross(p2.sub(p0)).length();
            const f0 = Vec3d.init(@as(f32, @floatCast(p0.x)), @as(f32, @floatCast(p0.y)), @as(f32, @floatCast(p0.z)));
            const f1 = Vec3d.init(@as(f32, @floatCast(p1.x)), @as(f32, @floatCast(p1.y)), @as(f32, @floatCast(p1.z)));
            const f2 = Vec3d.init(@as(f32, @floatCast(p2.x)), @as(f32, @floatCast(p2.y)), @as(f32, @floatCast(p2.z)));
            const area2_f32 = f1.sub(f0).cross(f2.sub(f0)).length();
            if (area2 >= 2e-11 and area2_f32 >= 1e-11) continue;

            const pts = [3]Vec3d{ p0, p1, p2 };
            var long_ei: usize = 0;
            var long_d2: f64 = -1.0;
            for (0..3) |ei| {
                const d2 = pts[(ei + 1) % 3].sub(pts[ei]).normSq();
                if (d2 > long_d2) {
                    long_d2 = d2;
                    long_ei = ei;
                }
            }
            if (long_d2 < 1e-12) continue;
            const a = tr.v[long_ei];
            const b = tr.v[(long_ei + 1) % 3];
            const mid = tr.v[(long_ei + 2) % 3];
            const t_proj = pts[(long_ei + 2) % 3].sub(pts[long_ei]).dot(pts[(long_ei + 1) % 3].sub(pts[long_ei])) / long_d2;
            if (t_proj <= 0.0 or t_proj >= 1.0) continue;

            try cands.append(alloc, .{ .ti = @intCast(ti), .a = a, .b = b, .mid = mid });
            try edge_map.put(makeEdgeKey(a, b), .{});
        }
        if (cands.items.len == 0) break;

        for (tris.items[0..n_cur], 0..) |tr, ti| {
            if (!tr.isAlive()) continue;
            inline for (0..3) |ei| {
                const ek = makeEdgeKey(tr.v[ei], tr.v[(ei + 1) % 3]);
                if (edge_map.getPtr(ek)) |info| {
                    if (info.cnt == 0) {
                        info.t0 = @intCast(ti);
                    } else if (info.cnt == 1) {
                        info.t1 = @intCast(ti);
                    }
                    info.cnt +|= 1;
                }
            }
        }

        for (cands.items) |cd| {
            const info = edge_map.get(makeEdgeKey(cd.a, cd.b)) orelse continue;
            if (info.cnt != 2) continue;
            const nb_ti = if (info.t0 == cd.ti) info.t1 else info.t0;
            if (nb_ti == cd.ti) continue;
            const nb = tris.items[nb_ti];
            for (0..3) |ek_i| {
                if (nb.v[ek_i] == cd.b and nb.v[(ek_i + 1) % 3] == cd.a) {
                    const opp = nb.v[(ek_i + 2) % 3];
                    try dup_check.put(makeEdgeKey(cd.mid, opp), false);
                    break;
                }
            }
        }
        if (dup_check.count() > 0) {
            for (tris.items[0..n_cur]) |tr| {
                if (!tr.isAlive()) continue;
                inline for (0..3) |ei| {
                    if (dup_check.getPtr(makeEdgeKey(tr.v[ei], tr.v[(ei + 1) % 3]))) |exists| {
                        exists.* = true;
                    }
                }
            }
        }

        var changed = false;
        for (cands.items) |cd| {
            const ti: usize = cd.ti;
            if (!tris.items[ti].isAlive() or touched.contains(cd.ti)) continue;
            const ek = makeEdgeKey(cd.a, cd.b);
            const info = edge_map.get(ek) orelse continue;
            if (info.cnt != 2) continue;
            const nb_ti: usize = if (info.t0 == cd.ti) info.t1 else info.t0;
            if (nb_ti == ti or !tris.items[nb_ti].isAlive() or touched.contains(@intCast(nb_ti))) continue;

            const nb = tris.items[nb_ti];
            var nb_ei: ?usize = null;
            for (0..3) |ek_i| {
                if (nb.v[ek_i] == cd.b and nb.v[(ek_i + 1) % 3] == cd.a) {
                    nb_ei = ek_i;
                    break;
                }
            }
            if (nb_ei == null) continue;
            const opp = nb.v[(nb_ei.? + 2) % 3];
            if (opp == cd.a or opp == cd.b or opp == cd.mid) continue;
            if (dup_check.get(makeEdgeKey(cd.mid, opp)) orelse false) continue;

            try touched.put(cd.ti, {});
            try touched.put(@intCast(nb_ti), {});
            const tr = tris.items[ti];
            for (tr.v) |vx| try touched.put(vx +% 1_000_000_000, {});
            for (nb.v) |vx| try touched.put(vx +% 1_000_000_000, {});

            // Also lock vertex-incident neighbors across subsequent candidates in same pass via vertex markers?
            // Checking if any vertex of tr/nb was already touched prevents stale nb_ti lookups in same pass!
            var vert_conflict = false;
            for (tr.v) |vx| {
                if (touched.contains(vx +% 2_000_000_000)) vert_conflict = true;
            }
            for (nb.v) |vx| {
                if (touched.contains(vx +% 2_000_000_000)) vert_conflict = true;
            }
            if (vert_conflict) continue;
            for (tr.v) |vx| try touched.put(vx +% 2_000_000_000, {});
            for (nb.v) |vx| try touched.put(vx +% 2_000_000_000, {});

            tris.items[ti].setAlive(false);
            tris.items[nb_ti].setAlive(false);
            try tris.append(alloc, ArrangedTri.init(.{ cd.b, cd.mid, opp }, nb.origTri(), nb.operand(), nb.isFlipped(), true));
            try tris.append(alloc, ArrangedTri.init(.{ cd.mid, cd.a, opp }, nb.origTri(), nb.operand(), nb.isFlipped(), true));
            changed = true;
        }
        if (!changed) break;
    }
}

/// Memory-lean exact `HEAD` link-condition collapse path used for large (`> 100,000`-tri) assemblies.
fn collapseSliversLinkConditionFast(
    alloc: std.mem.Allocator,
    coords: [][3]f64,
    tris: *std.ArrayList(ArrangedTri),
    seam_vert_flags: []const u8,
) !void {
    if (tris.items.len < 4 or coords.len == 0) return;

    // 1. Absorb zero-area collinear bridge triangles and flip coplanar flat slivers first
    try eliminateZeroAreaBridges(alloc, coords, tris);
    try flipCoplanarSlivers(alloc, coords, tris.items, seam_vert_flags);

    // Check if any triangle is a collapse candidate before building adjacency
    var has_candidates = false;
    const min_edge_sq: f64 = 3.0e-5 * 3.0e-5;
    for (tris.items) |tr| {
        if (!tr.isAlive()) continue;
        var best_len_sq: f64 = 1e30;
        for (0..3) |ei| {
            const u = tr.v[ei];
            const v = tr.v[(ei + 1) % 3];
            const d2 = Vec3d.init(coords[u][0] - coords[v][0], coords[u][1] - coords[v][1], coords[u][2] - coords[v][2]).normSq();
            if (d2 < best_len_sq) best_len_sq = d2;
        }
        if (best_len_sq < 0.25) {
            has_candidates = true;
            break;
        }
    }
    if (!has_candidates) {
        try eliminateZeroAreaBridges(alloc, coords, tris);
        try flipCoplanarSlivers(alloc, coords, tris.items, seam_vert_flags);
        return;
    }

    // Build flat CSR vertex -> alive triangle list (2 allocations instead of N_v ArrayLists)
    const n_v = coords.len;
    const v_counts = try alloc.alloc(u32, n_v);
    defer alloc.free(v_counts);
    @memset(v_counts, 0);
    var total_inc: usize = 0;
    for (tris.items) |tr| {
        if (!tr.isAlive()) continue;
        for (tr.v) |vi| {
            v_counts[vi] += 1;
            total_inc += 1;
        }
    }
    const v_offsets = try alloc.alloc(u32, n_v + 1);
    defer alloc.free(v_offsets);
    var running: u32 = 0;
    for (0..n_v) |vi| {
        v_offsets[vi] = running;
        running += v_counts[vi];
        v_counts[vi] = 0;
    }
    v_offsets[n_v] = running;

    const v_csr = try alloc.alloc(u32, total_inc);
    defer alloc.free(v_csr);
    for (tris.items, 0..) |tr, ti| {
        if (!tr.isAlive()) continue;
        for (tr.v) |vi| {
            const pos = v_offsets[vi] + v_counts[vi];
            v_csr[pos] = @intCast(ti);
            v_counts[vi] += 1;
        }
    }

    var v_extra = std.AutoHashMap(u32, std.ArrayList(u32)).init(alloc);
    defer {
        var vit = v_extra.valueIterator();
        while (vit.next()) |l| l.deinit(alloc);
        v_extra.deinit();
    }
    var v_dropped = try alloc.alloc(bool, n_v);
    defer alloc.free(v_dropped);
    @memset(v_dropped, false);

    var list_u: std.ArrayList(u32) = .empty;
    defer list_u.deinit(alloc);
    var list_v: std.ArrayList(u32) = .empty;
    defer list_v.deinit(alloc);
    const collectVTris = struct {
        fn run(
            a: std.mem.Allocator,
            vi: u32,
            offsets: []const u32,
            csr: []const u32,
            extra: *const std.AutoHashMap(u32, std.ArrayList(u32)),
            dropped: []const bool,
            out: *std.ArrayList(u32),
        ) !void {
            out.clearRetainingCapacity();
            if (dropped[vi]) return;
            try out.appendSlice(a, csr[offsets[vi]..offsets[vi + 1]]);
            if (extra.get(vi)) |ex| {
                try out.appendSlice(a, ex.items);
            }
        }
    }.run;

    var nbr_u: std.ArrayList(u32) = .empty;
    defer nbr_u.deinit(alloc);
    var nbr_v: std.ArrayList(u32) = .empty;
    defer nbr_v.deinit(alloc);

    var pass: usize = 0;
    while (pass < 16) : (pass += 1) {
        var collapsed_any = false;
        for (0..tris.items.len) |ti| {
            const tr = tris.items[ti];
            if (!tr.isAlive()) continue;

            // Check shortest edge of triangle
            var best_ei: ?usize = null;
            var best_len_sq: f64 = 1e30;
            for (0..3) |ei| {
                const u = tr.v[ei];
                const v = tr.v[(ei + 1) % 3];
                const d2 = Vec3d.init(coords[u][0] - coords[v][0], coords[u][1] - coords[v][1], coords[u][2] - coords[v][2]).normSq();
                if (d2 < best_len_sq) {
                    best_len_sq = d2;
                    best_ei = ei;
                }
            }
            if (best_ei == null) continue;

            const p0 = Vec3d.init(coords[tr.v[0]][0], coords[tr.v[0]][1], coords[tr.v[0]][2]);
            const p1 = Vec3d.init(coords[tr.v[1]][0], coords[tr.v[1]][1], coords[tr.v[1]][2]);
            const p2 = Vec3d.init(coords[tr.v[2]][0], coords[tr.v[2]][1], coords[tr.v[2]][2]);
            const area2 = p1.sub(p0).cross(p2.sub(p0)).length();
            const is_micro_edge = best_len_sq < min_edge_sq;
            const is_degen_area = area2 < 2e-11 and best_len_sq < 1e-2;
            const is_collinear_candidate = !is_micro_edge and !is_degen_area and best_len_sq < 0.25;
            if (!is_micro_edge and !is_degen_area and !is_collinear_candidate) continue;

            // Try shortest edge (and both collapse directions v->u and u->v)
            var u = tr.v[best_ei.?];
            var v = tr.v[(best_ei.? + 1) % 3];
            // Prefer keeping seam vertex stationary first
            if (seam_vert_flags[u] != 3 and seam_vert_flags[v] == 3) {
                std.mem.swap(u32, &u, &v);
            }

            try collectVTris(alloc, u, v_offsets, v_csr, &v_extra, v_dropped, &list_u);
            try collectVTris(alloc, v, v_offsets, v_csr, &v_extra, v_dropped, &list_v);

            // Collect unique directed/incident triangles to edge (u, v)
            var t_uv: [4]usize = undefined;
            var n_uv: usize = 0;
            var opp_verts: [4]u32 = undefined;
            for (list_u.items) |uti| {
                const ut = tris.items[uti];
                if (!ut.isAlive()) continue;
                inline for (0..3) |ek| {
                    const a = ut.v[ek];
                    const b = ut.v[(ek + 1) % 3];
                    if ((a == u and b == v) or (a == v and b == u)) {
                        if (n_uv < 4) {
                            t_uv[n_uv] = uti;
                            opp_verts[n_uv] = ut.v[(ek + 2) % 3];
                            n_uv += 1;
                        }
                    }
                }
            }
            if (n_uv != 2 or opp_verts[0] == opp_verts[1]) continue;

            // 3D Link condition: neighbors(u) \intersect neighbors(v) must equal {opp0, opp1}
            nbr_u.clearRetainingCapacity();
            nbr_v.clearRetainingCapacity();
            for (list_u.items) |uti| {
                if (!tris.items[uti].isAlive()) continue;
                for (tris.items[uti].v) |wv| {
                    if (wv == u or wv == v) continue;
                    var has = false;
                    for (nbr_u.items) |x| {
                        if (x == wv) {
                            has = true;
                            break;
                        }
                    }
                    if (!has) try nbr_u.append(alloc, wv);
                }
            }
            for (list_v.items) |vti| {
                if (!tris.items[vti].isAlive()) continue;
                for (tris.items[vti].v) |wv| {
                    if (wv == u or wv == v) continue;
                    var has = false;
                    for (nbr_v.items) |x| {
                        if (x == wv) {
                            has = true;
                            break;
                        }
                    }
                    if (!has) try nbr_v.append(alloc, wv);
                }
            }

            var common_count: usize = 0;
            var link_ok = true;
            for (nbr_u.items) |nu| {
                for (nbr_v.items) |nv| {
                    if (nu == nv) {
                        common_count += 1;
                        if (nu != opp_verts[0] and nu != opp_verts[1]) link_ok = false;
                    }
                }
            }
            if (!link_ok or common_count != 2) continue;

            const canCollapseDir = struct {
                fn check(
                    keep_u: u32,
                    drop_v: u32,
                    tri_list: []const ArrangedTri,
                    vt_list: []const u32,
                    c_arr: [][3]f64,
                    skip0: usize,
                    skip1: usize,
                    exact_planar_only: bool,
                ) bool {
                    const p_keep = Vec3d.init(c_arr[keep_u][0], c_arr[keep_u][1], c_arr[keep_u][2]);
                    for (vt_list) |vti| {
                        if (!tri_list[vti].isAlive() or vti == skip0 or vti == skip1) continue;
                        const vt = tri_list[vti];
                        const op0 = Vec3d.init(c_arr[vt.v[0]][0], c_arr[vt.v[0]][1], c_arr[vt.v[0]][2]);
                        const op1 = Vec3d.init(c_arr[vt.v[1]][0], c_arr[vt.v[1]][1], c_arr[vt.v[1]][2]);
                        const op2 = Vec3d.init(c_arr[vt.v[2]][0], c_arr[vt.v[2]][1], c_arr[vt.v[2]][2]);
                        const nv0 = if (vt.v[0] == drop_v) keep_u else vt.v[0];
                        const nv1 = if (vt.v[1] == drop_v) keep_u else vt.v[1];
                        const nv2 = if (vt.v[2] == drop_v) keep_u else vt.v[2];
                        if (nv0 == nv1 or nv1 == nv2 or nv2 == nv0) return false;
                        const np0 = Vec3d.init(c_arr[nv0][0], c_arr[nv0][1], c_arr[nv0][2]);
                        const np1 = Vec3d.init(c_arr[nv1][0], c_arr[nv1][1], c_arr[nv1][2]);
                        const np2 = Vec3d.init(c_arr[nv2][0], c_arr[nv2][1], c_arr[nv2][2]);
                        const n_old = op1.sub(op0).cross(op2.sub(op0));
                        const n_new = np1.sub(np0).cross(np2.sub(np0));
                        const lo = n_old.length();
                        const ln = n_new.length();
                        if (exact_planar_only) {
                            if (lo < 1e-11 or ln < 1e-11) return false;
                            if (n_old.dot(n_new) < 0.99999 * lo * ln) return false;
                            if (@abs(p_keep.sub(op0).dot(n_old)) > 1e-7 * lo) return false;
                        } else if (lo >= 1e-11) {
                            if (ln < 1e-12 or n_old.dot(n_new) <= 0.05 * lo * ln) return false;
                        }
                    }
                    return true;
                }
            }.check;

            var keep_u = u;
            var drop_v = v;
            var drop_list = list_v.items;
            if (!canCollapseDir(keep_u, drop_v, tris.items, list_v.items, coords, t_uv[0], t_uv[1], is_collinear_candidate)) {
                if (canCollapseDir(v, u, tris.items, list_u.items, coords, t_uv[0], t_uv[1], is_collinear_candidate)) {
                    keep_u = v;
                    drop_v = u;
                    drop_list = list_u.items;
                } else {
                    continue;
                }
            }

            // Commit collapse drop_v -> keep_u
            tris.items[t_uv[0]].setAlive(false);
            tris.items[t_uv[1]].setAlive(false);
            const gop_ex = try v_extra.getOrPut(keep_u);
            if (!gop_ex.found_existing) gop_ex.value_ptr.* = .empty;
            for (drop_list) |vti| {
                if (!tris.items[vti].isAlive()) continue;
                for (&tris.items[vti].v) |*vx| {
                    if (vx.* == drop_v) vx.* = keep_u;
                }
                try gop_ex.value_ptr.append(alloc, vti);
            }
            v_dropped[drop_v] = true;
            collapsed_any = true;
        }
        if (!collapsed_any) break;
    }
    try eliminateZeroAreaBridges(alloc, coords, tris);
    try flipCoplanarSlivers(alloc, coords, tris.items, seam_vert_flags);
}

/// Stage 3: Topology-safe 3D link-condition collapse of sub-micron edges (`len < min_edge`) and ultra-thin slivers.
/// Strictly preserves closed 2-manifold topology (`openE=0, nmE=0, om=0, degen=0`).
fn collapseSliversLinkCondition(
    alloc: std.mem.Allocator,
    coords: [][3]f64,
    tris: *std.ArrayList(ArrangedTri),
    seam_vert_flags: []const u8,
) !void {
    if (tris.items.len < 4 or coords.len == 0) return;
    if (tris.items.len > 100_000) {
        return collapseSliversLinkConditionFast(alloc, coords, tris, seam_vert_flags);
    }

    // 1. Absorb zero-area collinear bridge triangles and flip coplanar/curved-face slivers first
    try eliminateZeroAreaBridges(alloc, coords, tris);
    try flipCoplanarSlivers(alloc, coords, tris.items, seam_vert_flags);

    var has_seam_verts = false;
    for (seam_vert_flags) |sf| {
        if (sf == 3) {
            has_seam_verts = true;
            break;
        }
    }
    const allow_needle_collapse = has_seam_verts;
    const min_edge_sq: f64 = if (allow_needle_collapse) 1.0e-3 * 1.0e-3 else 3.0e-5 * 3.0e-5;
    const cand_thresh_sq: f64 = 0.25;
    const outer_rounds: usize = if (allow_needle_collapse) 2 else 1;
    const CollapseMode = enum { micro_or_degen, needle, exact_planar };
    const n_v = coords.len;

    for (0..outer_rounds) |_| {
        var has_candidates = false;
        for (tris.items) |tr| {
            if (!tr.isAlive()) continue;
            var best_len_sq: f64 = 1e30;
            for (0..3) |ei| {
                const u = tr.v[ei];
                const v = tr.v[(ei + 1) % 3];
                const d2 = Vec3d.init(coords[u][0] - coords[v][0], coords[u][1] - coords[v][1], coords[u][2] - coords[v][2]).normSq();
                if (d2 < best_len_sq) best_len_sq = d2;
            }
            if (best_len_sq < cand_thresh_sq) {
                has_candidates = true;
                break;
            }
        }
        if (!has_candidates) break;

        {
            const v_counts = try alloc.alloc(u32, n_v);
            defer alloc.free(v_counts);
            const v_offsets = try alloc.alloc(u32, n_v + 1);
            defer alloc.free(v_offsets);
            const vert_locked = try alloc.alloc(bool, n_v);
            defer alloc.free(vert_locked);
            var v_csr: std.ArrayList(u32) = .empty;
            defer v_csr.deinit(alloc);
            var nbr_u: std.ArrayList(u32) = .empty;
            defer nbr_u.deinit(alloc);
            var nbr_v: std.ArrayList(u32) = .empty;
            defer nbr_v.deinit(alloc);

            var pass: usize = 0;
        while (pass < 16) : (pass += 1) {
            // Rebuild fresh CSR adjacency at the start of every inner pass
            @memset(v_counts, 0);
            var total_inc: usize = 0;
            for (tris.items) |tr| {
                if (!tr.isAlive()) continue;
                for (tr.v) |vi| {
                    v_counts[vi] += 1;
                    total_inc += 1;
                }
            }
            var running: u32 = 0;
            for (0..n_v) |vi| {
                v_offsets[vi] = running;
                running += v_counts[vi];
                v_counts[vi] = 0;
            }
            v_offsets[n_v] = running;
            if (total_inc > v_csr.capacity) {
                try v_csr.ensureTotalCapacityPrecise(alloc, total_inc);
            }
            v_csr.items.len = total_inc;
            for (tris.items, 0..) |tr, ti| {
                if (!tr.isAlive()) continue;
                for (tr.v) |vi| {
                    const pos = v_offsets[vi] + v_counts[vi];
                    v_csr.items[pos] = @intCast(ti);
                    v_counts[vi] += 1;
                }
            }
            @memset(vert_locked, false);

            var collapsed_any = false;
            for (0..tris.items.len) |ti| {
                const tr = tris.items[ti];
                if (!tr.isAlive()) continue;

                // Check shortest and longest edge of triangle
                var best_ei: ?usize = null;
                var best_len_sq: f64 = 1e30;
                var max_len_sq: f64 = 0.0;
                for (0..3) |ei| {
                    const u_e = tr.v[ei];
                    const v_e = tr.v[(ei + 1) % 3];
                    const d2 = Vec3d.init(coords[u_e][0] - coords[v_e][0], coords[u_e][1] - coords[v_e][1], coords[u_e][2] - coords[v_e][2]).normSq();
                    if (d2 < best_len_sq) {
                        best_len_sq = d2;
                        best_ei = ei;
                    }
                    if (d2 > max_len_sq) max_len_sq = d2;
                }
                if (best_ei == null) continue;

                const p0 = Vec3d.init(coords[tr.v[0]][0], coords[tr.v[0]][1], coords[tr.v[0]][2]);
                const p1 = Vec3d.init(coords[tr.v[1]][0], coords[tr.v[1]][1], coords[tr.v[1]][2]);
                const p2 = Vec3d.init(coords[tr.v[2]][0], coords[tr.v[2]][1], coords[tr.v[2]][2]);
                const area2 = p1.sub(p0).cross(p2.sub(p0)).length();
                const ar = surface_brep.triAspectRatio(p0, p1, p2);
                const is_micro_edge = best_len_sq < min_edge_sq;
                const is_degen_area = area2 < 2e-11 and best_len_sq < 1e-2;
                const is_needle = allow_needle_collapse and !is_micro_edge and !is_degen_area and ar > 18.0 and best_len_sq < 0.25 * max_len_sq and best_len_sq < 0.25;
                const is_collinear_candidate = !is_micro_edge and !is_degen_area and !is_needle and best_len_sq < 0.25;
                if (!is_micro_edge and !is_degen_area and !is_needle and !is_collinear_candidate) continue;
                const mode: CollapseMode = if (is_micro_edge or is_degen_area) .micro_or_degen else if (is_needle) .needle else .exact_planar;

                var u = tr.v[best_ei.?];
                var v = tr.v[(best_ei.? + 1) % 3];
                if (vert_locked[u] or vert_locked[v]) continue;
                if (seam_vert_flags[u] != 3 and seam_vert_flags[v] == 3) {
                    std.mem.swap(u32, &u, &v);
                }

                const list_u = v_csr.items[v_offsets[u]..v_offsets[u + 1]];
                const list_v = v_csr.items[v_offsets[v]..v_offsets[v + 1]];

                var t_uv: [4]usize = undefined;
                var n_uv: usize = 0;
                var opp_verts: [4]u32 = undefined;
                var dir_fwd = false;
                var dir_rev = false;
                for (list_u) |uti| {
                    const ut = tris.items[uti];
                    if (!ut.isAlive()) continue;
                    inline for (0..3) |ek| {
                        const a = ut.v[ek];
                        const b = ut.v[(ek + 1) % 3];
                        if ((a == u and b == v) or (a == v and b == u)) {
                            if (a == u and b == v) dir_fwd = true;
                            if (a == v and b == u) dir_rev = true;
                            if (n_uv < 4) {
                                t_uv[n_uv] = uti;
                                opp_verts[n_uv] = ut.v[(ek + 2) % 3];
                            }
                            n_uv += 1;
                        }
                    }
                }
                if (n_uv != 2 or t_uv[0] == t_uv[1] or opp_verts[0] == opp_verts[1] or !dir_fwd or !dir_rev) continue;

                // Confirm list_v agrees on the exact two shared triangles
                var nv_uv: usize = 0;
                var v_match_ok = true;
                for (list_v) |vti| {
                    const vt = tris.items[vti];
                    if (!vt.isAlive()) continue;
                    inline for (0..3) |ek| {
                        const a = vt.v[ek];
                        const b = vt.v[(ek + 1) % 3];
                        if ((a == u and b == v) or (a == v and b == u)) {
                            if (vti != t_uv[0] and vti != t_uv[1]) v_match_ok = false;
                            nv_uv += 1;
                        }
                    }
                }
                if (!v_match_ok or nv_uv != 2) continue;

                // Collect 1-ring neighbors (excluding u, v)
                nbr_u.clearRetainingCapacity();
                nbr_v.clearRetainingCapacity();
                for (list_u) |uti| {
                    if (!tris.items[uti].isAlive()) continue;
                    for (tris.items[uti].v) |wv| {
                        if (wv == u or wv == v) continue;
                        var has = false;
                        for (nbr_u.items) |x| {
                            if (x == wv) {
                                has = true;
                                break;
                            }
                        }
                        if (!has) try nbr_u.append(alloc, wv);
                    }
                }
                for (list_v) |vti| {
                    if (!tris.items[vti].isAlive()) continue;
                    for (tris.items[vti].v) |wv| {
                        if (wv == u or wv == v) continue;
                        var has = false;
                        for (nbr_v.items) |x| {
                            if (x == wv) {
                                has = true;
                                break;
                            }
                        }
                        if (!has) try nbr_v.append(alloc, wv);
                    }
                }

                // Reject only when both endpoints have valence 3 (tetrahedron / degree-2 pinch)
                if (nbr_u.items.len < 3 and nbr_v.items.len < 3) continue;

                // 0-simplex Link condition: neighbors(u) \intersect neighbors(v) must equal {opp0, opp1}
                var common_count: usize = 0;
                var link_ok = true;
                for (nbr_u.items) |nu| {
                    for (nbr_v.items) |nv| {
                        if (nu == nv) {
                            common_count += 1;
                            if (nu != opp_verts[0] and nu != opp_verts[1]) link_ok = false;
                        }
                    }
                }
                if (!link_ok or common_count != 2) continue;

                // 1-simplex Link condition: Lk_1(u) \intersect Lk_1(v) == \emptyset (reject iff BOTH {u,opp0,opp1} and {v,opp0,opp1} exist)
                var has_u_opp = false;
                for (list_u) |uti| {
                    if (!tris.items[uti].isAlive()) continue;
                    const tv = tris.items[uti].v;
                    const has0 = tv[0] == opp_verts[0] or tv[1] == opp_verts[0] or tv[2] == opp_verts[0];
                    const has1 = tv[0] == opp_verts[1] or tv[1] == opp_verts[1] or tv[2] == opp_verts[1];
                    if (has0 and has1) {
                        has_u_opp = true;
                        break;
                    }
                }
                var has_v_opp = false;
                if (has_u_opp) {
                    for (list_v) |vti| {
                        if (!tris.items[vti].isAlive()) continue;
                        const tv = tris.items[vti].v;
                        const has0 = tv[0] == opp_verts[0] or tv[1] == opp_verts[0] or tv[2] == opp_verts[0];
                        const has1 = tv[0] == opp_verts[1] or tv[1] == opp_verts[1] or tv[2] == opp_verts[1];
                        if (has0 and has1) {
                            has_v_opp = true;
                            break;
                        }
                    }
                }
                if (has_u_opp and has_v_opp) continue;

                const canCollapseDir = struct {
                    fn check(
                        keep_u: u32,
                        drop_v: u32,
                        tri_list: []const ArrangedTri,
                        vt_list: []const u32,
                        c_arr: [][3]f64,
                        seam_flags: []const u8,
                        skip0: usize,
                        skip1: usize,
                        c_mode: CollapseMode,
                        edge_len: f64,
                        needle_ar: f64,
                    ) bool {
                        if ((c_mode == .needle or (c_mode == .micro_or_degen and edge_len > 3.0e-5)) and seam_flags[drop_v] == 3 and seam_flags[keep_u] != 3) return false;
                        const p_keep = Vec3d.init(c_arr[keep_u][0], c_arr[keep_u][1], c_arr[keep_u][2]);
                        const max_dev = if (edge_len <= 0.025) edge_len + 1e-6 else @min(0.025, @max(4.0e-3, 0.25 * edge_len));
                        for (vt_list) |vti| {
                            if (!tri_list[vti].isAlive() or vti == skip0 or vti == skip1) continue;
                            const vt = tri_list[vti];
                            const op0 = Vec3d.init(c_arr[vt.v[0]][0], c_arr[vt.v[0]][1], c_arr[vt.v[0]][2]);
                            const op1 = Vec3d.init(c_arr[vt.v[1]][0], c_arr[vt.v[1]][1], c_arr[vt.v[1]][2]);
                            const op2 = Vec3d.init(c_arr[vt.v[2]][0], c_arr[vt.v[2]][1], c_arr[vt.v[2]][2]);
                            const nv0 = if (vt.v[0] == drop_v) keep_u else vt.v[0];
                            const nv1 = if (vt.v[1] == drop_v) keep_u else vt.v[1];
                            const nv2 = if (vt.v[2] == drop_v) keep_u else vt.v[2];
                            if (nv0 == nv1 or nv1 == nv2 or nv2 == nv0) return false;
                            const np0 = Vec3d.init(c_arr[nv0][0], c_arr[nv0][1], c_arr[nv0][2]);
                            const np1 = Vec3d.init(c_arr[nv1][0], c_arr[nv1][1], c_arr[nv1][2]);
                            const np2 = Vec3d.init(c_arr[nv2][0], c_arr[nv2][1], c_arr[nv2][2]);

                            // Quantized 1e-5 coordinate safety guard (matches cli_main/checker welding grid).
                            // Only reject when a previously non-degenerate neighbor would become quantized/f32 degenerate
                            // so pairs of already-degenerate 0 mm triangles never deadlock.
                            const isQuantOrF32Degen = struct {
                                fn check(a: Vec3d, b: Vec3d, c: Vec3d) bool {
                                    const ax: i64 = @intFromFloat(@round(a.x * 1e5));
                                    const ay: i64 = @intFromFloat(@round(a.y * 1e5));
                                    const az: i64 = @intFromFloat(@round(a.z * 1e5));
                                    const bx: i64 = @intFromFloat(@round(b.x * 1e5));
                                    const by: i64 = @intFromFloat(@round(b.y * 1e5));
                                    const bz: i64 = @intFromFloat(@round(b.z * 1e5));
                                    const cx: i64 = @intFromFloat(@round(c.x * 1e5));
                                    const cy: i64 = @intFromFloat(@round(c.y * 1e5));
                                    const cz: i64 = @intFromFloat(@round(c.z * 1e5));
                                    if ((ax == bx and ay == by and az == bz) or
                                        (bx == cx and by == cy and bz == cz) or
                                        (cx == ax and cy == ay and cz == az)) return true;
                                    const fa = Vec3d.init(@as(f32, @floatCast(a.x)), @as(f32, @floatCast(a.y)), @as(f32, @floatCast(a.z)));
                                    const fb = Vec3d.init(@as(f32, @floatCast(b.x)), @as(f32, @floatCast(b.y)), @as(f32, @floatCast(b.z)));
                                    const fc = Vec3d.init(@as(f32, @floatCast(c.x)), @as(f32, @floatCast(c.y)), @as(f32, @floatCast(c.z)));
                                    return fb.sub(fa).cross(fc.sub(fa)).length() < 1e-11;
                                }
                            }.check;
                            const old_degen = isQuantOrF32Degen(op0, op1, op2);
                            const new_degen = isQuantOrF32Degen(np0, np1, np2);
                            if (!old_degen and new_degen) return false;

                            const n_old = op1.sub(op0).cross(op2.sub(op0));
                            const n_new = np1.sub(np0).cross(np2.sub(np0));
                            const lo = n_old.length();
                            const ln = n_new.length();
                            switch (c_mode) {
                                .exact_planar => {
                                    if (lo < 1e-11 or ln < 1e-11) return false;
                                    if (n_old.dot(n_new) < 0.99999 * lo * ln) return false;
                                    if (@abs(p_keep.sub(op0).dot(n_old)) > 1e-7 * lo) return false;
                                },
                                .needle => {
                                    if (ln < 1e-12) return false;
                                    if (lo >= 1e-11) {
                                        if (n_old.dot(n_new) <= 0.70 * lo * ln) return false;
                                        if (@abs(p_keep.sub(op0).dot(n_old)) > max_dev * lo) return false;
                                        const ar_o = surface_brep.triAspectRatio(op0, op1, op2);
                                        const ar_n = surface_brep.triAspectRatio(np0, np1, np2);
                                        if (ar_n > @max(ar_o * 1.02, 18.0) and !(ar_n < 0.5 * needle_ar)) return false;
                                    }
                                },
                                .micro_or_degen => {
                                    if (lo >= 1e-11) {
                                        const dot_min: f64 = if (edge_len <= 3.0e-5) 0.05 else 0.25;
                                        if (ln < 1e-12 or n_old.dot(n_new) <= dot_min * lo * ln) return false;
                                    }
                                },
                            }
                        }
                        return true;
                    }
                }.check;

                const edge_len = @sqrt(best_len_sq);
                var keep_u = u;
                var drop_v = v;
                var drop_list = list_v;
                if (!canCollapseDir(keep_u, drop_v, tris.items, list_v, coords, seam_vert_flags, t_uv[0], t_uv[1], mode, edge_len, ar)) {
                    if (canCollapseDir(v, u, tris.items, list_u, coords, seam_vert_flags, t_uv[0], t_uv[1], mode, edge_len, ar)) {
                        keep_u = v;
                        drop_v = u;
                        drop_list = list_u;
                    } else {
                        continue;
                    }
                }

                // Commit collapse drop_v -> keep_u and lock entire 1-ring of both endpoints for this pass
                tris.items[t_uv[0]].setAlive(false);
                tris.items[t_uv[1]].setAlive(false);
                for (drop_list) |vti| {
                    if (!tris.items[vti].isAlive()) continue;
                    for (&tris.items[vti].v) |*vx| {
                        if (vx.* == drop_v) vx.* = keep_u;
                    }
                }
                vert_locked[u] = true;
                vert_locked[v] = true;
                for (nbr_u.items) |w| vert_locked[w] = true;
                for (nbr_v.items) |w| vert_locked[w] = true;
                collapsed_any = true;
            }
            if (!collapsed_any) break;
        }
        }
        try eliminateZeroAreaBridges(alloc, coords, tris);
        try flipCoplanarSlivers(alloc, coords, tris.items, seam_vert_flags);
    }
    if (allow_needle_collapse) {
        try cancelQuantizedOppositeTwins(alloc, coords, tris);
    }
}

/// Cancels pairs of alive triangles that map to the exact same 1e-5 mm quantized vertex triplet
/// with opposite winding parity (e.g. sub-micron `abs_smooth` fins separated by ~80 nm in f64
/// that snap to zero-volume opposite-twin flaps when quantized to STL / checker / a3drlib).
/// Uses a compact sorted (hash64, ti, parity) slice (16 B/tri) instead of a 72 B-key HashMap
/// so large CSG assemblies stay well within WASM linear memory budgets.
fn cancelQuantizedOppositeTwins(
    alloc: std.mem.Allocator,
    coords: [][3]f64,
    tris: *std.ArrayList(ArrangedTri),
) !void {
    const QPt = struct { x: i64, y: i64, z: i64 };
    const helpers = struct {
        fn quant(c: [3]f64) QPt {
            return .{
                .x = @intFromFloat(@round(c[0] * 1e5)),
                .y = @intFromFloat(@round(c[1] * 1e5)),
                .z = @intFromFloat(@round(c[2] * 1e5)),
            };
        }
        fn less(a: QPt, b: QPt) bool {
            if (a.x != b.x) return a.x < b.x;
            if (a.y != b.y) return a.y < b.y;
            return a.z < b.z;
        }
        fn canonicalTri(c_arr: [][3]f64, v: [3]u32) ?struct { key: [3]QPt, parity_even: bool } {
            var q = [3]QPt{
                quant(c_arr[v[0]]),
                quant(c_arr[v[1]]),
                quant(c_arr[v[2]]),
            };
            if (std.meta.eql(q[0], q[1]) or std.meta.eql(q[1], q[2]) or std.meta.eql(q[2], q[0])) return null;
            var swaps: u8 = 0;
            if (less(q[1], q[0])) {
                std.mem.swap(QPt, &q[0], &q[1]);
                swaps += 1;
            }
            if (less(q[2], q[1])) {
                std.mem.swap(QPt, &q[1], &q[2]);
                swaps += 1;
            }
            if (less(q[1], q[0])) {
                std.mem.swap(QPt, &q[0], &q[1]);
                swaps += 1;
            }
            return .{ .key = q, .parity_even = (swaps & 1) == 0 };
        }
        fn hashKey(key: [3]QPt) u64 {
            return std.hash.Wyhash.hash(0, std.mem.asBytes(&key));
        }
    };

    const Rec = struct { hash: u64, ti: u32, parity_even: bool };
    var rec_cnt: usize = 0;
    for (tris.items) |tr| {
        if (!tr.isAlive()) continue;
        if (helpers.canonicalTri(coords, tr.v) != null) rec_cnt += 1;
    }
    if (rec_cnt < 2) return;

    const recs = alloc.alloc(Rec, rec_cnt) catch return;
    defer alloc.free(recs);
    var write_i: usize = 0;
    for (tris.items, 0..) |tr, ti| {
        if (!tr.isAlive()) continue;
        const ct = helpers.canonicalTri(coords, tr.v) orelse continue;
        recs[write_i] = .{
            .hash = helpers.hashKey(ct.key),
            .ti = @intCast(ti),
            .parity_even = ct.parity_even,
        };
        write_i += 1;
    }

    std.sort.pdq(Rec, recs[0..write_i], {}, struct {
        fn lt(_: void, a: Rec, b: Rec) bool {
            return a.hash < b.hash;
        }
    }.lt);

    var i: usize = 0;
    while (i < write_i) {
        var j = i + 1;
        while (j < write_i and recs[j].hash == recs[i].hash) : (j += 1) {}
        if (j - i >= 2) {
            var a = i;
            while (a < j) : (a += 1) {
                const ta = recs[a].ti;
                if (!tris.items[ta].isAlive()) continue;
                const ca = helpers.canonicalTri(coords, tris.items[ta].v) orelse continue;
                var b = a + 1;
                while (b < j) : (b += 1) {
                    const tb = recs[b].ti;
                    if (!tris.items[tb].isAlive()) continue;
                    if (recs[a].parity_even == recs[b].parity_even) continue;
                    const cb = helpers.canonicalTri(coords, tris.items[tb].v) orelse continue;
                    if (std.meta.eql(ca.key, cb.key)) {
                        tris.items[ta].setAlive(false);
                        tris.items[tb].setAlive(false);
                        break;
                    }
                }
            }
        }
        i = j;
    }
}

pub fn booleanArrange(
    alloc: std.mem.Allocator,
    src_a: *const BRepSolid,
    src_b: *const BRepSolid,
    op: u32,
    other_a_h: u64,
    other_b_h: u64,
    out_solid_id: u32,
) !BRepSolid {
    const work_alloc = alloc;

    var st = ArrangementState.init(work_alloc);
    defer st.deinit();
    const est_tris_raw = src_a.indices.items.len / 3 + src_b.indices.items.len / 3;
    const est_verts_raw = src_a.vertices.items.len + src_b.vertices.items.len + 4096;
    const est_tris = if (op == 2) @min(est_tris_raw, (src_a.indices.items.len / 3) * 2 + est_tris_raw / 2) else est_tris_raw;
    const est_verts = if (op == 2) @min(est_verts_raw, src_a.vertices.items.len * 2 + est_verts_raw / 2) else est_verts_raw;
    try st.tris.ensureTotalCapacity(work_alloc, est_tris + 16);
    try st.pt_refs.ensureTotalCapacity(work_alloc, est_verts + 1024);
    try st.coords_f64.ensureTotalCapacity(work_alloc, est_verts + 1024);
    try st.explicit_map.ensureTotalCapacity(@intCast(@min(est_verts, 200_000)));

    const computeBounds = struct {
        fn f(s: *const BRepSolid) struct { min: Vec3d, max: Vec3d } {
            var bmin = Vec3d.init(1e30, 1e30, 1e30);
            var bmax = Vec3d.init(-1e30, -1e30, -1e30);
            for (s.vertices.items) |v| {
                bmin.x = @min(bmin.x, v.x);
                bmin.y = @min(bmin.y, v.y);
                bmin.z = @min(bmin.z, v.z);
                bmax.x = @max(bmax.x, v.x);
                bmax.y = @max(bmax.y, v.y);
                bmax.z = @max(bmax.z, v.z);
            }
            return .{ .min = bmin, .max = bmax };
        }
    }.f;
    const bb_a = computeBounds(src_a);
    const bb_b = computeBounds(src_b);
    const clip_a_min: ?Vec3d = if (op == 2) bb_b.min else null;
    const clip_a_max: ?Vec3d = if (op == 2) bb_b.max else null;
    const clip_b_min: ?Vec3d = if (op == 1 or op == 2) bb_a.min else null;
    const clip_b_max: ?Vec3d = if (op == 1 or op == 2) bb_a.max else null;

    const count_a = try ingestOperand(&st, work_alloc, src_a, 0, clip_a_min, clip_a_max);
    const count_b = try ingestOperand(&st, work_alloc, src_b, 1, clip_b_min, clip_b_max);
    st.explicit_map.deinit();
    st.explicit_map = std.AutoHashMap(u64, u32).init(work_alloc);

    // Handle degenerate empty operand cases cleanly
    if (count_a == 0 and count_b == 0) return BRepSolid.init(alloc, out_solid_id);
    if (count_a == 0) {
        if (op == 0) return try src_b.clone(alloc, out_solid_id);
        return BRepSolid.init(alloc, out_solid_id);
    }
    if (count_b == 0) {
        if (op == 0 or op == 1) return try src_a.clone(alloc, out_solid_id);
        return BRepSolid.init(alloc, out_solid_id);
    }

    // 1. Dual-BVH Broadphase
    {
        var bvh_a = try FlatBvh.build(work_alloc, st.tris.items, st.coords_f64.items, 0, count_a);
        defer bvh_a.deinit(work_alloc);
        var bvh_b = try FlatBvh.build(work_alloc, st.tris.items, st.coords_f64.items, count_a, count_b);
        defer bvh_b.deinit(work_alloc);

        if (bvh_a.nodes.items.len > 0 and bvh_b.nodes.items.len > 0 and
            boxesOverlapF32(bvh_a.nodes.items[0].min, bvh_a.nodes.items[0].max, bvh_b.nodes.items[0].min, bvh_b.nodes.items[0].max))
        {
            const Pair = struct { a: u32, b: u32 };
            var stack: std.ArrayList(Pair) = .empty;
            defer stack.deinit(work_alloc);
            try stack.append(work_alloc, .{ .a = 0, .b = 0 });

            while (stack.items.len > 0) {
                if (!config.consumeFuel(1)) return error.FuelExceeded;
                const p = stack.pop().?;
                const na = bvh_a.nodes.items[p.a];
                const nb = bvh_b.nodes.items[p.b];
                if (!boxesOverlapF32(na.min, na.max, nb.min, nb.max)) continue;

                if (na.count > 0 and nb.count > 0) {
                    for (bvh_a.tri_indices[na.left_or_start .. na.left_or_start + na.count]) |ia_idx| {
                        const ta_v = st.tris.items[ia_idx].v;
                        const ap0 = st.coords_f64.items[ta_v[0]];
                        const ap1 = st.coords_f64.items[ta_v[1]];
                        const ap2 = st.coords_f64.items[ta_v[2]];
                        const amin = Vec3d.init(@min(ap0[0], @min(ap1[0], ap2[0])), @min(ap0[1], @min(ap1[1], ap2[1])), @min(ap0[2], @min(ap1[2], ap2[2])));
                        const amax = Vec3d.init(@max(ap0[0], @max(ap1[0], ap2[0])), @max(ap0[1], @max(ap1[1], ap2[1])), @max(ap0[2], @max(ap1[2], ap2[2])));
                        for (bvh_b.tri_indices[nb.left_or_start .. nb.left_or_start + nb.count]) |ib_idx| {
                            if (!config.consumeFuel(1)) return error.FuelExceeded;
                            const tb_v = st.tris.items[ib_idx].v;
                            const bp0 = st.coords_f64.items[tb_v[0]];
                            const bp1 = st.coords_f64.items[tb_v[1]];
                            const bp2 = st.coords_f64.items[tb_v[2]];
                            const bmin = Vec3d.init(@min(bp0[0], @min(bp1[0], bp2[0])), @min(bp0[1], @min(bp1[1], bp2[1])), @min(bp0[2], @min(bp1[2], bp2[2])));
                            const bmax = Vec3d.init(@max(bp0[0], @max(bp1[0], bp2[0])), @max(bp0[1], @max(bp1[1], bp2[1])), @max(bp0[2], @max(bp1[2], bp2[2])));
                            if (boxesOverlap(amin, amax, bmin, bmax, 1e-9)) {
                                try intersectTriTri(&st, ia_idx, ib_idx);
                            }
                        }
                    }
                } else if (na.count > 0) {
                    try stack.append(work_alloc, .{ .a = p.a, .b = nb.left_or_start });
                    try stack.append(work_alloc, .{ .a = p.a, .b = nb.left_or_start + 1 });
                } else if (nb.count > 0) {
                    try stack.append(work_alloc, .{ .a = na.left_or_start, .b = p.b });
                    try stack.append(work_alloc, .{ .a = na.left_or_start + 1, .b = p.b });
                } else {
                    const al = na.left_or_start;
                    const bl = nb.left_or_start;
                    try stack.append(work_alloc, .{ .a = al, .b = bl });
                    try stack.append(work_alloc, .{ .a = al, .b = bl + 1 });
                    try stack.append(work_alloc, .{ .a = al + 1, .b = bl });
                    try stack.append(work_alloc, .{ .a = al + 1, .b = bl + 1 });
                }
            }
        }
    }

    // 2. Per-Triangle Exact 2D CDT Arrangement
    var arr_tris: std.ArrayList(ArrangedTri) = .empty;
    defer arr_tris.deinit(work_alloc);
    try arr_tris.ensureTotalCapacity(work_alloc, st.tris.items.len + 4096);

    {
        var sub_buf: std.ArrayList([3]u32) = .empty;
        defer sub_buf.deinit(work_alloc);
        var tri_scratch = std.heap.ArenaAllocator.init(alloc);
        defer tri_scratch.deinit();
        var cdt_diag = CdtDiagStats{};

        for (0..st.tris.items.len) |ti| {
            if (!config.consumeFuel(1)) return error.FuelExceeded;
            sub_buf.clearRetainingCapacity();
            try triangulateArrangedTriangle(&st, work_alloc, tri_scratch.allocator(), @intCast(ti), &sub_buf, &cdt_diag);
            _ = tri_scratch.reset(.retain_capacity);
            const orig = st.tris.items[ti];
            for (sub_buf.items) |sv| {
                if (arr_tris.items.len >= @as(usize, config.runtime.max_output_triangles) * 2) {
                    config.noteBudgetClamped("max_output_triangles budget exceeded during boolean arrangement");
                    break;
                }
                try arr_tris.append(work_alloc, ArrangedTri.init(sv, @intCast(ti), orig.operand, false, true));
            }
        }
    }
    st.releaseArrangementMaps();

    const total_arr = arr_tris.items.len;
    if (total_arr == 0) return BRepSolid.init(alloc, out_solid_id);

    // 3. Coplanar Face Matching & Patch-Level Exact Classification
    var kept_tris: std.ArrayList(ArrangedTri) = .empty;
    defer kept_tris.deinit(work_alloc);
    {
        const vert_in_a = try work_alloc.alloc(bool, st.coords_f64.items.len);
        defer work_alloc.free(vert_in_a);
        @memset(vert_in_a, false);
        for (arr_tris.items) |tr| {
            if (tr.operand() == 0) {
                vert_in_a[tr.v[0]] = true;
                vert_in_a[tr.v[1]] = true;
                vert_in_a[tr.v[2]] = true;
            }
        }
        var coplanar_map = std.AutoHashMap([3]u32, usize).init(work_alloc);
        defer coplanar_map.deinit();
        for (arr_tris.items, 0..) |tr, ti| {
            if (tr.operand() == 1 and vert_in_a[tr.v[0]] and vert_in_a[tr.v[1]] and vert_in_a[tr.v[2]]) {
                try coplanar_map.put(sortedTriKey(tr.v), ti);
            }
        }

        const TriState = enum { pending, keep_normal, keep_flip, drop };
        const t_state = try work_alloc.alloc(TriState, total_arr);
        defer work_alloc.free(t_state);
        @memset(t_state, .pending);

        for (arr_tris.items, 0..) |ta, ti| {
            if (ta.operand() != 0) continue;
            if (coplanar_map.get(sortedTriKey(ta.v))) |tb_idx| {
                const tb = arr_tris.items[tb_idx];
                const same_sense = triHasSameSense(ta.v, tb.v);
                switch (op) {
                    0, 2 => { // Union & Intersect
                        if (same_sense) {
                            t_state[ti] = .keep_normal;
                            t_state[tb_idx] = .drop;
                        } else {
                            t_state[ti] = .drop;
                            t_state[tb_idx] = .drop;
                        }
                    },
                    1 => { // Subtract A \ B
                        if (same_sense) {
                            t_state[ti] = .drop;
                            t_state[tb_idx] = .drop;
                        } else {
                            t_state[ti] = .keep_normal;
                            t_state[tb_idx] = .drop;
                        }
                    },
                    else => {
                        t_state[ti] = .keep_normal;
                        t_state[tb_idx] = .drop;
                    },
                }
            }
        }

        {
            const INVALID_NB: u32 = std.math.maxInt(u32);
            const tri_adj = try work_alloc.alloc([3]u32, total_arr);
            defer work_alloc.free(tri_adj);
            @memset(tri_adj, .{ INVALID_NB, INVALID_NB, INVALID_NB });

            {
                const EdgeRec = extern struct {
                    lo: u32,
                    hi: u32,
                    ti_ei_op: u32, // bits 0..29 = ti, bit 30..31 = ei
                };
                const lessEdgeRec = struct {
                    fn f(_: void, a: EdgeRec, b: EdgeRec) bool {
                        if (a.lo != b.lo) return a.lo < b.lo;
                        return a.hi < b.hi;
                    }
                }.f;

                var edge_recs: std.ArrayList(EdgeRec) = .empty;
                defer edge_recs.deinit(work_alloc);
                const num_buckets: u32 = if (total_arr > 80_000) 4 else 1;
                const mask: u32 = num_buckets - 1;
                if (num_buckets > 1) {
                    try edge_recs.ensureTotalCapacity(work_alloc, (total_arr * 3) / num_buckets + 4096);
                } else {
                    try edge_recs.ensureTotalCapacity(work_alloc, total_arr * 3);
                }

                for (0..num_buckets) |bkt| {
                    edge_recs.clearRetainingCapacity();
                    const bkt_u: u32 = @intCast(bkt);
                    for (arr_tris.items, 0..) |tr, ti| {
                        if (t_state[ti] != .pending) continue;
                        inline for (0..3) |ei| {
                            const u = tr.v[ei];
                            const v = tr.v[(ei + 1) % 3];
                            const lo = @min(u, v);
                            if ((lo & mask) == bkt_u) {
                                try edge_recs.append(work_alloc, .{
                                    .lo = lo,
                                    .hi = @max(u, v),
                                    .ti_ei_op = (@as(u32, @intCast(ti)) << 2) | @as(u32, @intCast(ei)),
                                });
                            }
                        }
                    }
                    std.mem.sort(EdgeRec, edge_recs.items, {}, lessEdgeRec);

                    var ri: usize = 0;
                    while (ri < edge_recs.items.len) {
                        const lo = edge_recs.items[ri].lo;
                        const hi = edge_recs.items[ri].hi;
                        var r_end = ri + 1;
                        while (r_end < edge_recs.items.len and edge_recs.items[r_end].lo == lo and edge_recs.items[r_end].hi == hi) : (r_end += 1) {}
                        if (r_end - ri == 2) {
                            const t0 = edge_recs.items[ri].ti_ei_op >> 2;
                            const e0 = edge_recs.items[ri].ti_ei_op & 3;
                            const t1 = edge_recs.items[ri + 1].ti_ei_op >> 2;
                            const e1 = edge_recs.items[ri + 1].ti_ei_op & 3;
                            if (arr_tris.items[t0].operand() == arr_tris.items[t1].operand() and
                                t_state[t0] == .pending and t_state[t1] == .pending)
                            {
                                tri_adj[t0][e0] = t1;
                                tri_adj[t1][e1] = t0;
                            }
                        }
                        ri = r_end;
                    }
                }
            }

            var orig_bvh_a: ?CompactRayBvh = if (src_a.indices.items.len / 3 >= 16)
                try CompactRayBvh.build(work_alloc, src_a)
            else
                null;
            defer if (orig_bvh_a) |*b| b.deinit(work_alloc);
            var orig_bvh_b: ?CompactRayBvh = if (src_b.indices.items.len / 3 >= 16)
                try CompactRayBvh.build(work_alloc, src_b)
            else
                null;
            defer if (orig_bvh_b) |*b| b.deinit(work_alloc);

            var patch_tris: std.ArrayList(usize) = .empty;
            defer patch_tris.deinit(work_alloc);
            var queue: std.ArrayList(usize) = .empty;
            defer queue.deinit(work_alloc);
            var patch_scratch = std.heap.ArenaAllocator.init(alloc);
            defer patch_scratch.deinit();

            for (0..total_arr) |seed_ti| {
                if (t_state[seed_ti] != .pending) continue;
                const cur_op = arr_tris.items[seed_ti].operand();
                patch_tris.clearRetainingCapacity();
                queue.clearRetainingCapacity();
                try queue.append(work_alloc, seed_ti);
                t_state[seed_ti] = .drop;

                var best_ti = seed_ti;
                var best_area2: f64 = -1.0;

                while (queue.items.len > 0) {
                    const cur_ti = queue.pop().?;
                    try patch_tris.append(work_alloc, cur_ti);
                    const ct = arr_tris.items[cur_ti];

                    const p0 = st.coords_f64.items[ct.v[0]];
                    const p1 = st.coords_f64.items[ct.v[1]];
                    const p2 = st.coords_f64.items[ct.v[2]];
                    const v0 = Vec3d.init(p0[0], p0[1], p0[2]);
                    const v1 = Vec3d.init(p1[0], p1[1], p1[2]);
                    const v2 = Vec3d.init(p2[0], p2[1], p2[2]);
                    const a2 = v1.sub(v0).cross(v2.sub(v0)).dot(v1.sub(v0).cross(v2.sub(v0)));
                    if (a2 > best_area2) {
                        best_area2 = a2;
                        best_ti = cur_ti;
                    }

                    for (0..3) |ei| {
                        const nb_ti = tri_adj[cur_ti][ei];
                        if (nb_ti != INVALID_NB and t_state[nb_ti] == .pending and arr_tris.items[nb_ti].operand() == cur_op) {
                            t_state[nb_ti] = .drop;
                            try queue.append(work_alloc, nb_ti);
                        }
                    }
                }

                const bt = arr_tris.items[best_ti];
                const bp0 = st.coords_f64.items[bt.v[0]];
                const bp1 = st.coords_f64.items[bt.v[1]];
                const bp2 = st.coords_f64.items[bt.v[2]];
                const ot = st.tris.items[bt.origTri()].v;
                const op_pts = [3][3]f64{
                    st.coords_f64.items[ot[0]],
                    st.coords_f64.items[ot[1]],
                    st.coords_f64.items[ot[2]],
                };
                const centroid = Vec3d.init(
                    (bp0[0] + bp1[0] + bp2[0]) / 3.0,
                    (bp0[1] + bp1[1] + bp2[1]) / 3.0,
                    (bp0[2] + bp1[2] + bp2[2]) / 3.0,
                );
                const bt_n = Vec3d.init(bp1[0] - bp0[0], bp1[1] - bp0[1], bp1[2] - bp0[2])
                    .cross(Vec3d.init(bp2[0] - bp0[0], bp2[1] - bp0[1], bp2[2] - bp0[2]));
                const pcls = if (cur_op == 0)
                    classifyPatchAgainstBrep(patch_scratch.allocator(), if (orig_bvh_b) |*b| b else null, src_b, .{ bp0, bp1, bp2 }, op_pts, bt_n, centroid)
                else
                    classifyPatchAgainstBrep(patch_scratch.allocator(), if (orig_bvh_a) |*b| b else null, src_a, .{ bp0, bp1, bp2 }, op_pts, bt_n, centroid);
                _ = patch_scratch.reset(.retain_capacity);

                const decision: TriState = switch (pcls) {
                    .outside => switch (op) {
                        0 => .keep_normal,
                        1 => if (cur_op == 0) .keep_normal else .drop,
                        else => .drop,
                    },
                    .inside => switch (op) {
                        0 => .drop,
                        1 => if (cur_op == 0) .drop else .keep_flip,
                        2 => .keep_normal,
                        else => .drop,
                    },
                    .coplanar_same => switch (op) {
                        0, 2 => if (cur_op == 0) .keep_normal else .drop,
                        else => .drop,
                    },
                    .coplanar_opp => switch (op) {
                        1 => if (cur_op == 0) .keep_normal else .drop,
                        else => .drop,
                    },
                };
                for (patch_tris.items) |pti| t_state[pti] = decision;
            }
        }

        // Collect kept triangles & apply winding flips
        var kept_count: usize = 0;
        for (t_state) |ts| {
            if (ts == .keep_normal or ts == .keep_flip) kept_count += 1;
        }
        try kept_tris.ensureTotalCapacity(work_alloc, kept_count + 64);
        for (arr_tris.items, 0..) |tr, ti| {
            switch (t_state[ti]) {
                .keep_normal => try kept_tris.append(work_alloc, tr),
                .keep_flip => try kept_tris.append(work_alloc, ArrangedTri.init(.{ tr.v[0], tr.v[2], tr.v[1] }, tr.origTri(), tr.operand(), !tr.isFlipped(), true)),
                .drop, .pending => {},
            }
        }
    }
    arr_tris.clearAndFree(work_alloc);

    if (kept_tris.items.len == 0) return BRepSolid.init(alloc, out_solid_id);

    // Build seam vertex bitmask (3 = touches both A and B)
    {
        const seam_vert_flags = try work_alloc.alloc(u8, st.coords_f64.items.len);
        defer work_alloc.free(seam_vert_flags);
        @memset(seam_vert_flags, 0);
        for (kept_tris.items) |tr| {
            const bit: u8 = if (tr.operand() == 0) 1 else 2;
            for (tr.v) |vi| seam_vert_flags[vi] |= bit;
        }

        // 4. Optional Post-Arrangement Analytic SSI Seam Projection onto Implicit Surfaces (f_B = 0)
        try projectSeamVerticesToImplicit(work_alloc, st.coords_f64.items, kept_tris.items, other_a_h, other_b_h);

        // 5. Topology-Safe 3D Link-Condition Collapse of Sub-Micron Edges & Slivers (non-fatal on WASM OOM)
        collapseSliversLinkCondition(work_alloc, st.coords_f64.items, &kept_tris, seam_vert_flags) catch |err| {
            if (err != error.OutOfMemory) return err;
        };
    }

    // 6. Emit final watertight BRepSolid preserving sharp crease normals
    var out = BRepSolid.init(alloc, out_solid_id);
    errdefer out.deinit();
    out.feature_hash = src_a.feature_hash;
    const preserve_curv = (src_a.triangle_curvatures.items.len > 0 or src_b.triangle_curvatures.items.len > 0);

    const OutVertKey = struct {
        vid: u32,
        nx: i16,
        ny: i16,
        nz: i16,
    };
    const INVALID_OUT: u32 = std.math.maxInt(u32);
    const smooth_out_vid = try work_alloc.alloc(u32, st.coords_f64.items.len);
    defer work_alloc.free(smooth_out_vid);
    @memset(smooth_out_vid, INVALID_OUT);
    var out_vmap = std.AutoHashMap(OutVertKey, u32).init(work_alloc);
    defer out_vmap.deinit();
    var alive_out_tris: usize = 0;
    for (kept_tris.items) |tr| {
        if (tr.isAlive() and tr.v[0] != tr.v[1] and tr.v[1] != tr.v[2] and tr.v[2] != tr.v[0]) alive_out_tris += 1;
    }
    try out.vertices.ensureTotalCapacity(alloc, @min(st.coords_f64.items.len, alive_out_tris + 1024));
    try out.normals.ensureTotalCapacity(alloc, @min(st.coords_f64.items.len, alive_out_tris + 1024));
    try out.indices.ensureTotalCapacity(alloc, alive_out_tris * 3);
    try out.triangle_to_topo_id.ensureTotalCapacity(alloc, alive_out_tris);
    if (preserve_curv) {
        try out.triangle_curvatures.ensureTotalCapacity(alloc, alive_out_tris);
    }

    for (kept_tris.items) |tr| {
        if (!config.consumeFuel(1)) return error.FuelExceeded;
        if (!tr.isAlive()) continue;
        if (tr.v[0] == tr.v[1] or tr.v[1] == tr.v[2] or tr.v[2] == tr.v[0]) continue;
        if (out.indices.items.len / 3 >= config.runtime.max_output_triangles) {
            config.noteBudgetClamped("max_output_triangles cap reached in boolean mesh emission");
            break;
        }

        const orig = st.tris.items[tr.origTri()];
        const src_ref = if (orig.operand == 0) src_a else src_b;
        const st_i = orig.src_tri;
        const op0 = st.coords_f64.items[orig.v[0]];
        const op1 = st.coords_f64.items[orig.v[1]];
        const op2 = st.coords_f64.items[orig.v[2]];
        const v0 = Vec3d.init(op0[0], op0[1], op0[2]);
        const v1 = Vec3d.init(op1[0], op1[1], op1[2]);
        const v2 = Vec3d.init(op2[0], op2[1], op2[2]);
        const face_cr = v1.sub(v0).cross(v2.sub(v0));
        const face_n = if (face_cr.dot(face_cr) > 1e-24) face_cr.normalize() else Vec3d.init(0, 0, 1);
        const sidx0 = src_ref.indices.items[st_i * 3 + 0];
        const sidx1 = src_ref.indices.items[st_i * 3 + 1];
        const sidx2 = src_ref.indices.items[st_i * 3 + 2];
        const orig_n0 = if (sidx0 < src_ref.normals.items.len and src_ref.normals.items[sidx0].dot(src_ref.normals.items[sidx0]) > 1e-12) src_ref.normals.items[sidx0].normalize() else face_n;
        const orig_n1 = if (sidx1 < src_ref.normals.items.len and src_ref.normals.items[sidx1].dot(src_ref.normals.items[sidx1]) > 1e-12) src_ref.normals.items[sidx1].normalize() else face_n;
        const orig_n2 = if (sidx2 < src_ref.normals.items.len and src_ref.normals.items[sidx2].dot(src_ref.normals.items[sidx2]) > 1e-12) src_ref.normals.items[sidx2].normalize() else face_n;
        const orig_tid = if (st_i < src_ref.triangle_to_topo_id.items.len) src_ref.triangle_to_topo_id.items[st_i] else surface_brep.makeTopoId(src_ref.solid_id, surface_brep.SUBSHAPE_FACE, 1);
        const orig_curv = src_ref.getCurvature(st_i);

        const e1 = v1.sub(v0);
        const e2 = v2.sub(v0);
        const denom = e1.dot(e1) * e2.dot(e2) - e1.dot(e2) * e1.dot(e2);
        const smooth_face = orig_n0.dot(orig_n1) > 0.90 and orig_n1.dot(orig_n2) > 0.90;
        const n_sign: f64 = if (tr.isFlipped()) -1.0 else 1.0;

        var out_idx: [3]u32 = undefined;
        for (0..3) |k| {
            const vid = tr.v[k];
            const nrm = blk: {
                if (!smooth_face or denom < 1e-18) break :blk orig_n0.scale(n_sign);
                const pc = st.coords_f64.items[vid];
                const rel = Vec3d.init(pc[0], pc[1], pc[2]).sub(v0);
                const d00 = e1.dot(e1);
                const d01 = e1.dot(e2);
                const d11 = e2.dot(e2);
                const d20 = rel.dot(e1);
                const d21 = rel.dot(e2);
                const bv = (d11 * d20 - d01 * d21) / denom;
                const bw = (d00 * d21 - d01 * d20) / denom;
                const bu = 1.0 - bv - bw;
                const ni = orig_n0.scale(bu).add(orig_n1.scale(bv)).add(orig_n2.scale(bw)).scale(n_sign);
                break :blk if (ni.dot(ni) > 1e-12) ni.normalize() else orig_n0.scale(n_sign);
            };
            if (smooth_face and smooth_out_vid[vid] != INVALID_OUT) {
                const ex = smooth_out_vid[vid];
                const ex_n = out.normals.items[ex];
                if (ex_n.dot(nrm) > 0.99) {
                    out_idx[k] = ex;
                    continue;
                }
            }
            const key = OutVertKey{
                .vid = vid,
                .nx = @intFromFloat(std.math.clamp(@round(nrm.x * 100.0), -100.0, 100.0)),
                .ny = @intFromFloat(std.math.clamp(@round(nrm.y * 100.0), -100.0, 100.0)),
                .nz = @intFromFloat(std.math.clamp(@round(nrm.z * 100.0), -100.0, 100.0)),
            };
            if (out_vmap.get(key)) |existing| {
                out_idx[k] = existing;
            } else {
                const nv: u32 = @intCast(out.vertices.items.len);
                const cf = st.coords_f64.items[vid];
                try out.vertices.append(alloc, Vec3d.init(cf[0], cf[1], cf[2]));
                try out.normals.append(alloc, nrm);
                if (smooth_face and smooth_out_vid[vid] == INVALID_OUT) {
                    smooth_out_vid[vid] = nv;
                } else {
                    try out_vmap.put(key, nv);
                }
                out_idx[k] = nv;
            }
        }
        if (preserve_curv) {
            try out.addTriangle(out_idx[0], out_idx[1], out_idx[2], orig_tid, orig_curv);
        } else {
            try out.indices.append(alloc, out_idx[0]);
            try out.indices.append(alloc, out_idx[1]);
            try out.indices.append(alloc, out_idx[2]);
            try out.triangle_to_topo_id.append(alloc, orig_tid);
        }
    }

    return out;
}

test "mesh_boolean: curved sliver flip and needle link collapse preserve watertightness and reduce maxAR" {
    const alloc = std.testing.allocator;
    // Closed triangular bipyramid/wedge strip on a gentle slope containing high-AR sliver edge (1,2)
    var coords = [_][3]f64{
        .{ 0.0, 0.0, 0.0 },
        .{ 1.0, 0.0, 0.01 },
        .{ 1.0005, 0.02, 0.012 },
        .{ 2.0, 0.0, 0.0 },
        .{ 1.0, 2.0, 0.0 },
        .{ 1.0, 1.0, -1.0 },
    };
    const raw = [_][3]u32{
        .{ 0, 1, 2 },
        .{ 2, 1, 3 },
        .{ 0, 2, 4 },
        .{ 2, 3, 4 },
        .{ 0, 5, 1 },
        .{ 1, 5, 3 },
        .{ 3, 5, 4 },
        .{ 4, 5, 0 },
    };
    var tris: std.ArrayList(ArrangedTri) = .empty;
    defer tris.deinit(alloc);
    for (raw) |tv| try tris.append(alloc, ArrangedTri.init(tv, 0, 0, false, true));
    const seam_flags = [_]u8{ 3, 3, 3, 1, 1, 1 };

    var before_max: f64 = 0.0;
    for (tris.items) |tr| {
        before_max = @max(before_max, surface_brep.triAspectRatio(
            Vec3d.init(coords[tr.v[0]][0], coords[tr.v[0]][1], coords[tr.v[0]][2]),
            Vec3d.init(coords[tr.v[1]][0], coords[tr.v[1]][1], coords[tr.v[1]][2]),
            Vec3d.init(coords[tr.v[2]][0], coords[tr.v[2]][1], coords[tr.v[2]][2]),
        ));
    }

    try collapseSliversLinkCondition(alloc, &coords, &tris, &seam_flags);

    var after_max: f64 = 0.0;
    var alive_cnt: usize = 0;
    var emap = std.AutoHashMap(u64, u32).init(alloc);
    defer emap.deinit();
    for (tris.items) |tr| {
        if (!tr.isAlive()) continue;
        alive_cnt += 1;
        after_max = @max(after_max, surface_brep.triAspectRatio(
            Vec3d.init(coords[tr.v[0]][0], coords[tr.v[0]][1], coords[tr.v[0]][2]),
            Vec3d.init(coords[tr.v[1]][0], coords[tr.v[1]][1], coords[tr.v[1]][2]),
            Vec3d.init(coords[tr.v[2]][0], coords[tr.v[2]][1], coords[tr.v[2]][2]),
        ));
        inline for (0..3) |ei| {
            const ek = makeEdgeKey(tr.v[ei], tr.v[(ei + 1) % 3]);
            const gop = try emap.getOrPut(ek);
            if (!gop.found_existing) gop.value_ptr.* = 0;
            gop.value_ptr.* += 1;
        }
    }
    try std.testing.expect(alive_cnt >= 4);
    try std.testing.expect(after_max < before_max);
    var eit = emap.valueIterator();
    while (eit.next()) |cnt| try std.testing.expectEqual(@as(u32, 2), cnt.*);
}

test "mesh_boolean: collapseSliversLinkCondition rejects valence-3 and Lk_1 pinch collapse keeping nmE=0" {
    const alloc = std.testing.allocator;
    // Closed triangular bipyramid where top cap (0, 1, 2) has a short needle edge (1, 2)
    // and vertices opp0=0, opp1=3 already share triangle (0, 3, 4) vs (1, 2) sharing 0,3 AND 4?
    // Even simpler: tetrahedron-like pinch / 5-vertex double bipyramid with micro-edge (1, 2) where
    // {0, 3} are opp0, opp1 AND face (0, 3, 1) exists on the other side?
    // Construct a 6-vertex manifold mesh where (1, 2) has opp0=0, opp1=3, and BOTH {1,0,3} and {2,0,3} are prevented,
    // plus a valence-3 vertex `3` adjacent to micro-edge (3, 0):
    var coords = [_][3]f64{
        .{ 0.0, 0.0, 0.0 }, // 0
        .{ 1.0, 0.0, 0.0 }, // 1
        .{ 1.0002, 0.0001, 0.0 }, // 2 (micro edge 1-2 AND triangle (0,3) test)
        .{ 0.5, 1.0, 0.0 }, // 3 (valence-3 apex over (0, 1, 4)? Let's use 4 vertices around 1-2)
        .{ 0.5, 0.2, 1.0 }, // 4
        .{ 0.5, 0.2, -1.0 }, // 5
    };
    // Make vertex 1 have valence 3 if possible, and create a 3-cycle {1, 2, 0} + {1, 2, 3} + {1, 0, 3}?
    // Wait: a closed 2-manifold containing triangles (1,2,0), (2,1,3), (1,0,3), (2,3,0) IS a tetrahedron!
    // Every edge in a tetrahedron has Lk_1(u) \cap Lk_1(v) = edge {opp0, opp1}, so collapsing any edge would create nmE > 0!
    // Verify with a tetrahedron with one sub-micron edge (1, 2): collapse MUST be rejected and nmE must stay 0!
    coords[0] = .{ 0.0, 0.0, 0.0 };
    coords[1] = .{ 1.0, 0.0, 0.0 };
    coords[2] = .{ 1.0001, 0.0, 0.0001 };
    coords[3] = .{ 0.5, 1.0, 0.5 };
    const tet = [_][3]u32{
        .{ 0, 1, 2 },
        .{ 2, 1, 3 },
        .{ 1, 0, 3 },
        .{ 0, 2, 3 },
    };
    var tris: std.ArrayList(ArrangedTri) = .empty;
    defer tris.deinit(alloc);
    for (tet) |tv| try tris.append(alloc, ArrangedTri.init(tv, 0, 0, false, true));
    const seam_flags = [_]u8{ 3, 3, 3, 3, 1, 1 };

    try collapseSliversLinkCondition(alloc, &coords, &tris, &seam_flags);

    var emap = std.AutoHashMap(u64, u32).init(alloc);
    defer emap.deinit();
    var alive_cnt: usize = 0;
    for (tris.items) |tr| {
        if (!tr.isAlive()) continue;
        alive_cnt += 1;
        inline for (0..3) |ei| {
            const ek = makeEdgeKey(tr.v[ei], tr.v[(ei + 1) % 3]);
            const gop = try emap.getOrPut(ek);
            if (!gop.found_existing) gop.value_ptr.* = 0;
            gop.value_ptr.* += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 4), alive_cnt);
    var eit = emap.valueIterator();
    while (eit.next()) |cnt| try std.testing.expectEqual(@as(u32, 2), cnt.*);
}

test "mesh_boolean: cancelQuantizedOppositeTwins removes sub-micron abs_smooth opposite-twin fin restoring nmE=0" {
    const alloc = std.testing.allocator;
    // Closed 4-tri tetrahedron (0,1,2,3) plus a 2-tri opposite-winding fin hanging off edge (0,1)
    // with distinct vertex IDs 4 and 5 separated by 83 nm along Z (snapping together at 1e-5 mm quantization).
    var coords = [_][3]f64{
        .{ 0.0, 0.0, 14.0 }, // 0
        .{ 1.0, 0.0, 14.0 }, // 1
        .{ 0.5, 1.0, 14.0 }, // 2
        .{ 0.5, 0.3, 15.0 }, // 3
        .{ 0.5, 0.5, 14.0 }, // 4 (C_0)
        .{ 0.5, 0.5, 13.999999917 }, // 5 (C_1: 83 nm offset)
    };
    const raw = [_][3]u32{
        .{ 0, 1, 2 },
        .{ 2, 1, 3 },
        .{ 1, 0, 3 },
        .{ 0, 2, 3 },
        .{ 1, 0, 4 }, // fin tri A (opposite winding)
        .{ 0, 1, 5 }, // fin tri B (matches quantized triplet of A with opposite parity)
    };
    var tris: std.ArrayList(ArrangedTri) = .empty;
    defer tris.deinit(alloc);
    for (raw) |tv| try tris.append(alloc, ArrangedTri.init(tv, 0, 0, false, true));

    try cancelQuantizedOppositeTwins(alloc, &coords, &tris);

    var alive_cnt: usize = 0;
    var emap = std.AutoHashMap(u64, u32).init(alloc);
    defer emap.deinit();
    for (tris.items) |tr| {
        if (!tr.isAlive()) continue;
        alive_cnt += 1;
        inline for (0..3) |ei| {
            const ek = makeEdgeKey(tr.v[ei], tr.v[(ei + 1) % 3]);
            const gop = try emap.getOrPut(ek);
            if (!gop.found_existing) gop.value_ptr.* = 0;
            gop.value_ptr.* += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 4), alive_cnt);
    var eit = emap.valueIterator();
    while (eit.next()) |cnt| try std.testing.expectEqual(@as(u32, 2), cnt.*);
}
