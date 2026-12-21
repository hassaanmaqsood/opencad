const std = @import("std");
const memory = @import("memory.zig");
const nurbs = @import("geom/nurbs.zig");
const curve_wire = @import("curve_wire.zig");
const topo_id = @import("topo/topo_id.zig");
const autodiff = @import("autodiff.zig");
const implicit_field = @import("implicit_field.zig");
const mesh_boolean = @import("ops/mesh_boolean.zig");

pub const Vec3d = nurbs.Vec3d;
pub const TopoId = topo_id.TopoId;
pub const TopoFlags = topo_id.TopoFlags;
pub const h64 = topo_id.h64;

pub const SUBSHAPE_VERTEX: u8 = 1;
pub const SUBSHAPE_EDGE: u8 = 2;
pub const SUBSHAPE_WIRE: u8 = 3;
pub const SUBSHAPE_FACE: u8 = 4;
pub const SUBSHAPE_SHELL: u8 = 5;
pub const SUBSHAPE_SOLID: u8 = 6;

pub const ERR_SWEEP_SELF_INTERSECT: u32 = 0x0401;
pub const ERR_FILLET_RADIUS_COLLAPSE: u32 = 0x0402;
pub const ERR_SSI_CONVERGENCE: u32 = 0x0403;
pub const ERR_EULER_POINCARE: u32 = 0x0404;
pub const ERR_NON_MANIFOLD_EDGE: u32 = 0x0405;
pub const ERR_REGION_UNBOUNDED: u32 = 0x0406;
pub const ERR_TOPOID_OVERFLOW: u32 = 0x0407;
pub const ERR_BOOLEAN_COPLANAR: u32 = 0x0408;
pub const ERR_BOOLEAN_TANGENT: u32 = 0x0409;
pub const WARN_HELICAL_CURVATURE: u32 = 0x0410;

pub const HelicalSweepInfo = struct {
    has_warning: bool = false,
    pitch_mm: f64 = 0.0,
    profile_radius_mm: f64 = 0.0,
    max_curvature_radius_mm: f64 = 0.0,
    max_tight_pitch_radius_mm: f64 = 0.0,
};

pub var last_brep_status: u32 = 0;
pub var last_helical_info: HelicalSweepInfo = .{};

pub fn makeTopoId(solid_id: u32, subshape_type: u8, local_idx: u32) TopoId {
    const f_hash = (@as(u64, solid_id) << 32) | @as(u64, local_idx);
    return TopoId.init(f_hash, 0, subshape_type, TopoFlags.ANALYTIC, 0);
}

pub fn makeNamedTopoId(feature_id: []const u8, branch_id: []const u8, subshape_type: u8, flags: u8, split_gen: u32) TopoId {
    const fh = if (feature_id.len > 0) h64(feature_id) else 1;
    const bh = if (branch_id.len > 0) h64(branch_id) else 0;
    return TopoId.init(fh, bh, subshape_type, flags, split_gen);
}

// ============================================================================
// Analytic Curvature Metadata per Face / Triangle (CDML §10.2)
// ============================================================================

pub const FaceCurvature = struct {
    k_min: f64 = 0.0,
    k_max: f64 = 0.0,
    k_gauss: f64 = 0.0,
    k_mean: f64 = 0.0,
};

// ============================================================================
// B-Rep Solid Mesh & Topology Data Structure
// ============================================================================

pub const BrepBvh = struct {
    pub const TriEntry = struct {
        min: Vec3d,
        max: Vec3d,
        p0: Vec3d,
        p1: Vec3d,
        p2: Vec3d,
    };

    pub const Node = struct {
        min: Vec3d,
        max: Vec3d,
        left_or_start: u32,
        count: u32, // 0 => internal node with children left_or_start and left_or_start + 1; >0 => leaf
    };

    tris: []TriEntry,
    nodes: []Node,

    pub fn build(allocator: std.mem.Allocator, brep: *const BRepSolid) !BrepBvh {
        const tri_count = brep.indices.items.len / 3;
        if (tri_count == 0) {
            return .{ .tris = &.{}, .nodes = &.{} };
        }

        const tris = try allocator.alloc(TriEntry, tri_count);
        errdefer allocator.free(tris);

        for (0..tri_count) |t| {
            const p0 = brep.vertices.items[brep.indices.items[t * 3 + 0]];
            const p1 = brep.vertices.items[brep.indices.items[t * 3 + 1]];
            const p2 = brep.vertices.items[brep.indices.items[t * 3 + 2]];
            tris[t] = .{
                .min = Vec3d.init(@min(p0.x, @min(p1.x, p2.x)), @min(p0.y, @min(p1.y, p2.y)), @min(p0.z, @min(p1.z, p2.z))),
                .max = Vec3d.init(@max(p0.x, @max(p1.x, p2.x)), @max(p0.y, @max(p1.y, p2.y)), @max(p0.z, @max(p1.z, p2.z))),
                .p0 = p0,
                .p1 = p1,
                .p2 = p2,
            };
        }

        var nodes: std.ArrayList(Node) = .empty;
        errdefer nodes.deinit(allocator);
        try nodes.ensureTotalCapacity(allocator, tri_count * 2);
        try nodes.append(allocator, undefined);
        try buildNodeRecursive(allocator, tris, &nodes, 0, 0, @intCast(tri_count));

        return .{
            .tris = tris,
            .nodes = try nodes.toOwnedSlice(allocator),
        };
    }

    pub fn deinit(self: *BrepBvh, allocator: std.mem.Allocator) void {
        if (self.tris.len > 0) allocator.free(self.tris);
        if (self.nodes.len > 0) allocator.free(self.nodes);
        self.tris = &.{};
        self.nodes = &.{};
    }

    fn computeBounds(tris: []const TriEntry, start: u32, count: u32) struct { min: Vec3d, max: Vec3d, cmin: Vec3d, cmax: Vec3d } {
        var bmin = Vec3d.init(1e30, 1e30, 1e30);
        var bmax = Vec3d.init(-1e30, -1e30, -1e30);
        var cmin = Vec3d.init(1e30, 1e30, 1e30);
        var cmax = Vec3d.init(-1e30, -1e30, -1e30);
        for (tris[start .. start + count]) |tr| {
            bmin.x = @min(bmin.x, tr.min.x);
            bmin.y = @min(bmin.y, tr.min.y);
            bmin.z = @min(bmin.z, tr.min.z);
            bmax.x = @max(bmax.x, tr.max.x);
            bmax.y = @max(bmax.y, tr.max.y);
            bmax.z = @max(bmax.z, tr.max.z);
            const cx = 0.5 * (tr.min.x + tr.max.x);
            const cy = 0.5 * (tr.min.y + tr.max.y);
            const cz = 0.5 * (tr.min.z + tr.max.z);
            cmin.x = @min(cmin.x, cx);
            cmin.y = @min(cmin.y, cy);
            cmin.z = @min(cmin.z, cz);
            cmax.x = @max(cmax.x, cx);
            cmax.y = @max(cmax.y, cy);
            cmax.z = @max(cmax.z, cz);
        }
        return .{ .min = bmin, .max = bmax, .cmin = cmin, .cmax = cmax };
    }

    fn buildNodeRecursive(
        allocator: std.mem.Allocator,
        tris: []TriEntry,
        nodes: *std.ArrayList(Node),
        node_idx: u32,
        start: u32,
        count: u32,
    ) !void {
        const bounds = computeBounds(tris, start, count);
        if (count <= 8) {
            nodes.items[node_idx] = .{
                .min = bounds.min,
                .max = bounds.max,
                .left_or_start = start,
                .count = count,
            };
            return;
        }

        const span_x = bounds.cmax.x - bounds.cmin.x;
        const span_y = bounds.cmax.y - bounds.cmin.y;
        const span_z = bounds.cmax.z - bounds.cmin.z;
        const axis: u2 = if (span_x >= span_y and span_x >= span_z) 0 else if (span_y >= span_z) 1 else 2;
        const split_pos: f64 = switch (axis) {
            0 => 0.5 * (bounds.cmin.x + bounds.cmax.x),
            1 => 0.5 * (bounds.cmin.y + bounds.cmax.y),
            else => 0.5 * (bounds.cmin.z + bounds.cmax.z),
        };

        var i: u32 = start;
        var j: u32 = start + count;
        while (i < j) {
            const tr = tris[i];
            const c = switch (axis) {
                0 => 0.5 * (tr.min.x + tr.max.x),
                1 => 0.5 * (tr.min.y + tr.max.y),
                else => 0.5 * (tr.min.z + tr.max.z),
            };
            if (c < split_pos) {
                i += 1;
            } else {
                j -= 1;
                const tmp = tris[i];
                tris[i] = tris[j];
                tris[j] = tmp;
            }
        }

        var left_count = i - start;
        if (left_count == 0 or left_count == count) {
            left_count = count / 2;
        }

        const left_idx: u32 = @intCast(nodes.items.len);
        try nodes.append(allocator, undefined);
        try nodes.append(allocator, undefined);

        nodes.items[node_idx] = .{
            .min = bounds.min,
            .max = bounds.max,
            .left_or_start = left_idx,
            .count = 0,
        };

        try buildNodeRecursive(allocator, tris, nodes, left_idx, start, left_count);
        try buildNodeRecursive(allocator, tris, nodes, left_idx + 1, start + left_count, count - left_count);
    }

    inline fn boxDistSq(pt: Vec3d, bmin: Vec3d, bmax: Vec3d) f64 {
        const dx = @max(0.0, @max(bmin.x - pt.x, pt.x - bmax.x));
        const dy = @max(0.0, @max(bmin.y - pt.y, pt.y - bmax.y));
        const dz = @max(0.0, @max(bmin.z - pt.z, pt.z - bmax.z));
        return dx * dx + dy * dy + dz * dz;
    }

    pub fn evalSignedDist(self: *const BrepBvh, pt: Vec3d) f64 {
        if (self.nodes.len == 0) return 1.0;
        const root = self.nodes[0];
        const d_box = @sqrt(boxDistSq(pt, root.min, root.max));
        if (d_box > 3.0) {
            return d_box;
        }

        // 1. Closest-point branch-and-bound
        var min_dist_sq: f64 = 16.0;
        var stack: [64]u32 = undefined;
        var sp: usize = 0;
        stack[sp] = 0;
        sp += 1;

        while (sp > 0) {
            sp -= 1;
            const node = self.nodes[stack[sp]];
            if (boxDistSq(pt, node.min, node.max) >= min_dist_sq) continue;
            if (node.count > 0) {
                for (self.tris[node.left_or_start .. node.left_or_start + node.count]) |tr| {
                    if (boxDistSq(pt, tr.min, tr.max) < min_dist_sq) {
                        const dsq = pointToTriangleDistSq(pt, tr.p0, tr.p1, tr.p2);
                        if (dsq < min_dist_sq) min_dist_sq = dsq;
                    }
                }
            } else {
                const l_idx = node.left_or_start;
                const r_idx = l_idx + 1;
                const dl = boxDistSq(pt, self.nodes[l_idx].min, self.nodes[l_idx].max);
                const dr = boxDistSq(pt, self.nodes[r_idx].min, self.nodes[r_idx].max);
                // Push farther child first so nearer child is popped first
                if (dl < dr) {
                    if (dr < min_dist_sq and sp < stack.len) {
                        stack[sp] = r_idx;
                        sp += 1;
                    }
                    if (dl < min_dist_sq and sp < stack.len) {
                        stack[sp] = l_idx;
                        sp += 1;
                    }
                } else {
                    if (dl < min_dist_sq and sp < stack.len) {
                        stack[sp] = l_idx;
                        sp += 1;
                    }
                    if (dr < min_dist_sq and sp < stack.len) {
                        stack[sp] = r_idx;
                        sp += 1;
                    }
                }
            }
        }

        // 2. Ray-parity test only when pt is inside root AABB
        if (d_box > 1e-5) {
            return @max(1e-9, @sqrt(min_dist_sq));
        }

        const dir = Vec3d.init(1.0, 0.000137, 0.000293).normalize();
        const slope_y = dir.y / dir.x;
        const slope_z = dir.z / dir.x;
        var hits: usize = 0;

        sp = 0;
        stack[sp] = 0;
        sp += 1;
        while (sp > 0) {
            sp -= 1;
            const node = self.nodes[stack[sp]];
            if (node.max.x < pt.x - 1e-7) continue;
            const dx_min = @max(0.0, node.min.x - pt.x);
            const dx_max = @max(0.0, node.max.x - pt.x);
            if (node.max.y < pt.y + dx_min * slope_y - 0.1 or node.min.y > pt.y + dx_max * slope_y + 0.01) continue;
            if (node.max.z < pt.z + dx_min * slope_z - 0.1 or node.min.z > pt.z + dx_max * slope_z + 0.01) continue;

            if (node.count > 0) {
                for (self.tris[node.left_or_start .. node.left_or_start + node.count]) |tr| {
                    if (tr.max.x < pt.x or pt.y < tr.min.y - 0.1 or pt.y > tr.max.y + 0.01 or pt.z < tr.min.z - 0.1 or pt.z > tr.max.z + 0.01) continue;
                    const e1 = tr.p1.sub(tr.p0);
                    const e2 = tr.p2.sub(tr.p0);
                    const h = dir.cross(e2);
                    const a = e1.dot(h);
                    if (@abs(a) < 1e-12) continue;
                    const f = 1.0 / a;
                    const s = pt.sub(tr.p0);
                    const u = f * s.dot(h);
                    if (u < 0.0 or u > 1.0) continue;
                    const q = s.cross(e1);
                    const v = f * dir.dot(q);
                    if (v < 0.0 or u + v > 1.0) continue;
                    const dist = f * e2.dot(q);
                    if (dist > 1e-7) hits += 1;
                }
            } else {
                if (sp + 2 <= stack.len) {
                    stack[sp] = node.left_or_start;
                    stack[sp + 1] = node.left_or_start + 1;
                    sp += 2;
                }
            }
        }

        const sign: f64 = if ((hits % 2) == 1) -1.0 else 1.0;
        return sign * @max(1e-9, @sqrt(min_dist_sq));
    }

    pub fn boxCanStraddle(self: *const BrepBvh, bmin: Vec3d, bmax: Vec3d, collar: f64) bool {
        if (self.nodes.len == 0) return false;
        var stack: [64]u32 = undefined;
        var sp: usize = 0;
        stack[sp] = 0;
        sp += 1;

        while (sp > 0) {
            sp -= 1;
            const node = self.nodes[stack[sp]];
            if (bmax.x < node.min.x - collar or bmin.x > node.max.x + collar) continue;
            if (bmax.y < node.min.y - collar or bmin.y > node.max.y + collar) continue;
            if (bmax.z < node.min.z - collar or bmin.z > node.max.z + collar) continue;

            if (node.count > 0) {
                for (self.tris[node.left_or_start .. node.left_or_start + node.count]) |tr| {
                    if (bmax.x < tr.min.x - collar or bmin.x > tr.max.x + collar) continue;
                    if (bmax.y < tr.min.y - collar or bmin.y > tr.max.y + collar) continue;
                    if (bmax.z < tr.min.z - collar or bmin.z > tr.max.z + collar) continue;
                    return true;
                }
            } else if (sp + 2 <= stack.len) {
                stack[sp] = node.left_or_start;
                stack[sp + 1] = node.left_or_start + 1;
                sp += 2;
            }
        }
        return false;
    }
};

pub const BRepSolid = struct {
    solid_id: u32,
    feature_hash: u64 = 0,
    vertices: std.ArrayList(Vec3d) = .empty,
    normals: std.ArrayList(Vec3d) = .empty,
    indices: std.ArrayList(u32) = .empty,
    triangle_to_topo_id: std.ArrayList(TopoId) = .empty,
    triangle_curvatures: std.ArrayList(FaceCurvature) = .empty,
    genus: usize = 0,
    shells: usize = 1,
    is_exact_medial_shell: bool = false,
    exact_volume_override: ?f64 = null,
    bvh: ?*BrepBvh = null,
    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator, solid_id: u32) BRepSolid {
        return .{
            .solid_id = solid_id,
            .feature_hash = (@as(u64, solid_id) << 32) | 1,
            .allocator = allocator,
        };
    }

    pub fn invalidateBvh(self: *BRepSolid) void {
        if (self.bvh) |ptr| {
            ptr.deinit(self.allocator);
            self.allocator.destroy(ptr);
            self.bvh = null;
        }
    }

    pub fn getOrBuildBvh(self: *BRepSolid) ?*const BrepBvh {
        if (self.bvh) |ptr| return ptr;
        if (self.indices.items.len / 3 < 16) return null;
        const ptr = self.allocator.create(BrepBvh) catch return null;
        ptr.* = BrepBvh.build(self.allocator, self) catch {
            self.allocator.destroy(ptr);
            return null;
        };
        self.bvh = ptr;
        return ptr;
    }

    pub fn deinit(self: *BRepSolid) void {
        self.invalidateBvh();
        self.vertices.deinit(self.allocator);
        self.normals.deinit(self.allocator);
        self.indices.deinit(self.allocator);
        self.triangle_to_topo_id.deinit(self.allocator);
        self.triangle_curvatures.deinit(self.allocator);
    }

    pub fn clone(self: *const BRepSolid, allocator: std.mem.Allocator, new_id: u32) !BRepSolid {
        var copy = BRepSolid.init(allocator, new_id);
        copy.feature_hash = self.feature_hash;
        copy.genus = self.genus;
        copy.shells = self.shells;
        copy.is_exact_medial_shell = self.is_exact_medial_shell;
        copy.exact_volume_override = self.exact_volume_override;
        try copy.vertices.appendSlice(allocator, self.vertices.items);
        try copy.normals.appendSlice(allocator, self.normals.items);
        try copy.indices.appendSlice(allocator, self.indices.items);
        try copy.triangle_to_topo_id.appendSlice(allocator, self.triangle_to_topo_id.items);
        try copy.triangle_curvatures.appendSlice(allocator, self.triangle_curvatures.items);
        return copy;
    }

    pub fn addTriangle(
        self: *BRepSolid,
        idx0: u32,
        idx1: u32,
        idx2: u32,
        tid: TopoId,
        curv: FaceCurvature,
    ) !void {
        try self.indices.appendSlice(self.allocator, &[_]u32{ idx0, idx1, idx2 });
        try self.triangle_to_topo_id.append(self.allocator, tid);
        try self.triangle_curvatures.append(self.allocator, curv);
    }

    pub fn getCurvature(self: *const BRepSolid, tri_idx: usize) FaceCurvature {
        if (tri_idx < self.triangle_curvatures.items.len) {
            return self.triangle_curvatures.items[tri_idx];
        }
        return .{};
    }

    /// Computes exact enclosed volume via the discrete Divergence Theorem:
    /// V = | (1/6) * sum_t p0_t . (p1_t x p2_t) |
    pub fn computeEnclosedVolume(self: *const BRepSolid) f64 {
        if (self.exact_volume_override) |vol| return vol;
        const tri_count = self.indices.items.len / 3;
        var sum6: f64 = 0.0;
        for (0..tri_count) |t| {
            const idx0 = self.indices.items[t * 3];
            const idx1 = self.indices.items[t * 3 + 1];
            const idx2 = self.indices.items[t * 3 + 2];
            if (idx0 >= self.vertices.items.len or idx1 >= self.vertices.items.len or idx2 >= self.vertices.items.len) continue;
            const p0 = self.vertices.items[idx0];
            const p1 = self.vertices.items[idx1];
            const p2 = self.vertices.items[idx2];
            sum6 += p0.dot(p1.cross(p2));
        }
        return @abs(sum6) / 6.0;
    }

    /// Verifies 2-manifold edge incidence (every undirected edge shared by exactly 2 triangles) (§10.3)
    pub fn verifyTwoManifoldEdges(self: *const BRepSolid) bool {
        const tri_count = self.indices.items.len / 3;
        if (tri_count < 4) return false;

        var edge_counts = std.AutoHashMap(u64, u32).init(self.allocator);
        defer edge_counts.deinit();

        for (0..tri_count) |t| {
            const idx0 = self.indices.items[t * 3];
            const idx1 = self.indices.items[t * 3 + 1];
            const idx2 = self.indices.items[t * 3 + 2];

            const e1 = makeEdgeKey(idx0, idx1);
            const e2 = makeEdgeKey(idx1, idx2);
            const e3 = makeEdgeKey(idx2, idx0);

            edge_counts.put(e1, (edge_counts.get(e1) orelse 0) + 1) catch {};
            edge_counts.put(e2, (edge_counts.get(e2) orelse 0) + 1) catch {};
            edge_counts.put(e3, (edge_counts.get(e3) orelse 0) + 1) catch {};
        }

        var it = edge_counts.valueIterator();
        while (it.next()) |cnt| {
            if (cnt.* != 2) return false;
        }
        return true;
    }

    /// Verifies the Euler–Poincaré formula: V - E + F = 2(S - G)
    pub fn verifyEulerPoincare(self: *const BRepSolid) bool {
        const V = self.vertices.items.len;
        const tri_count = self.indices.items.len / 3;
        if (V < 4 or tri_count < 4) return false;

        var edge_set = std.AutoHashMap(u64, void).init(self.allocator);
        defer edge_set.deinit();

        for (0..tri_count) |t| {
            const idx0 = self.indices.items[t * 3];
            const idx1 = self.indices.items[t * 3 + 1];
            const idx2 = self.indices.items[t * 3 + 2];

            const e1 = makeEdgeKey(idx0, idx1);
            const e2 = makeEdgeKey(idx1, idx2);
            const e3 = makeEdgeKey(idx2, idx0);

            edge_set.put(e1, {}) catch {};
            edge_set.put(e2, {}) catch {};
            edge_set.put(e3, {}) catch {};
        }

        const E = edge_set.count();
        const F = tri_count;
        const S: usize = @max(1, self.shells);
        const G = self.genus;

        const lhs = @as(i64, @intCast(V)) - @as(i64, @intCast(E)) + @as(i64, @intCast(F));
        const rhs = 2 * (@as(i64, @intCast(S)) - @as(i64, @intCast(G)));

        return lhs == rhs;
    }
};

pub fn makeEdgeKey(v0: u32, v1: u32) u64 {
    const min_v = @min(v0, v1);
    const max_v = @max(v0, v1);
    return (@as(u64, min_v) << 32) | @as(u64, max_v);
}

// ============================================================================
// Sampled 2D Wire Profile Loop (Outer or Hole) for Sweeps (§6.3, §7.1)
// ============================================================================

pub const ProfileEdgeSample2D = struct {
    u: f64,
    v: f64,
    curve_hash: u64,
    curvature_2d: f64 = 0.0,
};

pub const ProfileLoop2D = struct {
    wire_id: []const u8,
    is_hole: bool,
    points: []const ProfileEdgeSample2D, // ordered counter-clockwise for outer, clockwise or CCW for hole
};

pub const TrajectoryStep = struct {
    v: f64,
    translation: Vec3d,
    axis: Vec3d = Vec3d.init(0.0, 0.0, 1.0),
    angle_rad: f64 = 0.0,
    /// When true, `frame_e1`, `frame_e2`, `frame_e3` define an explicit right-handed
    /// orthonormal basis at this station (used by path-curve RMF / axis-locked / fixed sweeps).
    use_explicit_frame: bool = false,
    frame_e1: Vec3d = Vec3d.init(1.0, 0.0, 0.0),
    frame_e2: Vec3d = Vec3d.init(0.0, 1.0, 0.0),
    frame_e3: Vec3d = Vec3d.init(0.0, 0.0, 1.0),
    /// Optional anisotropic scale applied to the profile in its local body frame (default 1,1,1).
    scale: Vec3d = Vec3d.init(1.0, 1.0, 1.0),
    /// Optional exact analytical body-frame angular velocity Omega(v) = (R^T R')^v and
    /// linear velocity V(v) = R^T d'(v) evaluated via dual numbers.
    omega_body: ?Vec3d = null,
    vel_body: ?Vec3d = null,
};

pub const PathFrameMode = enum {
    rmf,
    axis_locked,
    fixed,
};

pub const SectionContinuity = enum {
    G0,
    G1,
    G2,
};

pub const MorphSection = struct {
    v_param: f64,
    frame_p0: Vec3d,
    frame_e1: Vec3d,
    frame_e2: Vec3d,
    outer: ProfileLoop2D,
    holes: []const ProfileLoop2D = &[_]ProfileLoop2D{},
};

pub const PathSample3D = struct {
    v: f64,
    point: Vec3d,
    tangent: Vec3d,
    twist_rad: f64 = 0.0,
    scale: Vec3d = Vec3d.init(1.0, 1.0, 1.0),
};

/// 3x3 column-major rotation matrix R = [c0, c1, c2] in SO(3)
pub const Mat3d = struct {
    c0: Vec3d,
    c1: Vec3d,
    c2: Vec3d,

    pub fn identity() Mat3d {
        return .{
            .c0 = Vec3d.init(1.0, 0.0, 0.0),
            .c1 = Vec3d.init(0.0, 1.0, 0.0),
            .c2 = Vec3d.init(0.0, 0.0, 1.0),
        };
    }

    pub fn fromAxisAngle(axis: Vec3d, angle_rad: f64) Mat3d {
        if (@abs(angle_rad) < 1e-15 or axis.length() < 1e-15) return identity();
        return .{
            .c0 = rotateRodrigues(Vec3d.init(1.0, 0.0, 0.0), axis, angle_rad),
            .c1 = rotateRodrigues(Vec3d.init(0.0, 1.0, 0.0), axis, angle_rad),
            .c2 = rotateRodrigues(Vec3d.init(0.0, 0.0, 1.0), axis, angle_rad),
        };
    }

    pub fn mulVec(self: Mat3d, v: Vec3d) Vec3d {
        return self.c0.scale(v.x).add(self.c1.scale(v.y)).add(self.c2.scale(v.z));
    }

    pub fn transposeMulVec(self: Mat3d, v: Vec3d) Vec3d {
        return Vec3d.init(self.c0.dot(v), self.c1.dot(v), self.c2.dot(v));
    }

    pub fn transposeMul(self: Mat3d, other: Mat3d) Mat3d {
        return .{
            .c0 = self.transposeMulVec(other.c0),
            .c1 = self.transposeMulVec(other.c1),
            .c2 = self.transposeMulVec(other.c2),
        };
    }

    /// Exact matrix logarithm log_{SO(3)}(R) returning the rotation vector phi * axis_hat in so(3).
    pub fn logSO3(self: Mat3d) Vec3d {
        const trace = self.c0.x + self.c1.y + self.c2.z;
        const cos_phi = std.math.clamp(0.5 * (trace - 1.0), -1.0, 1.0);
        const phi = std.math.acos(cos_phi);
        // Skew part: (R - R^T)^v = (R_21 - R_12, R_02 - R_20, R_10 - R_01)
        const wx = self.c1.z - self.c2.y;
        const wy = self.c2.x - self.c0.z;
        const wz = self.c0.y - self.c1.x;
        const w = Vec3d.init(wx, wy, wz);
        if (phi < 1e-6) {
            return w.scale(0.5 * (1.0 + (phi * phi) / 6.0));
        }
        const sin_phi = @sin(phi);
        if (@abs(sin_phi) < 1e-10) {
            // Near pi: extract axis from largest diagonal entry of (R + I)
            const dx = @max(0.0, 0.5 * (self.c0.x + 1.0));
            const dy = @max(0.0, 0.5 * (self.c1.y + 1.0));
            const dz = @max(0.0, 0.5 * (self.c2.z + 1.0));
            var ax = Vec3d.init(@sqrt(dx), @sqrt(dy), @sqrt(dz));
            if (self.c0.y + self.c1.x < 0.0) ax.y = -ax.y;
            if (self.c0.z + self.c2.x < 0.0) ax.z = -ax.z;
            const alen = ax.length();
            return if (alen > 1e-12) ax.scale(phi / alen) else Vec3d.zero();
        }
        return w.scale(phi / (2.0 * sin_phi));
    }
};

/// Rodrigues / Lie algebra exponential map rotation R(v) = exp(theta * [omega]_x)
pub fn rotateRodrigues(pt: Vec3d, axis: Vec3d, angle_rad: f64) Vec3d {
    if (@abs(angle_rad) < 1e-15) return pt;
    const alen = axis.length();
    if (alen < 1e-15) return pt;
    const k = axis.scale(1.0 / alen);
    const cos_a = @cos(angle_rad);
    const sin_a = @sin(angle_rad);
    const k_cross_p = k.cross(pt);
    const k_dot_p = k.dot(pt);
    return pt.scale(cos_a).add(k_cross_p.scale(sin_a)).add(k.scale(k_dot_p * (1.0 - cos_a)));
}

pub fn evalTrajectoryPoint(
    local_u: f64,
    local_v: f64,
    frame_p0: Vec3d,
    frame_e1: Vec3d,
    frame_e2: Vec3d,
    step: TrajectoryStep,
) Vec3d {
    if (step.use_explicit_frame) {
        return step.translation
            .add(step.frame_e1.scale(local_u * step.scale.x))
            .add(step.frame_e2.scale(local_v * step.scale.y));
    }
    const c_u = frame_p0
        .add(frame_e1.scale(local_u * step.scale.x))
        .add(frame_e2.scale(local_v * step.scale.y));
    const scaled = if (step.scale.z != 1.0)
        Vec3d.init(c_u.x, c_u.y, c_u.z * step.scale.z)
    else
        c_u;
    const rotated = rotateRodrigues(scaled, step.axis, step.angle_rad);
    return rotated.add(step.translation);
}

/// Builds orthonormal TrajectoryStep frames along a 3D path curve using
/// RMF (Bishop double-reflection), axis-locked, or fixed frame transport.
pub fn buildPathTrajectorySteps(
    allocator: std.mem.Allocator,
    samples: []const PathSample3D,
    mode: PathFrameMode,
    up_hint: Vec3d,
    chart_e1: Vec3d,
    chart_e2: Vec3d,
) ![]TrajectoryStep {
    if (samples.len < 2) return error.SweepSelfIntersect;
    const K = samples.len;
    const steps = try allocator.alloc(TrajectoryStep, K);
    errdefer allocator.free(steps);

    const up_unit = if (up_hint.length() > 1e-12) up_hint.normalize() else Vec3d.init(0.0, 0.0, 1.0);
    const p_start = samples[0].point;

    if (mode == .fixed) {
        const e1_u = chart_e1.normalize();
        const e2_u = chart_e2.normalize();
        const e3_u = e1_u.cross(e2_u).normalize();
        for (samples, 0..) |smp, k| {
            steps[k] = .{
                .v = smp.v,
                .translation = smp.point.sub(p_start),
                .axis = e3_u,
                .angle_rad = smp.twist_rad,
                .use_explicit_frame = false,
                .scale = smp.scale,
            };
        }
        return steps;
    }

    // Compute unit tangents along the path
    var tangents = try allocator.alloc(Vec3d, K);
    defer allocator.free(tangents);
    for (samples, 0..) |smp, k| {
        const tlen = smp.tangent.length();
        if (tlen > 1e-12) {
            tangents[k] = smp.tangent.scale(1.0 / tlen);
        } else if (k + 1 < K) {
            const d = samples[k + 1].point.sub(smp.point);
            tangents[k] = if (d.length() > 1e-12) d.normalize() else Vec3d.init(0.0, 0.0, 1.0);
        } else {
            const d = smp.point.sub(samples[k - 1].point);
            tangents[k] = if (d.length() > 1e-12) d.normalize() else tangents[k - 1];
        }
    }

    // Initialize frame at k = 0
    const t0 = tangents[0];
    var e1_prev: Vec3d = undefined;
    var e2_prev: Vec3d = undefined;

    if (mode == .axis_locked) {
        const proj_up = up_unit.sub(t0.scale(up_unit.dot(t0)));
        if (proj_up.length() > 1e-7) {
            e2_prev = proj_up.normalize();
            e1_prev = e2_prev.cross(t0).normalize();
        } else {
            const arb = if (@abs(t0.z) < 0.9) Vec3d.init(0.0, 0.0, 1.0) else Vec3d.init(1.0, 0.0, 0.0);
            e1_prev = arb.cross(t0).normalize();
            e2_prev = t0.cross(e1_prev).normalize();
        }
    } else {
        // RMF initial frame: project chart_e1 onto normal plane orthogonal to t0
        const proj_e1 = chart_e1.sub(t0.scale(chart_e1.dot(t0)));
        if (proj_e1.length() > 1e-7) {
            e1_prev = proj_e1.normalize();
        } else {
            const arb = if (@abs(t0.z) < 0.9) Vec3d.init(0.0, 0.0, 1.0) else Vec3d.init(1.0, 0.0, 0.0);
            e1_prev = arb.cross(t0).normalize();
        }
        e2_prev = t0.cross(e1_prev).normalize();
    }

    for (0..K) |k| {
        const tk = tangents[k];
        var e1_k = e1_prev;
        var e2_k = e2_prev;

        if (k > 0) {
            if (mode == .axis_locked) {
                const proj_up = up_unit.sub(tk.scale(up_unit.dot(tk)));
                if (proj_up.length() > 1e-7) {
                    e2_k = proj_up.normalize();
                    e1_k = e2_k.cross(tk).normalize();
                } else {
                    // Tangent aligned with up axis: parallel-transport via double reflection
                    const v1 = samples[k].point.sub(samples[k - 1].point);
                    const c1 = v1.dot(v1);
                    if (c1 > 1e-14) {
                        const r_l = e1_prev.sub(v1.scale(2.0 * v1.dot(e1_prev) / c1));
                        const t_l = tangents[k - 1].sub(v1.scale(2.0 * v1.dot(tangents[k - 1]) / c1));
                        const v2 = tk.sub(t_l);
                        const c2 = v2.dot(v2);
                        e1_k = (if (c2 > 1e-14) r_l.sub(v2.scale(2.0 * v2.dot(r_l) / c2)) else r_l).normalize();
                        e2_k = tk.cross(e1_k).normalize();
                    }
                }
            } else {
                // Wang et al. (2008) Double Reflection Rotation-Minimizing Frame (Bishop Frame)
                const v1 = samples[k].point.sub(samples[k - 1].point);
                const c1 = v1.dot(v1);
                if (c1 > 1e-14) {
                    const r_l = e1_prev.sub(v1.scale(2.0 * v1.dot(e1_prev) / c1));
                    const t_l = tangents[k - 1].sub(v1.scale(2.0 * v1.dot(tangents[k - 1]) / c1));
                    const v2 = tk.sub(t_l);
                    const c2 = v2.dot(v2);
                    e1_k = (if (c2 > 1e-14) r_l.sub(v2.scale(2.0 * v2.dot(r_l) / c2)) else r_l).normalize();
                    e2_k = tk.cross(e1_k).normalize();
                }
            }
        }

        e1_prev = e1_k;
        e2_prev = e2_k;

        // Apply optional twist around tangent tk
        var final_e1 = e1_k;
        var final_e2 = e2_k;
        if (@abs(samples[k].twist_rad) > 1e-15) {
            final_e1 = rotateRodrigues(e1_k, tk, samples[k].twist_rad).normalize();
            final_e2 = tk.cross(final_e1).normalize();
        }

        steps[k] = .{
            .v = samples[k].v,
            .translation = samples[k].point,
            .use_explicit_frame = true,
            .frame_e1 = final_e1,
            .frame_e2 = final_e2,
            .frame_e3 = tk,
            .scale = samples[k].scale,
        };
    }

    return steps;
}

// ============================================================================
// 2D Constrained Ear-Clipping Triangulator with Hole Bridge Merging (§6.3, §7.1)
// ============================================================================

const PolyVert2D = struct {
    u: f64,
    v: f64,
    orig_idx: u32,
};

fn signedArea2D(pts: []const PolyVert2D) f64 {
    if (pts.len < 3) return 0.0;
    var area2: f64 = 0.0;
    for (0..pts.len) |i| {
        const p0 = pts[i];
        const p1 = pts[(i + 1) % pts.len];
        area2 += p0.u * p1.v - p1.u * p0.v;
    }
    return 0.5 * area2;
}

fn cross2D(ax: f64, ay: f64, bx: f64, by: f64, cx: f64, cy: f64) f64 {
    return (bx - ax) * (cy - ay) - (by - ay) * (cx - ax);
}

/// Normalized 2D triangle quality Q = 2*sqrt(3)*cross2D / (l0^2 + l1^2 + l2^2) in [0, 1] (1 = equilateral, 0 = needle/collinear).
fn triQuality2D(au: f64, av: f64, bu: f64, bv: f64, cu: f64, cv: f64) f64 {
    const cr = cross2D(au, av, bu, bv, cu, cv);
    if (cr <= 1e-14) return 0.0;
    const d0 = (bu - au) * (bu - au) + (bv - av) * (bv - av);
    const d1 = (cu - bu) * (cu - bu) + (cv - bv) * (cv - bv);
    const d2 = (au - cu) * (au - cu) + (av - cv) * (av - cv);
    const denom = d0 + d1 + d2;
    if (denom <= 1e-24) return 0.0;
    return (3.4641016151377544 * cr) / denom;
}

/// Normalized 3D triangle quality Q = 2*sqrt(3)*||(b-a)x(c-a)|| / (||b-a||^2 + ||c-b||^2 + ||a-c||^2) in [0, 1].
pub fn triQuality3D(a: Vec3d, b: Vec3d, c: Vec3d) f64 {
    const e0 = b.sub(a);
    const e1 = c.sub(b);
    const e2 = a.sub(c);
    const cr_len = e0.cross(c.sub(a)).length();
    const denom = e0.normSq() + e1.normSq() + e2.normSq();
    if (denom <= 1e-24) return 0.0;
    return (3.4641016151377544 * cr_len) / denom;
}

fn pointInTriangle2D(px: f64, py: f64, ax: f64, ay: f64, bx: f64, by: f64, cx: f64, cy: f64) bool {
    const c1 = cross2D(ax, ay, bx, by, px, py);
    const c2 = cross2D(bx, by, cx, cy, px, py);
    const c3 = cross2D(cx, cy, ax, ay, px, py);
    return (c1 >= -1e-11 and c2 >= -1e-11 and c3 >= -1e-11);
}

fn segmentsIntersectStrict2D(ax: f64, ay: f64, bx: f64, by: f64, cx: f64, cy: f64, dx: f64, dy: f64) bool {
    const d1 = cross2D(cx, cy, dx, dy, ax, ay);
    const d2 = cross2D(cx, cy, dx, dy, bx, by);
    const d3 = cross2D(ax, ay, bx, by, cx, cy);
    const d4 = cross2D(ax, ay, bx, by, dx, dy);
    if (((d1 > 1e-10 and d2 < -1e-10) or (d1 < -1e-10 and d2 > 1e-10)) and
        ((d3 > 1e-10 and d4 < -1e-10) or (d3 < -1e-10 and d4 > 1e-10)))
    {
        return true;
    }
    return false;
}

/// Triangulates an outer 2D polygon with 0 or more interior holes into CCW triangles of `orig_idx`
pub fn triangulatePolygonWithHoles2D(
    allocator: std.mem.Allocator,
    outer_pts: []const PolyVert2D,
    holes: []const []const PolyVert2D,
    out_tris: *std.ArrayList([3]u32),
) !void {
    var poly: std.ArrayList(PolyVert2D) = .empty;
    defer poly.deinit(allocator);

    try poly.appendSlice(allocator, outer_pts);
    // Ensure outer polygon is CCW (positive signed area)
    if (signedArea2D(poly.items) < 0.0) {
        std.mem.reverse(PolyVert2D, poly.items);
    }

    // Splice each hole into `poly` via rightmost-vertex visibility bridge (Eberly hole-merging)
    var hole_flags = try allocator.alloc(bool, holes.len);
    defer allocator.free(hole_flags);
    @memset(hole_flags, false);

    for (0..holes.len) |_| {
        // Pick unprocessed hole with maximum u coordinate
        var best_h: ?usize = null;
        var best_right_u: f64 = -1e30;
        var best_h_v_idx: usize = 0;

        for (holes, 0..) |h_slice, h_idx| {
            if (hole_flags[h_idx] or h_slice.len < 3) continue;
            for (h_slice, 0..) |hv, vi| {
                if (hv.u > best_right_u) {
                    best_right_u = hv.u;
                    best_h = h_idx;
                    best_h_v_idx = vi;
                }
            }
        }

        const h_idx = best_h orelse break;
        hole_flags[h_idx] = true;

        const h_loop = try allocator.dupe(PolyVert2D, holes[h_idx]);
        defer allocator.free(h_loop);

        // Ensure hole is CW (negative signed area)
        if (signedArea2D(h_loop) > 0.0) {
            std.mem.reverse(PolyVert2D, h_loop);
        }

        // Re-find rightmost vertex index in CW hole
        var rm_idx: usize = 0;
        for (h_loop, 0..) |hv, vi| {
            if (hv.u > h_loop[rm_idx].u) {
                rm_idx = vi;
            }
        }
        const M = h_loop[rm_idx];

        // Find mutually visible vertex on current outer polygon `poly` in the +u half-plane of M
        // (since M is the rightmost vertex of h_loop, any segment M->pv with pv.u >= M.u cannot cross h_loop).
        var best_outer_idx: usize = 0;
        var best_dist_sq: f64 = 1e30;
        var found_right: bool = false;
        for (0..2) |pass| {
            for (poly.items, 0..) |pv, pi| {
                const du = pv.u - M.u;
                if (pass == 0 and du < -1e-9) continue;
                const dv = pv.v - M.v;
                const dsq = du * du + dv * dv;
                if (dsq >= best_dist_sq) continue;
                var crosses = false;
                for (0..poly.items.len) |ei| {
                    const e_next = (ei + 1) % poly.items.len;
                    if (ei == pi or e_next == pi) continue;
                    const a = poly.items[ei];
                    const b = poly.items[e_next];
                    if (segmentsIntersectStrict2D(M.u, M.v, pv.u, pv.v, a.u, a.v, b.u, b.v)) {
                        crosses = true;
                        break;
                    }
                }
                if (!crosses) {
                    // Also ensure bridge does not cross any edge of h_loop itself
                    for (0..h_loop.len) |hi| {
                        const h_next = (hi + 1) % h_loop.len;
                        if (hi == rm_idx or h_next == rm_idx) continue;
                        const ha = h_loop[hi];
                        const hb = h_loop[h_next];
                        if (segmentsIntersectStrict2D(M.u, M.v, pv.u, pv.v, ha.u, ha.v, hb.u, hb.v)) {
                            crosses = true;
                            break;
                        }
                    }
                }
                if (!crosses) {
                    best_dist_sq = dsq;
                    best_outer_idx = pi;
                    found_right = true;
                }
            }
            if (found_right) break;
        }

        // Splice: poly[0..best_outer_idx] + M..h_loop..M + poly[best_outer_idx..]
        var merged: std.ArrayList(PolyVert2D) = .empty;
        for (0..best_outer_idx + 1) |k| {
            try merged.append(allocator, poly.items[k]);
        }
        for (0..h_loop.len) |k| {
            try merged.append(allocator, h_loop[(rm_idx + k) % h_loop.len]);
        }
        try merged.append(allocator, M);
        for (best_outer_idx..poly.items.len) |k| {
            try merged.append(allocator, poly.items[k]);
        }
        poly.deinit(allocator);
        poly = merged;
    }

    // Ear clipping on merged simple polygon `poly`
    var guard: usize = 0;
    const max_guard = poly.items.len * poly.items.len + 64;
    while (poly.items.len >= 3 and guard < max_guard) : (guard += 1) {
        const n = poly.items.len;
        if (n == 3) {
            const p0 = poly.items[0];
            const p1 = poly.items[1];
            const p2 = poly.items[2];
            if (p0.orig_idx != p1.orig_idx and p1.orig_idx != p2.orig_idx and p2.orig_idx != p0.orig_idx) {
                try out_tris.append(allocator, .{ p0.orig_idx, p1.orig_idx, p2.orig_idx });
            }
            break;
        }

        var ear_found = false;
        var best_ear_i: usize = 0;
        var best_ear_q: f64 = -1.0;

        // Pass 1: select strict convex ear with no interior vertices that maximizes triangle quality Q
        // (eliminates fan-needle slivers around holes and high-resolution NURBS profile boundaries)
        for (0..n) |i| {
            const prev = poly.items[(i + n - 1) % n];
            const curr = poly.items[i];
            const next = poly.items[(i + 1) % n];

            const cr = cross2D(prev.u, prev.v, curr.u, curr.v, next.u, next.v);
            if (cr <= 1e-11) continue;

            var contains_other = false;
            for (0..n) |j| {
                if (j == (i + n - 1) % n or j == i or j == (i + 1) % n) continue;
                const p = poly.items[j];
                if (p.orig_idx == prev.orig_idx or p.orig_idx == curr.orig_idx or p.orig_idx == next.orig_idx) continue;
                if (pointInTriangle2D(p.u, p.v, prev.u, prev.v, curr.u, curr.v, next.u, next.v)) {
                    contains_other = true;
                    break;
                }
            }

            if (!contains_other) {
                const q = triQuality2D(prev.u, prev.v, curr.u, curr.v, next.u, next.v);
                if (!ear_found or q > best_ear_q) {
                    ear_found = true;
                    best_ear_q = q;
                    best_ear_i = i;
                }
            }
        }

        if (ear_found) {
            const prev = poly.items[(best_ear_i + n - 1) % n];
            const curr = poly.items[best_ear_i];
            const next = poly.items[(best_ear_i + 1) % n];
            if (prev.orig_idx != curr.orig_idx and curr.orig_idx != next.orig_idx and next.orig_idx != prev.orig_idx) {
                try out_tris.append(allocator, .{ prev.orig_idx, curr.orig_idx, next.orig_idx });
            }
            _ = poly.orderedRemove(best_ear_i);
        } else {
            // Fallback: clip best convex (or least-reflex) vertex to guarantee termination on degenerate bridge slits
            var best_i: usize = 0;
            var best_cr: f64 = -1e30;
            for (0..n) |i| {
                const prev = poly.items[(i + n - 1) % n];
                const curr = poly.items[i];
                const next = poly.items[(i + 1) % n];
                const cr = cross2D(prev.u, prev.v, curr.u, curr.v, next.u, next.v);
                if (cr > best_cr) {
                    best_cr = cr;
                    best_i = i;
                }
            }
            const prev = poly.items[(best_i + n - 1) % n];
            const curr = poly.items[best_i];
            const next = poly.items[(best_i + 1) % n];
            if (prev.orig_idx != curr.orig_idx and curr.orig_idx != next.orig_idx and next.orig_idx != prev.orig_idx and best_cr > -1e-9) {
                try out_tris.append(allocator, .{ prev.orig_idx, curr.orig_idx, next.orig_idx });
            }
            _ = poly.orderedRemove(best_i);
        }
    }

    // Lawson / Max-Min-Quality interior diagonal edge-flipping on the planar cap triangulation:
    // Converts any remaining skinny bridge/ear diagonals into a high-quality Constrained Delaunay
    // triangulation while leaving all outer and hole boundary edges (incidence == 1) 100% untouched.
    const tri_start_idx: usize = 0;
    if (out_tris.items.len > tri_start_idx + 1) {
        var uv_map = std.AutoHashMap(u32, [2]f64).init(allocator);
        defer uv_map.deinit();
        for (outer_pts) |p| try uv_map.put(p.orig_idx, .{ p.u, p.v });
        for (holes) |h_slice| {
            for (h_slice) |p| try uv_map.put(p.orig_idx, .{ p.u, p.v });
        }

        const EdgeAdj = struct {
            t0: usize,
            e0: u8,
            t1: usize = std.math.maxInt(usize),
            e1: u8 = 0,
            count: u8 = 1,
        };
        var edge_adj = std.AutoHashMap(u64, EdgeAdj).init(allocator);
        defer edge_adj.deinit();

        for (0..8) |_| {
            edge_adj.clearRetainingCapacity();
            for (out_tris.items, 0..) |tri, ti| {
                for (0..3) |ei| {
                    const a = tri[ei];
                    const b = tri[(ei + 1) % 3];
                    const ek = makeEdgeKey(a, b);
                    if (edge_adj.getPtr(ek)) |adj| {
                        if (adj.count == 1) {
                            adj.t1 = ti;
                            adj.e1 = @intCast(ei);
                        }
                        adj.count +|= 1;
                    } else {
                        try edge_adj.put(ek, .{ .t0 = ti, .e0 = @intCast(ei) });
                    }
                }
            }

            var flipped_any = false;
            var tri_locked = try allocator.alloc(bool, out_tris.items.len);
            defer allocator.free(tri_locked);
            @memset(tri_locked, false);

            var it_e = edge_adj.iterator();
            while (it_e.next()) |entry| {
                const adj = entry.value_ptr.*;
                if (adj.count != 2) continue;
                if (tri_locked[adj.t0] or tri_locked[adj.t1]) continue;

                const t0 = out_tris.items[adj.t0];
                const t1 = out_tris.items[adj.t1];
                const u = t0[adj.e0];
                const v = t0[(adj.e0 + 1) % 3];
                const opp0 = t0[(adj.e0 + 2) % 3];

                // Verify opposite half-edge orientation (v -> u) in t1
                const nb_u = t1[adj.e1];
                const nb_v = t1[(adj.e1 + 1) % 3];
                if (nb_u != v or nb_v != u) continue;
                const opp1 = t1[(adj.e1 + 2) % 3];
                if (opp0 == opp1 or opp0 == u or opp0 == v or opp1 == u or opp1 == v) continue;

                // Link condition: do not flip if edge (opp0, opp1) already exists in cap
                const new_ek = makeEdgeKey(opp0, opp1);
                if (edge_adj.contains(new_ek)) continue;

                const pu = uv_map.get(u) orelse continue;
                const pv = uv_map.get(v) orelse continue;
                const pa = uv_map.get(opp0) orelse continue;
                const pb = uv_map.get(opp1) orelse continue;

                // New triangles after flipping (u, v) -> (opp0, opp1):
                // new_t0 = (opp0, opp1, v), new_t1 = (opp1, opp0, u)
                const cr_new0 = cross2D(pa[0], pa[1], pb[0], pb[1], pv[0], pv[1]);
                const cr_new1 = cross2D(pb[0], pb[1], pa[0], pa[1], pu[0], pu[1]);
                if (cr_new0 <= 1e-11 or cr_new1 <= 1e-11) continue; // quad not strictly convex

                const q_old = @min(
                    triQuality2D(pu[0], pu[1], pv[0], pv[1], pa[0], pa[1]),
                    triQuality2D(pv[0], pv[1], pu[0], pu[1], pb[0], pb[1]),
                );
                const q_new = @min(
                    triQuality2D(pa[0], pa[1], pb[0], pb[1], pv[0], pv[1]),
                    triQuality2D(pb[0], pb[1], pa[0], pa[1], pu[0], pu[1]),
                );

                if (q_new > q_old + 1e-4) {
                    out_tris.items[adj.t0] = .{ opp0, opp1, v };
                    out_tris.items[adj.t1] = .{ opp1, opp0, u };
                    tri_locked[adj.t0] = true;
                    tri_locked[adj.t1] = true;
                    // Reserve new_ek so no other flip in this sweep creates a duplicate edge
                    try edge_adj.put(new_ek, .{ .t0 = adj.t0, .e0 = 0, .t1 = adj.t1, .e1 = 0, .count = 2 });
                    flipped_any = true;
                }
            }
            if (!flipped_any) break;
        }
    }
}

// ============================================================================
// Unified SE(3)-Transported Bivariate Morphing Sweep / Loft Evaluator (§7.1–§7.2)
// S(u, v) = R(v) * M(v) * (sum_j N_j(v) C_j(u)) + d(v)
// ============================================================================

const IntervalVec3 = struct {
    x: autodiff.Interval,
    y: autodiff.Interval,
    z: autodiff.Interval,

    fn point(v: Vec3d) IntervalVec3 {
        return .{
            .x = autodiff.Interval.point(v.x),
            .y = autodiff.Interval.point(v.y),
            .z = autodiff.Interval.point(v.z),
        };
    }

    fn fromPair(a: Vec3d, b: Vec3d) IntervalVec3 {
        return .{
            .x = autodiff.Interval.init(a.x, b.x),
            .y = autodiff.Interval.init(a.y, b.y),
            .z = autodiff.Interval.init(a.z, b.z),
        };
    }

    fn fromQuad(a: Vec3d, b: Vec3d, c: Vec3d, d: Vec3d) IntervalVec3 {
        return .{
            .x = autodiff.Interval.init(@min(@min(a.x, b.x), @min(c.x, d.x)), @max(@max(a.x, b.x), @max(c.x, d.x))),
            .y = autodiff.Interval.init(@min(@min(a.y, b.y), @min(c.y, d.y)), @max(@max(a.y, b.y), @max(c.y, d.y))),
            .z = autodiff.Interval.init(@min(@min(a.z, b.z), @min(c.z, d.z)), @max(@max(a.z, b.z), @max(c.z, d.z))),
        };
    }

    fn add(a: IntervalVec3, b: IntervalVec3) IntervalVec3 {
        return .{ .x = a.x.add(b.x), .y = a.y.add(b.y), .z = a.z.add(b.z) };
    }

    fn cross(a: IntervalVec3, b: IntervalVec3) IntervalVec3 {
        return .{
            .x = a.y.mul(b.z).sub(a.z.mul(b.y)),
            .y = a.z.mul(b.x).sub(a.x.mul(b.z)),
            .z = a.x.mul(b.y).sub(a.y.mul(b.x)),
        };
    }

    fn normSq(a: IntervalVec3) autodiff.Interval {
        return a.x.sqr().add(a.y.sqr()).add(a.z.sqr());
    }
};

fn stepRotationMatrix(step: TrajectoryStep) Mat3d {
    if (step.use_explicit_frame) {
        return .{
            .c0 = step.frame_e1,
            .c1 = step.frame_e2,
            .c2 = step.frame_e3,
        };
    }
    return Mat3d.fromAxisAngle(step.axis, step.angle_rad);
}

fn resampleLoopPoints(
    allocator: std.mem.Allocator,
    src: []const ProfileEdgeSample2D,
    target_m: usize,
) ![]ProfileEdgeSample2D {
    const dst = try allocator.alloc(ProfileEdgeSample2D, target_m);
    if (src.len == target_m) {
        @memcpy(dst, src);
        return dst;
    }
    // Arc-length parameterization for smooth correspondence across dissimilar sections
    var cum = try allocator.alloc(f64, src.len + 1);
    defer allocator.free(cum);
    cum[0] = 0.0;
    for (0..src.len) |i| {
        const p0 = src[i];
        const p1 = src[(i + 1) % src.len];
        const seg = @sqrt((p1.u - p0.u) * (p1.u - p0.u) + (p1.v - p0.v) * (p1.v - p0.v));
        cum[i + 1] = cum[i] + seg;
    }
    const total_len = cum[src.len];
    if (total_len < 1e-12) {
        for (0..target_m) |j| {
            dst[j] = src[j % src.len];
        }
        return dst;
    }
    for (0..target_m) |j| {
        const s = (@as(f64, @floatFromInt(j)) / @as(f64, @floatFromInt(target_m))) * total_len;
        var seg_idx: usize = 0;
        while (seg_idx + 1 < src.len and cum[seg_idx + 1] <= s) : (seg_idx += 1) {}
        const seg_len = cum[seg_idx + 1] - cum[seg_idx];
        const alpha = if (seg_len > 1e-15) std.math.clamp((s - cum[seg_idx]) / seg_len, 0.0, 1.0) else 0.0;
        const p0 = src[seg_idx];
        const p1 = src[(seg_idx + 1) % src.len];
        dst[j] = .{
            .u = p0.u * (1.0 - alpha) + p1.u * alpha,
            .v = p0.v * (1.0 - alpha) + p1.v * alpha,
            .curve_hash = p0.curve_hash,
            .curvature_2d = p0.curvature_2d * (1.0 - alpha) + p1.curvature_2d * alpha,
        };
    }
    return dst;
}

/// Evaluates Fritsch-Carlson monotone cubic Hermite (G1), monotone quintic (G2),
/// or piecewise linear (G0) interpolation across explicit section breakpoints v_0 <= ... <= v_{K-1}.
fn evalSectionBlendScalar(
    vals: []const f64,
    v_knots: []const f64,
    v: f64,
    continuity: SectionContinuity,
) struct { val: f64, d1: f64, d2: f64 } {
    const n = vals.len;
    if (n == 1) return .{ .val = vals[0], .d1 = 0.0, .d2 = 0.0 };

    // Locate segment [seg, seg + 1] containing v
    var seg: usize = 0;
    while (seg + 2 < n and v > v_knots[seg + 1]) : (seg += 1) {}

    const v0 = v_knots[seg];
    const v1 = v_knots[seg + 1];
    const h = v1 - v0;
    if (h < 1e-15) return .{ .val = vals[seg], .d1 = 0.0, .d2 = 0.0 };
    const t = std.math.clamp((v - v0) / h, 0.0, 1.0);
    const y0 = vals[seg];
    const y1 = vals[seg + 1];
    const dy = y1 - y0;

    if (continuity == .G0) {
        return .{ .val = y0 + dy * t, .d1 = dy / h, .d2 = 0.0 };
    }

    // Compute monotone Fritsch-Carlson endpoint slopes m0, m1
    const slopeAt = struct {
        fn get(ys: []const f64, vs: []const f64, idx: usize) f64 {
            const len = ys.len;
            if (idx == 0) {
                const h0 = vs[1] - vs[0];
                return if (h0 > 1e-15) (ys[1] - ys[0]) / h0 else 0.0;
            }
            if (idx + 1 == len) {
                const hl = vs[len - 1] - vs[len - 2];
                return if (hl > 1e-15) (ys[len - 1] - ys[len - 2]) / hl else 0.0;
            }
            const h_prev = vs[idx] - vs[idx - 1];
            const h_next = vs[idx + 1] - vs[idx];
            const d_prev = if (h_prev > 1e-15) (ys[idx] - ys[idx - 1]) / h_prev else 0.0;
            const d_next = if (h_next > 1e-15) (ys[idx + 1] - ys[idx]) / h_next else 0.0;
            // Flat plateau or local extremum -> zero slope prevents overshoot/ringing
            if (d_prev * d_next <= 1e-18) return 0.0;
            // Weighted harmonic mean (Fritsch-Butland)
            const w1 = 2.0 * h_next + h_prev;
            const w2 = h_next + 2.0 * h_prev;
            return (w1 + w2) / (w1 / d_prev + w2 / d_next);
        }
    }.get;

    if (continuity == .G2) {
        // Quintic smoothstep C2 blend (zero 1st and 2nd derivatives at endpoints -> C2 plateau transitions)
        const t2 = t * t;
        const t3 = t2 * t;
        const s = t3 * (10.0 + t * (-15.0 + 6.0 * t));
        const ds_dt = 30.0 * t2 * (1.0 - t) * (1.0 - t);
        const d2s_dt2 = 60.0 * t * (1.0 - t) * (1.0 - 2.0 * t);
        return .{
            .val = y0 + dy * s,
            .d1 = dy * ds_dt / h,
            .d2 = dy * d2s_dt2 / (h * h),
        };
    }

    // G1: Monotone Cubic Hermite
    const m0 = slopeAt(vals, v_knots, seg);
    const m1 = slopeAt(vals, v_knots, seg + 1);
    const t2 = t * t;
    const t3 = t2 * t;
    const h00 = 2.0 * t3 - 3.0 * t2 + 1.0;
    const h10 = t3 - 2.0 * t2 + t;
    const h01 = -2.0 * t3 + 3.0 * t2;
    const h11 = t3 - t2;

    const dh00 = 6.0 * t2 - 6.0 * t;
    const dh10 = 3.0 * t2 - 4.0 * t + 1.0;
    const dh01 = -6.0 * t2 + 6.0 * t;
    const dh11 = 3.0 * t2 - 2.0 * t;

    const d2h00 = 12.0 * t - 6.0;
    const d2h10 = 6.0 * t - 4.0;
    const d2h01 = -12.0 * t + 6.0;
    const d2h11 = 6.0 * t - 2.0;

    return .{
        .val = h00 * y0 + h10 * h * m0 + h01 * y1 + h11 * h * m1,
        .d1 = (dh00 * y0 + dh10 * h * m0 + dh01 * y1 + dh11 * h * m1) / h,
        .d2 = (d2h00 * y0 + d2h10 * h * m0 + d2h01 * y1 + d2h11 * h * m1) / (h * h),
    };
}

/// Unified SE(3)-transported bivariate morphing sweep / loft engine.
/// Evaluates S(u, v) = R(v) * M(v) * C(u, v) + d(v) for K_sec >= 1 sections along K_traj >= 2 stations.
/// Validates local regularity in the co-moving body frame (eliminating sin/cos interval wrapping),
/// checks cross-section normal velocity sign consistency (catching tight bends and axis crossings),
/// and enforces global axial pitch clearance for periodic multi-turn rotations (|Delta theta| > 2*pi).
pub fn sweepMorphingSE3(
    allocator: std.mem.Allocator,
    feature_hash: u64,
    sweep_branch_hash: u64,
    sections: []const MorphSection,
    traj_steps: []const TrajectoryStep,
    continuity: SectionContinuity,
    use_bspline_basis: bool,
    bspline_degree_v: u32,
    cap_ends: bool,
) !u64 {
    last_brep_status = 0;
    last_helical_info = .{};
    if (sections.len == 0 or traj_steps.len < 2) {
        last_brep_status = ERR_SWEEP_SELF_INTERSECT;
        return error.SweepSelfIntersect;
    }

    const K_sec = sections.len;
    const K = traj_steps.len;
    const num_holes = sections[0].holes.len;

    // Validate minimum loop size across sections
    for (sections) |sec| {
        if (sec.outer.points.len < 3) {
            last_brep_status = ERR_SWEEP_SELF_INTERSECT;
            return error.SweepSelfIntersect;
        }
    }

    // Harmonize outer loop vertex count M across all K_sec sections
    var M_outer: usize = sections[0].outer.points.len;
    var need_resample_outer = false;
    for (1..K_sec) |s_idx| {
        if (sections[s_idx].outer.points.len != M_outer) {
            need_resample_outer = true;
            if (sections[s_idx].outer.points.len > M_outer) M_outer = sections[s_idx].outer.points.len;
        }
    }
    if (need_resample_outer and M_outer < 64) M_outer = 64;

    // Harmonize hole loop counts (only keep holes present across all sections)
    var common_holes: usize = num_holes;
    for (1..K_sec) |s_idx| {
        if (sections[s_idx].holes.len < common_holes) common_holes = sections[s_idx].holes.len;
    }

    const total_loops = 1 + common_holes;
    var loop_M = try allocator.alloc(usize, total_loops);
    defer allocator.free(loop_M);
    loop_M[0] = M_outer;
    for (0..common_holes) |h_idx| {
        var mh: usize = sections[0].holes[h_idx].points.len;
        var resamp = false;
        for (1..K_sec) |s_idx| {
            const l = sections[s_idx].holes[h_idx].points.len;
            if (l != mh) {
                resamp = true;
                if (l > mh) mh = l;
            }
        }
        if (resamp and mh < 32) mh = 32;
        loop_M[1 + h_idx] = mh;
    }

    // Allocate resampled 2D loops: [total_loops][K_sec][]ProfileEdgeSample2D
    var resampled = try allocator.alloc([]ProfileEdgeSample2D, total_loops * K_sec);
    var resampled_init: usize = 0;
    defer {
        for (0..resampled_init) |idx| allocator.free(resampled[idx]);
        allocator.free(resampled);
    }

    for (0..total_loops) |l_idx| {
        const m_target = loop_M[l_idx];
        for (0..K_sec) |s_idx| {
            const raw_pts = if (l_idx == 0) sections[s_idx].outer.points else sections[s_idx].holes[l_idx - 1].points;
            resampled[l_idx * K_sec + s_idx] = try resampleLoopPoints(allocator, raw_pts, m_target);
            resampled_init += 1;
        }
    }

    // Prepare section breakpoints v_knots (and clamped B-spline knot vector when use_bspline_basis == true)
    var sec_v = try allocator.alloc(f64, K_sec);
    defer allocator.free(sec_v);
    for (0..K_sec) |s_idx| {
        sec_v[s_idx] = sections[s_idx].v_param;
    }

    const p_v: u32 = if (K_sec <= 1)
        0
    else if (use_bspline_basis)
        @min(@max(bspline_degree_v, 1), @as(u32, @intCast(K_sec - 1)))
    else switch (continuity) {
        .G0 => 1,
        .G1 => @min(@as(u32, 2), @as(u32, @intCast(K_sec - 1))),
        .G2 => @min(@as(u32, 3), @as(u32, @intCast(K_sec - 1))),
    };

    var bspline_knots: []f64 = &[_]f64{};
    if (use_bspline_basis and K_sec >= 2) {
        const knot_count = K_sec + @as(usize, p_v) + 1;
        bspline_knots = try allocator.alloc(f64, knot_count);
        for (0..@as(usize, p_v) + 1) |i| {
            bspline_knots[i] = 0.0;
            bspline_knots[knot_count - 1 - i] = 1.0;
        }
        const interior_spans = K_sec - @as(usize, p_v);
        if (interior_spans > 1) {
            for (1..interior_spans) |j| {
                bspline_knots[@as(usize, p_v) + j] = @as(f64, @floatFromInt(j)) / @as(f64, @floatFromInt(interior_spans));
            }
        }
    }
    defer if (bspline_knots.len > 0) allocator.free(bspline_knots);

    const solid_id = next_solid_id;
    next_solid_id += 1;

    var solid = BRepSolid.init(allocator, solid_id);
    errdefer solid.deinit();
    solid.feature_hash = feature_hash;
    solid.genus = common_holes;

    // Precompute rotation matrices R_k for all K stations
    var R_mats = try allocator.alloc(Mat3d, K);
    defer allocator.free(R_mats);
    for (0..K) |k| {
        R_mats[k] = stepRotationMatrix(traj_steps[k]);
    }

    // Track per-loop vertex offsets & body-frame positions/derivatives
    var loop_offsets = try allocator.alloc(u32, total_loops * K);
    defer allocator.free(loop_offsets);

    // Scratch buffers for section scalar blending
    var tmp_u = try allocator.alloc(f64, K_sec);
    defer allocator.free(tmp_u);
    var tmp_v = try allocator.alloc(f64, K_sec);
    defer allocator.free(tmp_v);
    var tmp_cx = try allocator.alloc(f64, K_sec);
    defer allocator.free(tmp_cx);
    var tmp_cy = try allocator.alloc(f64, K_sec);
    defer allocator.free(tmp_cy);
    var tmp_cz = try allocator.alloc(f64, K_sec);
    defer allocator.free(tmp_cz);

    var total_loop_verts_per_station: usize = 0;
    for (0..total_loops) |l_idx| total_loop_verts_per_station += loop_M[l_idx];

    var has_varying_scale = false;
    for (1..K) |k| {
        if (@abs(traj_steps[k].scale.x - traj_steps[0].scale.x) > 1e-12 or
            @abs(traj_steps[k].scale.y - traj_steps[0].scale.y) > 1e-12 or
            @abs(traj_steps[k].scale.z - traj_steps[0].scale.z) > 1e-12)
        {
            has_varying_scale = true;
            break;
        }
    }
    const is_rigid_section = (K_sec == 1 and !has_varying_scale);
    const body_k_stride: usize = if (is_rigid_section) 1 else K;

    var body_pos = try allocator.alloc(Vec3d, total_loop_verts_per_station * body_k_stride);
    defer allocator.free(body_pos);
    var body_dv: []Vec3d = &[_]Vec3d{};
    var body_d2v: []Vec3d = &[_]Vec3d{};
    if (!is_rigid_section) {
        body_dv = try allocator.alloc(Vec3d, total_loop_verts_per_station * K);
        errdefer allocator.free(body_dv);
        body_d2v = try allocator.alloc(Vec3d, total_loop_verts_per_station * K);
    }
    defer {
        if (body_dv.len > 0) allocator.free(body_dv);
        if (body_d2v.len > 0) allocator.free(body_d2v);
    }

    var loop_v_base = try allocator.alloc(usize, total_loops);
    defer allocator.free(loop_v_base);
    {
        var acc: usize = 0;
        for (0..total_loops) |l_idx| {
            loop_v_base[l_idx] = acc;
            acc += loop_M[l_idx];
        }
    }

    // Pre-size solid buffers precisely to avoid 2x ArrayList growth overhead in WASM linear memory
    const expected_verts = total_loop_verts_per_station * K;
    const expected_tris = total_loop_verts_per_station * (K - 1) * 2 + (if (cap_ends) 2 * total_loop_verts_per_station else 0);
    try solid.vertices.ensureTotalCapacityPrecise(allocator, expected_verts);
    try solid.normals.ensureTotalCapacityPrecise(allocator, expected_verts);
    try solid.indices.ensureTotalCapacityPrecise(allocator, expected_tris * 3);
    try solid.triangle_to_topo_id.ensureTotalCapacityPrecise(allocator, expected_tris);
    try solid.triangle_curvatures.ensureTotalCapacityPrecise(allocator, expected_tris);

    const base_chart_normal = sections[0].frame_e1.cross(sections[0].frame_e2).normalize();

    // 1. Evaluate body-frame C(u_i, v_k), C_v(u_i, v_k), C_vv(u_i, v_k) and world-frame S(u_i, v_k)
    for (0..K) |k| {
        const step = traj_steps[k];
        const v_param = step.v;
        const R_k = R_mats[k];

        var b_span: usize = 0;
        var N0: [16]f64 = undefined;
        var N1: [16]f64 = undefined;
        var N2: [16]f64 = undefined;
        if (use_bspline_basis and K_sec >= 2) {
            b_span = nurbs.findSpan(@intCast(K_sec - 1), p_v, v_param, bspline_knots);
            nurbs.evalBasisAndDerivs(b_span, v_param, p_v, bspline_knots, N0[0 .. p_v + 1], N1[0 .. p_v + 1], N2[0 .. p_v + 1]);
        }

        const station_nrm = if (step.use_explicit_frame)
            step.frame_e3
        else
            R_k.mulVec(base_chart_normal).normalize();

        for (0..total_loops) |l_idx| {
            const M = loop_M[l_idx];
            loop_offsets[l_idx * K + k] = @intCast(solid.vertices.items.len);

            for (0..M) |i| {
                var c_body: Vec3d = undefined;
                var c_dv: Vec3d = Vec3d.zero();
                var c_d2v: Vec3d = Vec3d.zero();

                if (is_rigid_section and k > 0) {
                    c_body = body_pos[loop_v_base[l_idx] + i];
                } else if (step.use_explicit_frame) {
                    // Explicit moving frame: blend local (u, v) coordinates across sections
                    if (K_sec == 1) {
                        const pt = resampled[l_idx * K_sec + 0][i];
                        c_body = Vec3d.init(pt.u * step.scale.x, pt.v * step.scale.y, 0.0);
                    } else if (use_bspline_basis) {
                        var u_acc: f64 = 0.0;
                        var v_acc: f64 = 0.0;
                        var du_acc: f64 = 0.0;
                        var dv_acc: f64 = 0.0;
                        var d2u_acc: f64 = 0.0;
                        var d2v_acc: f64 = 0.0;
                        for (0..@as(usize, p_v) + 1) |b| {
                            const s_i = (b_span - @as(usize, p_v)) + b;
                            const pt = resampled[l_idx * K_sec + s_i][i];
                            u_acc += pt.u * N0[b];
                            v_acc += pt.v * N0[b];
                            du_acc += pt.u * N1[b];
                            dv_acc += pt.v * N1[b];
                            d2u_acc += pt.u * N2[b];
                            d2v_acc += pt.v * N2[b];
                        }
                        c_body = Vec3d.init(u_acc * step.scale.x, v_acc * step.scale.y, 0.0);
                        c_dv = Vec3d.init(du_acc * step.scale.x, dv_acc * step.scale.y, 0.0);
                        c_d2v = Vec3d.init(d2u_acc * step.scale.x, d2v_acc * step.scale.y, 0.0);
                    } else {
                        for (0..K_sec) |s_i| {
                            const pt = resampled[l_idx * K_sec + s_i][i];
                            tmp_u[s_i] = pt.u;
                            tmp_v[s_i] = pt.v;
                        }
                        const bu = evalSectionBlendScalar(tmp_u, sec_v, v_param, continuity);
                        const bv = evalSectionBlendScalar(tmp_v, sec_v, v_param, continuity);
                        c_body = Vec3d.init(bu.val * step.scale.x, bv.val * step.scale.y, 0.0);
                        c_dv = Vec3d.init(bu.d1 * step.scale.x, bv.d1 * step.scale.y, 0.0);
                        c_d2v = Vec3d.init(bu.d2 * step.scale.x, bv.d2 * step.scale.y, 0.0);
                    }
                } else {
                    // Chart-embedded 3D body-frame coordinates C_j(u) = p0_j + (sx*u)*e1_j + (sy*v)*e2_j
                    if (K_sec == 1) {
                        const sec0 = sections[0];
                        const pt = resampled[l_idx * K_sec + 0][i];
                        var c_raw = sec0.frame_p0
                            .add(sec0.frame_e1.scale(pt.u * step.scale.x))
                            .add(sec0.frame_e2.scale(pt.v * step.scale.y));
                        if (step.scale.z != 1.0) c_raw.z *= step.scale.z;
                        c_body = c_raw;
                    } else if (use_bspline_basis) {
                        var pt_acc = Vec3d.zero();
                        var d1_acc = Vec3d.zero();
                        var d2_acc = Vec3d.zero();
                        for (0..@as(usize, p_v) + 1) |b| {
                            const s_i = (b_span - @as(usize, p_v)) + b;
                            const sec = sections[s_i];
                            const pt = resampled[l_idx * K_sec + s_i][i];
                            var cp = sec.frame_p0
                                .add(sec.frame_e1.scale(pt.u * step.scale.x))
                                .add(sec.frame_e2.scale(pt.v * step.scale.y));
                            if (step.scale.z != 1.0) cp.z *= step.scale.z;
                            pt_acc = pt_acc.add(cp.scale(N0[b]));
                            d1_acc = d1_acc.add(cp.scale(N1[b]));
                            d2_acc = d2_acc.add(cp.scale(N2[b]));
                        }
                        c_body = pt_acc;
                        c_dv = d1_acc;
                        c_d2v = d2_acc;
                    } else {
                        for (0..K_sec) |s_i| {
                            const sec = sections[s_i];
                            const pt = resampled[l_idx * K_sec + s_i][i];
                            var cp = sec.frame_p0
                                .add(sec.frame_e1.scale(pt.u * step.scale.x))
                                .add(sec.frame_e2.scale(pt.v * step.scale.y));
                            if (step.scale.z != 1.0) cp.z *= step.scale.z;
                            tmp_cx[s_i] = cp.x;
                            tmp_cy[s_i] = cp.y;
                            tmp_cz[s_i] = cp.z;
                        }
                        const bx = evalSectionBlendScalar(tmp_cx, sec_v, v_param, continuity);
                        const by = evalSectionBlendScalar(tmp_cy, sec_v, v_param, continuity);
                        const bz = evalSectionBlendScalar(tmp_cz, sec_v, v_param, continuity);
                        c_body = Vec3d.init(bx.val, by.val, bz.val);
                        c_dv = Vec3d.init(bx.d1, by.d1, bz.d1);
                        c_d2v = Vec3d.init(bx.d2, by.d2, bz.d2);
                    }
                }

                if (is_rigid_section) {
                    if (k == 0) body_pos[loop_v_base[l_idx] + i] = c_body;
                } else {
                    const flat_idx = (loop_v_base[l_idx] + i) * K + k;
                    body_pos[flat_idx] = c_body;
                    body_dv[flat_idx] = c_dv;
                    body_d2v[flat_idx] = c_d2v;
                }

                const wp = R_k.mulVec(c_body).add(step.translation);
                try solid.vertices.append(allocator, wp);
                try solid.normals.append(allocator, station_nrm);
            }
        }
    }

    // Account for scale variation dM/dv in body_dv when scale varies across stations
    if (!is_rigid_section) {
        for (0..total_loops) |l_idx| {
            const M = loop_M[l_idx];
            for (0..K - 1) |k| {
                const dv = traj_steps[k + 1].v - traj_steps[k].v;
                if (dv < 1e-15) continue;
                const scale_changed =
                    @abs(traj_steps[k + 1].scale.x - traj_steps[k].scale.x) > 1e-12 or
                    @abs(traj_steps[k + 1].scale.y - traj_steps[k].scale.y) > 1e-12 or
                    @abs(traj_steps[k + 1].scale.z - traj_steps[k].scale.z) > 1e-12;
                if (!scale_changed) continue;
                for (0..M) |i| {
                    const idx0 = (loop_v_base[l_idx] + i) * K + k;
                    const idx1 = (loop_v_base[l_idx] + i) * K + (k + 1);
                    body_dv[idx0] = body_pos[idx1].sub(body_pos[idx0]).scale(1.0 / dv);
                }
            }
        }
    }

    const getBodyPos = struct {
        fn get(bp: []const Vec3d, base: usize, i: usize, k: usize, num_k: usize, rigid: bool) Vec3d {
            return if (rigid) bp[base + i] else bp[(base + i) * num_k + k];
        }
    }.get;
    const getBodyDv = struct {
        fn get(bdv: []const Vec3d, base: usize, i: usize, k: usize, num_k: usize, rigid: bool) Vec3d {
            return if (rigid) Vec3d.zero() else bdv[(base + i) * num_k + k];
        }
    }.get;

    // 2. Co-Moving Body-Frame Interval Self-Intersection Check + Global Axial Pitch-Clearance Check
    var total_rot_world = Vec3d.zero();
    var total_rot_scalar: f64 = 0.0;
    var span_omegas = try allocator.alloc(Vec3d, K - 1);
    defer allocator.free(span_omegas);
    var span_vels = try allocator.alloc(Vec3d, K - 1);
    defer allocator.free(span_vels);

    for (0..K - 1) |k| {
        const step0 = traj_steps[k];
        const step1 = traj_steps[k + 1];
        const dv = step1.v - step0.v;
        if (dv < 1e-15) {
            span_omegas[k] = Vec3d.zero();
            span_vels[k] = Vec3d.zero();
            continue;
        }

        const R0 = R_mats[k];
        const R1 = R_mats[k + 1];

        const omega_iv = if (step0.omega_body != null and step1.omega_body != null)
            IntervalVec3.fromPair(step0.omega_body.?, step1.omega_body.?)
        else blk: {
            const dR = R0.transposeMul(R1);
            const om = dR.logSO3().scale(1.0 / dv);
            break :blk IntervalVec3.point(om);
        };

        const vel_iv = if (step0.vel_body != null and step1.vel_body != null)
            IntervalVec3.fromPair(step0.vel_body.?, step1.vel_body.?)
        else blk: {
            const vd = R0.transposeMulVec(step1.translation.sub(step0.translation)).scale(1.0 / dv);
            break :blk IntervalVec3.point(vd);
        };

        const omega_mid = Vec3d.init(
            0.5 * (omega_iv.x.min + omega_iv.x.max),
            0.5 * (omega_iv.y.min + omega_iv.y.max),
            0.5 * (omega_iv.z.min + omega_iv.z.max),
        );
        const vel_mid = Vec3d.init(
            0.5 * (vel_iv.x.min + vel_iv.x.max),
            0.5 * (vel_iv.y.min + vel_iv.y.max),
            0.5 * (vel_iv.z.min + vel_iv.z.max),
        );
        span_omegas[k] = omega_mid;
        span_vels[k] = vel_mid;

        // Track cumulative world-frame rotation vector for global periodic turn-overlap check
        const d_theta_world = if (!step0.use_explicit_frame and step0.axis.length() > 1e-12)
            step0.axis.normalize().scale(step1.angle_rad - step0.angle_rad)
        else
            R0.mulVec(omega_mid).scale(dv);
        total_rot_world = total_rot_world.add(d_theta_world);
        total_rot_scalar += d_theta_world.length();

        // Cross-section normal in body frame
        const n_chart_body = if (step0.use_explicit_frame)
            Vec3d.init(0.0, 0.0, 1.0)
        else
            base_chart_normal;

        // (a) Check cross-section normal velocity sign consistency across the outer loop
        const M0 = loop_M[0];
        var wn_min: f64 = 1e30;
        var wn_max: f64 = -1e30;
        var w_speed_min: f64 = 1e30;
        var w_speed_max: f64 = 0.0;
        for (0..M0) |i| {
            const c0 = getBodyPos(body_pos, loop_v_base[0], i, k, K, is_rigid_section);
            const c1 = getBodyPos(body_pos, loop_v_base[0], i, k + 1, K, is_rigid_section);
            const cv0 = getBodyDv(body_dv, loop_v_base[0], i, k, K, is_rigid_section);
            const cv1 = getBodyDv(body_dv, loop_v_base[0], i, k + 1, K, is_rigid_section);
            const c_mid = c0.add(c1).scale(0.5);
            const cv_mid = cv0.add(cv1).scale(0.5);
            const w_vec = cv_mid.add(omega_mid.cross(c_mid)).add(vel_mid);
            const wn = n_chart_body.dot(w_vec);
            const wsp = w_vec.length();
            if (wn < wn_min) wn_min = wn;
            if (wn > wn_max) wn_max = wn;
            if (wsp < w_speed_min) w_speed_min = wsp;
            if (wsp > w_speed_max) w_speed_max = wsp;
        }
        if (wn_max > 1e-7 and wn_min < -1e-7) {
            last_brep_status = ERR_SWEEP_SELF_INTERSECT;
            return error.SweepSelfIntersect;
        }
        if (omega_mid.length() > 1e-7 and w_speed_max > 1e-5 and w_speed_min < 1e-9 and (wn_max > 1e-7 or wn_min < -1e-7)) {
            if (@abs(wn_min) < 1e-9 or @abs(wn_max) < 1e-9) {
                last_brep_status = ERR_SWEEP_SELF_INTERSECT;
                return error.SweepSelfIntersect;
            }
        }

        // (b) Check co-moving body-frame Jacobian interval || t_u x (C_v + Omega x C + V) || > 0
        for (0..total_loops) |l_idx| {
            const M = loop_M[l_idx];
            var active_edges: usize = 0;
            for (0..M) |i| {
                const next_i = (i + 1) % M;
                const c00 = getBodyPos(body_pos, loop_v_base[l_idx], i, k, K, is_rigid_section);
                const c10 = getBodyPos(body_pos, loop_v_base[l_idx], next_i, k, K, is_rigid_section);
                const c01 = getBodyPos(body_pos, loop_v_base[l_idx], i, k + 1, K, is_rigid_section);
                const c11 = getBodyPos(body_pos, loop_v_base[l_idx], next_i, k + 1, K, is_rigid_section);

                const du0 = c10.sub(c00);
                const du1 = c11.sub(c01);
                const len0 = du0.length();
                const len1 = du1.length();
                if (len0 < 1e-11 and len1 < 1e-11) continue;
                active_edges += 1;

                const t_u = if (len0 >= len1) du0.scale(1.0 / len0) else du1.scale(1.0 / len1);
                const t_u_iv = IntervalVec3.point(t_u);
                const c_iv = IntervalVec3.fromQuad(c00, c10, c01, c11);
                const cv00 = getBodyDv(body_dv, loop_v_base[l_idx], i, k, K, is_rigid_section);
                const cv10 = getBodyDv(body_dv, loop_v_base[l_idx], next_i, k, K, is_rigid_section);
                const cv01 = getBodyDv(body_dv, loop_v_base[l_idx], i, k + 1, K, is_rigid_section);
                const cv11 = getBodyDv(body_dv, loop_v_base[l_idx], next_i, k + 1, K, is_rigid_section);
                const cv_iv = IntervalVec3.fromQuad(cv00, cv10, cv01, cv11);

                const w_iv = cv_iv.add(omega_iv.cross(c_iv)).add(vel_iv);
                const n_iv = t_u_iv.cross(w_iv);
                const n_sq_iv = n_iv.normSq();

                const c_mid = c00.add(c10).add(c01).add(c11).scale(0.25);
                const cv_mid = cv00.add(cv10).add(cv01).add(cv11).scale(0.25);
                const w_mid = cv_mid.add(omega_mid.cross(c_mid)).add(vel_mid);
                const n_mid = t_u.cross(w_mid);

                if (n_sq_iv.max < 1e-18 or n_mid.length() < 1e-9) {
                    last_brep_status = ERR_SWEEP_SELF_INTERSECT;
                    return error.SweepSelfIntersect;
                }
            }
            if (active_edges == 0) {
                last_brep_status = ERR_SWEEP_SELF_INTERSECT;
                return error.SweepSelfIntersect;
            }
        }
    }

    // (c) Global turn-to-turn axial pitch clearance check for periodic multi-turn rotations (|Delta theta| > 2*pi)
    const net_rot_angle = total_rot_world.length();
    if (net_rot_angle > 2.0 * std.math.pi + 1e-5 and total_rot_scalar > 1e-9 and (net_rot_angle / total_rot_scalar) > 0.85) {
        const omega_hat = total_rot_world.scale(1.0 / net_rot_angle);

        var min_pitch: f64 = 1e30;
        var has_rotating_span = false;
        for (0..K - 1) |k| {
            const step0 = traj_steps[k];
            const step1 = traj_steps[k + 1];
            const dv = step1.v - step0.v;
            if (dv < 1e-15) continue;
            const d_theta_vec = if (!step0.use_explicit_frame and step0.axis.length() > 1e-12)
                step0.axis.normalize().scale(step1.angle_rad - step0.angle_rad)
            else
                R_mats[k].mulVec(span_omegas[k]).scale(dv);
            const d_theta_ax = @abs(d_theta_vec.dot(omega_hat));
            if (d_theta_ax < 1e-9) continue;
            const d_z_ax = @abs(step1.translation.sub(step0.translation).dot(omega_hat));
            const local_pitch = (2.0 * std.math.pi * d_z_ax) / d_theta_ax;
            if (local_pitch < min_pitch) min_pitch = local_pitch;
            has_rotating_span = true;
        }

        if (has_rotating_span) {
            var max_axial_extent: f64 = 0.0;
            var r_profile_max: f64 = 0.0;
            var r_helix_mean: f64 = 0.0;
            const M0 = loop_M[0];
            for (0..K) |k| {
                const R_k = R_mats[k];
                var z_lo: f64 = 1e30;
                var z_hi: f64 = -1e30;
                var c_rot = Vec3d.zero();
                for (0..M0) |i| {
                    const rot_c = R_k.mulVec(getBodyPos(body_pos, loop_v_base[0], i, k, K, is_rigid_section));
                    c_rot = c_rot.add(rot_c);
                    const z_proj = rot_c.dot(omega_hat);
                    if (z_proj < z_lo) z_lo = z_proj;
                    if (z_proj > z_hi) z_hi = z_proj;
                }
                c_rot = c_rot.scale(1.0 / @as(f64, @floatFromInt(M0)));
                const c_perp = c_rot.sub(omega_hat.scale(c_rot.dot(omega_hat)));
                r_helix_mean += c_perp.length();
                for (0..M0) |i| {
                    const rot_c = R_k.mulVec(getBodyPos(body_pos, loop_v_base[0], i, k, K, is_rigid_section));
                    const dr = rot_c.sub(c_rot).length();
                    if (dr > r_profile_max) r_profile_max = dr;
                }
                const ext = z_hi - z_lo;
                if (ext > max_axial_extent) max_axial_extent = ext;
            }
            r_helix_mean /= @as(f64, @floatFromInt(K));

            const b_pitch = min_pitch / (2.0 * std.math.pi);
            const rho_helix = if (r_helix_mean > 1e-7)
                (r_helix_mean * r_helix_mean + b_pitch * b_pitch) / r_helix_mean
            else
                1e30;
            const max_allowable_r = @min(0.5 * min_pitch, rho_helix);

            last_helical_info = .{
                .has_warning = (r_profile_max > b_pitch + 1e-7),
                .pitch_mm = min_pitch,
                .profile_radius_mm = r_profile_max,
                .max_curvature_radius_mm = max_allowable_r,
                .max_tight_pitch_radius_mm = b_pitch,
            };

            if (min_pitch <= 1e-7) {
                last_brep_status = ERR_SWEEP_SELF_INTERSECT;
                return error.SweepSelfIntersect;
            }
            if (max_axial_extent > 1e-7 and max_axial_extent >= min_pitch - 1e-7) {
                last_brep_status = ERR_SWEEP_SELF_INTERSECT;
                return error.SweepSelfIntersect;
            }
            if (r_helix_mean > 1e-7 and r_profile_max >= rho_helix - 1e-7) {
                last_brep_status = ERR_SWEEP_SELF_INTERSECT;
                return error.SweepSelfIntersect;
            }
        }
    }

    // Deduplicate coincident vertices across adjacent stations (e.g., identical-diameter loft steps or runout edges)
    const vert_alias = try allocator.alloc(u32, solid.vertices.items.len);
    defer allocator.free(vert_alias);
    for (vert_alias, 0..) |*va, vi| va.* = @intCast(vi);
    for (0..total_loops) |l_idx| {
        const M = loop_M[l_idx];
        for (0..K - 1) |k| {
            for (0..M) |i| {
                const prev_v = vert_alias[loop_offsets[l_idx * K + k] + @as(u32, @intCast(i))];
                const cur_v = loop_offsets[l_idx * K + (k + 1)] + @as(u32, @intCast(i));
                if (solid.vertices.items[cur_v].sub(solid.vertices.items[prev_v]).length() < 1e-10) {
                    vert_alias[cur_v] = prev_v;
                }
            }
        }
    }

    // 3. Emit lateral faces for outer and hole loops
    for (0..total_loops) |l_idx| {
        const M = loop_M[l_idx];
        const is_hole = (l_idx > 0);
        const loop_samples_0 = resampled[l_idx * K_sec + 0];

        // Pick signed area from the section with largest magnitude (handles zero-thickness run-out end sections!)
        var area2_loop: f64 = 0.0;
        for (0..K_sec) |s_i| {
            const sec_pts = resampled[l_idx * K_sec + s_i];
            var a2: f64 = 0.0;
            for (0..M) |mi| {
                const p_curr = sec_pts[mi];
                const p_next = sec_pts[(mi + 1) % M];
                a2 += p_curr.u * p_next.v - p_next.u * p_curr.v;
            }
            if (@abs(a2) > @abs(area2_loop)) area2_loop = a2;
        }

        for (0..K - 1) |k| {
            for (0..M) |i| {
                const next_i = (i + 1) % M;
                const b0 = vert_alias[loop_offsets[l_idx * K + k] + @as(u32, @intCast(i))];
                const b1 = vert_alias[loop_offsets[l_idx * K + k] + @as(u32, @intCast(next_i))];
                const t0 = vert_alias[loop_offsets[l_idx * K + (k + 1)] + @as(u32, @intCast(i))];
                const t1 = vert_alias[loop_offsets[l_idx * K + (k + 1)] + @as(u32, @intCast(next_i))];

                if ((b0 == t0 and b1 == t1) or (b0 == b1 and t0 == t1)) continue;

                const p_b0 = solid.vertices.items[b0];
                const p_b1 = solid.vertices.items[b1];
                const p_t0 = solid.vertices.items[t0];
                const p_t1 = solid.vertices.items[t1];

                // Compute outward lateral normal from quad diagonals (robust even if one boundary edge collapsed)
                const diag1 = p_t1.sub(p_b0);
                const diag2 = p_t0.sub(p_b1);
                const cross_q = diag1.cross(diag2);
                const out_n = if (cross_q.length() > 1e-12)
                    (if (!is_hole) cross_q.normalize() else cross_q.normalize().scale(-1.0))
                else
                    solid.normals.items[b0];
                solid.normals.items[b0] = out_n;
                solid.normals.items[t0] = out_n;

                const c_hash = if (loop_samples_0[i].curve_hash != 0) loop_samples_0[i].curve_hash else sweep_branch_hash;
                const tid = TopoId.init(feature_hash, c_hash, SUBSHAPE_FACE, TopoFlags.ANALYTIC | TopoFlags.PRESERVE, 0);

                // Analytic principal curvatures combining profile 2D curvature and longitudinal second derivative
                const k_u = loop_samples_0[i].curvature_2d;
                const bp_cur = getBodyPos(body_pos, loop_v_base[l_idx], i, k, K, is_rigid_section);
                const bdv_cur = getBodyDv(body_dv, loop_v_base[l_idx], i, k, K, is_rigid_section);
                const bd2v_cur = getBodyDv(body_d2v, loop_v_base[l_idx], i, k, K, is_rigid_section);
                const d1v_w = R_mats[k].mulVec(bdv_cur.add(span_omegas[k].cross(bp_cur)).add(span_vels[k]));
                const d2v_w = R_mats[k].mulVec(bd2v_cur);
                const v_speed2 = d1v_w.dot(d1v_w);
                const k_v = if (v_speed2 > 1e-12) d2v_w.dot(out_n) / v_speed2 else 0.0;
                const curv = if (K_sec == 1 and @abs(k_v) < 1e-12) FaceCurvature{
                    .k_min = 0.0,
                    .k_max = k_u,
                    .k_gauss = 0.0,
                    .k_mean = 0.5 * k_u,
                } else FaceCurvature{
                    .k_min = @min(k_u, k_v),
                    .k_max = @max(k_u, k_v),
                    .k_gauss = k_u * k_v,
                    .k_mean = 0.5 * (k_u + k_v),
                };

                const reverse_winding = if (!is_hole) (area2_loop < 0.0) else (area2_loop > 0.0);
                if (!reverse_winding) {
                    if (b0 != b1 and b1 != t1 and t1 != b0 and
                        p_b1.sub(p_b0).cross(p_t1.sub(p_b0)).length() > 1e-12)
                    {
                        try solid.addTriangle(b0, b1, t1, tid, curv);
                    }
                    if (b0 != t1 and t1 != t0 and t0 != b0 and
                        p_t1.sub(p_b0).cross(p_t0.sub(p_b0)).length() > 1e-12)
                    {
                        try solid.addTriangle(b0, t1, t0, tid, curv);
                    }
                } else {
                    if (b0 != t1 and t1 != b1 and b1 != b0 and
                        p_t1.sub(p_b0).cross(p_b1.sub(p_b0)).length() > 1e-12)
                    {
                        try solid.addTriangle(b0, t1, b1, tid, curv);
                    }
                    if (b0 != t0 and t0 != t1 and t1 != b0 and
                        p_t0.sub(p_b0).cross(p_t1.sub(p_b0)).length() > 1e-12)
                    {
                        try solid.addTriangle(b0, t0, t1, tid, curv);
                    }
                }
            }
        }
    }

    // 4. Triangulate bottom (k = 0, section 0) and top (k = K - 1, section K_sec - 1) planar caps with holes
    if (cap_ends) {
        const cap_stations = [2]usize{ 0, K - 1 };
        const cap_sec_indices = [2]usize{ 0, K_sec - 1 };
        const flat_curv = FaceCurvature{};

        const mapLocalIdx = struct {
            fn map(local_idx: u32, station_k: usize, num_k: usize, m_lens: []const usize, offsets: []const u32) u32 {
                var rem = local_idx;
                for (m_lens, 0..) |ml, li| {
                    const ml_u32: u32 = @intCast(ml);
                    if (rem < ml_u32) {
                        return offsets[li * num_k + station_k] + rem;
                    }
                    rem -= ml_u32;
                }
                return offsets[station_k];
            }
        }.map;

        for (0..2) |cap_i| {
            const st_k = cap_stations[cap_i];
            const s_idx = cap_sec_indices[cap_i];

            var outer_poly = try allocator.alloc(PolyVert2D, M_outer);
            defer allocator.free(outer_poly);
            for (resampled[0 * K_sec + s_idx], 0..) |pt, i| {
                outer_poly[i] = .{ .u = pt.u, .v = pt.v, .orig_idx = @intCast(i) };
            }

            var hole_polys = try allocator.alloc([]PolyVert2D, common_holes);
            defer {
                for (hole_polys) |hp| allocator.free(hp);
                allocator.free(hole_polys);
            }
            var cum_offset: u32 = @intCast(M_outer);
            for (0..common_holes) |h_idx| {
                const mh = loop_M[1 + h_idx];
                hole_polys[h_idx] = try allocator.alloc(PolyVert2D, mh);
                for (resampled[(1 + h_idx) * K_sec + s_idx], 0..) |pt, i| {
                    hole_polys[h_idx][i] = .{
                        .u = pt.u,
                        .v = pt.v,
                        .orig_idx = cum_offset + @as(u32, @intCast(i)),
                    };
                }
                cum_offset += @intCast(mh);
            }

            var cap_tris: std.ArrayList([3]u32) = .empty;
            defer cap_tris.deinit(allocator);
            try triangulatePolygonWithHoles2D(allocator, outer_poly, hole_polys, &cap_tris);

            const cap_tid = TopoId.init(feature_hash, sweep_branch_hash, SUBSHAPE_FACE, TopoFlags.ANALYTIC | TopoFlags.BOUNDARY, 0);
            for (cap_tris.items) |tri| {
                const v0 = vert_alias[mapLocalIdx(tri[0], st_k, K, loop_M, loop_offsets)];
                const v1 = vert_alias[mapLocalIdx(tri[1], st_k, K, loop_M, loop_offsets)];
                const v2 = vert_alias[mapLocalIdx(tri[2], st_k, K, loop_M, loop_offsets)];
                if (v0 == v1 or v1 == v2 or v2 == v0) continue;
                const cp0 = solid.vertices.items[v0];
                const cp1 = solid.vertices.items[v1];
                const cp2 = solid.vertices.items[v2];
                if (cp1.sub(cp0).cross(cp2.sub(cp0)).length() <= 1e-12) continue;
                if (cap_i == 0) {
                    try solid.addTriangle(v0, v2, v1, cap_tid, flat_curv);
                } else {
                    try solid.addTriangle(v0, v1, v2, cap_tid, flat_curv);
                }
            }
        }

        // Compact away unreferenced vertices left by station-ring aliasing
        {
            const n_v = solid.vertices.items.len;
            const remap_v = try allocator.alloc(u32, n_v);
            defer allocator.free(remap_v);
            @memset(remap_v, std.math.maxInt(u32));
            for (solid.indices.items) |vi| {
                remap_v[vi] = 0;
            }
            var write_v: u32 = 0;
            for (0..n_v) |vi| {
                if (remap_v[vi] == 0) {
                    remap_v[vi] = write_v;
                    if (write_v != vi) {
                        solid.vertices.items[write_v] = solid.vertices.items[vi];
                        solid.normals.items[write_v] = solid.normals.items[vi];
                    }
                    write_v += 1;
                }
            }
            if (write_v < n_v) {
                solid.vertices.shrinkRetainingCapacity(write_v);
                solid.normals.shrinkRetainingCapacity(write_v);
                for (solid.indices.items) |*idx| {
                    idx.* = remap_v[idx.*];
                }
            }
        }

        // Guarantee consistent outward orientation via signed enclosed volume (handles -Z sweeps and XZ meridional helices!)
        const tri_count = solid.indices.items.len / 3;
        var signed_vol6: f64 = 0.0;
        for (0..tri_count) |t| {
            const p0 = solid.vertices.items[solid.indices.items[t * 3]];
            const p1 = solid.vertices.items[solid.indices.items[t * 3 + 1]];
            const p2 = solid.vertices.items[solid.indices.items[t * 3 + 2]];
            signed_vol6 += p0.dot(p1.cross(p2));
        }
        if (signed_vol6 < 0.0) {
            for (0..tri_count) |t| {
                const tmp_idx = solid.indices.items[t * 3 + 1];
                solid.indices.items[t * 3 + 1] = solid.indices.items[t * 3 + 2];
                solid.indices.items[t * 3 + 2] = tmp_idx;
            }
            for (solid.normals.items) |*n| {
                n.* = n.scale(-1.0);
            }
        }
    }

    const handle: u64 = (@as(u64, 0b00) << 62) | @as(u64, solid_id);
    try solid_brep_store.put(handle, solid);

    // Record SweepSource for downstream <fillet> on standard single-section non-scaled sweeps
    if (K_sec == 1 and !traj_steps[0].use_explicit_frame) {
        recordSweepSource(
            handle,
            feature_hash,
            sweep_branch_hash,
            sections[0].frame_p0,
            sections[0].frame_e1,
            sections[0].frame_e2,
            sections[0].outer,
            sections[0].holes,
            traj_steps,
            cap_ends,
        ) catch {};
    }

    return handle;
}

// ============================================================================
// Multi-Wire SE(3) Sweep with Outer + Hole Loops & SHA-256 TopoId (§7.1, §10.1)
// ============================================================================

pub fn sweepProfileLoopsSE3(
    allocator: std.mem.Allocator,
    feature_hash: u64,
    sweep_branch_hash: u64,
    frame_p0: Vec3d,
    frame_e1: Vec3d,
    frame_e2: Vec3d,
    outer_loop: ProfileLoop2D,
    hole_loops: []const ProfileLoop2D,
    traj_steps: []const TrajectoryStep,
    cap_ends: bool,
) !u64 {
    const sections = [1]MorphSection{.{
        .v_param = 0.0,
        .frame_p0 = frame_p0,
        .frame_e1 = frame_e1,
        .frame_e2 = frame_e2,
        .outer = outer_loop,
        .holes = hole_loops,
    }};
    return sweepMorphingSE3(
        allocator,
        feature_hash,
        sweep_branch_hash,
        &sections,
        traj_steps,
        .G0,
        false,
        1,
        cap_ends,
    );
}

// ============================================================================
// Multi-Wire SE(3) Revolution Solid with Watertight Closure
// ============================================================================

pub fn revolveProfileLoops(
    allocator: std.mem.Allocator,
    feature_hash: u64,
    revolve_branch_hash: u64,
    frame_p0: Vec3d,
    frame_e1: Vec3d,
    frame_e2: Vec3d,
    outer_loop: ProfileLoop2D,
    axis_origin: Vec3d,
    axis_direction: Vec3d,
    angle_rad: f64,
    n_slices_opt: ?usize,
) !u64 {
    last_brep_status = 0;
    const M = outer_loop.points.len;
    if (M < 3) {
        last_brep_status = ERR_SWEEP_SELF_INTERSECT;
        return error.SweepSelfIntersect;
    }

    const axis_norm = axis_direction.normalize();
    if (axis_norm.length() < 1e-9) {
        last_brep_status = ERR_SWEEP_SELF_INTERSECT;
        return error.SweepSelfIntersect;
    }

    const N = n_slices_opt orelse 32;
    if (N < 3) {
        last_brep_status = ERR_SWEEP_SELF_INTERSECT;
        return error.SweepSelfIntersect;
    }

    // Check signed area to ensure CCW polygon orientation
    var area2: f64 = 0.0;
    for (0..M) |i| {
        const curr = outer_loop.points[i];
        const next = outer_loop.points[(i + 1) % M];
        area2 += curr.u * next.v - next.u * curr.v;
    }
    const is_ccw = (area2 >= 0.0);

    // Create oriented points slice
    var poly_pts = try allocator.alloc(ProfileEdgeSample2D, M);
    defer allocator.free(poly_pts);
    for (0..M) |i| {
        if (is_ccw) {
            poly_pts[i] = outer_loop.points[i];
        } else {
            poly_pts[i] = outer_loop.points[M - 1 - i];
        }
    }

    const solid_id = next_solid_id;
    next_solid_id += 1;

    var solid = BRepSolid.init(allocator, solid_id);
    errdefer solid.deinit();
    solid.feature_hash = feature_hash;

    // Check if any vertex touches the axis (determines genus)
    var touches_axis = false;
    for (0..M) |i| {
        const p_3d = frame_p0.add(frame_e1.scale(poly_pts[i].u)).add(frame_e2.scale(poly_pts[i].v));
        const w = p_3d.sub(axis_origin);
        const w_proj = axis_norm.scale(axis_norm.dot(w));
        const w_perp = w.sub(w_proj);
        if (w_perp.length() < 1e-5) {
            touches_axis = true;
            break;
        }
    }
    solid.genus = if (touches_axis) 0 else 1;

    // Allocate vertex index mapping: [M][N]
    var vert_indices = try allocator.alloc(u32, M * N);
    defer allocator.free(vert_indices);

    // Emit vertices
    for (0..M) |i| {
        const p_3d = frame_p0.add(frame_e1.scale(poly_pts[i].u)).add(frame_e2.scale(poly_pts[i].v));
        const w = p_3d.sub(axis_origin);
        const w_proj = axis_norm.scale(axis_norm.dot(w));
        const w_perp = w.sub(w_proj);
        const r_axis = w_perp.length();

        if (r_axis < 1e-5) {
            // Apex vertex on axis: single shared vertex for all k
            const apex_pt = axis_origin.add(w_proj);
            const v_idx: u32 = @intCast(solid.vertices.items.len);
            try solid.vertices.append(allocator, apex_pt);
            try solid.normals.append(allocator, Vec3d.init(0.0, 0.0, 0.0));
            for (0..N) |k| {
                vert_indices[i * N + k] = v_idx;
            }
        } else {
            // Off axis: N vertices rotated around the axis
            const inv_n: f64 = 1.0 / @as(f64, @floatFromInt(N));
            for (0..N) |k| {
                const theta = @as(f64, @floatFromInt(k)) * inv_n * angle_rad;
                const pt_k = axis_origin.add(rotateRodrigues(w, axis_norm, theta));
                const v_idx: u32 = @intCast(solid.vertices.items.len);
                try solid.vertices.append(allocator, pt_k);
                try solid.normals.append(allocator, Vec3d.init(0.0, 0.0, 0.0));
                vert_indices[i * N + k] = v_idx;
            }
        }
    }

    // Emit triangles
    for (0..M) |i| {
        const next_i = (i + 1) % M;
        const p0_3d = frame_p0.add(frame_e1.scale(poly_pts[i].u)).add(frame_e2.scale(poly_pts[i].v));
        const p1_3d = frame_p0.add(frame_e1.scale(poly_pts[next_i].u)).add(frame_e2.scale(poly_pts[next_i].v));
        const w0 = p0_3d.sub(axis_origin);
        const w1 = p1_3d.sub(axis_origin);
        const r0 = w0.sub(axis_norm.scale(axis_norm.dot(w0))).length();
        const r1 = w1.sub(axis_norm.scale(axis_norm.dot(w1))).length();

        if (r0 < 1e-5 and r1 < 1e-5) {
            // Both vertices on axis -> segment lies along the rotation axis, sweeps zero area
            continue;
        }

        const c_hash = if (poly_pts[i].curve_hash != 0) poly_pts[i].curve_hash else revolve_branch_hash;
        const tid = TopoId.init(feature_hash, c_hash, SUBSHAPE_FACE, TopoFlags.ANALYTIC | TopoFlags.PRESERVE, 0);
        const curv = FaceCurvature{};

        for (0..N) |k| {
            const next_k = (k + 1) % N;
            const v00 = vert_indices[i * N + k];
            const v01 = vert_indices[i * N + next_k];
            const v10 = vert_indices[next_i * N + k];
            const v11 = vert_indices[next_i * N + next_k];

            if (r0 < 1e-5) {
                // v00 == v01 (apex)
                try solid.addTriangle(v10, v00, v11, tid, curv);
            } else if (r1 < 1e-5) {
                // v10 == v11 (apex)
                try solid.addTriangle(v00, v01, v10, tid, curv);
            } else {
                try solid.addTriangle(v00, v01, v10, tid, curv);
                try solid.addTriangle(v10, v01, v11, tid, curv);
            }
        }
    }

    // Compute smooth vertex normals by accumulating triangle face normals
    const num_tris = solid.indices.items.len / 3;
    for (0..num_tris) |t| {
        const idx0 = solid.indices.items[t * 3 + 0];
        const idx1 = solid.indices.items[t * 3 + 1];
        const idx2 = solid.indices.items[t * 3 + 2];
        const p0 = solid.vertices.items[idx0];
        const p1 = solid.vertices.items[idx1];
        const p2 = solid.vertices.items[idx2];
        const fn_vec = p1.sub(p0).cross(p2.sub(p0));
        solid.normals.items[idx0] = solid.normals.items[idx0].add(fn_vec);
        solid.normals.items[idx1] = solid.normals.items[idx1].add(fn_vec);
        solid.normals.items[idx2] = solid.normals.items[idx2].add(fn_vec);
    }

    for (solid.normals.items) |*n| {
        const len = n.length();
        if (len > 1e-9) {
            n.* = n.scale(1.0 / len);
        } else {
            n.* = Vec3d.init(0.0, 0.0, 1.0);
        }
    }

    const handle: u64 = (@as(u64, 0b00) << 62) | @as(u64, solid_id);
    try solid_brep_store.put(handle, solid);
    return handle;
}

// ============================================================================
// Analytic Region B-Rep Builder (<brep region="..."/>, CDML §4.4–§4.5)
// ============================================================================

pub const RegionIneqTerm = struct {
    id: []const u8,
    branch_hash: u64,
    expr_str: []const u8, // f_i(x,y,z) >= 0 inside the region
};

/// Evaluates an analytic conjunction of inequalities `<brep region="..."/>`.
/// Supports cylinder/prism/box half-space intersections, tags every face with its `<ineq id>`'s `h64`,
/// and verifies 2-manifold closure and Euler–Poincaré.
pub fn constructAnalyticRegionBrep(
    allocator: std.mem.Allocator,
    feature_hash: u64,
    terms: []const RegionIneqTerm,
    var_indices: *const std.StringHashMap(u32),
    var_values: []const f64,
) !u64 {
    last_brep_status = 0;
    if (terms.len < 2) {
        last_brep_status = ERR_REGION_UNBOUNDED;
        return error.RegionUnbounded;
    }

    // Compile each inequality f_i(x,y,z) >= 0 in field context with x,y,z mapped to vars 0,1,2
    var map_with_xyz = std.StringHashMap(u32).init(allocator);
    defer map_with_xyz.deinit();

    var it = var_indices.iterator();
    while (it.next()) |entry| {
        try map_with_xyz.put(entry.key_ptr.*, entry.value_ptr.* + 3);
    }
    try map_with_xyz.put("x", 0);
    try map_with_xyz.put("y", 1);
    try map_with_xyz.put("z", 2);

    var compiled = try allocator.alloc(autodiff.Expression, terms.len);
    var compiled_count: usize = 0;
    defer {
        for (0..compiled_count) |i| compiled[i].deinit();
        allocator.free(compiled);
    }

    for (terms, 0..) |t, i| {
        compiled[i] = try autodiff.compileExpressionWithContext(allocator, t.expr_str, .field, &map_with_xyz);
        compiled_count += 1;
    }

    var eval_vars = try allocator.alloc(f64, 3 + var_values.len);
    defer allocator.free(eval_vars);
    for (var_values, 0..) |vv, i| {
        eval_vars[3 + i] = vv;
    }

    const evalTermAt = struct {
        fn call(expr: *const autodiff.Expression, ev_slice: []f64, x: f64, y: f64, z: f64) f64 {
            ev_slice[0] = x;
            ev_slice[1] = y;
            ev_slice[2] = z;
            return expr.evalScalar(ev_slice);
        }
    }.call;

    // 1. Check boundedness along +/-X, +/-Y, +/-Z at distance 1e6
    const far: f64 = 1e6;
    const dirs = [6][3]f64{
        .{ far, 0, 0 }, .{ -far, 0, 0 },
        .{ 0, far, 0 }, .{ 0, -far, 0 },
        .{ 0, 0, far }, .{ 0, 0, -far },
    };
    for (dirs) |d| {
        var all_pos = true;
        for (compiled) |*c| {
            if (evalTermAt(c, eval_vars, d[0], d[1], d[2]) < 0.0) {
                all_pos = false;
                break;
            }
        }
        if (all_pos) {
            last_brep_status = ERR_REGION_UNBOUNDED;
            return error.RegionUnbounded;
        }
    }

    // 2. Locate an interior seed point (seed_x, seed_y, seed_z) and find z_min, z_max, and XY bounds.
    var seed_x: f64 = 0.0;
    var seed_y: f64 = 0.0;
    var seed_z: f64 = 0.0;
    var z_lo: f64 = -500.0;
    var z_hi: f64 = 500.0;
    var z_mid: f64 = 1.0;

    // Fast path: check along (0, 0, z)
    var found_seed = false;
    var scan_z: f64 = -200.0;
    while (scan_z <= 200.0) : (scan_z += 0.5) {
        var inside = true;
        for (compiled) |*c| {
            if (evalTermAt(c, eval_vars, 0.0, 0.0, scan_z) < -1e-7) {
                inside = false;
                break;
            }
        }
        if (inside) {
            if (!found_seed) {
                z_lo = scan_z;
                found_seed = true;
            }
            z_hi = scan_z;
        }
    }

    if (found_seed) {
        seed_z = 0.5 * (z_lo + z_hi);
    } else {
        // General off-axis path: 3D Interval Arithmetic octree subdivision over [-500, 500]^3
        var eval_ivs = try allocator.alloc(autodiff.Interval, 3 + var_values.len);
        defer allocator.free(eval_ivs);
        for (var_values, 0..) |vv, i| {
            eval_ivs[3 + i] = autodiff.Interval.point(vv);
        }

        const SeedSearchCtx = struct {
            exprs: []const autodiff.Expression,
            ev_vars: []f64,
            ev_ivs: []autodiff.Interval,
            sum_x: f64 = 0.0,
            sum_y: f64 = 0.0,
            sum_z: f64 = 0.0,
            count: usize = 0,

            fn search(self: *@This(), depth: u5, x0: f64, x1: f64, y0: f64, y1: f64, z0: f64, z1: f64) void {
                if (self.count >= 64) return;
                self.ev_ivs[0] = autodiff.Interval.init(x0, x1);
                self.ev_ivs[1] = autodiff.Interval.init(y0, y1);
                self.ev_ivs[2] = autodiff.Interval.init(z0, z1);
                for (self.exprs) |*c| {
                    const iv = c.evalInterval(self.ev_ivs);
                    if (iv.max < -1e-7) return; // Pruned by Interval Arithmetic!
                }

                const xc = 0.5 * (x0 + x1);
                const yc = 0.5 * (y0 + y1);
                const zc = 0.5 * (z0 + z1);
                var center_in = true;
                self.ev_vars[0] = xc;
                self.ev_vars[1] = yc;
                self.ev_vars[2] = zc;
                for (self.exprs) |*c| {
                    if (c.evalScalar(self.ev_vars) < -1e-7) {
                        center_in = false;
                        break;
                    }
                }
                if (center_in) {
                    self.sum_x += xc;
                    self.sum_y += yc;
                    self.sum_z += zc;
                    self.count += 1;
                }
                if (depth >= 6) return;
                const next_d = depth + 1;
                self.search(next_d, x0, xc, y0, yc, z0, zc);
                self.search(next_d, xc, x1, y0, yc, z0, zc);
                self.search(next_d, x0, xc, yc, y1, z0, zc);
                self.search(next_d, xc, x1, yc, y1, z0, zc);
                self.search(next_d, x0, xc, y0, yc, zc, z1);
                self.search(next_d, xc, x1, y0, yc, zc, z1);
                self.search(next_d, x0, xc, yc, y1, zc, z1);
                self.search(next_d, xc, x1, yc, y1, zc, z1);
            }
        };

        var sctx = SeedSearchCtx{
            .exprs = compiled,
            .ev_vars = eval_vars,
            .ev_ivs = eval_ivs,
        };
        sctx.search(0, -500.0, 500.0, -500.0, 500.0, -500.0, 500.0);
        if (sctx.count == 0) {
            last_brep_status = ERR_REGION_UNBOUNDED;
            return error.RegionUnbounded;
        }
        const inv_c = 1.0 / @as(f64, @floatFromInt(sctx.count));
        seed_x = sctx.sum_x * inv_c;
        seed_y = sctx.sum_y * inv_c;
        seed_z = sctx.sum_z * inv_c;
        found_seed = true;

        // Center (seed_x, seed_y) via X and Y chord bisection at seed_z
        var x_in_pos = seed_x;
        var x_out_pos = seed_x + 500.0;
        for (0..40) |_| {
            const xm = 0.5 * (x_in_pos + x_out_pos);
            var inside = true;
            for (compiled) |*c| {
                if (evalTermAt(c, eval_vars, xm, seed_y, seed_z) < 0.0) {
                    inside = false;
                    break;
                }
            }
            if (inside) x_in_pos = xm else x_out_pos = xm;
        }
        var x_in_neg = seed_x;
        var x_out_neg = seed_x - 500.0;
        for (0..40) |_| {
            const xm = 0.5 * (x_in_neg + x_out_neg);
            var inside = true;
            for (compiled) |*c| {
                if (evalTermAt(c, eval_vars, xm, seed_y, seed_z) < 0.0) {
                    inside = false;
                    break;
                }
            }
            if (inside) x_in_neg = xm else x_out_neg = xm;
        }
        seed_x = 0.5 * (x_in_pos + x_in_neg);

        var y_in_pos = seed_y;
        var y_out_pos = seed_y + 500.0;
        for (0..40) |_| {
            const ym = 0.5 * (y_in_pos + y_out_pos);
            var inside = true;
            for (compiled) |*c| {
                if (evalTermAt(c, eval_vars, seed_x, ym, seed_z) < 0.0) {
                    inside = false;
                    break;
                }
            }
            if (inside) y_in_pos = ym else y_out_pos = ym;
        }
        var y_in_neg = seed_y;
        var y_out_neg = seed_y - 500.0;
        for (0..40) |_| {
            const ym = 0.5 * (y_in_neg + y_out_neg);
            var inside = true;
            for (compiled) |*c| {
                if (evalTermAt(c, eval_vars, seed_x, ym, seed_z) < 0.0) {
                    inside = false;
                    break;
                }
            }
            if (inside) y_in_neg = ym else y_out_neg = ym;
        }
        seed_y = 0.5 * (y_in_pos + y_in_neg);
        z_lo = seed_z;
        z_hi = seed_z;
    }

    // Refine exact z_lo and z_hi via bisection along (seed_x, seed_y, z)
    var a_lo: f64 = -500.0;
    var b_lo: f64 = seed_z;
    var bot_term_idx: usize = 0;
    for (0..45) |_| {
        const mid = 0.5 * (a_lo + b_lo);
        var inside = true;
        for (compiled, 0..) |*c, idx| {
            if (evalTermAt(c, eval_vars, seed_x, seed_y, mid) < 0.0) {
                inside = false;
                bot_term_idx = idx;
                break;
            }
        }
        if (inside) b_lo = mid else a_lo = mid;
    }
    z_lo = 0.5 * (a_lo + b_lo);

    var a_hi: f64 = seed_z;
    var b_hi: f64 = 500.0;
    var top_term_idx: usize = 0;
    for (0..45) |_| {
        const mid = 0.5 * (a_hi + b_hi);
        var inside = true;
        for (compiled, 0..) |*c, idx| {
            if (evalTermAt(c, eval_vars, seed_x, seed_y, mid) < 0.0) {
                inside = false;
                top_term_idx = idx;
                break;
            }
        }
        if (inside) a_hi = mid else b_hi = mid;
    }
    z_hi = 0.5 * (a_hi + b_hi);
    z_mid = 0.5 * (z_lo + z_hi);

    // 3. Sample radial boundary r(theta) in the XY plane around (seed_x, seed_y) at z_mid for N_theta = 128 angular stations
    const N_theta: usize = 128;
    var r_profile: [N_theta]f64 = undefined;
    var wall_term_indices: [N_theta]usize = undefined;

    for (0..N_theta) |ti| {
        const theta = (2.0 * std.math.pi * @as(f64, @floatFromInt(ti))) / @as(f64, @floatFromInt(N_theta));
        const ct = @cos(theta);
        const st = @sin(theta);

        var r_in: f64 = 0.0;
        var r_out: f64 = 500.0;
        var active_wall_idx: usize = 0;
        for (0..45) |_| {
            const r_m = 0.5 * (r_in + r_out);
            var inside = true;
            for (compiled, 0..) |*c, idx| {
                if (evalTermAt(c, eval_vars, seed_x + r_m * ct, seed_y + r_m * st, z_mid) < 0.0) {
                    inside = false;
                    active_wall_idx = idx;
                    break;
                }
            }
            if (inside) r_in = r_m else r_out = r_m;
        }
        r_profile[ti] = 0.5 * (r_in + r_out);
        wall_term_indices[ti] = active_wall_idx;
    }

    const solid_id = next_solid_id;
    next_solid_id += 1;

    var solid = BRepSolid.init(allocator, solid_id);
    errdefer solid.deinit();
    solid.feature_hash = feature_hash;

    // Vertices:
    // 0..N_theta-1: bottom ring at z_lo
    // N_theta..2*N_theta-1: top ring at z_hi
    // 2*N_theta: bottom center (seed_x, seed_y, z_lo)
    // 2*N_theta + 1: top center (seed_x, seed_y, z_hi)
    for (0..N_theta) |ti| {
        const theta = (2.0 * std.math.pi * @as(f64, @floatFromInt(ti))) / @as(f64, @floatFromInt(N_theta));
        const r = r_profile[ti];
        try solid.vertices.append(allocator, Vec3d.init(seed_x + r * @cos(theta), seed_y + r * @sin(theta), z_lo));
        try solid.normals.append(allocator, Vec3d.init(@cos(theta), @sin(theta), 0.0));
    }
    for (0..N_theta) |ti| {
        const theta = (2.0 * std.math.pi * @as(f64, @floatFromInt(ti))) / @as(f64, @floatFromInt(N_theta));
        const r = r_profile[ti];
        try solid.vertices.append(allocator, Vec3d.init(seed_x + r * @cos(theta), seed_y + r * @sin(theta), z_hi));
        try solid.normals.append(allocator, Vec3d.init(@cos(theta), @sin(theta), 0.0));
    }
    const bot_center_idx: u32 = @intCast(solid.vertices.items.len);
    try solid.vertices.append(allocator, Vec3d.init(seed_x, seed_y, z_lo));
    try solid.normals.append(allocator, Vec3d.init(0.0, 0.0, -1.0));

    const top_center_idx: u32 = @intCast(solid.vertices.items.len);
    try solid.vertices.append(allocator, Vec3d.init(seed_x, seed_y, z_hi));
    try solid.normals.append(allocator, Vec3d.init(0.0, 0.0, 1.0));

    const bot_tid = TopoId.init(feature_hash, terms[bot_term_idx].branch_hash, SUBSHAPE_FACE, TopoFlags.ANALYTIC | TopoFlags.BOUNDARY, 0);
    const top_tid = TopoId.init(feature_hash, terms[top_term_idx].branch_hash, SUBSHAPE_FACE, TopoFlags.ANALYTIC | TopoFlags.BOUNDARY, 0);

    const avg_r = @max(1e-6, r_profile[0]);
    const wall_curv = FaceCurvature{ .k_min = 0.0, .k_max = 1.0 / avg_r, .k_gauss = 0.0, .k_mean = 0.5 / avg_r };
    const flat_curv = FaceCurvature{};

    for (0..N_theta) |ti| {
        const next_ti = (ti + 1) % N_theta;
        const b0: u32 = @intCast(ti);
        const b1: u32 = @intCast(next_ti);
        const t0: u32 = @intCast(N_theta + ti);
        const t1: u32 = @intCast(N_theta + next_ti);
        const wall_tid = TopoId.init(feature_hash, terms[wall_term_indices[ti]].branch_hash, SUBSHAPE_FACE, TopoFlags.ANALYTIC | TopoFlags.PRESERVE, 0);

        // Lateral wall
        try solid.addTriangle(b0, b1, t1, wall_tid, wall_curv);
        try solid.addTriangle(b0, t1, t0, wall_tid, wall_curv);

        // Bottom cap (outward normal -Z)
        try solid.addTriangle(bot_center_idx, b1, b0, bot_tid, flat_curv);

        // Top cap (outward normal +Z)
        try solid.addTriangle(top_center_idx, t0, t1, top_tid, flat_curv);
    }

    // Verify 2-manifold edge incidence and Euler–Poincaré (V - E + F = 2)
    if (!solid.verifyTwoManifoldEdges()) {
        last_brep_status = ERR_NON_MANIFOLD_EDGE;
        return error.NonManifoldEdge;
    }
    if (!solid.verifyEulerPoincare()) {
        last_brep_status = ERR_EULER_POINCARE;
        return error.EulerPoincareFailed;
    }

    const handle: u64 = (@as(u64, 0b00) << 62) | @as(u64, solid_id);
    try solid_brep_store.put(handle, solid);

    // Store compiled analytical inequality expressions for O(1) exact CSG distance evaluation
    const p_alloc = memory.persistent_allocator;
    if (p_alloc.alloc(autodiff.Expression, terms.len)) |reg_exprs| {
        var reg_cnt: usize = 0;
        var reg_ok = true;
        for (terms, 0..) |t, i| {
            reg_exprs[i] = autodiff.compileExpressionWithContext(p_alloc, t.expr_str, .field, &map_with_xyz) catch {
                reg_ok = false;
                break;
            };
            reg_cnt += 1;
        }
        if (reg_ok) {
            if (p_alloc.dupe(f64, var_values)) |reg_vars| {
                region_solid_store.put(handle, .{
                    .allocator = p_alloc,
                    .exprs = reg_exprs,
                    .var_values = reg_vars,
                }) catch {
                    for (reg_exprs) |*re| re.deinit();
                    p_alloc.free(reg_exprs);
                    p_alloc.free(reg_vars);
                };
            } else |_| {
                for (reg_exprs) |*re| re.deinit();
                p_alloc.free(reg_exprs);
            }
        } else {
            for (0..reg_cnt) |i| reg_exprs[i].deinit();
            p_alloc.free(reg_exprs);
        }
    } else |_| {}

    // Record equivalent linear SweepSource so analytic region solids also support lateral & cap fillets
    var reg_samples: [N_theta]ProfileEdgeSample2D = undefined;
    for (0..N_theta) |ti| {
        const theta = (2.0 * std.math.pi * @as(f64, @floatFromInt(ti))) / @as(f64, @floatFromInt(N_theta));
        const r = r_profile[ti];
        reg_samples[ti] = .{
            .u = seed_x + r * @cos(theta),
            .v = seed_y + r * @sin(theta),
            .curve_hash = terms[wall_term_indices[ti]].branch_hash,
            .curvature_2d = 1.0 / @max(1e-6, r),
        };
    }
    const reg_steps = [2]TrajectoryStep{
        .{ .v = 0.0, .translation = Vec3d.init(0.0, 0.0, z_lo), .axis = Vec3d.init(0.0, 0.0, 1.0), .angle_rad = 0.0 },
        .{ .v = 1.0, .translation = Vec3d.init(0.0, 0.0, z_hi), .axis = Vec3d.init(0.0, 0.0, 1.0), .angle_rad = 0.0 },
    };
    recordSweepSource(
        handle,
        feature_hash,
        terms[0].branch_hash,
        Vec3d.zero(),
        Vec3d.init(1.0, 0.0, 0.0),
        Vec3d.init(0.0, 1.0, 0.0),
        .{ .wire_id = "outer", .is_hole = false, .points = &reg_samples },
        &[_]ProfileLoop2D{},
        &reg_steps,
        true,
    ) catch {};

    return handle;
}

// ============================================================================
// Exact Constant-Radius Fillet of Sweep-Parallel Edges (§7.3, §10.2)
// ============================================================================
//
// For a pure-translation sweep, every sharp lateral edge is the straight segment traced by a profile
// corner along the sweep vector S. The rolling-ball blend of radius r along such an edge is exactly the
// cylinder obtained by sweeping the circular arc that is tangent to both adjacent profile lines. We
// therefore rebuild the solid from the stored sweep source with those profile corners replaced by exact
// tangent arcs (k_max = 1/r, k_gauss = 0 on the blend faces).
//
// Unsupported configurations (rotating trajectories, corners between non-linear curves, or predicates
// that select cap edges) are reported as errors; no geometry is approximated or faked.

/// Sweep inputs retained per B-Rep handle so that downstream features (fillet) can rebuild exactly.
pub const SweepSource = struct {
    feature_hash: u64,
    sweep_branch_hash: u64,
    frame_p0: Vec3d,
    frame_e1: Vec3d,
    frame_e2: Vec3d,
    outer: []ProfileEdgeSample2D,
    holes: [][]ProfileEdgeSample2D,
    steps: []TrajectoryStep,
    cap_ends: bool,

    fn deinit(self: *SweepSource, allocator: std.mem.Allocator) void {
        allocator.free(self.outer);
        for (self.holes) |h| allocator.free(h);
        allocator.free(self.holes);
        allocator.free(self.steps);
    }
};

pub var sweep_source_store: std.AutoHashMap(u64, SweepSource) = std.AutoHashMap(u64, SweepSource).init(memory.persistent_allocator);

fn recordSweepSource(
    handle: u64,
    feature_hash: u64,
    sweep_branch_hash: u64,
    p0: Vec3d,
    e1: Vec3d,
    e2: Vec3d,
    outer_loop: ProfileLoop2D,
    hole_loops: []const ProfileLoop2D,
    traj_steps: []const TrajectoryStep,
    cap_ends: bool,
) !void {
    const a = memory.persistent_allocator;
    const outer = try a.dupe(ProfileEdgeSample2D, outer_loop.points);
    errdefer a.free(outer);
    const holes = try a.alloc([]ProfileEdgeSample2D, hole_loops.len);
    var n_done: usize = 0;
    errdefer {
        for (holes[0..n_done]) |h| a.free(h);
        a.free(holes);
    }
    for (hole_loops, 0..) |hl, i| {
        holes[i] = try a.dupe(ProfileEdgeSample2D, hl.points);
        n_done += 1;
    }
    const steps = try a.dupe(TrajectoryStep, traj_steps);
    errdefer a.free(steps);
    if (try sweep_source_store.fetchPut(handle, .{
        .feature_hash = feature_hash,
        .sweep_branch_hash = sweep_branch_hash,
        .frame_p0 = p0,
        .frame_e1 = e1,
        .frame_e2 = e2,
        .outer = outer,
        .holes = holes,
        .steps = steps,
        .cap_ends = cap_ends,
    })) |old| {
        var o = old.value;
        o.deinit(a);
    }
}

/// Edge selector: either a CDML predicate-context expression, an expression handle (C-ABI), or
/// "every sharp edge parallel to the sweep vector" when neither is given. Variable layout (both forms):
/// [x, y, z, nx, ny, nz, tx, ty, tz, k_min, k_max, k_gauss, k_mean, area, length, user vars...]
pub const EdgeSelector = struct {
    expr: ?*const autodiff.Expression = null,
    expr_h: u64 = 0,
    vars: []f64,

    fn matches(self: *const EdgeSelector, mid: Vec3d, n: Vec3d, t: Vec3d, len: f64, tid: TopoId) bool {
        self.vars[0] = mid.x;
        self.vars[1] = mid.y;
        self.vars[2] = mid.z;
        self.vars[3] = n.x;
        self.vars[4] = n.y;
        self.vars[5] = n.z;
        self.vars[6] = t.x;
        self.vars[7] = t.y;
        self.vars[8] = t.z;
        for (9..14) |i| self.vars[i] = 0.0;
        self.vars[14] = len;
        autodiff.setCurrentTopoId(tid);
        if (self.expr) |e| return e.evalScalar(self.vars) != 0.0;
        if (self.expr_h != 0) return autodiff.expr_eval(self.expr_h, self.vars.ptr, @intCast(self.vars.len), null) != 0.0;
        return true;
    }
};

pub const FilletError = error{
    FilletRadiusCollapse,
    FilletNotSweepSolid,
    FilletRotatingTrajectory,
    FilletNonLinearCorner,
    FilletCapEdgeUnsupported,
    OutOfMemory,
};

pub var last_fillet_message: []const u8 = "";

fn failFillet(comptime e: FilletError, msg: []const u8) FilletError {
    last_brep_status = ERR_FILLET_RADIUS_COLLAPSE;
    last_fillet_message = msg;
    return e;
}

fn dir2(ax: f64, ay: f64, bx: f64, by: f64) [3]f64 {
    const dx = bx - ax;
    const dy = by - ay;
    const l = @sqrt(dx * dx + dy * dy);
    if (l < 1e-15) return .{ 0, 0, 0 };
    return .{ dx / l, dy / l, l };
}

/// Rounds the selected corners of one profile loop with exact tangent arcs. Returns #corners filleted.
fn filletProfileLoop(
    allocator: std.mem.Allocator,
    src: *const SweepSource,
    pts: []const ProfileEdgeSample2D,
    sel: *const EdgeSelector,
    fillet_hash: u64,
    radius: f64,
    angle_tol: f64,
    out: *std.ArrayList(ProfileEdgeSample2D),
) FilletError!usize {
    const M = pts.len;
    const step0 = src.steps[0];
    const S = src.steps[src.steps.len - 1].translation.sub(step0.translation);
    const s_len = S.length();
    const t_dir = S.scale(1.0 / s_len);

    // Orientation: outward lateral normal of segment d is (d.v, -d.u) for CCW loops (outer material on the left).
    var area2: f64 = 0.0;
    for (0..M) |i| {
        const p = pts[i];
        const q = pts[(i + 1) % M];
        area2 += p.u * q.v - q.u * p.v;
    }
    const ccw = area2 > 0.0;

    const corner_sel = try allocator.alloc(bool, M);
    defer allocator.free(corner_sel);
    const trimmed_sample = try allocator.alloc(bool, M);
    defer allocator.free(trimmed_sample);
    const setback = try allocator.alloc(f64, M);
    defer allocator.free(setback);
    @memset(corner_sel, false);
    @memset(trimmed_sample, false);
    @memset(setback, 0.0);

    const lateralNormal = struct {
        fn f(s: *const SweepSource, d: [3]f64, is_ccw: bool) Vec3d {
            const nu = if (is_ccw) d[1] else -d[1];
            const nv = if (is_ccw) -d[0] else d[0];
            return s.frame_e1.scale(nu).add(s.frame_e2.scale(nv)).normalize();
        }
    }.f;

    var n_corners: usize = 0;
    for (0..M) |i| {
        const prev = pts[(i + M - 1) % M];
        const cur = pts[i];
        const next = pts[(i + 1) % M];
        if (prev.curve_hash == cur.curve_hash) continue; // interior of one smooth curve
        const din = dir2(prev.u, prev.v, cur.u, cur.v);
        const dout = dir2(cur.u, cur.v, next.u, next.v);
        if (din[2] < 1e-12 or dout[2] < 1e-12) continue;
        const cross_z = din[0] * dout[1] - din[1] * dout[0];
        const dotp = din[0] * dout[0] + din[1] * dout[1];
        const turn = std.math.atan2(cross_z, dotp);
        if (@abs(turn) < 1e-6) continue; // G1 joint: no sharp edge

        const n_in = lateralNormal(src, din, ccw);
        const n_out = lateralNormal(src, dout, ccw);
        const corner_w = evalTrajectoryPoint(cur.u, cur.v, src.frame_p0, src.frame_e1, src.frame_e2, step0);
        const mid = corner_w.add(S.scale(0.5));
        const tid = TopoId.init(src.feature_hash, if (cur.curve_hash != 0) cur.curve_hash else src.sweep_branch_hash, SUBSHAPE_FACE, TopoFlags.ANALYTIC | TopoFlags.PRESERVE, 0);
        if (!sel.matches(mid, n_in.add(n_out).normalize(), t_dir, s_len, tid)) continue;

        // Interior angle between the two tangents is (pi - |turn|); tangent setback s = r * tan(|turn| / 2)
        setback[i] = radius * @tan(0.5 * @abs(turn));
        corner_sel[i] = true;
        n_corners += 1;
    }

    // Collapse check & multi-sample curve setback trimming
    for (0..M) |i| {
        if (!corner_sel[i]) continue;
        const sb = setback[i];

        // Measure available incoming curve arc-length and trim intermediate samples within setback
        const in_hash = pts[(i + M - 1) % M].curve_hash;
        var len_in: f64 = 0.0;
        var k_back: usize = 0;
        while (k_back < M) : (k_back += 1) {
            const idx_cur = (i + M - k_back) % M;
            const idx_prev = (i + M - k_back - 1) % M;
            if (pts[idx_prev].curve_hash != in_hash) break;
            const seg_l = dir2(pts[idx_prev].u, pts[idx_prev].v, pts[idx_cur].u, pts[idx_cur].v)[2];
            if (len_in + seg_l < sb and k_back + 1 < M) {
                trimmed_sample[idx_prev] = true;
            }
            len_in += seg_l;
            if (corner_sel[idx_prev]) {
                if (sb + setback[idx_prev] > len_in * (1.0 - 1e-9)) {
                    return failFillet(error.FilletRadiusCollapse, "fillet radius exceeds available adjacent edge length");
                }
                break;
            }
        }
        if (sb > len_in * (1.0 - 1e-9)) {
            return failFillet(error.FilletRadiusCollapse, "fillet radius exceeds available incoming curve length");
        }

        // Measure available outgoing curve arc-length and trim intermediate samples within setback
        const out_hash = pts[i].curve_hash;
        var len_out: f64 = 0.0;
        var k_fwd: usize = 0;
        while (k_fwd < M) : (k_fwd += 1) {
            const idx_cur = (i + k_fwd) % M;
            const idx_next = (i + k_fwd + 1) % M;
            if (pts[idx_cur].curve_hash != out_hash) break;
            const seg_l = dir2(pts[idx_cur].u, pts[idx_cur].v, pts[idx_next].u, pts[idx_next].v)[2];
            if (len_out + seg_l < sb and k_fwd + 1 < M) {
                trimmed_sample[idx_next] = true;
            }
            len_out += seg_l;
            if (corner_sel[idx_next]) {
                if (sb + setback[idx_next] > len_out * (1.0 - 1e-9)) {
                    return failFillet(error.FilletRadiusCollapse, "fillet radius exceeds available adjacent edge length");
                }
                break;
            }
        }
        if (sb > len_out * (1.0 - 1e-9)) {
            return failFillet(error.FilletRadiusCollapse, "fillet radius exceeds available outgoing curve length");
        }
    }

    // Emit the new loop.
    const k_arc = 1.0 / radius;
    for (0..M) |i| {
        const cur = pts[i];
        if (!corner_sel[i]) {
            if (!trimmed_sample[i]) {
                try out.append(allocator, cur);
            }
            continue;
        }
        const prev = pts[(i + M - 1) % M];
        const next = pts[(i + 1) % M];
        const din = dir2(prev.u, prev.v, cur.u, cur.v);
        const dout = dir2(cur.u, cur.v, next.u, next.v);
        // Tangent points on the incoming / outgoing lines
        const t1u = cur.u - din[0] * setback[i];
        const t1v = cur.v - din[1] * setback[i];
        const t2u = cur.u + dout[0] * setback[i];
        const t2v = cur.v + dout[1] * setback[i];
        // Center: offset T1 by r along the inward normal of the incoming line (towards the turn side)
        const cross_z = din[0] * dout[1] - din[1] * dout[0];
        const side: f64 = if (cross_z > 0.0) 1.0 else -1.0;
        const cu = t1u + side * (-din[1]) * radius;
        const cv = t1v + side * (din[0]) * radius;
        const a0 = std.math.atan2(t1v - cv, t1u - cu);
        var a1 = std.math.atan2(t2v - cv, t2u - cu);
        // Arc sweeps in the turn direction by exactly |turn|
        const turn = std.math.atan2(cross_z, din[0] * dout[0] + din[1] * dout[1]);
        a1 = a0 + turn;
        const n_seg: usize = @max(2, @as(usize, @intFromFloat(@ceil(@abs(turn) / @max(1e-3, angle_tol)))));
        var hbuf: [16]u8 = undefined;
        std.mem.writeInt(u64, hbuf[0..8], fillet_hash, .little);
        std.mem.writeInt(u64, hbuf[8..16], cur.curve_hash, .little);
        const arc_hash = std.hash.Wyhash.hash(0, &hbuf) & 0x3FFFFFFFFFFFFFFF;
        for (0..n_seg) |s| {
            const ang = a0 + (a1 - a0) * @as(f64, @floatFromInt(s)) / @as(f64, @floatFromInt(n_seg));
            try out.append(allocator, .{
                .u = cu + radius * @cos(ang),
                .v = cv + radius * @sin(ang),
                .curve_hash = arc_hash,
                .curvature_2d = k_arc,
            });
        }
        // T2 starts the (trimmed) outgoing line and keeps its identity
        try out.append(allocator, .{ .u = t2u, .v = t2v, .curve_hash = cur.curve_hash, .curvature_2d = cur.curvature_2d });
    }
    return n_corners;
}

/// Applies an exact constant-radius fillet to the sweep-parallel edges of `solid_h` selected by `sel`.
/// On success the old solid is freed and the rebuilt handle is returned.
pub fn filletSweptSolid(
    allocator: std.mem.Allocator,
    solid_h: u64,
    fillet_hash: u64,
    sel: *const EdgeSelector,
    radius: f64,
    angle_tol: f64,
) FilletError!u64 {
    last_brep_status = 0;
    last_fillet_message = "";
    if (!(radius > 0.0) or !std.math.isFinite(radius)) {
        return failFillet(error.FilletRadiusCollapse, "fillet radius must be positive and finite");
    }
    const src = sweep_source_store.getPtr(solid_h) orelse
        return failFillet(error.FilletNotSweepSolid, "fillet target is not a swept B-Rep");

    const st = src.steps;
    const S = st[st.len - 1].translation.sub(st[0].translation);
    if (S.length() < 1e-12) return failFillet(error.FilletRotatingTrajectory, "sweep has zero translation");
    for (st) |s| {
        if (@abs(s.angle_rad) > 1e-12) {
            return failFillet(error.FilletRotatingTrajectory, "fillet on rotating SE(3) sweeps is not supported");
        }
        const expect = st[0].translation.add(S.scale(s.v));
        if (s.translation.sub(expect).length() > 1e-9 * (1.0 + S.length())) {
            return failFillet(error.FilletRotatingTrajectory, "fillet requires a linear translation trajectory");
        }
    }

    var outer_out: std.ArrayList(ProfileEdgeSample2D) = .empty;
    defer outer_out.deinit(allocator);
    var count = try filletProfileLoop(allocator, src, src.outer, sel, fillet_hash, radius, angle_tol, &outer_out);

    var hole_bufs = try allocator.alloc(std.ArrayList(ProfileEdgeSample2D), src.holes.len);
    defer {
        for (hole_bufs) |*hb| hb.deinit(allocator);
        allocator.free(hole_bufs);
    }
    for (hole_bufs) |*hb| hb.* = .empty;
    const hole_loops = try allocator.alloc(ProfileLoop2D, src.holes.len);
    defer allocator.free(hole_loops);
    for (src.holes, 0..) |h, i| {
        count += try filletProfileLoop(allocator, src, h, sel, fillet_hash, radius, angle_tol, &hole_bufs[i]);
        hole_loops[i] = .{ .wire_id = "hole", .is_hole = true, .points = hole_bufs[i].items };
    }

    // Check if predicate also selects bottom cap (v = 0) or top cap (v = 1) dihedral edges (where |tz| < 0.001)
    var fillet_bot_cap = false;
    var fillet_top_cap = false;
    if (src.cap_ends and (sel.expr != null or sel.expr_h != 0)) {
        const pts = outer_out.items;
        const M = pts.len;
        const frame_nrm = src.frame_e1.cross(src.frame_e2).normalize();
        const step_bot = st[0];
        const step_top = st[st.len - 1];
        var area2: f64 = 0.0;
        for (0..M) |i| {
            const p = pts[i];
            const q = pts[(i + 1) % M];
            area2 += p.u * q.v - q.u * p.v;
        }
        const ccw = area2 > 0.0;

        for (0..M) |i| {
            const cur = pts[i];
            const next = pts[(i + 1) % M];
            const d = dir2(cur.u, cur.v, next.u, next.v);
            if (d[2] < 1e-12) continue;
            const nu = if (ccw) d[1] else -d[1];
            const nv = if (ccw) -d[0] else d[0];
            const n_lat = src.frame_e1.scale(nu).add(src.frame_e2.scale(nv)).normalize();
            const t_edge = src.frame_e1.scale(d[0]).add(src.frame_e2.scale(d[1])).normalize();
            const mid_u = 0.5 * (cur.u + next.u);
            const mid_v = 0.5 * (cur.v + next.v);
            const tid = TopoId.init(src.feature_hash, if (cur.curve_hash != 0) cur.curve_hash else src.sweep_branch_hash, SUBSHAPE_FACE, TopoFlags.ANALYTIC | TopoFlags.BOUNDARY, 0);

            if (!fillet_bot_cap) {
                const mid_bot = evalTrajectoryPoint(mid_u, mid_v, src.frame_p0, src.frame_e1, src.frame_e2, step_bot);
                const n_bis_bot = n_lat.sub(frame_nrm).normalize();
                if (sel.matches(mid_bot, n_bis_bot, t_edge, d[2], tid)) {
                    fillet_bot_cap = true;
                }
            }
            if (!fillet_top_cap) {
                const mid_top = evalTrajectoryPoint(mid_u, mid_v, src.frame_p0, src.frame_e1, src.frame_e2, step_top);
                const n_bis_top = n_lat.add(frame_nrm).normalize();
                if (sel.matches(mid_top, n_bis_top, t_edge, d[2], tid)) {
                    fillet_top_cap = true;
                }
            }
        }
    }

    if (fillet_bot_cap or fillet_top_cap) {
        const new_h = try rebuildSweepWithCapFillets(
            allocator,
            src,
            outer_out.items,
            hole_loops,
            fillet_hash,
            radius,
            angle_tol,
            fillet_bot_cap,
            fillet_top_cap,
        );
        solid_free(solid_h);
        return new_h;
    }

    if (count == 0) return solid_h; // predicate selected nothing: solid unchanged

    const new_h = sweepProfileLoopsSE3(
        memory.persistent_allocator,
        src.feature_hash,
        src.sweep_branch_hash,
        src.frame_p0,
        src.frame_e1,
        src.frame_e2,
        .{ .wire_id = "outer", .is_hole = false, .points = outer_out.items },
        hole_loops,
        st,
        src.cap_ends,
    ) catch return failFillet(error.FilletRadiusCollapse, "rebuilt filleted sweep is degenerate");

    solid_free(solid_h);
    return new_h;
}

fn rebuildSweepWithCapFillets(
    allocator: std.mem.Allocator,
    src: *const SweepSource,
    outer_pts: []const ProfileEdgeSample2D,
    hole_loops: []const ProfileLoop2D,
    fillet_hash: u64,
    radius: f64,
    angle_tol: f64,
    fillet_bot_cap: bool,
    fillet_top_cap: bool,
) FilletError!u64 {
    const M = outer_pts.len;
    if (M < 3) return failFillet(error.FilletRadiusCollapse, "degenerate outer profile loop");

    const step0 = src.steps[0];
    const step_last = src.steps[src.steps.len - 1];
    const S = step_last.translation.sub(step0.translation);
    const s_len = S.length();
    const req_z = (if (fillet_bot_cap) radius else 0.0) + (if (fillet_top_cap) radius else 0.0);
    if (req_z >= s_len * (1.0 - 1e-6)) {
        return failFillet(error.FilletRadiusCollapse, "cap fillet radius exceeds sweep depth");
    }

    var area2: f64 = 0.0;
    for (0..M) |i| {
        const p = outer_pts[i];
        const q = outer_pts[(i + 1) % M];
        area2 += p.u * q.v - q.u * p.v;
    }
    const ccw = area2 > 0.0;

    // Compute inward miter offset vector (miter_u[i], miter_v[i]) per outer vertex
    var miter_u = try allocator.alloc(f64, M);
    defer allocator.free(miter_u);
    var miter_v = try allocator.alloc(f64, M);
    defer allocator.free(miter_v);

    for (0..M) |i| {
        const prev = outer_pts[(i + M - 1) % M];
        const cur = outer_pts[i];
        const next = outer_pts[(i + 1) % M];
        const din = dir2(prev.u, prev.v, cur.u, cur.v);
        const dout = dir2(cur.u, cur.v, next.u, next.v);
        const nin_u = if (ccw) din[1] else -din[1];
        const nin_v = if (ccw) -din[0] else din[0];
        const nout_u = if (ccw) dout[1] else -dout[1];
        const nout_v = if (ccw) -dout[0] else dout[0];
        const bx = nin_u + nout_u;
        const by = nin_v + nout_v;
        const blen = @sqrt(bx * bx + by * by);
        const bu = if (blen > 1e-12) bx / blen else nout_u;
        const bv = if (blen > 1e-12) by / blen else nout_v;
        const cos_half = @max(0.25, bu * nout_u + bv * nout_v);
        miter_u[i] = -bu / cos_half;
        miter_v[i] = -bv / cos_half;
    }

    // Validate that full inset by `radius` does not invert any edge or collapse loop area
    var inset_area2: f64 = 0.0;
    for (0..M) |i| {
        const ni = (i + 1) % M;
        const pu0 = outer_pts[i].u + radius * miter_u[i];
        const pv0 = outer_pts[i].v + radius * miter_v[i];
        const pu1 = outer_pts[ni].u + radius * miter_u[ni];
        const pv1 = outer_pts[ni].v + radius * miter_v[ni];
        const orig_du = outer_pts[ni].u - outer_pts[i].u;
        const orig_dv = outer_pts[ni].v - outer_pts[i].v;
        if ((pu1 - pu0) * orig_du + (pv1 - pv0) * orig_dv <= 1e-9) {
            return failFillet(error.FilletRadiusCollapse, "cap fillet radius collapses profile edge");
        }
        inset_area2 += pu0 * pv1 - pu1 * pv0;
    }
    if (@abs(inset_area2) <= 1e-6 or (inset_area2 > 0.0) != ccw) {
        return failFillet(error.FilletRadiusCollapse, "cap fillet radius collapses profile area");
    }

    const CapStation = struct {
        v_frac: f64,
        inset: f64,
        is_fillet_span: bool,
    };
    const n_strip: usize = @max(4, @as(usize, @intFromFloat(@ceil((0.5 * std.math.pi) / @max(0.05, angle_tol)))));
    var stations: std.ArrayList(CapStation) = .empty;
    defer stations.deinit(allocator);

    if (fillet_bot_cap) {
        for (0..n_strip + 1) |k| {
            const phi = 0.5 * std.math.pi * (1.0 - @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(n_strip)));
            const z_off = radius * (1.0 - @sin(phi));
            const inset = radius * (1.0 - @cos(phi));
            try stations.append(allocator, .{
                .v_frac = z_off / s_len,
                .inset = inset,
                .is_fillet_span = (k < n_strip),
            });
        }
    } else {
        try stations.append(allocator, .{ .v_frac = 0.0, .inset = 0.0, .is_fillet_span = false });
    }

    if (fillet_top_cap) {
        for (0..n_strip + 1) |k| {
            const phi = 0.5 * std.math.pi * (@as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(n_strip)));
            const z_off = (s_len - radius) + radius * @sin(phi);
            const inset = radius * (1.0 - @cos(phi));
            try stations.append(allocator, .{
                .v_frac = z_off / s_len,
                .inset = inset,
                .is_fillet_span = (k < n_strip),
            });
        }
    } else {
        try stations.append(allocator, .{ .v_frac = 1.0, .inset = 0.0, .is_fillet_span = false });
    }

    const p_alloc = memory.persistent_allocator;
    const solid_id = next_solid_id;
    next_solid_id += 1;
    var solid = BRepSolid.init(p_alloc, solid_id);
    errdefer solid.deinit();
    solid.feature_hash = src.feature_hash;
    solid.genus = hole_loops.len;

    const K = stations.items.len;
    const total_loops = 1 + hole_loops.len;
    var loop_offsets = try allocator.alloc(u32, total_loops * K);
    defer allocator.free(loop_offsets);

    const frame_normal = src.frame_e1.cross(src.frame_e2).normalize();

    for (0..K) |k| {
        const st_k = stations.items[k];
        const step = TrajectoryStep{
            .v = st_k.v_frac,
            .translation = step0.translation.add(S.scale(st_k.v_frac)),
            .axis = Vec3d.init(0.0, 0.0, 1.0),
            .angle_rad = 0.0,
        };
        loop_offsets[0 * K + k] = @intCast(solid.vertices.items.len);
        for (outer_pts, 0..) |pt, i| {
            const u_in = pt.u + st_k.inset * miter_u[i];
            const v_in = pt.v + st_k.inset * miter_v[i];
            const wp = evalTrajectoryPoint(u_in, v_in, src.frame_p0, src.frame_e1, src.frame_e2, step);
            try solid.vertices.append(p_alloc, wp);
            try solid.normals.append(p_alloc, frame_normal);
        }
        for (hole_loops, 0..) |hl, h_idx| {
            loop_offsets[(1 + h_idx) * K + k] = @intCast(solid.vertices.items.len);
            for (hl.points) |pt| {
                const wp = evalTrajectoryPoint(pt.u, pt.v, src.frame_p0, src.frame_e1, src.frame_e2, step);
                try solid.vertices.append(p_alloc, wp);
                try solid.normals.append(p_alloc, frame_normal);
            }
        }
    }

    const k_fillet = 1.0 / radius;
    for (0..total_loops) |l_idx| {
        const pts = if (l_idx == 0) outer_pts else hole_loops[l_idx - 1].points;
        const is_hole = (l_idx > 0);
        const L = pts.len;

        var h_area2: f64 = 0.0;
        if (is_hole) {
            for (0..L) |mi| {
                const p_c = pts[mi];
                const p_n = pts[(mi + 1) % L];
                h_area2 += p_c.u * p_n.v - p_n.u * p_c.v;
            }
        }

        for (0..K - 1) |k| {
            const is_f_span = (l_idx == 0) and stations.items[k].is_fillet_span;
            for (0..L) |i| {
                const next_i = (i + 1) % L;
                const b0 = loop_offsets[l_idx * K + k] + @as(u32, @intCast(i));
                const b1 = loop_offsets[l_idx * K + k] + @as(u32, @intCast(next_i));
                const t0 = loop_offsets[l_idx * K + (k + 1)] + @as(u32, @intCast(i));
                const t1 = loop_offsets[l_idx * K + (k + 1)] + @as(u32, @intCast(next_i));

                const p_b0 = solid.vertices.items[b0];
                const p_b1 = solid.vertices.items[b1];
                const p_t0 = solid.vertices.items[t0];
                const cross_uv = p_b1.sub(p_b0).cross(p_t0.sub(p_b0));
                if (cross_uv.length() < 1e-10) {
                    return failFillet(error.FilletRadiusCollapse, "degenerate cap fillet strip triangle");
                }
                const out_n = if (!is_hole) cross_uv.normalize() else cross_uv.normalize().scale(-1.0);
                solid.normals.items[b0] = out_n;
                solid.normals.items[t0] = out_n;

                const base_chash = if (pts[i].curve_hash != 0) pts[i].curve_hash else src.sweep_branch_hash;
                var c_hash = base_chash;
                if (is_f_span) {
                    var hbuf: [16]u8 = undefined;
                    std.mem.writeInt(u64, hbuf[0..8], fillet_hash, .little);
                    std.mem.writeInt(u64, hbuf[8..16], base_chash, .little);
                    c_hash = std.hash.Wyhash.hash(0, &hbuf) & 0x3FFFFFFFFFFFFFFF;
                }
                const tid = TopoId.init(src.feature_hash, c_hash, SUBSHAPE_FACE, TopoFlags.ANALYTIC | TopoFlags.PRESERVE, 0);

                const k2d = pts[i].curvature_2d;
                const curv = if (is_f_span) FaceCurvature{
                    .k_min = @min(k2d, k_fillet),
                    .k_max = @max(k2d, k_fillet),
                    .k_gauss = k2d * k_fillet,
                    .k_mean = 0.5 * (k2d + k_fillet),
                } else FaceCurvature{
                    .k_min = 0.0,
                    .k_max = k2d,
                    .k_gauss = 0.0,
                    .k_mean = 0.5 * k2d,
                };

                if (!is_hole or h_area2 <= 0.0) {
                    try solid.addTriangle(b0, b1, t1, tid, curv);
                    try solid.addTriangle(b0, t1, t0, tid, curv);
                } else {
                    try solid.addTriangle(b0, t1, b1, tid, curv);
                    try solid.addTriangle(b0, t0, t1, tid, curv);
                }
            }
        }
    }

    // Triangulate bottom cap (station 0) and top cap (station K - 1) using their respective inset outer loops
    const cap_stations = [2]usize{ 0, K - 1 };
    for (cap_stations, 0..) |st_idx, cap_i| {
        const st_inset = stations.items[st_idx].inset;
        var outer_poly = try allocator.alloc(PolyVert2D, M);
        defer allocator.free(outer_poly);
        for (outer_pts, 0..) |pt, i| {
            outer_poly[i] = .{
                .u = pt.u + st_inset * miter_u[i],
                .v = pt.v + st_inset * miter_v[i],
                .orig_idx = @intCast(i),
            };
        }

        var hole_polys = try allocator.alloc([]PolyVert2D, hole_loops.len);
        defer {
            for (hole_polys) |hp| allocator.free(hp);
            allocator.free(hole_polys);
        }
        var cum_offset: u32 = @intCast(M);
        for (hole_loops, 0..) |hl, h_idx| {
            hole_polys[h_idx] = try allocator.alloc(PolyVert2D, hl.points.len);
            for (hl.points, 0..) |pt, i| {
                hole_polys[h_idx][i] = .{
                    .u = pt.u,
                    .v = pt.v,
                    .orig_idx = cum_offset + @as(u32, @intCast(i)),
                };
            }
            cum_offset += @intCast(hl.points.len);
        }

        var cap_tris: std.ArrayList([3]u32) = .empty;
        defer cap_tris.deinit(allocator);
        triangulatePolygonWithHoles2D(allocator, outer_poly, hole_polys, &cap_tris) catch {
            return failFillet(error.FilletRadiusCollapse, "cap triangulation failed after cap fillet inset");
        };

        const mapIdx = struct {
            fn f(local_idx: u32, station_k: usize, num_k: usize, outer_len: usize, holes_slice: []const ProfileLoop2D, offsets: []const u32) u32 {
                if (local_idx < outer_len) return offsets[0 * num_k + station_k] + local_idx;
                var rem = local_idx - @as(u32, @intCast(outer_len));
                for (holes_slice, 0..) |hl, hi| {
                    const hlen: u32 = @intCast(hl.points.len);
                    if (rem < hlen) return offsets[(1 + hi) * num_k + station_k] + rem;
                    rem -= hlen;
                }
                return offsets[station_k];
            }
        }.f;

        const cap_tid = TopoId.init(src.feature_hash, src.sweep_branch_hash, SUBSHAPE_FACE, TopoFlags.ANALYTIC | TopoFlags.BOUNDARY, 0);
        const flat_curv = FaceCurvature{};
        for (cap_tris.items) |tri| {
            const v0 = mapIdx(tri[0], st_idx, K, M, hole_loops, loop_offsets);
            const v1 = mapIdx(tri[1], st_idx, K, M, hole_loops, loop_offsets);
            const v2 = mapIdx(tri[2], st_idx, K, M, hole_loops, loop_offsets);
            if (cap_i == 0) {
                try solid.addTriangle(v0, v2, v1, cap_tid, flat_curv);
            } else {
                try solid.addTriangle(v0, v1, v2, cap_tid, flat_curv);
            }
        }
    }

    const handle: u64 = (@as(u64, 0b00) << 62) | @as(u64, solid_id);
    try solid_brep_store.put(handle, solid);
    return handle;
}

/// CDML-facing wrapper: compiles `edge_predicate_str` in predicate context against document variables.
pub fn applyEdgePredicateFillet(
    allocator: std.mem.Allocator,
    solid_h: u64,
    fillet_feature_hash: u64,
    edge_predicate_str: []const u8,
    radius_val: f64,
    angle_tol: f64,
    var_indices: ?*const std.StringHashMap(u32),
    var_values: []const f64,
) !u64 {
    var pred_map = std.StringHashMap(u32).init(allocator);
    defer pred_map.deinit();
    if (var_indices) |vi| {
        var it = vi.iterator();
        while (it.next()) |entry| try pred_map.put(entry.key_ptr.*, entry.value_ptr.* + 15);
    }
    const names = [_][]const u8{ "x", "y", "z", "nx", "ny", "nz", "tx", "ty", "tz", "k_min", "k_max", "k_gauss", "k_mean", "area", "length" };
    for (names, 0..) |nm, i| try pred_map.put(nm, @intCast(i));

    var maybe_pred: ?autodiff.Expression = null;
    defer if (maybe_pred) |*p| p.deinit();
    if (edge_predicate_str.len > 0) {
        maybe_pred = try autodiff.compileExpressionWithContext(allocator, edge_predicate_str, .predicate, &pred_map);
    }

    const vars = try allocator.alloc(f64, 15 + var_values.len);
    defer allocator.free(vars);
    @memset(vars, 0.0);
    @memcpy(vars[15..], var_values);

    const sel = EdgeSelector{ .expr = if (maybe_pred) |*p| p else null, .vars = vars };
    return filletSweptSolid(allocator, solid_h, fillet_feature_hash, &sel, radius_val, angle_tol);
}

fn computeTriNormal(solid: *const BRepSolid, tri_idx: usize) Vec3d {
    const idx0 = solid.indices.items[tri_idx * 3];
    const idx1 = solid.indices.items[tri_idx * 3 + 1];
    const idx2 = solid.indices.items[tri_idx * 3 + 2];
    const p0 = solid.vertices.items[idx0];
    const p1 = solid.vertices.items[idx1];
    const p2 = solid.vertices.items[idx2];
    return p1.sub(p0).cross(p2.sub(p0)).normalize();
}

// ============================================================================
// Lazy CSG Node & Real Hybrid B-Rep / Implicit CSG Evaluation (§9)
// ============================================================================

pub const CsgNode = struct {
    op: u32, // 0 = Union, 1 = Subtract (Cut), 2 = Intersect
    left: u64,
    right: u64,
    preserve_brep_tags: bool = true,
    collar_tol: f64 = 1e-6,
};

pub const RegionAnalyticalSolid = struct {
    allocator: std.mem.Allocator,
    exprs: []autodiff.Expression,
    var_values: []f64,

    pub fn deinit(self: *RegionAnalyticalSolid) void {
        for (self.exprs) |*e| e.deinit();
        self.allocator.free(self.exprs);
        self.allocator.free(self.var_values);
    }

    pub fn evalSignedDistance(self: *const RegionAnalyticalSolid, pt: Vec3d) f64 {
        var ev_buf: [64]f64 = undefined;
        const total = 3 + self.var_values.len;
        if (total > ev_buf.len) return 1.0;
        ev_buf[0] = pt.x;
        ev_buf[1] = pt.y;
        ev_buf[2] = pt.z;
        @memcpy(ev_buf[3..total], self.var_values);
        var max_f: f64 = -1e30;
        for (self.exprs) |*e| {
            const f_i = -e.evalScalar(ev_buf[0..total]);
            if (f_i > max_f) max_f = f_i;
        }
        return max_f;
    }
};

var next_solid_id: u32 = 1;
pub var solid_brep_store: std.AutoHashMap(u64, BRepSolid) = std.AutoHashMap(u64, BRepSolid).init(memory.persistent_allocator);
pub var csg_store: std.AutoHashMap(u64, CsgNode) = std.AutoHashMap(u64, CsgNode).init(memory.persistent_allocator);
pub var region_solid_store: std.AutoHashMap(u64, RegionAnalyticalSolid) = std.AutoHashMap(u64, RegionAnalyticalSolid).init(memory.persistent_allocator);

/// Evaluates a continuous signed distance to a solid handle (`<= 0` inside, `> 0` outside)
pub fn evalSolidSignedDistance(solid_h: u64, pt: Vec3d) f64 {
    const tag = solid_h >> 62;
    if (tag == 0b10) {
        // Implicit field solid: evaluate exact scalar expression F(x,y,z) bounded continuously by domain box
        if (implicit_field.implicit_store.get(solid_h)) |imp| {
            const dx_dom = @max(imp.bbox_min.x - pt.x, pt.x - imp.bbox_max.x);
            const dy_dom = @max(imp.bbox_min.y - pt.y, pt.y - imp.bbox_max.y);
            const dz_dom = @max(imp.bbox_min.z - pt.z, pt.z - imp.bbox_max.z);
            const d_dom = @max(dx_dom, @max(dy_dom, dz_dom));
            if (d_dom > 5.0) return d_dom;
            const f_val = autodiff.expr_eval(imp.scalar_expr_h, &[3]f64{ pt.x, pt.y, pt.z }, 3, null);
            return @max(f_val, d_dom);
        }
    } else if (tag == 0b01) {
        if (csg_store.get(solid_h)) |node| {
            // Short-circuit when right operand is an O(1) analytical/implicit field and determines outside/inside sign
            const is_fast_b = ((node.right >> 62) == 0b10) or region_solid_store.contains(node.right);
            const is_fast_a = ((node.left >> 62) == 0b10) or region_solid_store.contains(node.left);
            if (is_fast_b and !is_fast_a) {
                const fb = evalSolidSignedDistance(node.right, pt);
                const tol_b: f64 = if (region_solid_store.contains(node.right)) 2.5 else 0.05;
                if (node.op == 1 and -fb >= -tol_b) return @max(0.0, -fb);
                if (node.op == 2 and fb >= -tol_b) return @max(0.0, fb);
                if (node.op == 0 and fb <= tol_b) return @min(0.0, fb);
                const fa = evalSolidSignedDistance(node.left, pt);
                return switch (node.op) {
                    0 => @min(fa, fb),
                    1 => @max(fa, -fb),
                    2 => @max(fa, fb),
                    else => fa,
                };
            }
            const fa = evalSolidSignedDistance(node.left, pt);
            if (node.op == 1 and fa > 1e-5) return fa;
            if (node.op == 2 and fa > 1e-5) return fa;
            if (node.op == 0 and fa < -1e-5) return fa;
            const fb = evalSolidSignedDistance(node.right, pt);
            return switch (node.op) {
                0 => @min(fa, fb), // union
                1 => @max(fa, -fb), // subtract A \ B
                2 => @max(fa, fb), // intersect A n B
                else => fa,
            };
        }
    }

    // Analytic region B-Rep solid: evaluate exact conjunction max_i(-f_i(x,y,z)) in O(1) time
    if (region_solid_store.getPtr(solid_h)) |reg| {
        return reg.evalSignedDistance(pt);
    }

    // B-Rep solid: evaluate continuous signed distance via ray-parity + closest point on mesh
    if (solid_brep_store.getPtr(solid_h)) |brep| {
        return evalPointInBrepMesh(brep, pt);
    }
    return 1.0;
}

inline fn vec3LenSq(v: Vec3d) f64 {
    return v.dot(v);
}

fn pointToTriangleDistSq(pt: Vec3d, a: Vec3d, b: Vec3d, c: Vec3d) f64 {
    const ab = b.sub(a);
    const ac = c.sub(a);
    const ap = pt.sub(a);
    const d1 = ab.dot(ap);
    const d2 = ac.dot(ap);
    if (d1 <= 0.0 and d2 <= 0.0) return vec3LenSq(ap);

    const bp = pt.sub(b);
    const d3 = ab.dot(bp);
    const d4 = ac.dot(bp);
    if (d3 >= 0.0 and d4 <= d3) return vec3LenSq(bp);

    const vc = d1 * d4 - d3 * d2;
    if (vc <= 0.0 and d1 >= 0.0 and d3 <= 0.0) {
        const v = d1 / (d1 - d3);
        return vec3LenSq(pt.sub(a.add(ab.scale(v))));
    }

    const cp = pt.sub(c);
    const d5 = ab.dot(cp);
    const d6 = ac.dot(cp);
    if (d6 >= 0.0 and d5 <= d6) return vec3LenSq(cp);

    const vb = d5 * d2 - d1 * d6;
    if (vb <= 0.0 and d2 >= 0.0 and d6 <= 0.0) {
        const w = d2 / (d2 - d6);
        return vec3LenSq(pt.sub(a.add(ac.scale(w))));
    }

    const va = d3 * d6 - d5 * d4;
    if (va <= 0.0 and (d4 - d3) >= 0.0 and (d5 - d6) >= 0.0) {
        const w = (d4 - d3) / ((d4 - d3) + (d5 - d6));
        return vec3LenSq(pt.sub(b.add(c.sub(b).scale(w))));
    }

    const denom = 1.0 / (va + vb + vc);
    const v = vb * denom;
    const w = vc * denom;
    const closest = a.add(ab.scale(v)).add(ac.scale(w));
    return vec3LenSq(pt.sub(closest));
}

fn evalPointInBrepMeshLinear(brep: *const BRepSolid, pt: Vec3d) f64 {
    if (brep.vertices.items.len == 0) return 1.0;
    var min_p = Vec3d.init(1e30, 1e30, 1e30);
    var max_p = Vec3d.init(-1e30, -1e30, -1e30);
    for (brep.vertices.items) |v| {
        if (v.x < min_p.x) min_p.x = v.x;
        if (v.y < min_p.y) min_p.y = v.y;
        if (v.z < min_p.z) min_p.z = v.z;
        if (v.x > max_p.x) max_p.x = v.x;
        if (v.y > max_p.y) max_p.y = v.y;
        if (v.z > max_p.z) max_p.z = v.z;
    }
    const dx_box = @max(0.0, @max(min_p.x - pt.x, pt.x - max_p.x));
    const dy_box = @max(0.0, @max(min_p.y - pt.y, pt.y - max_p.y));
    const dz_box = @max(0.0, @max(min_p.z - pt.z, pt.z - max_p.z));
    const d_box = @sqrt(dx_box * dx_box + dy_box * dy_box + dz_box * dz_box);
    if (d_box > 3.0) {
        return d_box;
    }

    // Cast perturbed +X ray to count intersections and compute closest surface distance
    const dir = Vec3d.init(1.0, 0.000137, 0.000293).normalize();
    const tri_count = brep.indices.items.len / 3;
    var hits: usize = 0;
    var min_dist_sq: f64 = 16.0;
    for (0..tri_count) |t| {
        const idx0 = brep.indices.items[t * 3];
        const idx1 = brep.indices.items[t * 3 + 1];
        const idx2 = brep.indices.items[t * 3 + 2];
        const p0 = brep.vertices.items[idx0];
        const p1 = brep.vertices.items[idx1];
        const p2 = brep.vertices.items[idx2];

        const t_min_x = @min(p0.x, @min(p1.x, p2.x));
        const t_max_x = @max(p0.x, @max(p1.x, p2.x));
        const t_min_y = @min(p0.y, @min(p1.y, p2.y));
        const t_max_y = @max(p0.y, @max(p1.y, p2.y));
        const t_min_z = @min(p0.z, @min(p1.z, p2.z));
        const t_max_z = @max(p0.z, @max(p1.z, p2.z));

        const dx_tri = @max(0.0, @max(t_min_x - pt.x, pt.x - t_max_x));
        const dy_tri = @max(0.0, @max(t_min_y - pt.y, pt.y - t_max_y));
        const dz_tri = @max(0.0, @max(t_min_z - pt.z, pt.z - t_max_z));
        if (dx_tri * dx_tri + dy_tri * dy_tri + dz_tri * dz_tri < min_dist_sq) {
            const dsq = pointToTriangleDistSq(pt, p0, p1, p2);
            if (dsq < min_dist_sq) min_dist_sq = dsq;
        }

        if (d_box > 1e-5) continue;
        if (t_max_x < pt.x or pt.y < t_min_y - 0.1 or pt.y > t_max_y + 0.01 or pt.z < t_min_z - 0.1 or pt.z > t_max_z + 0.01) continue;

        const e1 = p1.sub(p0);
        const e2 = p2.sub(p0);
        const h = dir.cross(e2);
        const a = e1.dot(h);
        if (@abs(a) < 1e-12) continue;
        const f = 1.0 / a;
        const s = pt.sub(p0);
        const u = f * s.dot(h);
        if (u < 0.0 or u > 1.0) continue;
        const q = s.cross(e1);
        const v = f * dir.dot(q);
        if (v < 0.0 or u + v > 1.0) continue;
        const dist = f * e2.dot(q);
        if (dist > 1e-7) hits += 1;
    }
    const sign: f64 = if (d_box <= 1e-5 and (hits % 2) == 1) -1.0 else 1.0;
    return sign * @max(1e-9, @sqrt(min_dist_sq));
}

fn evalPointInBrepMesh(brep: *BRepSolid, pt: Vec3d) f64 {
    if (brep.getOrBuildBvh()) |bvh| {
        return bvh.evalSignedDist(pt);
    }
    return evalPointInBrepMeshLinear(brep, pt);
}

const CsgVertData = struct {
    pos: Vec3d,
    nrm: Vec3d,
};

fn hashCsgWeldKey(pos: Vec3d, nrm: Vec3d) u64 {
    const qx: i64 = @intFromFloat(@round(pos.x * 1e5));
    const qy: i64 = @intFromFloat(@round(pos.y * 1e5));
    const qz: i64 = @intFromFloat(@round(pos.z * 1e5));
    const nx: i64 = @intFromFloat(@round(nrm.x * 50.0));
    const ny: i64 = @intFromFloat(@round(nrm.y * 50.0));
    const nz: i64 = @intFromFloat(@round(nrm.z * 50.0));
    var buf: [48]u8 = undefined;
    std.mem.writeInt(i64, buf[0..8], qx, .little);
    std.mem.writeInt(i64, buf[8..16], qy, .little);
    std.mem.writeInt(i64, buf[16..24], qz, .little);
    std.mem.writeInt(i64, buf[24..32], nx, .little);
    std.mem.writeInt(i64, buf[32..40], ny, .little);
    std.mem.writeInt(i64, buf[40..48], nz, .little);
    return std.hash.Wyhash.hash(0, &buf);
}

fn addWeldedCsgVertex(
    out: *BRepSolid,
    allocator: std.mem.Allocator,
    weld_map: *std.AutoHashMap(u64, u32),
    v: CsgVertData,
) !u32 {
    const key = hashCsgWeldKey(v.pos, v.nrm);
    if (weld_map.get(key)) |existing_idx| {
        if (vec3LenSq(out.vertices.items[existing_idx].sub(v.pos)) < 1e-8) {
            return existing_idx;
        }
    }
    const new_idx: u32 = @intCast(out.vertices.items.len);
    try out.vertices.append(allocator, v.pos);
    try out.normals.append(allocator, v.nrm);
    try weld_map.put(key, new_idx);
    return new_idx;
}

fn addWeldedCsgTriangle(
    out: *BRepSolid,
    allocator: std.mem.Allocator,
    weld_map: *std.AutoHashMap(u64, u32),
    v0: CsgVertData,
    v1: CsgVertData,
    v2: CsgVertData,
    invert: bool,
    tid: TopoId,
    curv: FaceCurvature,
) !void {
    if (vec3LenSq(v1.pos.sub(v0.pos).cross(v2.pos.sub(v0.pos))) < 1e-18) return;
    const idx0 = try addWeldedCsgVertex(out, allocator, weld_map, v0);
    const idx1 = try addWeldedCsgVertex(out, allocator, weld_map, v1);
    const idx2 = try addWeldedCsgVertex(out, allocator, weld_map, v2);
    if (idx0 == idx1 or idx1 == idx2 or idx2 == idx0) return;
    if (invert) {
        try out.addTriangle(idx0, idx2, idx1, tid, curv);
    } else {
        try out.addTriangle(idx0, idx1, idx2, tid, curv);
    }
}

/// Finds the zero-crossing of `s(x) = sign_mul * evalSolidSignedDistance(other_h, x) + collar = 0`
/// along edge `(va, vb)` via safeguarded secant/bisection root-finding with canonical endpoint ordering.
fn findEdgeZeroCrossing(
    other_h: u64,
    va: CsgVertData,
    sa: f64,
    vb: CsgVertData,
    sb: f64,
    sign_mul: f64,
    collar: f64,
) CsgVertData {
    // Canonicalize endpoint ordering lexicographically so shared edges between adjacent triangles
    // produce bit-identical intersection points regardless of traversal direction.
    const swap = if (va.pos.x != vb.pos.x)
        va.pos.x > vb.pos.x
    else if (va.pos.y != vb.pos.y)
        va.pos.y > vb.pos.y
    else
        va.pos.z > vb.pos.z;

    const p0 = if (swap) vb.pos else va.pos;
    const n0 = if (swap) vb.nrm else va.nrm;
    const f0 = if (swap) sb else sa;
    const p1 = if (swap) va.pos else vb.pos;
    const n1 = if (swap) va.nrm else vb.nrm;
    const f1 = if (swap) sa else sb;

    var t_lo: f64 = 0.0;
    var t_hi: f64 = 1.0;
    var flo = f0;
    var fhi = f1;
    const denom = @abs(f0) + @abs(f1);
    var t_cur: f64 = if (denom > 1e-15) std.math.clamp(@abs(f0) / denom, 0.02, 0.98) else 0.5;

    for (0..14) |iter| {
        const pt = p0.add(p1.sub(p0).scale(t_cur));
        const fm = sign_mul * evalSolidSignedDistance(other_h, pt) + collar;
        if (@abs(fm) < 1e-7) break;
        const prev_span = t_hi - t_lo;
        if ((flo >= 0.0 and fm >= 0.0) or (flo < 0.0 and fm < 0.0)) {
            t_lo = t_cur;
            flo = fm;
            // Illinois anti-stagnation: scale opposite endpoint weight when same side repeats
            fhi *= 0.5;
        } else {
            t_hi = t_cur;
            fhi = fm;
            flo *= 0.5;
        }
        if (t_hi - t_lo < 1e-9) break;
        const span_d = @abs(flo) + @abs(fhi);
        const use_bisect = (iter % 3 == 2) or ((t_hi - t_lo) > 0.75 * prev_span);
        const next_t = if (!use_bisect and span_d > 1e-15)
            t_lo + (t_hi - t_lo) * (@abs(flo) / span_d)
        else
            0.5 * (t_lo + t_hi);
        // Safeguard step within the bracket [t_lo, t_hi]
        const margin = 0.02 * (t_hi - t_lo);
        t_cur = std.math.clamp(next_t, t_lo + margin, t_hi - margin);
    }

    const pos = p0.add(p1.sub(p0).scale(t_cur));
    // Snap grazing edge-vertex intersections within max(1e-4 mm, 0.5% of edge length capped at 0.02 mm)
    // directly onto the canonical endpoint so neither adjacent triangle emits a needle sliver.
    const edge_len = @sqrt(vec3LenSq(p1.sub(p0)));
    const snap_r = @min(0.02, @max(1e-4, 0.005 * edge_len));
    const snap_r_sq = snap_r * snap_r;
    if (vec3LenSq(pos.sub(p0)) <= snap_r_sq) {
        return .{ .pos = p0, .nrm = n0 };
    }
    if (vec3LenSq(pos.sub(p1)) <= snap_r_sq) {
        return .{ .pos = p1, .nrm = n1 };
    }
    const nrm = n0.scale(1.0 - t_cur).add(n1.scale(t_cur)).normalize();
    return .{ .pos = pos, .nrm = nrm };
}

fn evalSolidBoxCanStraddleZero(other_h: u64, bmin: Vec3d, bmax: Vec3d, collar: f64) bool {
    const tag = other_h >> 62;
    if (tag == 0b10) {
        if (implicit_field.implicit_store.get(other_h)) |imp| {
            if (bmax.x < imp.bbox_min.x - collar or bmin.x > imp.bbox_max.x + collar or
                bmax.y < imp.bbox_min.y - collar or bmin.y > imp.bbox_max.y + collar or
                bmax.z < imp.bbox_min.z - collar or bmin.z > imp.bbox_max.z + collar)
            {
                return false;
            }
            const dx_lo = @max(imp.bbox_min.x - bmax.x, bmin.x - imp.bbox_max.x);
            const dy_lo = @max(imp.bbox_min.y - bmax.y, bmin.y - imp.bbox_max.y);
            const dz_lo = @max(imp.bbox_min.z - bmax.z, bmin.z - imp.bbox_max.z);
            const d_dom_min = @max(dx_lo, @max(dy_lo, dz_lo));
            if (d_dom_min > collar) return false;

            const dx_hi = @max(imp.bbox_min.x - bmin.x, bmax.x - imp.bbox_max.x);
            const dy_hi = @max(imp.bbox_min.y - bmin.y, bmax.y - imp.bbox_max.y);
            const dz_hi = @max(imp.bbox_min.z - bmin.z, bmax.z - imp.bbox_max.z);
            const d_dom_max = @max(dx_hi, @max(dy_hi, dz_hi));

            const ivs = [3]autodiff.Interval{
                autodiff.Interval.init(bmin.x, bmax.x),
                autodiff.Interval.init(bmin.y, bmax.y),
                autodiff.Interval.init(bmin.z, bmax.z),
            };
            const raw = autodiff.expr_eval_interval(imp.scalar_expr_h, &ivs);
            const f_min = @max(raw.min, d_dom_min);
            const f_max = @max(raw.max, d_dom_max);
            return f_min <= collar and f_max >= -collar;
        }
    } else if (tag == 0b01) {
        if (solid_brep_store.getPtr(other_h)) |csg_brep| {
            var cmin = Vec3d.init(1e30, 1e30, 1e30);
            var cmax = Vec3d.init(-1e30, -1e30, -1e30);
            if (csg_brep.getOrBuildBvh()) |bvh| {
                cmin = bvh.nodes[0].min;
                cmax = bvh.nodes[0].max;
            } else {
                for (csg_brep.vertices.items) |v| {
                    cmin.x = @min(cmin.x, v.x);
                    cmin.y = @min(cmin.y, v.y);
                    cmin.z = @min(cmin.z, v.z);
                    cmax.x = @max(cmax.x, v.x);
                    cmax.y = @max(cmax.y, v.y);
                    cmax.z = @max(cmax.z, v.z);
                }
            }
            if (bmax.x < cmin.x - collar or bmin.x > cmax.x + collar or
                bmax.y < cmin.y - collar or bmin.y > cmax.y + collar or
                bmax.z < cmin.z - collar or bmin.z > cmax.z + collar)
            {
                return false;
            }
        }
        if (csg_store.get(other_h)) |node| {
            return evalSolidBoxCanStraddleZero(node.left, bmin, bmax, collar) or
                (node.right != 0 and evalSolidBoxCanStraddleZero(node.right, bmin, bmax, collar));
        }
    } else if (solid_brep_store.getPtr(other_h)) |other_brep| {
        if (other_brep.getOrBuildBvh()) |bvh| {
            return bvh.boxCanStraddle(bmin, bmax, collar);
        }
        const tri_count = other_brep.indices.items.len / 3;
        for (0..tri_count) |t| {
            const p0 = other_brep.vertices.items[other_brep.indices.items[t * 3 + 0]];
            const p1 = other_brep.vertices.items[other_brep.indices.items[t * 3 + 1]];
            const p2 = other_brep.vertices.items[other_brep.indices.items[t * 3 + 2]];
            const t_min_x = @min(p0.x, @min(p1.x, p2.x)) - collar;
            const t_max_x = @max(p0.x, @max(p1.x, p2.x)) + collar;
            if (bmax.x < t_min_x or bmin.x > t_max_x) continue;
            const t_min_y = @min(p0.y, @min(p1.y, p2.y)) - collar;
            const t_max_y = @max(p0.y, @max(p1.y, p2.y)) + collar;
            if (bmax.y < t_min_y or bmin.y > t_max_y) continue;
            const t_min_z = @min(p0.z, @min(p1.z, p2.z)) - collar;
            const t_max_z = @max(p0.z, @max(p1.z, p2.z)) + collar;
            if (bmax.z < t_min_z or bmin.z > t_max_z) continue;
            return true;
        }
        return false;
    }
    return false;
}

fn getCsgMaxBisectDepth(other_h: u64) u8 {
    if (other_h == 0) return 0;
    const tag = other_h >> 62;
    if (tag == 0b10) return 16;
    if (tag == 0b01) return 6;
    if (solid_brep_store.getPtr(other_h)) |brep| {
        const tri_count = brep.indices.items.len / 3;
        if (tri_count <= 12_000) return 10;
        if (tri_count <= 40_000) return 6;
        return 3;
    }
    return 4;
}

fn getCsgSeamTargetEdge(other_h: u64) f64 {
    if (other_h == 0) return 1.5;
    if ((other_h >> 62) == 0b10) {
        if (implicit_field.implicit_store.get(other_h)) |imp| {
            const sx = imp.bbox_max.x - imp.bbox_min.x;
            const sy = imp.bbox_max.y - imp.bbox_min.y;
            const sz = imp.bbox_max.z - imp.bbox_min.z;
            const min_dim = @max(1.0, @min(sx, @min(sy, sz)));
            const grid_n = @as(f64, @floatFromInt(@as(u32, 1) << imp.octree_depth));
            return std.math.clamp(min_dim / grid_n, 0.9, 2.2);
        }
    }
    if (solid_brep_store.getPtr(other_h)) |brep| {
        const tri_count = brep.indices.items.len / 3;
        if (brep.vertices.items.len > 0 and tri_count > 0) {
            if (tri_count > 40_000) return 4.0;
            var bmin = Vec3d.init(1e30, 1e30, 1e30);
            var bmax = Vec3d.init(-1e30, -1e30, -1e30);
            if (brep.getOrBuildBvh()) |bvh| {
                bmin = bvh.nodes[0].min;
                bmax = bvh.nodes[0].max;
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
            const sx = bmax.x - bmin.x;
            const sy = bmax.y - bmin.y;
            const sz = bmax.z - bmin.z;
            const min_dim = @max(1.0, @min(sx, @min(sy, sz)));

            // Sample up to 64 triangles of `brep` to size seam bisection to fine B-Rep features (e.g. thread pitch)
            const stride = @max(@as(usize, 1), tri_count / 64);
            var edge_sum: f64 = 0.0;
            var edge_n: usize = 0;
            var ti: usize = 0;
            while (ti < tri_count and edge_n < 192) : (ti += stride) {
                const pa = brep.vertices.items[brep.indices.items[ti * 3 + 0]];
                const pb = brep.vertices.items[brep.indices.items[ti * 3 + 1]];
                const pc = brep.vertices.items[brep.indices.items[ti * 3 + 2]];
                edge_sum += pb.sub(pa).length() + pc.sub(pb).length() + pa.sub(pc).length();
                edge_n += 3;
            }
            const mean_edge = if (edge_n > 0) edge_sum / @as(f64, @floatFromInt(edge_n)) else min_dim / 10.0;
            return std.math.clamp(@min(min_dim / 10.0, mean_edge * 0.85), 0.35, 2.2);
        }
    }
    return 1.5;
}

pub const DegenerateContactKind = enum {
    none,
    coplanar_overlap,
    tangent_contact,
    vertex_touch,
};

pub fn triAspectRatio(a: Vec3d, b: Vec3d, c: Vec3d) f64 {
    const l0 = b.sub(a).length();
    const l1 = c.sub(b).length();
    const l2 = a.sub(c).length();
    const l_max = @max(l0, @max(l1, l2));
    if (l_max <= 1e-14) return 1.0;
    const area2 = b.sub(a).cross(c.sub(a)).length(); // 2 * Area
    if (area2 <= 1e-16) return 1e30;
    const min_alt = area2 / l_max;
    return l_max / min_alt;
}

fn tri2dPointInTri(px: f64, py: f64, ax: f64, ay: f64, bx: f64, by: f64, cx: f64, cy: f64, eps: f64) bool {
    const s1 = (bx - ax) * (py - ay) - (by - ay) * (px - ax);
    const s2 = (cx - bx) * (py - by) - (cy - by) * (px - bx);
    const s3 = (ax - cx) * (py - cy) - (ay - cy) * (px - cx);
    const all_pos = (s1 >= -eps and s2 >= -eps and s3 >= -eps);
    const all_neg = (s1 <= eps and s2 <= eps and s3 <= eps);
    return all_pos or all_neg;
}

fn seg2dCross(ax: f64, ay: f64, bx: f64, by: f64, cx: f64, cy: f64) f64 {
    return (bx - ax) * (cy - ay) - (by - ay) * (cx - ax);
}

fn trisCoplanar2DOverlap(a0: Vec3d, a1: Vec3d, a2: Vec3d, b0: Vec3d, b1: Vec3d, b2: Vec3d, nrm: Vec3d) bool {
    // Project onto the dominant orthogonal plane to avoid coordinate degeneracy
    const ax = @abs(nrm.x);
    const ay = @abs(nrm.y);
    const az = @abs(nrm.z);
    const drop_axis: u8 = if (ax >= ay and ax >= az) 0 else if (ay >= az) 1 else 2;
    const proj = struct {
        fn p2(v: Vec3d, drop: u8) [2]f64 {
            return switch (drop) {
                0 => .{ v.y, v.z },
                1 => .{ v.x, v.z },
                else => .{ v.x, v.y },
            };
        }
    }.p2;

    const pa = [3][2]f64{ proj(a0, drop_axis), proj(a1, drop_axis), proj(a2, drop_axis) };
    const pb = [3][2]f64{ proj(b0, drop_axis), proj(b1, drop_axis), proj(b2, drop_axis) };
    const eps = 1e-6;

    // Centroids and vertices containment (counts only genuine interior overlap, or multi-point coincidence)
    const ca = [2]f64{ (pa[0][0] + pa[1][0] + pa[2][0]) / 3.0, (pa[0][1] + pa[1][1] + pa[2][1]) / 3.0 };
    const cb = [2]f64{ (pb[0][0] + pb[1][0] + pb[2][0]) / 3.0, (pb[0][1] + pb[1][1] + pb[2][1]) / 3.0 };
    if (tri2dPointInTri(ca[0], ca[1], pb[0][0], pb[0][1], pb[1][0], pb[1][1], pb[2][0], pb[2][1], -eps)) return true;
    if (tri2dPointInTri(cb[0], cb[1], pa[0][0], pa[0][1], pa[1][0], pa[1][1], pa[2][0], pa[2][1], -eps)) return true;

    for (pa) |pt| {
        if (tri2dPointInTri(pt[0], pt[1], pb[0][0], pb[0][1], pb[1][0], pb[1][1], pb[2][0], pb[2][1], -eps)) return true;
    }
    for (pb) |pt| {
        if (tri2dPointInTri(pt[0], pt[1], pa[0][0], pa[0][1], pa[1][0], pa[1][1], pa[2][0], pa[2][1], -eps)) return true;
    }

    // Proper edge-edge crossings or edge-midpoint overlaps
    for (0..3) |i| {
        const ae0 = pa[i];
        const ae1 = pa[(i + 1) % 3];
        const mid_a = [2]f64{ 0.5 * (ae0[0] + ae1[0]), 0.5 * (ae0[1] + ae1[1]) };
        if (tri2dPointInTri(mid_a[0], mid_a[1], pb[0][0], pb[0][1], pb[1][0], pb[1][1], pb[2][0], pb[2][1], -eps)) return true;
        for (0..3) |j| {
            const be0 = pb[j];
            const be1 = pb[(j + 1) % 3];
            const d1 = seg2dCross(be0[0], be0[1], be1[0], be1[1], ae0[0], ae0[1]);
            const d2 = seg2dCross(be0[0], be0[1], be1[0], be1[1], ae1[0], ae1[1]);
            const d3 = seg2dCross(ae0[0], ae0[1], ae1[0], ae1[1], be0[0], be0[1]);
            const d4 = seg2dCross(ae0[0], ae0[1], ae1[0], ae1[1], be1[0], be1[1]);
            if (((d1 > eps and d2 < -eps) or (d1 < -eps and d2 > eps)) and
                ((d3 > eps and d4 < -eps) or (d3 < -eps and d4 > eps)))
            {
                return true;
            }
        }
    }
    return false;
}

/// Epsilon-band geometric guard detecting coplanar face overlaps, tangent contacts,
/// and zero-thickness vertex touches when two B-Rep operands graze with zero volumetric penetration.
pub fn detectDegenerateBooleanContact(lm: *const BRepSolid, rm: *const BRepSolid, op: u32) DegenerateContactKind {
    _ = op;
    const COPLANAR_NRM_DOT: f64 = 1.0 - 1e-7;
    const COPLANAR_DIST_EPS: f64 = 1e-5;
    const TANGENT_GAP_EPS: f64 = 1e-5;
    const VERTEX_TOUCH_EPS: f64 = 1e-6;
    const INTERIOR_PENETRATION_EPS: f64 = 1e-4;

    if (lm.vertices.items.len == 0 or rm.vertices.items.len == 0) return .none;
    if (lm.indices.items.len < 3 or rm.indices.items.len < 3) return .none;

    var min_a = Vec3d.init(1e30, 1e30, 1e30);
    var max_a = Vec3d.init(-1e30, -1e30, -1e30);
    for (lm.vertices.items) |v| {
        min_a.x = @min(min_a.x, v.x);
        min_a.y = @min(min_a.y, v.y);
        min_a.z = @min(min_a.z, v.z);
        max_a.x = @max(max_a.x, v.x);
        max_a.y = @max(max_a.y, v.y);
        max_a.z = @max(max_a.z, v.z);
    }

    var min_b = Vec3d.init(1e30, 1e30, 1e30);
    var max_b = Vec3d.init(-1e30, -1e30, -1e30);
    for (rm.vertices.items) |v| {
        min_b.x = @min(min_b.x, v.x);
        min_b.y = @min(min_b.y, v.y);
        min_b.z = @min(min_b.z, v.z);
        max_b.x = @max(max_b.x, v.x);
        max_b.y = @max(max_b.y, v.y);
        max_b.z = @max(max_b.z, v.z);
    }

    // Disjoint beyond tolerance band -> valid disjoint operands
    if (max_a.x < min_b.x - TANGENT_GAP_EPS or min_a.x > max_b.x + TANGENT_GAP_EPS or
        max_a.y < min_b.y - TANGENT_GAP_EPS or min_a.y > max_b.y + TANGENT_GAP_EPS or
        max_a.z < min_b.z - TANGENT_GAP_EPS or min_a.z > max_b.z + TANGENT_GAP_EPS)
    {
        return .none;
    }

    // Check for genuine volumetric penetration (if either operand has points strictly inside the other)
    const evalSd = struct {
        fn sd(brep: *const BRepSolid, pt: Vec3d) f64 {
            const mut_b: *BRepSolid = @constCast(brep);
            if (mut_b.getOrBuildBvh()) |bvh| {
                return bvh.evalSignedDist(pt);
            }
            return evalPointInBrepMeshLinear(brep, pt);
        }
    }.sd;

    for (lm.vertices.items) |vp| {
        if (vp.x < min_b.x - 1e-4 or vp.x > max_b.x + 1e-4 or
            vp.y < min_b.y - 1e-4 or vp.y > max_b.y + 1e-4 or
            vp.z < min_b.z - 1e-4 or vp.z > max_b.z + 1e-4) continue;
        if (evalSd(rm, vp) < -INTERIOR_PENETRATION_EPS) return .none;
    }
    const ta_cnt = lm.indices.items.len / 3;
    for (0..ta_cnt) |t| {
        const p0 = lm.vertices.items[lm.indices.items[t * 3 + 0]];
        const p1 = lm.vertices.items[lm.indices.items[t * 3 + 1]];
        const p2 = lm.vertices.items[lm.indices.items[t * 3 + 2]];
        const c = p0.add(p1).add(p2).scale(1.0 / 3.0);
        if (evalSd(rm, c) < -INTERIOR_PENETRATION_EPS) return .none;
        const m0 = p0.add(p1).scale(0.5);
        const m1 = p1.add(p2).scale(0.5);
        const m2 = p2.add(p0).scale(0.5);
        if (evalSd(rm, m0) < -INTERIOR_PENETRATION_EPS) return .none;
        if (evalSd(rm, m1) < -INTERIOR_PENETRATION_EPS) return .none;
        if (evalSd(rm, m2) < -INTERIOR_PENETRATION_EPS) return .none;
    }

    for (rm.vertices.items) |vp| {
        if (vp.x < min_a.x - 1e-4 or vp.x > max_a.x + 1e-4 or
            vp.y < min_a.y - 1e-4 or vp.y > max_a.y + 1e-4 or
            vp.z < min_a.z - 1e-4 or vp.z > max_a.z + 1e-4) continue;
        if (evalSd(lm, vp) < -INTERIOR_PENETRATION_EPS) return .none;
    }
    const tb_cnt = rm.indices.items.len / 3;
    for (0..tb_cnt) |t| {
        const p0 = rm.vertices.items[rm.indices.items[t * 3 + 0]];
        const p1 = rm.vertices.items[rm.indices.items[t * 3 + 1]];
        const p2 = rm.vertices.items[rm.indices.items[t * 3 + 2]];
        const c = p0.add(p1).add(p2).scale(1.0 / 3.0);
        if (evalSd(lm, c) < -INTERIOR_PENETRATION_EPS) return .none;
        const m0 = p0.add(p1).scale(0.5);
        const m1 = p1.add(p2).scale(0.5);
        const m2 = p2.add(p0).scale(0.5);
        if (evalSd(lm, m0) < -INTERIOR_PENETRATION_EPS) return .none;
        if (evalSd(lm, m1) < -INTERIOR_PENETRATION_EPS) return .none;
        if (evalSd(lm, m2) < -INTERIOR_PENETRATION_EPS) return .none;
    }

    // Zero volumetric penetration yet AABBs touch within epsilon band -> classify grazing contact
    var found_coplanar = false;
    var found_tangent = false;
    var found_vertex_touch = false;

    const max_pairs = 4096;
    if (ta_cnt <= max_pairs and tb_cnt <= max_pairs) {
        for (0..ta_cnt) |ta| {
            const a0 = lm.vertices.items[lm.indices.items[ta * 3 + 0]];
            const a1 = lm.vertices.items[lm.indices.items[ta * 3 + 1]];
            const a2 = lm.vertices.items[lm.indices.items[ta * 3 + 2]];
            const amin_x = @min(a0.x, @min(a1.x, a2.x)) - TANGENT_GAP_EPS;
            const amax_x = @max(a0.x, @max(a1.x, a2.x)) + TANGENT_GAP_EPS;
            const amin_y = @min(a0.y, @min(a1.y, a2.y)) - TANGENT_GAP_EPS;
            const amax_y = @max(a0.y, @max(a1.y, a2.y)) + TANGENT_GAP_EPS;
            const amin_z = @min(a0.z, @min(a1.z, a2.z)) - TANGENT_GAP_EPS;
            const amax_z = @max(a0.z, @max(a1.z, a2.z)) + TANGENT_GAP_EPS;
            if (amax_x < min_b.x or amin_x > max_b.x or
                amax_y < min_b.y or amin_y > max_b.y or
                amax_z < min_b.z or amin_z > max_b.z) continue;

            const na_raw = a1.sub(a0).cross(a2.sub(a0));
            if (na_raw.length() < 1e-14) continue;
            const na = na_raw.normalize();

            for (0..tb_cnt) |tb| {
                const b0 = rm.vertices.items[rm.indices.items[tb * 3 + 0]];
                const b1 = rm.vertices.items[rm.indices.items[tb * 3 + 1]];
                const b2 = rm.vertices.items[rm.indices.items[tb * 3 + 2]];
                if (@max(b0.x, @max(b1.x, b2.x)) < amin_x or @min(b0.x, @min(b1.x, b2.x)) > amax_x or
                    @max(b0.y, @max(b1.y, b2.y)) < amin_y or @min(b0.y, @min(b1.y, b2.y)) > amax_y or
                    @max(b0.z, @max(b1.z, b2.z)) < amin_z or @min(b0.z, @min(b1.z, b2.z)) > amax_z) continue;

                const nb_raw = b1.sub(b0).cross(b2.sub(b0));
                if (nb_raw.length() < 1e-14) continue;
                const nb = nb_raw.normalize();

                const ndot = na.dot(nb);
                if (@abs(ndot) >= COPLANAR_NRM_DOT) {
                    const d0 = @abs(na.dot(b0.sub(a0)));
                    const d1 = @abs(na.dot(b1.sub(a0)));
                    const d2 = @abs(na.dot(b2.sub(a0)));
                    if (@max(d0, @max(d1, d2)) <= COPLANAR_DIST_EPS) {
                        if (trisCoplanar2DOverlap(a0, a1, a2, b0, b1, b2, na)) {
                            found_coplanar = true;
                        }
                    }
                }

                // Distance check for tangent cylinder/curved face contacts and vertex touches
                const d_eps_sq = TANGENT_GAP_EPS * TANGENT_GAP_EPS;
                const v_eps_sq = VERTEX_TOUCH_EPS * VERTEX_TOUCH_EPS;
                var tri_touch = false;
                var interior_or_edge_touch = false;

                inline for ([3]Vec3d{ a0, a1, a2 }) |va| {
                    if (pointToTriangleDistSq(va, b0, b1, b2) <= d_eps_sq) {
                        tri_touch = true;
                        const min_bv_sq = @min(vec3LenSq(va.sub(b0)), @min(vec3LenSq(va.sub(b1)), vec3LenSq(va.sub(b2))));
                        if (min_bv_sq > v_eps_sq) interior_or_edge_touch = true;
                    }
                }
                inline for ([3]Vec3d{ b0, b1, b2 }) |vb| {
                    if (pointToTriangleDistSq(vb, a0, a1, a2) <= d_eps_sq) {
                        tri_touch = true;
                        const min_av_sq = @min(vec3LenSq(vb.sub(a0)), @min(vec3LenSq(vb.sub(a1)), vec3LenSq(vb.sub(a2))));
                        if (min_av_sq > v_eps_sq) interior_or_edge_touch = true;
                    }
                }
                const m_a = [3]Vec3d{ a0.add(a1).scale(0.5), a1.add(a2).scale(0.5), a2.add(a0).scale(0.5) };
                for (m_a) |ma| {
                    if (pointToTriangleDistSq(ma, b0, b1, b2) <= d_eps_sq) {
                        tri_touch = true;
                        interior_or_edge_touch = true;
                    }
                }
                const m_b = [3]Vec3d{ b0.add(b1).scale(0.5), b1.add(b2).scale(0.5), b2.add(b0).scale(0.5) };
                for (m_b) |mb| {
                    if (pointToTriangleDistSq(mb, a0, a1, a2) <= d_eps_sq) {
                        tri_touch = true;
                        interior_or_edge_touch = true;
                    }
                }
                if (tri_touch) {
                    if (interior_or_edge_touch and ndot < -0.75) {
                        found_tangent = true;
                    }
                    inline for ([3]Vec3d{ a0, a1, a2 }) |va| {
                        inline for ([3]Vec3d{ b0, b1, b2 }) |vb| {
                            if (vec3LenSq(va.sub(vb)) <= v_eps_sq) found_vertex_touch = true;
                        }
                    }
                }
            }
        }
    }

    if (found_coplanar) return .coplanar_overlap;
    if (found_tangent) return .tangent_contact;
    if (found_vertex_touch) return .vertex_touch;

    // Fallback tight vertex proximity check on larger meshes
    const v_eps_sq = VERTEX_TOUCH_EPS * VERTEX_TOUCH_EPS;
    for (lm.vertices.items) |va| {
        if (va.x < min_b.x - TANGENT_GAP_EPS or va.x > max_b.x + TANGENT_GAP_EPS or
            va.y < min_b.y - TANGENT_GAP_EPS or va.y > max_b.y + TANGENT_GAP_EPS or
            va.z < min_b.z - TANGENT_GAP_EPS or va.z > max_b.z + TANGENT_GAP_EPS) continue;
        for (rm.vertices.items) |vb| {
            if (vec3LenSq(va.sub(vb)) <= v_eps_sq) return .vertex_touch;
        }
    }

    return .none;
}

const CsgWorkTri = struct {
    v0: u32,
    v1: u32,
    v2: u32,
    tid: TopoId,
    curv: FaceCurvature,
};

fn makeCanonPosEdgeKey(a: u32, b: u32) u64 {
    const lo = @min(a, b);
    const hi = @max(a, b);
    return (@as(u64, lo) << 32) | @as(u64, hi);
}

/// Refines a B-Rep/Implicit operand conformally via multi-round Red-Green edge bisection around the
/// zero-level intersection surface `F_other = 0` so neighboring faces share every split vertex
/// (zero T-junctions), then clips straddling triangles using a shared per-edge crossing cache.
fn refineAndClipCsgOperand(
    out: *BRepSolid,
    allocator: std.mem.Allocator,
    weld_map: *std.AutoHashMap(u64, u32),
    src: *const BRepSolid,
    other_h: u64,
    sign_mul: f64,
    collar: f64,
    h_seam: f64,
    max_depth: u8,
    invert: bool,
    nrm_scale: f64,
    solid_id: u32,
    default_face_tag: u32,
) !void {
    const src_tri_count = src.indices.items.len / 3;
    if (src_tri_count == 0 or src.vertices.items.len == 0) return;

    var verts: std.ArrayList(Vec3d) = .empty;
    defer verts.deinit(allocator);
    var nrms: std.ArrayList(Vec3d) = .empty;
    defer nrms.deinit(allocator);
    var pos_ids: std.ArrayList(u32) = .empty;
    defer pos_ids.deinit(allocator);
    var s_vals: std.ArrayList(f64) = .empty;
    defer s_vals.deinit(allocator);

    var pos_map = std.AutoHashMap(u64, u32).init(allocator);
    defer pos_map.deinit();
    var next_pos_id: u32 = 0;

    try verts.ensureTotalCapacity(allocator, src.vertices.items.len);
    try nrms.ensureTotalCapacity(allocator, src.vertices.items.len);
    try pos_ids.ensureTotalCapacity(allocator, src.vertices.items.len);
    try s_vals.ensureTotalCapacity(allocator, src.vertices.items.len);

    for (src.vertices.items, 0..) |vp, vi| {
        try verts.append(allocator, vp);
        const vn = if (vi < src.normals.items.len) src.normals.items[vi].scale(nrm_scale) else Vec3d.init(0, 0, 1);
        try nrms.append(allocator, vn);
        const pk = hashPosOnlyKey(vp);
        const pid = if (pos_map.get(pk)) |existing| existing else blk: {
            const p_new = next_pos_id;
            next_pos_id += 1;
            try pos_map.put(pk, p_new);
            break :blk p_new;
        };
        try pos_ids.append(allocator, pid);
        const sv = if (other_h != 0)
            sign_mul * evalSolidSignedDistance(other_h, vp) + collar
        else
            1.0;
        try s_vals.append(allocator, sv);
    }

    var tris: std.ArrayList(CsgWorkTri) = .empty;
    defer tris.deinit(allocator);
    try tris.ensureTotalCapacity(allocator, src_tri_count);
    for (0..src_tri_count) |t| {
        const v_i0 = src.indices.items[t * 3 + 0];
        const v_i1 = src.indices.items[t * 3 + 1];
        const v_i2 = src.indices.items[t * 3 + 2];
        if (v_i0 == v_i1 or v_i1 == v_i2 or v_i2 == v_i0) continue;
        const tid = if (t < src.triangle_to_topo_id.items.len)
            src.triangle_to_topo_id.items[t]
        else
            makeTopoId(solid_id, SUBSHAPE_FACE, default_face_tag);
        const curv = src.getCurvature(t);
        try tris.append(allocator, .{ .v0 = v_i0, .v1 = v_i1, .v2 = v_i2, .tid = tid, .curv = curv });
    }

    if (other_h != 0 and tris.items.len < 160_000) {
        const SplitEdgeInfo = struct {
            pos_id: u32,
            pos: Vec3d,
            s: f64,
        };
        var edge_mid_map = std.AutoHashMap(u64, SplitEdgeInfo).init(allocator);
        defer edge_mid_map.deinit();

        const max_rounds: usize = @min(@as(usize, max_depth), 8);
        const h_edge_thresh = @max(0.25, h_seam * 0.65);

        for (0..max_rounds) |_| {
            if (tris.items.len >= 160_000 or out.indices.items.len >= 420_000) break;
            edge_mid_map.clearRetainingCapacity();

            // 1. Mark edges of all triangles straddling F_other = 0 with length > h_seam
            for (tris.items) |tri| {
                const p0 = verts.items[tri.v0];
                const p1 = verts.items[tri.v1];
                const p2 = verts.items[tri.v2];
                const l0 = @sqrt(vec3LenSq(p1.sub(p0)));
                const l1 = @sqrt(vec3LenSq(p2.sub(p1)));
                const l2 = @sqrt(vec3LenSq(p0.sub(p2)));
                const max_edge = @max(l0, @max(l1, l2));
                if (max_edge <= h_seam) continue;

                const s0 = s_vals.items[tri.v0];
                const s1 = s_vals.items[tri.v1];
                const s2 = s_vals.items[tri.v2];
                const k0 = s0 >= 0.0;
                const k1 = s1 >= 0.0;
                const k2 = s2 >= 0.0;
                const kept_count: u8 = @as(u8, @intFromBool(k0)) + @as(u8, @intFromBool(k1)) + @as(u8, @intFromBool(k2));

                var straddles = (kept_count == 1 or kept_count == 2);
                if (!straddles and max_edge > h_seam * 1.15) {
                    const bmin = Vec3d.init(@min(p0.x, @min(p1.x, p2.x)), @min(p0.y, @min(p1.y, p2.y)), @min(p0.z, @min(p1.z, p2.z)));
                    const bmax = Vec3d.init(@max(p0.x, @max(p1.x, p2.x)), @max(p0.y, @max(p1.y, p2.y)), @max(p0.z, @max(p1.z, p2.z)));
                    straddles = evalSolidBoxCanStraddleZero(other_h, bmin, bmax, collar);
                }
                if (!straddles) continue;

                const e_lens = [3]f64{ l0, l1, l2 };
                const e_pids = [3][2]u32{
                    .{ pos_ids.items[tri.v0], pos_ids.items[tri.v1] },
                    .{ pos_ids.items[tri.v1], pos_ids.items[tri.v2] },
                    .{ pos_ids.items[tri.v2], pos_ids.items[tri.v0] },
                };
                const e_pts = [3][2]Vec3d{
                    .{ p0, p1 },
                    .{ p1, p2 },
                    .{ p2, p0 },
                };
                for (0..3) |ei| {
                    if (e_lens[ei] < h_edge_thresh and e_lens[ei] < 0.72 * max_edge) continue;
                    const pid_a = e_pids[ei][0];
                    const pid_b = e_pids[ei][1];
                    if (pid_a == pid_b) continue;
                    const ek = makeCanonPosEdgeKey(pid_a, pid_b);
                    if (!edge_mid_map.contains(ek)) {
                        const mid_pos = e_pts[ei][0].add(e_pts[ei][1]).scale(0.5);
                        const pk = hashPosOnlyKey(mid_pos);
                        const mpid = if (pos_map.get(pk)) |ex| ex else blk: {
                            const np = next_pos_id;
                            next_pos_id += 1;
                            try pos_map.put(pk, np);
                            break :blk np;
                        };
                        const sm = sign_mul * evalSolidSignedDistance(other_h, mid_pos) + collar;
                        try edge_mid_map.put(ek, .{ .pos_id = mpid, .pos = mid_pos, .s = sm });
                    }
                }
            }

            if (edge_mid_map.count() == 0) break;

            // 2. Apply conformal Red-Green splits across ALL triangles touching any marked edge
            var next_tris: std.ArrayList(CsgWorkTri) = .empty;
            errdefer next_tris.deinit(allocator);
            try next_tris.ensureTotalCapacity(allocator, tris.items.len + edge_mid_map.count() * 2);

            for (tris.items) |tri| {
                const pids = [3]u32{ pos_ids.items[tri.v0], pos_ids.items[tri.v1], pos_ids.items[tri.v2] };
                const verts_i = [3]u32{ tri.v0, tri.v1, tri.v2 };

                var m_idx: [3]?u32 = .{ null, null, null };
                var split_mask: u8 = 0;
                for (0..3) |ei| {
                    const pa = pids[ei];
                    const pb = pids[(ei + 1) % 3];
                    if (pa == pb) continue;
                    const ek = makeCanonPosEdgeKey(pa, pb);
                    if (edge_mid_map.get(ek)) |info| {
                        const va = verts_i[ei];
                        const vb = verts_i[(ei + 1) % 3];
                        const mid_v: u32 = @intCast(verts.items.len);
                        const mid_n = nrms.items[va].add(nrms.items[vb]).normalize();
                        try verts.append(allocator, info.pos);
                        try nrms.append(allocator, mid_n);
                        try pos_ids.append(allocator, info.pos_id);
                        try s_vals.append(allocator, info.s);
                        m_idx[ei] = mid_v;
                        split_mask |= (@as(u8, 1) << @intCast(ei));
                    }
                }

                const split_cnt = @popCount(split_mask);
                if (split_cnt == 0) {
                    try next_tris.append(allocator, tri);
                } else if (split_cnt == 3) {
                    // Red 1 -> 4 regular subdivision
                    const m0 = m_idx[0].?;
                    const m1 = m_idx[1].?;
                    const m2 = m_idx[2].?;
                    try next_tris.append(allocator, .{ .v0 = tri.v0, .v1 = m0, .v2 = m2, .tid = tri.tid, .curv = tri.curv });
                    try next_tris.append(allocator, .{ .v0 = m0, .v1 = tri.v1, .v2 = m1, .tid = tri.tid, .curv = tri.curv });
                    try next_tris.append(allocator, .{ .v0 = m2, .v1 = m1, .v2 = tri.v2, .tid = tri.tid, .curv = tri.curv });
                    try next_tris.append(allocator, .{ .v0 = m0, .v1 = m1, .v2 = m2, .tid = tri.tid, .curv = tri.curv });
                } else if (split_cnt == 1) {
                    // Green 1 -> 2 conformal closure on neighbor triangle
                    const ei: usize = if (m_idx[0] != null) 0 else if (m_idx[1] != null) 1 else 2;
                    const a = verts_i[ei];
                    const b = verts_i[(ei + 1) % 3];
                    const c = verts_i[(ei + 2) % 3];
                    const mv = m_idx[ei].?;
                    try next_tris.append(allocator, .{ .v0 = a, .v1 = mv, .v2 = c, .tid = tri.tid, .curv = tri.curv });
                    try next_tris.append(allocator, .{ .v0 = mv, .v1 = b, .v2 = c, .tid = tri.tid, .curv = tri.curv });
                } else {
                    // split_cnt == 2: rotate so unsplit edge is `e2` (between v2 and v0), splits are on e0 and e1
                    const rot: usize = if (m_idx[2] == null) 0 else if (m_idx[0] == null) 1 else 2;
                    const a = verts_i[rot];
                    const b = verts_i[(rot + 1) % 3];
                    const c = verts_i[(rot + 2) % 3];
                    const mab = m_idx[rot].?;
                    const mbc = m_idx[(rot + 1) % 3].?;
                    // Pick better diagonal inside quad (a, mab, mbc, c)
                    const q_ac = @min(triQuality3D(verts.items[a], verts.items[mab], verts.items[mbc]), triQuality3D(verts.items[a], verts.items[mbc], verts.items[c]));
                    const q_cm = @min(triQuality3D(verts.items[a], verts.items[mab], verts.items[c]), triQuality3D(verts.items[mab], verts.items[mbc], verts.items[c]));
                    try next_tris.append(allocator, .{ .v0 = mab, .v1 = b, .v2 = mbc, .tid = tri.tid, .curv = tri.curv });
                    if (q_cm > q_ac) {
                        try next_tris.append(allocator, .{ .v0 = a, .v1 = mab, .v2 = c, .tid = tri.tid, .curv = tri.curv });
                        try next_tris.append(allocator, .{ .v0 = mab, .v1 = mbc, .v2 = c, .tid = tri.tid, .curv = tri.curv });
                    } else {
                        try next_tris.append(allocator, .{ .v0 = a, .v1 = mab, .v2 = mbc, .tid = tri.tid, .curv = tri.curv });
                        try next_tris.append(allocator, .{ .v0 = a, .v1 = mbc, .v2 = c, .tid = tri.tid, .curv = tri.curv });
                    }
                }
            }

            tris.deinit(allocator);
            tris = next_tris;
        }
    }

    // 3. Clip conformally refined triangles against F_other = 0 using shared per-edge zero-crossing cache
    var cross_pos_cache = std.AutoHashMap(u64, Vec3d).init(allocator);
    defer cross_pos_cache.deinit();

    const clipEdge = struct {
        fn eval(
            cache: *std.AutoHashMap(u64, Vec3d),
            oh: u64,
            pa_id: u32,
            va: CsgVertData,
            sa: f64,
            pb_id: u32,
            vb: CsgVertData,
            sb: f64,
            smul: f64,
            col: f64,
        ) !CsgVertData {
            if (oh == 0) return va;
            const ek = makeCanonPosEdgeKey(pa_id, pb_id);
            const raw_v = findEdgeZeroCrossing(oh, va, sa, vb, sb, smul, col);
            if (cache.get(ek)) |cached_p| {
                return .{ .pos = cached_p, .nrm = raw_v.nrm };
            }
            try cache.put(ek, raw_v.pos);
            return raw_v;
        }
    }.eval;

    for (tris.items) |tri| {
        const s0 = s_vals.items[tri.v0];
        const s1 = s_vals.items[tri.v1];
        const s2 = s_vals.items[tri.v2];
        const k0 = s0 >= 0.0;
        const k1 = s1 >= 0.0;
        const k2 = s2 >= 0.0;
        const kept_count: u8 = @as(u8, @intFromBool(k0)) + @as(u8, @intFromBool(k1)) + @as(u8, @intFromBool(k2));
        if (kept_count == 0) continue;

        const v_data = [3]CsgVertData{
            .{ .pos = verts.items[tri.v0], .nrm = nrms.items[tri.v0] },
            .{ .pos = verts.items[tri.v1], .nrm = nrms.items[tri.v1] },
            .{ .pos = verts.items[tri.v2], .nrm = nrms.items[tri.v2] },
        };

        if (kept_count == 3 or other_h == 0) {
            try addWeldedCsgTriangle(out, allocator, weld_map, v_data[0], v_data[1], v_data[2], invert, tri.tid, tri.curv);
            continue;
        }

        const p_arr = [3]u32{ pos_ids.items[tri.v0], pos_ids.items[tri.v1], pos_ids.items[tri.v2] };
        const s_arr = [3]f64{ s0, s1, s2 };

        if (kept_count == 1) {
            const a: usize = if (k0) 0 else if (k1) 1 else 2;
            const b: usize = (a + 1) % 3;
            const c: usize = (a + 2) % 3;
            const m_ab = try clipEdge(&cross_pos_cache, other_h, p_arr[a], v_data[a], s_arr[a], p_arr[b], v_data[b], s_arr[b], sign_mul, collar);
            const m_ca = try clipEdge(&cross_pos_cache, other_h, p_arr[c], v_data[c], s_arr[c], p_arr[a], v_data[a], s_arr[a], sign_mul, collar);
            try addWeldedCsgTriangle(out, allocator, weld_map, v_data[a], m_ab, m_ca, invert, tri.tid, tri.curv);
        } else {
            const c: usize = if (!k2) 2 else if (!k0) 0 else 1;
            const a: usize = (c + 1) % 3;
            const b: usize = (c + 2) % 3;
            const m_bc = try clipEdge(&cross_pos_cache, other_h, p_arr[b], v_data[b], s_arr[b], p_arr[c], v_data[c], s_arr[c], sign_mul, collar);
            const m_ca = try clipEdge(&cross_pos_cache, other_h, p_arr[c], v_data[c], s_arr[c], p_arr[a], v_data[a], s_arr[a], sign_mul, collar);

            const parent_n = v_data[1].pos.sub(v_data[0].pos).cross(v_data[2].pos.sub(v_data[0].pos));
            const q_diag_a = @min(triQuality3D(v_data[a].pos, v_data[b].pos, m_bc.pos), triQuality3D(v_data[a].pos, m_bc.pos, m_ca.pos));
            const q_diag_b = @min(triQuality3D(v_data[a].pos, v_data[b].pos, m_ca.pos), triQuality3D(v_data[b].pos, m_bc.pos, m_ca.pos));
            const nb1 = v_data[b].pos.sub(v_data[a].pos).cross(m_ca.pos.sub(v_data[a].pos));
            const nb2 = m_bc.pos.sub(v_data[b].pos).cross(m_ca.pos.sub(v_data[b].pos));
            const diag_b_valid = (nb1.dot(parent_n) >= 0.0 and nb2.dot(parent_n) >= 0.0);

            if (diag_b_valid and q_diag_b > q_diag_a + 1e-4) {
                try addWeldedCsgTriangle(out, allocator, weld_map, v_data[a], v_data[b], m_ca, invert, tri.tid, tri.curv);
                try addWeldedCsgTriangle(out, allocator, weld_map, v_data[b], m_bc, m_ca, invert, tri.tid, tri.curv);
            } else {
                try addWeldedCsgTriangle(out, allocator, weld_map, v_data[a], v_data[b], m_bc, invert, tri.tid, tri.curv);
                try addWeldedCsgTriangle(out, allocator, weld_map, v_data[a], m_bc, m_ca, invert, tri.tid, tri.curv);
            }
        }
    }
}

pub fn buildBrepFromPeriodicPack(allocator: std.mem.Allocator, handle: u64, pack: *const implicit_field.PeriodicInstancePack) !BRepSolid {
    const solid_id: u32 = @truncate(handle & 0xFFFFFFFF);
    var brep = BRepSolid.init(allocator, solid_id);
    errdefer brep.deinit();
    brep.is_exact_medial_shell = true;

    if (solid_brep_store.getPtr(handle)) |old_stub| {
        brep.exact_volume_override = old_stub.exact_volume_override;
        brep.feature_hash = old_stub.feature_hash;
    }
    if (pack.total_tris == 0) return brep;
    if (pack.total_tris > 600_000) return error.OutOfMemory;

    const VertKey = struct { qx: i64, qy: i64, qz: i64, nx: i16, ny: i16, nz: i16 };
    var vmap = std.AutoHashMap(u64, u32).init(allocator);
    defer vmap.deinit();
    try vmap.ensureTotalCapacity(@intCast(@min(pack.total_verts, 200_000)));
    try brep.vertices.ensureTotalCapacity(allocator, @intCast(@min(pack.total_verts, 200_000)));
    try brep.normals.ensureTotalCapacity(allocator, @intCast(@min(pack.total_verts, 200_000)));
    try brep.indices.ensureTotalCapacity(allocator, @intCast(pack.total_tris * 3));
    try brep.triangle_to_topo_id.ensureTotalCapacity(allocator, @intCast(pack.total_tris));

    const tid = makeTopoId(solid_id, SUBSHAPE_FACE, 1);

    for (pack.templates.items) |tpl| {
        const inst_cnt = tpl.instances.len / 4;
        const tpl_tris = tpl.indices.len / 3;
        const use_f64 = (tpl.positions_f64.len == tpl.positions.len) and (tpl.instances_f64.len == tpl.instances.len);
        for (0..inst_cnt) |ii| {
            const tx: f64 = if (use_f64) tpl.instances_f64[ii * 4 + 0] else tpl.instances[ii * 4 + 0];
            const ty: f64 = if (use_f64) tpl.instances_f64[ii * 4 + 1] else tpl.instances[ii * 4 + 1];
            const tz: f64 = if (use_f64) tpl.instances_f64[ii * 4 + 2] else tpl.instances[ii * 4 + 2];
            const ts_raw: f64 = if (use_f64) tpl.instances_f64[ii * 4 + 3] else tpl.instances[ii * 4 + 3];
            const ts: f64 = if (ts_raw > 0.0) ts_raw else 1.0;

            for (0..tpl_tris) |t| {
                var tri_out: [3]u32 = undefined;
                for (0..3) |k| {
                    const vi = tpl.indices[t * 3 + k];
                    const lx: f64 = if (use_f64) tpl.positions_f64[vi * 3 + 0] else tpl.positions[vi * 3 + 0];
                    const ly: f64 = if (use_f64) tpl.positions_f64[vi * 3 + 1] else tpl.positions[vi * 3 + 1];
                    const lz: f64 = if (use_f64) tpl.positions_f64[vi * 3 + 2] else tpl.positions[vi * 3 + 2];
                    const px = lx * ts + tx;
                    const py = ly * ts + ty;
                    const pz = lz * ts + tz;
                    const nx: f64 = if (vi * 3 + 2 < tpl.normals.len) tpl.normals[vi * 3 + 0] else 0.0;
                    const ny: f64 = if (vi * 3 + 2 < tpl.normals.len) tpl.normals[vi * 3 + 1] else 0.0;
                    const nz: f64 = if (vi * 3 + 2 < tpl.normals.len) tpl.normals[vi * 3 + 2] else 1.0;

                    const vk = VertKey{
                        .qx = @intFromFloat(@round(px * 1e6)),
                        .qy = @intFromFloat(@round(py * 1e6)),
                        .qz = @intFromFloat(@round(pz * 1e6)),
                        .nx = @intFromFloat(std.math.clamp(@round(nx * 50.0), -50.0, 50.0)),
                        .ny = @intFromFloat(std.math.clamp(@round(ny * 50.0), -50.0, 50.0)),
                        .nz = @intFromFloat(std.math.clamp(@round(nz * 50.0), -50.0, 50.0)),
                    };
                    const vh = std.hash.Wyhash.hash(0, std.mem.asBytes(&vk));
                    if (vmap.get(vh)) |existing_v| {
                        tri_out[k] = existing_v;
                    } else {
                        const nv: u32 = @intCast(brep.vertices.items.len);
                        try brep.vertices.append(allocator, Vec3d.init(px, py, pz));
                        try brep.normals.append(allocator, Vec3d.init(nx, ny, nz));
                        try vmap.put(vh, nv);
                        tri_out[k] = nv;
                    }
                }
                if (tri_out[0] != tri_out[1] and tri_out[1] != tri_out[2] and tri_out[2] != tri_out[0]) {
                    try brep.indices.append(allocator, tri_out[0]);
                    try brep.indices.append(allocator, tri_out[1]);
                    try brep.indices.append(allocator, tri_out[2]);
                    try brep.triangle_to_topo_id.append(allocator, tid);
                }
            }
        }
    }
    return brep;
}

/// Expands a lazy Regime-2 `PeriodicInstancePack` into a welded `f64` `BRepSolid` so exact CSG arrangements
/// operate uniformly over periodic thin-shells and B-Rep solids with zero seam drift.
pub fn materializePeriodicPackToBrep(allocator: std.mem.Allocator, handle: u64) !void {
    if ((handle >> 62) != 0b10) return;
    if (solid_brep_store.getPtr(handle)) |existing| {
        if (existing.indices.items.len > 0) return;
    }
    const pack_kv = implicit_field.periodic_pack_store.fetchRemove(handle) orelse return;
    var pack = pack_kv.value;
    defer pack.deinit();

    if (pack.total_tris == 0) return;
    var brep = try buildBrepFromPeriodicPack(allocator, handle, &pack);
    errdefer brep.deinit();

    if (solid_brep_store.fetchRemove(handle)) |old_kv| {
        var old_b = old_kv.value;
        old_b.deinit();
    }
    try solid_brep_store.put(handle, brep);
}

/// Resolves a CSG node into an evaluated mesh stored in `solid_brep_store[handle]`,
/// running exact symbolic indirect-predicate mesh arrangement + 2D CDT + SSI seam projection (§9.1–§9.4).
pub fn materializeCsgNode(
    allocator: std.mem.Allocator,
    handle: u64,
    node: CsgNode,
) !void {
    if (solid_brep_store.contains(handle)) return;

    var tmp_left: ?BRepSolid = null;
    defer if (tmp_left) |*tl| tl.deinit();
    var tmp_right: ?BRepSolid = null;
    defer if (tmp_right) |*tr| tr.deinit();

    // Ensure children are materialized first (keep large Regime-2 periodic expansions transient to bound peak memory)
    if ((node.left >> 62) == 0b01) {
        if (csg_store.get(node.left)) |l_node| {
            try materializeCsgNode(allocator, node.left, l_node);
        }
    } else if ((node.left >> 62) == 0b10) {
        const has_stored = if (solid_brep_store.getPtr(node.left)) |ex| ex.indices.items.len > 0 else false;
        if (!has_stored) {
            if (implicit_field.periodic_pack_store.getPtr(node.left)) |pack| {
                tmp_left = try buildBrepFromPeriodicPack(allocator, node.left, pack);
            }
        }
    }
    if ((node.right >> 62) == 0b01) {
        if (csg_store.get(node.right)) |r_node| {
            try materializeCsgNode(allocator, node.right, r_node);
        }
    } else if ((node.right >> 62) == 0b10 and node.right != node.left) {
        const has_stored = if (solid_brep_store.getPtr(node.right)) |ex| ex.indices.items.len > 0 else false;
        if (!has_stored) {
            if (implicit_field.periodic_pack_store.getPtr(node.right)) |pack| {
                tmp_right = try buildBrepFromPeriodicPack(allocator, node.right, pack);
            }
        }
    }

    const left_mesh: ?*const BRepSolid = if (tmp_left) |*tl| tl else solid_brep_store.getPtr(node.left);
    const right_mesh: ?*const BRepSolid = if (node.right == node.left)
        left_mesh
    else if (tmp_right) |*tr|
        tr
    else
        solid_brep_store.getPtr(node.right);

    const both_pure_brep = ((node.left >> 62) == 0b00 and (node.right >> 62) == 0b00);
    if (both_pure_brep and left_mesh != null and right_mesh != null and node.right != node.left) {
        const contact = detectDegenerateBooleanContact(left_mesh.?, right_mesh.?, node.op);
        switch (contact) {
            .coplanar_overlap => {
                last_brep_status = ERR_BOOLEAN_COPLANAR;
                return error.BooleanCoplanarOverlap;
            },
            .tangent_contact, .vertex_touch => {
                last_brep_status = ERR_BOOLEAN_TANGENT;
                return error.BooleanTangentContact;
            },
            .none => {},
        }
    }

    const solid_id: u32 = @intCast(handle & 0xFFFFFFFF);
    var out = if (left_mesh != null and right_mesh != null and node.right != node.left and
        left_mesh.?.indices.items.len > 0 and right_mesh.?.indices.items.len > 0)
        mesh_boolean.booleanArrange(allocator, left_mesh.?, right_mesh.?, node.op, node.left, node.right, solid_id) catch |err| {
            if (err == error.FuelExceeded) {
                last_brep_status = 0x0511;
            }
            return err;
        }
    else if (left_mesh) |lm| blk: {
        if (node.op == 2 and node.right != node.left and (right_mesh == null or right_mesh.?.indices.items.len == 0)) {
            break :blk BRepSolid.init(allocator, solid_id);
        }
        break :blk try lm.clone(allocator, solid_id);
    } else if (right_mesh) |rm| blk: {
        if (node.op == 0) break :blk try rm.clone(allocator, solid_id);
        break :blk BRepSolid.init(allocator, solid_id);
    } else BRepSolid.init(allocator, solid_id);
    errdefer out.deinit();

    // Fallback if boolean classification clipped all triangles (e.g. disjoint subtract/union edge case)
    if (out.indices.items.len == 0) {
        if (left_mesh) |lm| {
            out.deinit();
            out = try lm.clone(allocator, solid_id);
        }
    }

    try solid_brep_store.put(handle, out);
}

fn hashPosOnlyKey(pos: Vec3d) u64 {
    const qx: i64 = @intFromFloat(@round(pos.x * 1e4));
    const qy: i64 = @intFromFloat(@round(pos.y * 1e4));
    const qz: i64 = @intFromFloat(@round(pos.z * 1e4));
    var buf: [24]u8 = undefined;
    std.mem.writeInt(i64, buf[0..8], qx, .little);
    std.mem.writeInt(i64, buf[8..16], qy, .little);
    std.mem.writeInt(i64, buf[16..24], qz, .little);
    return std.hash.Wyhash.hash(0, &buf);
}

fn hashCellKey3D(cx: i64, cy: i64, cz: i64) u64 {
    var buf: [24]u8 = undefined;
    std.mem.writeInt(i64, buf[0..8], cx, .little);
    std.mem.writeInt(i64, buf[8..16], cy, .little);
    std.mem.writeInt(i64, buf[16..24], cz, .little);
    return std.hash.Wyhash.hash(0, &buf);
}

fn makeUndirectedEdgeKey(a: u32, b: u32) u64 {
    const lo = @min(a, b);
    const hi = @max(a, b);
    return (@as(u64, lo) << 32) | @as(u64, hi);
}

/// Post-CSG watertight seam stitcher & needle cleaner:
///  Stage 1: Conformal T-junction splitting along open boundary edges (closes bisection cracks).
///  Stage 2: Cross-operand A<->B intersection seam edge-splitting & mutual-nearest vertex snapping.
///  Stage 3: Coplanar needle-sliver edge flipping & micro-edge collapsing.
fn stitchAndCleanCsgMesh(out: *BRepSolid, allocator: std.mem.Allocator) !void {
    const max_tris_for_stitch: usize = 200_000;
    if (out.indices.items.len < 12 or out.indices.items.len / 3 > max_tris_for_stitch) return;

    // --- Stage 1 & 2A: Conformal T-junction + Seam-Vertex Edge Splitting (6 passes) ---
    // Progressive tolerances close bisection T-junctions and near-seam vertices before Stage 5 needle cleanup.
    const split_tols = [6]f64{ 0.005, 0.012, 0.025, 0.045, 0.065, 0.085 };
    for (split_tols, 0..) |perp_tol, pass_idx| {
        const v_count = out.vertices.items.len;
        const tri_count = out.indices.items.len / 3;
        if (tri_count == 0 or tri_count > max_tris_for_stitch) break;

        // Build position-only canonical IDs so sharp-normal split vertices share topological edges
        var pos_map = std.AutoHashMap(u64, u32).init(allocator);
        defer pos_map.deinit();
        var pos_id = try allocator.alloc(u32, v_count);
        defer allocator.free(pos_id);
        var canon_pos: std.ArrayList(Vec3d) = .empty;
        defer canon_pos.deinit(allocator);

        for (out.vertices.items, 0..) |vp, vi| {
            const pk = hashPosOnlyKey(vp);
            if (pos_map.get(pk)) |pid| {
                pos_id[vi] = pid;
            } else {
                const pid: u32 = @intCast(canon_pos.items.len);
                try pos_map.put(pk, pid);
                try canon_pos.append(allocator, vp);
                pos_id[vi] = pid;
            }
        }

        // Count undirected edges using canonical position IDs
        var edge_counts = std.AutoHashMap(u64, u32).init(allocator);
        defer edge_counts.deinit();
        try edge_counts.ensureTotalCapacity(@intCast(@min(tri_count * 2, 400_000)));

        for (0..tri_count) |t| {
            const a = pos_id[out.indices.items[t * 3 + 0]];
            const b = pos_id[out.indices.items[t * 3 + 1]];
            const c = pos_id[out.indices.items[t * 3 + 2]];
            if (a == b or b == c or c == a) continue;
            inline for ([3][2]u32{ .{ a, b }, .{ b, c }, .{ c, a } }) |e| {
                const ek = makeUndirectedEdgeKey(e[0], e[1]);
                const gop = try edge_counts.getOrPut(ek);
                if (gop.found_existing) gop.value_ptr.* += 1 else gop.value_ptr.* = 1;
            }
        }

        // Mark all canonical vertices that touch at least one open boundary edge (count == 1)
        const num_pos = canon_pos.items.len;
        const is_open_pos = try allocator.alloc(bool, num_pos);
        defer allocator.free(is_open_pos);
        @memset(is_open_pos, false);

        var open_edge_count: usize = 0;
        var open_edge_len_sum: f64 = 0.0;
        var it_e = edge_counts.iterator();
        while (it_e.next()) |entry| {
            if (entry.value_ptr.* == 1) {
                const u: u32 = @intCast(entry.key_ptr.* >> 32);
                const v: u32 = @intCast(entry.key_ptr.* & 0xFFFFFFFF);
                is_open_pos[u] = true;
                is_open_pos[v] = true;
                open_edge_count += 1;
                open_edge_len_sum += canon_pos.items[u].sub(canon_pos.items[v]).length();
            }
        }
        if (open_edge_count == 0) break;

        // Build spatial hash of open boundary vertices
        const mean_open_len = open_edge_len_sum / @as(f64, @floatFromInt(open_edge_count));
        const cell_sz = std.math.clamp(mean_open_len, 0.25, 2.5);
        const inv_cell = 1.0 / cell_sz;

        var grid_buckets = std.AutoHashMap(u64, std.ArrayList(u32)).init(allocator);
        defer {
            var git = grid_buckets.valueIterator();
            while (git.next()) |lst| lst.deinit(allocator);
            grid_buckets.deinit();
        }

        var open_pos_list: std.ArrayList(u32) = .empty;
        defer open_pos_list.deinit(allocator);
        for (0..num_pos) |pi| {
            if (!is_open_pos[pi]) continue;
            try open_pos_list.append(allocator, @intCast(pi));
            const p = canon_pos.items[pi];
            const cx: i64 = @intFromFloat(@floor(p.x * inv_cell));
            const cy: i64 = @intFromFloat(@floor(p.y * inv_cell));
            const cz: i64 = @intFromFloat(@floor(p.z * inv_cell));
            const ck = hashCellKey3D(cx, cy, cz);
            const gop = try grid_buckets.getOrPut(ck);
            if (!gop.found_existing) gop.value_ptr.* = .empty;
            try gop.value_ptr.append(allocator, @intCast(pi));
        }

        // Find open edges containing interior open boundary vertices and split their triangles conformally
        var split_any = false;
        const orig_tri_count = tri_count;
        var t_idx: usize = 0;
        while (t_idx < orig_tri_count) : (t_idx += 1) {
            const iv = [3]u32{
                out.indices.items[t_idx * 3 + 0],
                out.indices.items[t_idx * 3 + 1],
                out.indices.items[t_idx * 3 + 2],
            };
            const pv = [3]u32{ pos_id[iv[0]], pos_id[iv[1]], pos_id[iv[2]] };
            if (pv[0] == pv[1] or pv[1] == pv[2] or pv[2] == pv[0]) continue;

            // Check each of the 3 edges; split the first open edge that has a collinear/seam vertex
            var did_split_tri = false;
            for (0..3) |ei| {
                if (did_split_tri) break;
                const a_i = iv[ei];
                const b_i = iv[(ei + 1) % 3];
                const c_i = iv[(ei + 2) % 3];
                const pa_id = pv[ei];
                const pb_id = pv[(ei + 1) % 3];
                const pc_id = pv[(ei + 2) % 3];
                const ek = makeUndirectedEdgeKey(pa_id, pb_id);
                if ((edge_counts.get(ek) orelse 0) != 1) continue;

                const pa = out.vertices.items[a_i];
                const pb = out.vertices.items[b_i];
                const ab = pb.sub(pa);
                const ab_len_sq = vec3LenSq(ab);
                if (!(ab_len_sq > 1e-10)) continue;
                const ab_len = @sqrt(ab_len_sq);
                const eff_tol = @min(perp_tol, 0.18 * ab_len);
                const eff_tol_sq = eff_tol * eff_tol;

                const cx0: i64 = @intFromFloat(@floor((@min(pa.x, pb.x) - eff_tol) * inv_cell));
                const cx1: i64 = @intFromFloat(@floor((@max(pa.x, pb.x) + eff_tol) * inv_cell));
                const cy0: i64 = @intFromFloat(@floor((@min(pa.y, pb.y) - eff_tol) * inv_cell));
                const cy1: i64 = @intFromFloat(@floor((@max(pa.y, pb.y) + eff_tol) * inv_cell));
                const cz0: i64 = @intFromFloat(@floor((@min(pa.z, pb.z) - eff_tol) * inv_cell));
                const cz1: i64 = @intFromFloat(@floor((@max(pa.z, pb.z) + eff_tol) * inv_cell));

                var best_s: f64 = 0.0;
                var best_d2: f64 = eff_tol_sq;
                var best_pid: ?u32 = null;

                const box_cells = (cx1 - cx0 + 1) * (cy1 - cy0 + 1) * (cz1 - cz0 + 1);
                if (box_cells <= 128) {
                    var gx = cx0;
                    while (gx <= cx1) : (gx += 1) {
                        var gy = cy0;
                        while (gy <= cy1) : (gy += 1) {
                            var gz = cz0;
                            while (gz <= cz1) : (gz += 1) {
                                const ck = hashCellKey3D(gx, gy, gz);
                                if (grid_buckets.get(ck)) |bucket| {
                                    for (bucket.items) |cand_pid| {
                                        if (cand_pid == pa_id or cand_pid == pb_id or cand_pid == pc_id) continue;
                                        const pm = canon_pos.items[cand_pid];
                                        const s = pm.sub(pa).dot(ab) / ab_len_sq;
                                        if (s <= 0.01 or s >= 0.99) continue;
                                        const proj = pa.add(ab.scale(s));
                                        const d2 = vec3LenSq(pm.sub(proj));
                                        if (d2 < best_d2) {
                                            best_d2 = d2;
                                            best_s = s;
                                            best_pid = cand_pid;
                                        }
                                    }
                                }
                            }
                        }
                    }
                } else if (open_pos_list.items.len <= 2048) {
                    const min_x = @min(pa.x, pb.x) - eff_tol;
                    const max_x = @max(pa.x, pb.x) + eff_tol;
                    const min_y = @min(pa.y, pb.y) - eff_tol;
                    const max_y = @max(pa.y, pb.y) + eff_tol;
                    const min_z = @min(pa.z, pb.z) - eff_tol;
                    const max_z = @max(pa.z, pb.z) + eff_tol;
                    for (open_pos_list.items) |cand_pid| {
                        if (cand_pid == pa_id or cand_pid == pb_id or cand_pid == pc_id) continue;
                        const pm = canon_pos.items[cand_pid];
                        if (pm.x < min_x or pm.x > max_x or pm.y < min_y or pm.y > max_y or pm.z < min_z or pm.z > max_z) continue;
                        const s = pm.sub(pa).dot(ab) / ab_len_sq;
                        if (s <= 0.01 or s >= 0.99) continue;
                        const proj = pa.add(ab.scale(s));
                        const d2 = vec3LenSq(pm.sub(proj));
                        if (d2 < best_d2) {
                            best_d2 = d2;
                            best_s = s;
                            best_pid = cand_pid;
                        }
                    }
                } else continue;

                if (best_pid) |mpid| {
                    const pm = canon_pos.items[mpid];
                    const pc = out.vertices.items[c_i];
                    // Prevent creating non-manifold edges if (mpid, pc_id) already has >= 2 incident triangles
                    if ((edge_counts.get(makeUndirectedEdgeKey(mpid, pc_id)) orelse 0) >= 2) continue;
                    // Ensure both child triangles keep positive orientation matching parent
                    const n_par = pb.sub(pa).cross(pc.sub(pa));
                    const n1 = pm.sub(pa).cross(pc.sub(pa));
                    const n2 = pb.sub(pm).cross(pc.sub(pm));
                    if (n1.dot(n_par) <= 0.0 or n2.dot(n_par) <= 0.0) continue;
                    if (vec3LenSq(n1) < 1e-22 or vec3LenSq(n2) < 1e-22) continue;
                    // Allow seam splits except extreme near-zero degenerate slivers (Stage 5 cleans minor needles after stitching)
                    const q_par = triQuality3D(pa, pb, pc);
                    const q_child = @min(triQuality3D(pa, pm, pc), triQuality3D(pm, pb, pc));
                    if (best_d2 > 1e-6 and q_child < @min(0.004, 0.25 * q_par)) continue;

                    const na = out.normals.items[a_i];
                    const nb = out.normals.items[b_i];
                    const nm = na.scale(1.0 - best_s).add(nb.scale(best_s)).normalize();
                    const m_idx: u32 = @intCast(out.vertices.items.len);
                    try out.vertices.append(allocator, pm);
                    try out.normals.append(allocator, nm);

                    const tid = if (t_idx < out.triangle_to_topo_id.items.len)
                        out.triangle_to_topo_id.items[t_idx]
                    else
                        makeTopoId(out.solid_id, SUBSHAPE_FACE, 1);
                    const curv = out.getCurvature(t_idx);

                    // Replace (a, b, c) -> (a, m, c) and append (m, b, c)
                    out.indices.items[t_idx * 3 + 0] = a_i;
                    out.indices.items[t_idx * 3 + 1] = m_idx;
                    out.indices.items[t_idx * 3 + 2] = c_i;
                    try out.addTriangle(m_idx, b_i, c_i, tid, curv);

                    split_any = true;
                    did_split_tri = true;
                }
            }
        }
        _ = pass_idx;
        if (!split_any) break;
    }

    // --- Stage 2B: Mutual-Nearest Open Boundary Seam Vertex Snapping ---
    // Snaps opposing A/B seam vertices within 0.05 mm onto their shared midpoint while strictly
    // forbidding collapses between 1-ring or 2-ring neighbors on the same open boundary loop.
    {
        const snap_tol: f64 = 0.05;
        const v_count = out.vertices.items.len;
        const tri_count = out.indices.items.len / 3;
        var pos_map = std.AutoHashMap(u64, u32).init(allocator);
        defer pos_map.deinit();
        var pos_id = try allocator.alloc(u32, v_count);
        defer allocator.free(pos_id);
        var canon_pos: std.ArrayList(Vec3d) = .empty;
        defer canon_pos.deinit(allocator);

        for (out.vertices.items, 0..) |vp, vi| {
            const pk = hashPosOnlyKey(vp);
            if (pos_map.get(pk)) |pid| {
                pos_id[vi] = pid;
            } else {
                const pid: u32 = @intCast(canon_pos.items.len);
                try pos_map.put(pk, pid);
                try canon_pos.append(allocator, vp);
                pos_id[vi] = pid;
            }
        }

        var edge_counts = std.AutoHashMap(u64, u32).init(allocator);
        defer edge_counts.deinit();
        for (0..tri_count) |t| {
            const a = pos_id[out.indices.items[t * 3 + 0]];
            const b = pos_id[out.indices.items[t * 3 + 1]];
            const c = pos_id[out.indices.items[t * 3 + 2]];
            if (a == b or b == c or c == a) continue;
            inline for ([3][2]u32{ .{ a, b }, .{ b, c }, .{ c, a } }) |e| {
                const ek = makeUndirectedEdgeKey(e[0], e[1]);
                const gop = try edge_counts.getOrPut(ek);
                if (gop.found_existing) gop.value_ptr.* += 1 else gop.value_ptr.* = 1;
            }
        }

        const num_pos = canon_pos.items.len;
        const is_open_pos = try allocator.alloc(bool, num_pos);
        defer allocator.free(is_open_pos);
        @memset(is_open_pos, false);
        var open_cnt: usize = 0;
        var it_e = edge_counts.iterator();
        while (it_e.next()) |entry| {
            if (entry.value_ptr.* == 1) {
                is_open_pos[@intCast(entry.key_ptr.* >> 32)] = true;
                is_open_pos[@intCast(entry.key_ptr.* & 0xFFFFFFFF)] = true;
                open_cnt += 1;
            }
        }

        if (open_cnt > 0) {
            const snap_tol_sq = snap_tol * snap_tol;
            const inv_cell = 1.0 / (snap_tol * 2.0);

            // Track open-edge neighbors per canonical vertex so we only snap vertices that
            // actually zipper open edges without merging 2-manifold interior edges into nmE.
            var open_nbrs = std.AutoHashMap(u32, std.ArrayList(u32)).init(allocator);
            defer {
                var oit = open_nbrs.valueIterator();
                while (oit.next()) |lst| lst.deinit(allocator);
                open_nbrs.deinit();
            }
            var it_oe = edge_counts.iterator();
            while (it_oe.next()) |entry| {
                if (entry.value_ptr.* == 1) {
                    const u: u32 = @intCast(entry.key_ptr.* >> 32);
                    const v: u32 = @intCast(entry.key_ptr.* & 0xFFFFFFFF);
                    const gu = try open_nbrs.getOrPut(u);
                    if (!gu.found_existing) gu.value_ptr.* = .empty;
                    try gu.value_ptr.append(allocator, v);
                    const gv = try open_nbrs.getOrPut(v);
                    if (!gv.found_existing) gv.value_ptr.* = .empty;
                    try gv.value_ptr.append(allocator, u);
                }
            }

            var grid = std.AutoHashMap(u64, std.ArrayList(u32)).init(allocator);
            defer {
                var git = grid.valueIterator();
                while (git.next()) |lst| lst.deinit(allocator);
                grid.deinit();
            }
            for (0..num_pos) |pi| {
                if (!is_open_pos[pi]) continue;
                const p = canon_pos.items[pi];
                const ck = hashCellKey3D(
                    @intFromFloat(@floor(p.x * inv_cell)),
                    @intFromFloat(@floor(p.y * inv_cell)),
                    @intFromFloat(@floor(p.z * inv_cell)),
                );
                const gop = try grid.getOrPut(ck);
                if (!gop.found_existing) gop.value_ptr.* = .empty;
                try gop.value_ptr.append(allocator, @intCast(pi));
            }

            const target_pos = try allocator.alloc(Vec3d, num_pos);
            defer allocator.free(target_pos);
            @memcpy(target_pos, canon_pos.items);
            const snapped = try allocator.alloc(bool, num_pos);
            defer allocator.free(snapped);
            @memset(snapped, false);

            for (0..num_pos) |pi| {
                if (!is_open_pos[pi] or snapped[pi]) continue;
                const p = canon_pos.items[pi];
                const pi_u32: u32 = @intCast(pi);
                const pi_nbrs = if (open_nbrs.get(pi_u32)) |l| l.items else &[_]u32{};
                if (pi_nbrs.len == 0) continue;

                const cx: i64 = @intFromFloat(@floor(p.x * inv_cell));
                const cy: i64 = @intFromFloat(@floor(p.y * inv_cell));
                const cz: i64 = @intFromFloat(@floor(p.z * inv_cell));
                var best_d2 = snap_tol_sq;
                var best_other: ?u32 = null;
                var dx: i64 = -1;
                while (dx <= 1) : (dx += 1) {
                    var dy: i64 = -1;
                    while (dy <= 1) : (dy += 1) {
                        var dz: i64 = -1;
                        while (dz <= 1) : (dz += 1) {
                            if (grid.get(hashCellKey3D(cx + dx, cy + dy, cz + dz))) |bucket| {
                                for (bucket.items) |cand| {
                                    if (cand == pi_u32 or snapped[cand]) continue;
                                    // Don't collapse two vertices that already share an edge
                                    if (edge_counts.contains(makeUndirectedEdgeKey(pi_u32, cand))) continue;
                                    // Reject if merging pi and cand would collide two edges onto an already-2-manifold edge
                                    const cand_nbrs = if (open_nbrs.get(cand)) |l| l.items else &[_]u32{};
                                    var creates_nm = false;
                                    for (pi_nbrs) |nw| {
                                        if ((edge_counts.get(makeUndirectedEdgeKey(cand, nw)) orelse 0) >= 2) {
                                            creates_nm = true;
                                            break;
                                        }
                                        for (cand_nbrs) |cw| {
                                            if (nw == cw) {
                                                creates_nm = true;
                                                break;
                                            }
                                        }
                                        if (creates_nm) break;
                                    }
                                    if (creates_nm) continue;
                                    for (cand_nbrs) |nw| {
                                        if ((edge_counts.get(makeUndirectedEdgeKey(pi_u32, nw)) orelse 0) >= 2) {
                                            creates_nm = true;
                                            break;
                                        }
                                    }
                                    if (creates_nm) continue;

                                    const d2 = vec3LenSq(p.sub(canon_pos.items[cand]));
                                    if (d2 < best_d2) {
                                        best_d2 = d2;
                                        best_other = cand;
                                    }
                                }
                            }
                        }
                    }
                }
                if (best_other) |other| {
                    const mid = p.add(canon_pos.items[other]).scale(0.5);
                    target_pos[pi] = mid;
                    target_pos[other] = mid;
                    snapped[pi] = true;
                    snapped[other] = true;
                }
            }

            for (out.vertices.items, 0..) |*vp, vi| {
                const pid = pos_id[vi];
                if (snapped[pid]) vp.* = target_pos[pid];
            }
        }
    }

    // --- Stage 3: Coplanar Needle-Sliver Diagonal Edge Flips (2 passes) ---
    // Improves flat-face CSG slivers (Q < 0.08) without altering geometry by even 1e-12 mm.
    for (0..2) |_| {
        const tri_count = out.indices.items.len / 3;
        if (tri_count < 4) break;

        const EdgeAdj = struct {
            t0: usize,
            e0: u8,
            t1: usize = std.math.maxInt(usize),
            e1: u8 = 0,
            count: u8 = 1,
        };
        var emap = std.AutoHashMap(u64, EdgeAdj).init(allocator);
        defer emap.deinit();
        try emap.ensureTotalCapacity(@intCast(@min(tri_count * 2, 400_000)));

        for (0..tri_count) |t| {
            const tv = [3]u32{
                out.indices.items[t * 3 + 0],
                out.indices.items[t * 3 + 1],
                out.indices.items[t * 3 + 2],
            };
            if (tv[0] == tv[1] or tv[1] == tv[2] or tv[2] == tv[0]) continue;
            for (0..3) |ei| {
                const ek = makeUndirectedEdgeKey(tv[ei], tv[(ei + 1) % 3]);
                const gop = try emap.getOrPut(ek);
                if (gop.found_existing) {
                    if (gop.value_ptr.count == 1) {
                        gop.value_ptr.t1 = t;
                        gop.value_ptr.e1 = @intCast(ei);
                    }
                    gop.value_ptr.count +|= 1;
                } else {
                    gop.value_ptr.* = .{ .t0 = t, .e0 = @intCast(ei) };
                }
            }
        }

        const locked = try allocator.alloc(bool, tri_count);
        defer allocator.free(locked);
        @memset(locked, false);

        var flipped_any = false;
        var it = emap.iterator();
        while (it.next()) |entry| {
            const adj = entry.value_ptr.*;
            if (adj.count != 2) continue;
            if (locked[adj.t0] or locked[adj.t1]) continue;

            const tv0 = [3]u32{
                out.indices.items[adj.t0 * 3 + 0],
                out.indices.items[adj.t0 * 3 + 1],
                out.indices.items[adj.t0 * 3 + 2],
            };
            const tv1 = [3]u32{
                out.indices.items[adj.t1 * 3 + 0],
                out.indices.items[adj.t1 * 3 + 1],
                out.indices.items[adj.t1 * 3 + 2],
            };
            const u = tv0[adj.e0];
            const v = tv0[(adj.e0 + 1) % 3];
            const a = tv0[(adj.e0 + 2) % 3];
            const nb_u = tv1[adj.e1];
            const nb_v = tv1[(adj.e1 + 1) % 3];
            if (nb_u != v or nb_v != u) continue;
            const b = tv1[(adj.e1 + 2) % 3];
            if (a == b or a == u or a == v or b == u or b == v) continue;
            if (emap.contains(makeUndirectedEdgeKey(a, b))) continue;

            const pu = out.vertices.items[u];
            const pv = out.vertices.items[v];
            const pa = out.vertices.items[a];
            const pb = out.vertices.items[b];

            const q_before = @min(triQuality3D(pu, pv, pa), triQuality3D(pv, pu, pb));
            if (q_before >= 0.08) continue;

            // Only flip strictly coplanar pairs (n0 · n1 > 0.995) so sharp creases are never touched
            const n0 = pv.sub(pu).cross(pa.sub(pu));
            const n1 = pu.sub(pv).cross(pb.sub(pv));
            const l0 = n0.length();
            const l1 = n1.length();
            if (!(l0 > 1e-14 and l1 > 1e-14)) continue;
            if (n0.dot(n1) / (l0 * l1) < 0.995) continue;

            const na = pb.sub(pa).cross(pv.sub(pa));
            const nb = pa.sub(pb).cross(pu.sub(pb));
            const la = na.length();
            const lb = nb.length();
            if (!(la > 1e-14 and lb > 1e-14)) continue;
            if (na.dot(n0) <= 0.0 or nb.dot(n0) <= 0.0) continue;

            const q_after = @min(triQuality3D(pa, pb, pv), triQuality3D(pb, pa, pu));
            if (q_after > q_before + 0.03) {
                out.indices.items[adj.t0 * 3 + 0] = a;
                out.indices.items[adj.t0 * 3 + 1] = b;
                out.indices.items[adj.t0 * 3 + 2] = v;
                out.indices.items[adj.t1 * 3 + 0] = b;
                out.indices.items[adj.t1 * 3 + 1] = a;
                out.indices.items[adj.t1 * 3 + 2] = u;
                locked[adj.t0] = true;
                locked[adj.t1] = true;
                flipped_any = true;
            }
        }
        if (!flipped_any) break;
    }

    // --- Stage 4: Disconnected Micro-Island Debris Pruner ---
    // Drops tiny disconnected 1..4 triangle clipping shards (< 0.5% of total area) left floating
    // along curved CSG cut seams without touching any genuine multi-body solid component.
    {
        const v_count = out.vertices.items.len;
        const tri_count = out.indices.items.len / 3;
        if (tri_count >= 16 and v_count >= 4) {
            var pos_map = std.AutoHashMap(u64, u32).init(allocator);
            defer pos_map.deinit();
            const pos_id = try allocator.alloc(u32, v_count);
            defer allocator.free(pos_id);
            var num_pos: u32 = 0;
            for (out.vertices.items, 0..) |vp, vi| {
                const pk = hashPosOnlyKey(vp);
                if (pos_map.get(pk)) |pid| {
                    pos_id[vi] = pid;
                } else {
                    try pos_map.put(pk, num_pos);
                    pos_id[vi] = num_pos;
                    num_pos += 1;
                }
            }

            const parent = try allocator.alloc(u32, num_pos);
            defer allocator.free(parent);
            for (0..num_pos) |i| parent[i] = @intCast(i);

            const ufFind = struct {
                fn find(par: []u32, x0: u32) u32 {
                    var x = x0;
                    while (par[x] != x) {
                        par[x] = par[par[x]];
                        x = par[x];
                    }
                    return x;
                }
                fn unite(par: []u32, a: u32, b: u32) void {
                    const ra = find(par, a);
                    const rb = find(par, b);
                    if (ra != rb) par[rb] = ra;
                }
            };

            for (0..tri_count) |t| {
                const pa = pos_id[out.indices.items[t * 3 + 0]];
                const pb = pos_id[out.indices.items[t * 3 + 1]];
                const pc = pos_id[out.indices.items[t * 3 + 2]];
                ufFind.unite(parent, pa, pb);
                ufFind.unite(parent, pb, pc);
            }

            const comp_tris = try allocator.alloc(u32, num_pos);
            defer allocator.free(comp_tris);
            @memset(comp_tris, 0);
            const comp_area = try allocator.alloc(f64, num_pos);
            defer allocator.free(comp_area);
            @memset(comp_area, 0.0);

            var total_area: f64 = 0.0;
            for (0..tri_count) |t| {
                const idx0 = out.indices.items[t * 3 + 0];
                const idx1 = out.indices.items[t * 3 + 1];
                const idx2 = out.indices.items[t * 3 + 2];
                const r = ufFind.find(parent, pos_id[idx0]);
                const area = 0.5 * out.vertices.items[idx1].sub(out.vertices.items[idx0]).cross(out.vertices.items[idx2].sub(out.vertices.items[idx0])).length();
                comp_tris[r] += 1;
                comp_area[r] += area;
                total_area += area;
            }

            const area_thresh = total_area * 0.005;
            var write_t: usize = 0;
            for (0..tri_count) |t| {
                const idx0 = out.indices.items[t * 3 + 0];
                const idx1 = out.indices.items[t * 3 + 1];
                const idx2 = out.indices.items[t * 3 + 2];
                const r = ufFind.find(parent, pos_id[idx0]);
                if (comp_tris[r] <= 4 and comp_area[r] < area_thresh) continue;
                if (write_t != t) {
                    out.indices.items[write_t * 3 + 0] = idx0;
                    out.indices.items[write_t * 3 + 1] = idx1;
                    out.indices.items[write_t * 3 + 2] = idx2;
                    if (t < out.triangle_to_topo_id.items.len) {
                        out.triangle_to_topo_id.items[write_t] = out.triangle_to_topo_id.items[t];
                    }
                    if (t < out.triangle_curvatures.items.len) {
                        out.triangle_curvatures.items[write_t] = out.triangle_curvatures.items[t];
                    }
                }
                write_t += 1;
            }
            if (write_t > 0 and write_t < tri_count) {
                out.indices.items.len = write_t * 3;
                if (out.triangle_to_topo_id.items.len > write_t) out.triangle_to_topo_id.items.len = write_t;
                if (out.triangle_curvatures.items.len > write_t) out.triangle_curvatures.items.len = write_t;
            }
        }
    }

    // --- Stage 5: Post-Boolean Needle Edge-Collapse & Constrained Delaunay Retriangulation ---
    collapseAndRetriangulateCsgSeams(out, allocator) catch {};

    // --- Stage 6: Final Zero-Area / Collapsed-Vertex Degenerate Facet Stripper ---
    {
        const final_tris = out.indices.items.len / 3;
        var wt: usize = 0;
        for (0..final_tris) |t| {
            const v_i0 = out.indices.items[t * 3 + 0];
            const v_i1 = out.indices.items[t * 3 + 1];
            const v_i2 = out.indices.items[t * 3 + 2];
            if (v_i0 == v_i1 or v_i1 == v_i2 or v_i2 == v_i0) continue;
            const p0 = out.vertices.items[v_i0];
            const p1 = out.vertices.items[v_i1];
            const p2 = out.vertices.items[v_i2];
            const area2_sq = vec3LenSq(p1.sub(p0).cross(p2.sub(p0)));
            if (!(area2_sq > 1e-18)) continue;
            if (wt != t) {
                out.indices.items[wt * 3 + 0] = v_i0;
                out.indices.items[wt * 3 + 1] = v_i1;
                out.indices.items[wt * 3 + 2] = v_i2;
                if (t < out.triangle_to_topo_id.items.len) {
                    out.triangle_to_topo_id.items[wt] = out.triangle_to_topo_id.items[t];
                }
                if (t < out.triangle_curvatures.items.len) {
                    out.triangle_curvatures.items[wt] = out.triangle_curvatures.items[t];
                }
            }
            wt += 1;
        }
        if (wt < final_tris) {
            out.indices.items.len = wt * 3;
            if (out.triangle_to_topo_id.items.len > wt) out.triangle_to_topo_id.items.len = wt;
            if (out.triangle_curvatures.items.len > wt) out.triangle_curvatures.items.len = wt;
        }
    }
}

/// Eliminates extreme needle triangles (aspect ratio > 20:1) along boolean intersection seams via
/// manifold link-condition-verified short-edge collapse followed by constrained coplanar Delaunay edge flips.
pub fn collapseAndRetriangulateCsgSeams(out: *BRepSolid, allocator: std.mem.Allocator) !void {
    const AR_LIMIT: f64 = 20.0;
    const max_tris: usize = 200_000;

    // Pass 5A: Manifold link-condition short-edge collapse (up to 3 sweeps)
    for (0..3) |_| {
        const v_count = out.vertices.items.len;
        const tri_count = out.indices.items.len / 3;
        if (tri_count < 4 or v_count < 4 or tri_count > max_tris) break;

        var pos_map = std.AutoHashMap(u64, u32).init(allocator);
        defer pos_map.deinit();
        const pos_id = try allocator.alloc(u32, v_count);
        defer allocator.free(pos_id);
        var canon_pos: std.ArrayList(Vec3d) = .empty;
        defer canon_pos.deinit(allocator);
        var canon_rep: std.ArrayList(u32) = .empty;
        defer canon_rep.deinit(allocator);

        for (out.vertices.items, 0..) |vp, vi| {
            const pk = hashPosOnlyKey(vp);
            if (pos_map.get(pk)) |pid| {
                pos_id[vi] = pid;
            } else {
                const pid: u32 = @intCast(canon_pos.items.len);
                try pos_map.put(pk, pid);
                try canon_pos.append(allocator, vp);
                try canon_rep.append(allocator, @intCast(vi));
                pos_id[vi] = pid;
            }
        }

        const num_pos = canon_pos.items.len;
        const vert_edge_cnt = try allocator.alloc(std.ArrayList(u32), num_pos);
        for (vert_edge_cnt) |*lst| lst.* = .empty;
        defer {
            for (vert_edge_cnt) |*lst| lst.deinit(allocator);
            allocator.free(vert_edge_cnt);
        }

        const vert_nbrs = try allocator.alloc(std.ArrayList(u32), num_pos);
        for (vert_nbrs) |*lst| lst.* = .empty;
        defer {
            for (vert_nbrs) |*lst| lst.deinit(allocator);
            allocator.free(vert_nbrs);
        }

        const vert_tris = try allocator.alloc(std.ArrayList(usize), num_pos);
        for (vert_tris) |*lst| lst.* = .empty;
        defer {
            for (vert_tris) |*lst| lst.deinit(allocator);
            allocator.free(vert_tris);
        }

        const CanonEdgeAdj = struct { t0: usize, t1: usize = std.math.maxInt(usize), count: u8 = 1 };
        var canon_edges = std.AutoHashMap(u64, CanonEdgeAdj).init(allocator);
        defer canon_edges.deinit();
        try canon_edges.ensureTotalCapacity(@intCast(@min(tri_count * 2, 400_000)));

        const is_seam_vert = try allocator.alloc(bool, num_pos);
        defer allocator.free(is_seam_vert);
        @memset(is_seam_vert, false);

        const is_nm_vert = try allocator.alloc(bool, num_pos);
        defer allocator.free(is_nm_vert);
        @memset(is_nm_vert, false);

        const is_bnd_vert = try allocator.alloc(bool, num_pos);
        defer allocator.free(is_bnd_vert);
        @memset(is_bnd_vert, false);

        for (0..tri_count) |t| {
            const c = [3]u32{
                pos_id[out.indices.items[t * 3 + 0]],
                pos_id[out.indices.items[t * 3 + 1]],
                pos_id[out.indices.items[t * 3 + 2]],
            };
            if (c[0] == c[1] or c[1] == c[2] or c[2] == c[0]) continue;
            inline for (c) |cv| try vert_tris[cv].append(allocator, t);
            inline for ([3][2]u32{ .{ c[0], c[1] }, .{ c[1], c[2] }, .{ c[2], c[0] } }) |e| {
                const ek = makeUndirectedEdgeKey(e[0], e[1]);
                const gop = try canon_edges.getOrPut(ek);
                if (gop.found_existing) {
                    if (gop.value_ptr.count == 1) gop.value_ptr.t1 = t;
                    gop.value_ptr.count +|= 1;
                } else {
                    gop.value_ptr.* = .{ .t0 = t };
                }
            }
        }

        var eit = canon_edges.iterator();
        while (eit.next()) |entry| {
            const adj = entry.value_ptr.*;
            const u: u32 = @intCast(entry.key_ptr.* >> 32);
            const v: u32 = @intCast(entry.key_ptr.* & 0xFFFFFFFF);
            try vert_nbrs[u].append(allocator, v);
            try vert_nbrs[v].append(allocator, u);
            if (adj.count == 1) {
                is_bnd_vert[u] = true;
                is_bnd_vert[v] = true;
                is_seam_vert[u] = true;
                is_seam_vert[v] = true;
            } else if (adj.count > 2) {
                is_nm_vert[u] = true;
                is_nm_vert[v] = true;
            } else if (adj.count == 2) {
                if (adj.t0 < out.triangle_to_topo_id.items.len and adj.t1 < out.triangle_to_topo_id.items.len) {
                    if (!out.triangle_to_topo_id.items[adj.t0].eql(out.triangle_to_topo_id.items[adj.t1])) {
                        is_seam_vert[u] = true;
                        is_seam_vert[v] = true;
                    }
                }
                const n0 = out.vertices.items[out.indices.items[adj.t0 * 3 + 1]].sub(out.vertices.items[out.indices.items[adj.t0 * 3 + 0]])
                    .cross(out.vertices.items[out.indices.items[adj.t0 * 3 + 2]].sub(out.vertices.items[out.indices.items[adj.t0 * 3 + 0]]));
                const n1 = out.vertices.items[out.indices.items[adj.t1 * 3 + 1]].sub(out.vertices.items[out.indices.items[adj.t1 * 3 + 0]])
                    .cross(out.vertices.items[out.indices.items[adj.t1 * 3 + 2]].sub(out.vertices.items[out.indices.items[adj.t1 * 3 + 0]]));
                const l0 = n0.length();
                const l1 = n1.length();
                if (l0 > 1e-14 and l1 > 1e-14 and (n0.dot(n1) / (l0 * l1)) < 0.85) {
                    is_seam_vert[u] = true;
                    is_seam_vert[v] = true;
                }
            }
        }

        const vert_locked = try allocator.alloc(bool, num_pos);
        defer allocator.free(vert_locked);
        @memset(vert_locked, false);

        const tri_deleted = try allocator.alloc(bool, tri_count);
        defer allocator.free(tri_deleted);
        @memset(tri_deleted, false);

        var collapsed_any = false;

        for (0..tri_count) |t| {
            if (tri_deleted[t]) continue;
            const ir = [3]u32{
                out.indices.items[t * 3 + 0],
                out.indices.items[t * 3 + 1],
                out.indices.items[t * 3 + 2],
            };
            const cr = [3]u32{ pos_id[ir[0]], pos_id[ir[1]], pos_id[ir[2]] };
            if (cr[0] == cr[1] or cr[1] == cr[2] or cr[2] == cr[0]) continue;

            const ar = triAspectRatio(out.vertices.items[ir[0]], out.vertices.items[ir[1]], out.vertices.items[ir[2]]);
            if (ar <= AR_LIMIT) continue;

            // Find shortest edge in needle triangle
            var best_ei: usize = 0;
            var best_len: f64 = 1e30;
            for (0..3) |ei| {
                const len_e = out.vertices.items[ir[(ei + 1) % 3]].sub(out.vertices.items[ir[ei]]).length();
                if (len_e < best_len) {
                    best_len = len_e;
                    best_ei = ei;
                }
            }

            const ca = cr[best_ei];
            const cb = cr[(best_ei + 1) % 3];
            const ia = ir[best_ei];
            const ib = ir[(best_ei + 1) % 3];
            if (vert_locked[ca] or vert_locked[cb]) continue;
            if (is_nm_vert[ca] or is_nm_vert[cb]) continue;

            const ek = makeUndirectedEdgeKey(ca, cb);
            const eadj = canon_edges.get(ek) orelse continue;
            if (eadj.count != 2 and eadj.count != 1) continue;
            if (eadj.count == 2 and (is_bnd_vert[ca] != is_bnd_vert[cb])) continue;

            // Canonical link condition: |N(ca) \cap N(cb)| == eadj.count
            var common_nbrs: usize = 0;
            for (vert_nbrs[ca].items) |na_v| {
                for (vert_nbrs[cb].items) |nb_v| {
                    if (na_v == nb_v) {
                        common_nbrs += 1;
                        break;
                    }
                }
            }
            if (common_nbrs != eadj.count) continue;

            // Never destroy two distinct sharp/seam corners; keep seam vertex fixed and drop non-seam vertex
            if (is_seam_vert[ca] and is_seam_vert[cb] and is_bnd_vert[ca]) continue;

            var drop_c = ca;
            var keep_c = cb;
            var keep_raw = ib;
            if (is_seam_vert[ca] and !is_seam_vert[cb]) {
                drop_c = cb;
                keep_c = ca;
                keep_raw = ia;
            }
            // If drop_c sits on a sharp seam corner, ensure keep_c stays on same flat face tangent (skip double-seam corner)
            if (is_seam_vert[drop_c] and is_seam_vert[keep_c]) {
                // Allow only if drop_c touches at most 2 seam edges collinearly (all seam triangles on smooth edge)
                var crease_edges: usize = 0;
                for (vert_nbrs[drop_c].items) |nv| {
                    const ne = canon_edges.get(makeUndirectedEdgeKey(drop_c, nv)) orelse continue;
                    if (ne.count == 2) {
                        const fn0 = out.vertices.items[out.indices.items[ne.t0 * 3 + 1]].sub(out.vertices.items[out.indices.items[ne.t0 * 3 + 0]])
                            .cross(out.vertices.items[out.indices.items[ne.t0 * 3 + 2]].sub(out.vertices.items[out.indices.items[ne.t0 * 3 + 0]]));
                        const fn1 = out.vertices.items[out.indices.items[ne.t1 * 3 + 1]].sub(out.vertices.items[out.indices.items[ne.t1 * 3 + 0]])
                            .cross(out.vertices.items[out.indices.items[ne.t1 * 3 + 2]].sub(out.vertices.items[out.indices.items[ne.t1 * 3 + 0]]));
                        const fl0 = fn0.length();
                        const fl1 = fn1.length();
                        if (fl0 > 1e-14 and fl1 > 1e-14 and (fn0.dot(fn1) / (fl0 * fl1)) < 0.85) crease_edges += 1;
                    }
                }
                if (crease_edges > 2) continue;
            }

            // Geometric validation over every surviving triangle touching drop_c
            const keep_pos = canon_pos.items[keep_c];
            var geom_ok = true;
            for (vert_tris[drop_c].items) |nt| {
                if (tri_deleted[nt]) {
                    geom_ok = false;
                    break;
                }
                const ni = [3]u32{
                    out.indices.items[nt * 3 + 0],
                    out.indices.items[nt * 3 + 1],
                    out.indices.items[nt * 3 + 2],
                };
                const nc = [3]u32{ pos_id[ni[0]], pos_id[ni[1]], pos_id[ni[2]] };
                if (nc[0] == keep_c or nc[1] == keep_c or nc[2] == keep_c) continue; // deleted triangle sharing collapsed edge

                const old_p = [3]Vec3d{ out.vertices.items[ni[0]], out.vertices.items[ni[1]], out.vertices.items[ni[2]] };
                const n_before = old_p[1].sub(old_p[0]).cross(old_p[2].sub(old_p[0]));
                const l_before = n_before.length();
                if (l_before <= 1e-15) continue;

                var new_p = old_p;
                for (0..3) |k| {
                    if (nc[k] == drop_c) new_p[k] = keep_pos;
                }
                const n_after = new_p[1].sub(new_p[0]).cross(new_p[2].sub(new_p[0]));
                const l_after = n_after.length();
                if (l_after <= 1e-14) {
                    geom_ok = false;
                    break;
                }
                if (n_before.scale(1.0 / l_before).dot(n_after.scale(1.0 / l_after)) < 0.70) {
                    geom_ok = false;
                    break;
                }
                const old_ar = triAspectRatio(old_p[0], old_p[1], old_p[2]);
                const new_ar = triAspectRatio(new_p[0], new_p[1], new_p[2]);
                if (new_ar > @max(AR_LIMIT, old_ar * 1.1)) {
                    geom_ok = false;
                    break;
                }
            }
            if (!geom_ok) continue;

            // Check keep_raw vertex matches canonical keep_c
            const rep_target = if (pos_id[keep_raw] == keep_c) keep_raw else canon_rep.items[keep_c];

            // Commit collapse drop_c -> keep_c across all incident triangles, locking 1-ring for pass safety
            for (vert_tris[drop_c].items) |nt| {
                const ni = [3]u32{
                    out.indices.items[nt * 3 + 0],
                    out.indices.items[nt * 3 + 1],
                    out.indices.items[nt * 3 + 2],
                };
                const nc = [3]u32{ pos_id[ni[0]], pos_id[ni[1]], pos_id[ni[2]] };
                inline for (nc) |vlock| vert_locked[vlock] = true;
                if (nc[0] == keep_c or nc[1] == keep_c or nc[2] == keep_c) {
                    tri_deleted[nt] = true;
                } else {
                    for (0..3) |k| {
                        if (nc[k] == drop_c) {
                            // Prefer matching normal vertex index at keep_c if one existed in collapsed pair, else rep_target
                            out.indices.items[nt * 3 + k] = rep_target;
                        }
                    }
                }
            }
            for (vert_tris[keep_c].items) |nt| {
                const nc0 = pos_id[out.indices.items[nt * 3 + 0]];
                const nc1 = pos_id[out.indices.items[nt * 3 + 1]];
                const nc2 = pos_id[out.indices.items[nt * 3 + 2]];
                vert_locked[nc0] = true;
                vert_locked[nc1] = true;
                vert_locked[nc2] = true;
            }
            vert_locked[drop_c] = true;
            vert_locked[keep_c] = true;
            collapsed_any = true;
        }

        if (!collapsed_any) break;

        // Compact deleted triangles
        var write_t: usize = 0;
        for (0..tri_count) |t| {
            if (tri_deleted[t]) continue;
            const idx0 = out.indices.items[t * 3 + 0];
            const idx1 = out.indices.items[t * 3 + 1];
            const idx2 = out.indices.items[t * 3 + 2];
            if (idx0 == idx1 or idx1 == idx2 or idx2 == idx0) continue;
            if (write_t != t) {
                out.indices.items[write_t * 3 + 0] = idx0;
                out.indices.items[write_t * 3 + 1] = idx1;
                out.indices.items[write_t * 3 + 2] = idx2;
                if (t < out.triangle_to_topo_id.items.len) {
                    out.triangle_to_topo_id.items[write_t] = out.triangle_to_topo_id.items[t];
                }
                if (t < out.triangle_curvatures.items.len) {
                    out.triangle_curvatures.items[write_t] = out.triangle_curvatures.items[t];
                }
            }
            write_t += 1;
        }
        out.indices.items.len = write_t * 3;
        if (out.triangle_to_topo_id.items.len > write_t) out.triangle_to_topo_id.items.len = write_t;
        if (out.triangle_curvatures.items.len > write_t) out.triangle_curvatures.items.len = write_t;
    }

    // Pass 5B: Constrained coplanar Delaunay min-angle / max-AR edge-flip refinement
    for (0..4) |_| {
        const tri_count = out.indices.items.len / 3;
        if (tri_count < 2 or tri_count > max_tris) break;

        const FlipAdj = struct { t0: usize, e0: u8, t1: usize = std.math.maxInt(usize), e1: u8 = 0, count: u8 = 1 };
        var fmap = std.AutoHashMap(u64, FlipAdj).init(allocator);
        defer fmap.deinit();
        try fmap.ensureTotalCapacity(@intCast(@min(tri_count * 2, 400_000)));

        for (0..tri_count) |t| {
            const tv = [3]u32{
                out.indices.items[t * 3 + 0],
                out.indices.items[t * 3 + 1],
                out.indices.items[t * 3 + 2],
            };
            if (tv[0] == tv[1] or tv[1] == tv[2] or tv[2] == tv[0]) continue;
            for (0..3) |ei| {
                const ek = makeUndirectedEdgeKey(tv[ei], tv[(ei + 1) % 3]);
                const gop = try fmap.getOrPut(ek);
                if (gop.found_existing) {
                    if (gop.value_ptr.count == 1) {
                        gop.value_ptr.t1 = t;
                        gop.value_ptr.e1 = @intCast(ei);
                    }
                    gop.value_ptr.count +|= 1;
                } else {
                    gop.value_ptr.* = .{ .t0 = t, .e0 = @intCast(ei) };
                }
            }
        }

        const locked = try allocator.alloc(bool, tri_count);
        defer allocator.free(locked);
        @memset(locked, false);

        var flipped_new_edges = std.AutoHashMap(u64, void).init(allocator);
        defer flipped_new_edges.deinit();

        var flipped = false;
        var fit = fmap.iterator();
        while (fit.next()) |entry| {
            const adj = entry.value_ptr.*;
            if (adj.count != 2 or locked[adj.t0] or locked[adj.t1]) continue;
            if (adj.t0 < out.triangle_to_topo_id.items.len and adj.t1 < out.triangle_to_topo_id.items.len) {
                if (!out.triangle_to_topo_id.items[adj.t0].eql(out.triangle_to_topo_id.items[adj.t1])) continue;
            }
            const tv0 = [3]u32{ out.indices.items[adj.t0 * 3 + 0], out.indices.items[adj.t0 * 3 + 1], out.indices.items[adj.t0 * 3 + 2] };
            const tv1 = [3]u32{ out.indices.items[adj.t1 * 3 + 0], out.indices.items[adj.t1 * 3 + 1], out.indices.items[adj.t1 * 3 + 2] };
            const u = tv0[adj.e0];
            const v = tv0[(adj.e0 + 1) % 3];
            const a = tv0[(adj.e0 + 2) % 3];
            if (tv1[adj.e1] != v or tv1[(adj.e1 + 1) % 3] != u) continue;
            const b = tv1[(adj.e1 + 2) % 3];
            if (a == b or a == u or a == v or b == u or b == v) continue;
            const new_ek = makeUndirectedEdgeKey(a, b);
            if (fmap.contains(new_ek) or flipped_new_edges.contains(new_ek)) continue;

            const pu = out.vertices.items[u];
            const pv = out.vertices.items[v];
            const pa = out.vertices.items[a];
            const pb = out.vertices.items[b];

            const max_ar_before = @max(triAspectRatio(pu, pv, pa), triAspectRatio(pv, pu, pb));
            if (max_ar_before <= 4.0) continue;

            const n0 = pv.sub(pu).cross(pa.sub(pu));
            const n1 = pu.sub(pv).cross(pb.sub(pv));
            const l0 = n0.length();
            const l1 = n1.length();
            if (!(l0 > 1e-14 and l1 > 1e-14) or (n0.dot(n1) / (l0 * l1)) < 0.995) continue;

            const na = pb.sub(pa).cross(pv.sub(pa));
            const nb = pa.sub(pb).cross(pu.sub(pb));
            if (na.length() <= 1e-14 or nb.length() <= 1e-14) continue;
            if (na.dot(n0) <= 0.0 or nb.dot(n0) <= 0.0) continue;

            const max_ar_after = @max(triAspectRatio(pa, pb, pv), triAspectRatio(pb, pa, pu));
            if (max_ar_after < max_ar_before * 0.85) {
                out.indices.items[adj.t0 * 3 + 0] = a;
                out.indices.items[adj.t0 * 3 + 1] = b;
                out.indices.items[adj.t0 * 3 + 2] = v;
                out.indices.items[adj.t1 * 3 + 0] = b;
                out.indices.items[adj.t1 * 3 + 1] = a;
                out.indices.items[adj.t1 * 3 + 2] = u;
                flipped_new_edges.put(new_ek, {}) catch {};
                locked[adj.t0] = true;
                locked[adj.t1] = true;
                flipped = true;
            }
        }
        if (!flipped) break;
    }
}

// ============================================================================
// Canonical 18-Function C-ABI Entry Points
// ============================================================================

pub var active_sweep_depth: f64 = 10.0;

pub fn solid_kinematic_sweep(
    wire_h: u64,
    se3_expr_h: u64,
    cap_ends: bool,
) u64 {
    const alloc = memory.persistent_allocator;
    const wire = curve_wire.wire_store.get(wire_h) orelse return 0;

    var depth: f64 = active_sweep_depth;
    if (se3_expr_h != 0) {
        const v_in = [_]f64{1.0};
        const res_val = autodiff.expr_eval(se3_expr_h, &v_in, 1, null);
        if (res_val > 0.0) {
            depth = res_val;
        }
    }

    // Sample wire in 2D chart coordinates
    var samples: std.ArrayList(ProfileEdgeSample2D) = .empty;
    defer samples.deinit(alloc);

    for (wire.curve_handles) |ch| {
        if (curve_wire.curve_store.get(ch)) |curve| {
            const u_min = curve.knots[curve.degree];
            const u_max = curve.knots[curve.ctrl_count];
            const n_steps: usize = if (curve.degree == 1) 1 else 16;
            for (0..n_steps) |s| {
                const frac = @as(f64, @floatFromInt(s)) / @as(f64, @floatFromInt(n_steps));
                const t = u_min + frac * (u_max - u_min);
                const d = curve.evalDerivs(t);
                const speed = @sqrt(d.d1.x * d.d1.x + d.d1.y * d.d1.y);
                const k2d = if (speed > 1e-9)
                    @abs(d.d1.x * d.d2.y - d.d1.y * d.d2.x) / (speed * speed * speed)
                else
                    0.0;
                samples.append(alloc, .{
                    .u = d.point.x,
                    .v = d.point.y,
                    .curve_hash = ch & 0x3FFFFFFFFFFFFFFF,
                    .curvature_2d = k2d,
                }) catch return 0;
            }
        }
    }

    if (samples.items.len < 3) return 0;

    const normal = wire.frame_u.cross(wire.frame_v).normalize();
    const steps = [2]TrajectoryStep{
        .{ .v = 0.0, .translation = Vec3d.zero() },
        .{ .v = 1.0, .translation = normal.scale(depth) },
    };

    const outer_loop = ProfileLoop2D{
        .wire_id = "outer",
        .is_hole = false,
        .points = samples.items,
    };

    const f_hash = (@as(u64, next_solid_id) << 32) | 1;
    return sweepProfileLoopsSE3(
        alloc,
        f_hash,
        wire_h & 0x3FFFFFFFFFFFFFFF,
        wire.frame_origin,
        wire.frame_u,
        wire.frame_v,
        outer_loop,
        &[_]ProfileLoop2D{},
        &steps,
        cap_ends,
    ) catch 0;
}

const LoftSectionSample = struct {
    world_p: Vec3d,
    local_u: f64,
    local_v: f64,
    curve_hash: u64,
    curvature_2d: f64,
};

fn sampleWireSection(
    alloc: std.mem.Allocator,
    wire: curve_wire.Wire,
    steps_per_curve: usize,
    out: *std.ArrayList(LoftSectionSample),
) !void {
    for (wire.curve_handles) |ch| {
        if (curve_wire.curve_store.get(ch)) |curve| {
            const u_min = curve.knots[curve.degree];
            const u_max = curve.knots[curve.ctrl_count];
            const n_steps: usize = if (steps_per_curve > 0) steps_per_curve else (if (curve.degree == 1) 1 else 16);
            for (0..n_steps) |s| {
                const frac = @as(f64, @floatFromInt(s)) / @as(f64, @floatFromInt(n_steps));
                const t = u_min + frac * (u_max - u_min);
                const d = curve.evalDerivs(t);
                const speed = @sqrt(d.d1.x * d.d1.x + d.d1.y * d.d1.y);
                const k2d = if (speed > 1e-9)
                    @abs(d.d1.x * d.d2.y - d.d1.y * d.d2.x) / (speed * speed * speed)
                else
                    0.0;
                const wp = wire.frame_origin
                    .add(wire.frame_u.scale(d.point.x))
                    .add(wire.frame_v.scale(d.point.y));
                try out.append(alloc, .{
                    .world_p = wp,
                    .local_u = d.point.x,
                    .local_v = d.point.y,
                    .curve_hash = ch & 0x3FFFFFFFFFFFFFFF,
                    .curvature_2d = k2d,
                });
            }
        }
    }
}

/// Evaluates a bivariate tensor-product NURBS loft across `count` profile wires of longitudinal degree `degree_v` (§7.2).
/// Delegates directly to the unified `sweepMorphingSE3` evaluator with an identity SE(3) trajectory.
pub fn solid_tensor_loft(
    wire_handles_ptr: [*]const u64,
    count: u32,
    degree_v: u32,
) u64 {
    last_brep_status = 0;
    if (count == 0) return 0;
    if (count == 1) return solid_kinematic_sweep(wire_handles_ptr[0], 0, true);

    const alloc = memory.persistent_allocator;
    const K: usize = @intCast(count);

    // Check whether all wires have identical curve counts and linear segments
    var first_curve_count: usize = 0;
    var same_curve_counts = true;
    var all_degree_one = true;
    for (0..K) |k| {
        const w = curve_wire.wire_store.get(wire_handles_ptr[k]) orelse return 0;
        if (w.curve_handles.len == 0) return 0;
        if (k == 0) {
            first_curve_count = w.curve_handles.len;
        } else if (w.curve_handles.len != first_curve_count) {
            same_curve_counts = false;
        }
        for (w.curve_handles) |ch| {
            const c = curve_wire.curve_store.get(ch) orelse return 0;
            if (c.degree > 1) all_degree_one = false;
        }
    }

    var raw_sections = alloc.alloc(std.ArrayList(LoftSectionSample), K) catch return 0;
    for (0..K) |k| raw_sections[k] = .empty;
    defer {
        for (0..K) |k| raw_sections[k].deinit(alloc);
        alloc.free(raw_sections);
    }

    var loop_pts = alloc.alloc([]ProfileEdgeSample2D, K) catch return 0;
    var loop_pts_init: usize = 0;
    defer {
        for (0..loop_pts_init) |k| alloc.free(loop_pts[k]);
        alloc.free(loop_pts);
    }

    var morph_secs = alloc.alloc(MorphSection, K) catch return 0;
    defer alloc.free(morph_secs);

    const steps_per_curve: usize = if (same_curve_counts and all_degree_one) 1 else 16;
    for (0..K) |k| {
        const w = curve_wire.wire_store.get(wire_handles_ptr[k]).?;
        sampleWireSection(alloc, w, steps_per_curve, &raw_sections[k]) catch return 0;
        if (raw_sections[k].items.len < 3) return 0;

        const pts = alloc.alloc(ProfileEdgeSample2D, raw_sections[k].items.len) catch return 0;
        loop_pts_init += 1;
        for (raw_sections[k].items, 0..) |rs, i| {
            pts[i] = .{
                .u = rs.local_u,
                .v = rs.local_v,
                .curve_hash = rs.curve_hash,
                .curvature_2d = rs.curvature_2d,
            };
        }
        loop_pts[k] = pts;
        morph_secs[k] = .{
            .v_param = @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(K - 1)),
            .frame_p0 = w.frame_origin,
            .frame_e1 = w.frame_u,
            .frame_e2 = w.frame_v,
            .outer = .{ .wire_id = "loft", .is_hole = false, .points = pts },
            .holes = &[_]ProfileLoop2D{},
        };
    }

    const p_v: u32 = @min(@max(degree_v, 1), @as(u32, @intCast(K - 1)));
    const N_v: usize = if (p_v == 1) K else (8 * (K - 1) + 1);
    var id_steps = alloc.alloc(TrajectoryStep, N_v) catch return 0;
    defer alloc.free(id_steps);
    for (0..N_v) |s| {
        id_steps[s] = .{
            .v = @as(f64, @floatFromInt(s)) / @as(f64, @floatFromInt(N_v - 1)),
            .translation = Vec3d.zero(),
            .axis = Vec3d.init(0.0, 0.0, 1.0),
            .angle_rad = 0.0,
        };
    }

    const f_hash = (@as(u64, next_solid_id) << 32) | 1;
    const loft_branch_hash = wire_handles_ptr[0] & 0x3FFFFFFFFFFFFFFF;
    const cont: SectionContinuity = if (p_v <= 1) .G0 else if (p_v == 2) .G1 else .G2;

    return sweepMorphingSE3(
        alloc,
        f_hash,
        loft_branch_hash,
        morph_secs,
        id_steps,
        cont,
        true,
        p_v,
        true,
    ) catch 0;
}

pub fn solid_envelope_fillet(
    solid_h: u64,
    edge_pred_expr_h: u64,
    radius_expr_h: u64,
) u64 {
    // radius_expr_h is a constant expression; edge_pred_expr_h (optional) is evaluated over the
    // EdgeSelector variable layout. Returns 0 and sets last_brep_status on failure.
    if (radius_expr_h == 0) {
        last_brep_status = ERR_FILLET_RADIUS_COLLAPSE;
        return 0;
    }
    const zero = [_]f64{0.0};
    const r_val = autodiff.expr_eval(radius_expr_h, &zero, 1, null);
    var vars: [15]f64 = undefined;
    @memset(&vars, 0.0);
    const sel = EdgeSelector{ .expr_h = edge_pred_expr_h, .vars = &vars };
    return filletSweptSolid(memory.persistent_allocator, solid_h, 0, &sel, r_val, 0.05) catch 0;
}

/// Constructs a non-destructive thick-walled offset shell from `solid_h` with wall thickness `offset_dist`.
/// Triangles where `face_pred_expr_h != 0` evaluates to non-zero are removed (pierced/open faces) and their
/// boundary edges are stitched between the outer and inner offset sheets to form a watertight 2-manifold shell.
pub fn solid_offset_shell(
    solid_h: u64,
    face_pred_expr_h: u64,
    offset_dist: f64,
) u64 {
    const alloc = memory.persistent_allocator;
    const base = solid_brep_store.getPtr(solid_h) orelse return 0;
    const tri_count = base.indices.items.len / 3;
    if (tri_count == 0 or @abs(offset_dist) < 1e-12) {
        const new_id = next_solid_id;
        next_solid_id += 1;
        const copy = base.clone(alloc, new_id) catch return 0;
        const h: u64 = (@as(u64, 0b00) << 62) | @as(u64, new_id);
        solid_brep_store.put(h, copy) catch return 0;
        return h;
    }

    // 1. Weld coincident vertices (within 1e-6) so shared corners offset coherently without cracking
    const v_len = base.vertices.items.len;
    var vert_to_group = alloc.alloc(u32, v_len) catch return 0;
    defer alloc.free(vert_to_group);

    var group_pos: std.ArrayList(Vec3d) = .empty;
    defer group_pos.deinit(alloc);

    for (base.vertices.items, 0..) |v, vi| {
        var found: ?u32 = null;
        for (group_pos.items, 0..) |gp, gi| {
            if (v.sub(gp).length() < 1e-6) {
                found = @intCast(gi);
                break;
            }
        }
        if (found) |gi| {
            vert_to_group[vi] = gi;
        } else {
            const gi: u32 = @intCast(group_pos.items.len);
            group_pos.append(alloc, v) catch return 0;
            vert_to_group[vi] = gi;
        }
    }

    const G = group_pos.items.len;
    var group_nrm_sum = alloc.alloc(Vec3d, G) catch return 0;
    defer alloc.free(group_nrm_sum);
    for (0..G) |g| group_nrm_sum[g] = Vec3d.zero();

    // 2. Evaluate face predicate on every triangle
    if (face_pred_expr_h != 0 and (solid_h >> 62) == 0b10) {
        if (autodiff.getExpressionPtr(face_pred_expr_h)) |pred_ep| {
            if (pred_ep.usesCurvatureVars()) {
                implicit_field.ensureImplicitCurvatures(solid_h, base);
            }
        }
    }
    var is_open = alloc.alloc(bool, tri_count) catch return 0;
    defer alloc.free(is_open);

    var open_count: usize = 0;
    for (0..tri_count) |t| {
        const idx0 = base.indices.items[t * 3 + 0];
        const idx1 = base.indices.items[t * 3 + 1];
        const idx2 = base.indices.items[t * 3 + 2];
        const p0 = base.vertices.items[idx0];
        const p1 = base.vertices.items[idx1];
        const p2 = base.vertices.items[idx2];

        const e1 = p1.sub(p0);
        const e2 = p2.sub(p0);
        const cr = e1.cross(e2);
        const area = 0.5 * cr.length();
        const n_unit = cr.normalize();

        if (face_pred_expr_h != 0) {
            const centroid = p0.add(p1).add(p2).scale(1.0 / 3.0);
            const tang = e1.normalize();
            const curv = base.getCurvature(t);
            const tid = if (t < base.triangle_to_topo_id.items.len)
                base.triangle_to_topo_id.items[t]
            else
                makeTopoId(base.solid_id, SUBSHAPE_FACE, 1);
            autodiff.setCurrentTopoId(tid);

            const pred_vars = [15]f64{
                centroid.x,
                centroid.y,
                centroid.z,
                n_unit.x,
                n_unit.y,
                n_unit.z,
                tang.x,
                tang.y,
                tang.z,
                curv.k_min,
                curv.k_max,
                curv.k_gauss,
                curv.k_mean,
                area,
                e1.length(),
            };
            is_open[t] = autodiff.expr_eval(face_pred_expr_h, &pred_vars, 15, null) != 0.0;
            if (is_open[t]) open_count += 1;
        } else {
            is_open[t] = false;
        }
    }

    // Collect distinct incident face normals per welded vertex so planar faces offset by exact perpendicular distance `offset_dist`
    var group_distinct_nrms = alloc.alloc([8]Vec3d, G) catch return 0;
    defer alloc.free(group_distinct_nrms);
    var group_distinct_cnt = alloc.alloc(u32, G) catch return 0;
    defer alloc.free(group_distinct_cnt);
    @memset(group_distinct_cnt, 0);

    for (0..tri_count) |t| {
        if (is_open[t]) continue;
        const idx0 = base.indices.items[t * 3 + 0];
        const idx1 = base.indices.items[t * 3 + 1];
        const idx2 = base.indices.items[t * 3 + 2];
        const n_tri = computeTriNormal(base, t);
        if (n_tri.length() < 1e-9) continue;
        const gs = [3]u32{ vert_to_group[idx0], vert_to_group[idx1], vert_to_group[idx2] };
        for (gs) |g| {
            const cnt = group_distinct_cnt[g];
            var dup = false;
            for (0..cnt) |k| {
                if (group_distinct_nrms[g][k].dot(n_tri) > 1.0 - 1e-5) {
                    dup = true;
                    break;
                }
            }
            if (!dup and cnt < 8) {
                group_distinct_nrms[g][cnt] = n_tri;
                group_distinct_cnt[g] = cnt + 1;
                group_nrm_sum[g] = group_nrm_sum[g].add(n_tri);
            }
        }
    }

    var group_inner_pos = alloc.alloc(Vec3d, G) catch return 0;
    defer alloc.free(group_inner_pos);
    for (0..G) |g| {
        const n_avg = group_nrm_sum[g].normalize();
        group_nrm_sum[g] = n_avg;
        const cnt = group_distinct_cnt[g];
        var dot_sum: f64 = 0.0;
        for (0..cnt) |k| {
            dot_sum += @abs(n_avg.dot(group_distinct_nrms[g][k]));
        }
        const avg_cos = if (cnt > 0)
            std.math.clamp(dot_sum / @as(f64, @floatFromInt(cnt)), 0.35, 1.0)
        else
            1.0;
        const miter_vec = n_avg.scale(offset_dist / avg_cos);
        group_inner_pos[g] = group_pos.items[g].sub(miter_vec);
    }

    // 3. Construct new shelled BRepSolid
    const new_id = next_solid_id;
    next_solid_id += 1;
    var out = BRepSolid.init(alloc, new_id);
    errdefer out.deinit();
    out.feature_hash = base.feature_hash;
    out.genus = base.genus;
    out.shells = if (open_count == 0 and open_count < tri_count) 2 else 1;

    // Emit outer welded vertices [0..G-1] and inner welded vertices [G..2*G-1]
    for (0..G) |g| {
        out.vertices.append(alloc, group_pos.items[g]) catch return 0;
        out.normals.append(alloc, group_nrm_sum[g]) catch return 0;
    }
    for (0..G) |g| {
        out.vertices.append(alloc, group_inner_pos[g]) catch return 0;
        out.normals.append(alloc, group_nrm_sum[g].scale(-1.0)) catch return 0;
    }

    const G_u32: u32 = @intCast(G);

    // Track directed edges (g_a << 32 | g_b) of kept triangles to identify rim edges bordering open faces
    var kept_half_edges = std.AutoHashMap(u64, u32).init(alloc);
    defer kept_half_edges.deinit();

    for (0..tri_count) |t| {
        if (is_open[t]) continue;

        const g0 = vert_to_group[base.indices.items[t * 3 + 0]];
        const g1 = vert_to_group[base.indices.items[t * 3 + 1]];
        const g2 = vert_to_group[base.indices.items[t * 3 + 2]];

        const tid_out = if (t < base.triangle_to_topo_id.items.len)
            base.triangle_to_topo_id.items[t]
        else
            makeTopoId(new_id, SUBSHAPE_FACE, 1);

        const tid_in = TopoId.init(
            tid_out.getFeatureHash(),
            tid_out.getBranchHash(),
            SUBSHAPE_FACE,
            tid_out.getTopoFlags(),
            tid_out.getSplitGeneration() + 1,
        );

        const curv_out = base.getCurvature(t);
        const curv_in = FaceCurvature{
            .k_min = -curv_out.k_max,
            .k_max = -curv_out.k_min,
            .k_gauss = curv_out.k_gauss,
            .k_mean = -curv_out.k_mean,
        };

        // Outer shell triangle (original CCW winding)
        out.addTriangle(g0, g1, g2, tid_out, curv_out) catch return 0;
        // Inner shell triangle (reversed winding so normal points inward into the cavity)
        out.addTriangle(G_u32 + g0, G_u32 + g2, G_u32 + g1, tid_in, curv_in) catch return 0;

        kept_half_edges.put((@as(u64, g0) << 32) | @as(u64, g1), @intCast(t)) catch return 0;
        kept_half_edges.put((@as(u64, g1) << 32) | @as(u64, g2), @intCast(t)) catch return 0;
        kept_half_edges.put((@as(u64, g2) << 32) | @as(u64, g0), @intCast(t)) catch return 0;
    }

    // 4. Stitch rim quads along every kept directed edge (g_a -> g_b) whose opposite (g_b -> g_a) is open
    var he_it = kept_half_edges.iterator();
    while (he_it.next()) |entry| {
        const key = entry.key_ptr.*;
        const ga: u32 = @intCast(key >> 32);
        const gb: u32 = @intCast(key & 0xFFFFFFFF);
        const opp_key = (@as(u64, gb) << 32) | @as(u64, ga);
        if (!kept_half_edges.contains(opp_key)) {
            const src_t = entry.value_ptr.*;
            const base_tid = if (src_t < base.triangle_to_topo_id.items.len)
                base.triangle_to_topo_id.items[src_t]
            else
                makeTopoId(new_id, SUBSHAPE_FACE, 2);
            const rim_tid = TopoId.init(
                base_tid.getFeatureHash(),
                base_tid.getBranchHash(),
                SUBSHAPE_FACE,
                TopoFlags.ANALYTIC | TopoFlags.BOUNDARY,
                base_tid.getSplitGeneration() + 1,
            );
            const flat_curv = FaceCurvature{};
            // Stitch outer boundary edge (gb -> ga) to inner boundary edge (G+ga -> G+gb)
            out.addTriangle(gb, ga, G_u32 + ga, rim_tid, flat_curv) catch return 0;
            out.addTriangle(gb, G_u32 + ga, G_u32 + gb, rim_tid, flat_curv) catch return 0;
        }
    }

    const handle: u64 = (@as(u64, 0b00) << 62) | @as(u64, new_id);
    solid_brep_store.put(handle, out) catch {
        out.deinit();
        return 0;
    };
    return handle;
}

pub fn registerImportedBrep(solid_in: BRepSolid) !u64 {
    var s = solid_in;
    const sid = next_solid_id;
    next_solid_id += 1;
    s.solid_id = sid;
    const handle: u64 = (@as(u64, 0b00) << 62) | @as(u64, sid);
    errdefer s.deinit();
    try solid_brep_store.put(handle, s);
    return handle;
}

pub fn solid_boolean(
    bool_op: u32,
    solid_a: u64,
    solid_b: u64,
) u64 {
    const node = CsgNode{
        .op = bool_op,
        .left = solid_a,
        .right = solid_b,
    };

    const id = next_solid_id;
    next_solid_id += 1;

    // Rule 4: bits [63:62] == 0b01 for CSG Tree Node
    const handle: u64 = (@as(u64, 0b01) << 62) | @as(u64, id);
    csg_store.put(handle, node) catch return 0;
    materializeCsgNode(memory.persistent_allocator, handle, node) catch |err| {
        _ = csg_store.remove(handle);
        if (err != error.BooleanCoplanarOverlap and err != error.BooleanTangentContact) {
            last_brep_status = ERR_SSI_CONVERGENCE;
        }
        return 0;
    };

    return handle;
}

pub fn solid_free(h: u64) void {
    const tag = h >> 62;
    if (sweep_source_store.fetchRemove(h)) |kv| {
        var src = kv.value;
        src.deinit(memory.persistent_allocator);
    }
    if (region_solid_store.fetchRemove(h)) |kv| {
        var reg = kv.value;
        reg.deinit();
    }
    if (tag == 0b00) {
        if (solid_brep_store.fetchRemove(h)) |kv| {
            var s = kv.value;
            s.deinit();
        }
    } else if (tag == 0b01) {
        _ = csg_store.remove(h);
        if (solid_brep_store.fetchRemove(h)) |kv| {
            var s = kv.value;
            s.deinit();
        }
    } else if (tag == 0b10) {
        _ = implicit_field.implicit_store.remove(h);
        if (solid_brep_store.fetchRemove(h)) |kv| {
            var s = kv.value;
            s.deinit();
        }
    }
}

test "CSG adaptive refinement cuts small implicit hole and slots through coarse B-Rep cap" {
    const allocator = std.testing.allocator;
    const outer_pts = [_]ProfileEdgeSample2D{
        .{ .u = -50.0, .v = -30.0, .curve_hash = 1 },
        .{ .u = 50.0, .v = -30.0, .curve_hash = 2 },
        .{ .u = 50.0, .v = 30.0, .curve_hash = 3 },
        .{ .u = -50.0, .v = 30.0, .curve_hash = 4 },
    };
    const steps = [_]TrajectoryStep{
        .{ .v = 0.0, .translation = Vec3d.init(0.0, 0.0, 0.0), .axis = Vec3d.init(0.0, 0.0, 1.0), .angle_rad = 0.0 },
        .{ .v = 1.0, .translation = Vec3d.init(0.0, 0.0, 10.0), .axis = Vec3d.init(0.0, 0.0, 1.0), .angle_rad = 0.0 },
    };
    const plate_h = try sweepProfileLoopsSE3(
        allocator,
        101,
        102,
        Vec3d.init(0.0, 0.0, 0.0),
        Vec3d.init(1.0, 0.0, 0.0),
        Vec3d.init(0.0, 1.0, 0.0),
        .{ .wire_id = "outer", .is_hole = false, .points = &outer_pts },
        &[_]ProfileLoop2D{},
        &steps,
        true,
    );
    defer solid_free(plate_h);

    // Off-center implicit hole at (20, 0) with r = 5.0 (misses all corners and box centroid!)
    const compiled = try autodiff.compileExpression(allocator, "sqrt((x - 20.0)^2 + y^2) - 5.0");
    const expr_h = autodiff.registerCompiledExpression(compiled);
    const bbox = [6]f64{ -52.0, -32.0, -2.0, 52.0, 32.0, 12.0 };
    const hole_h = implicit_field.solid_implicit_field_WithParams(expr_h, &bbox, 4, 1e-4);
    try std.testing.expect(hole_h != 0);
    defer implicit_field.freeImplicitSolid(hole_h);

    const cut_h = solid_boolean(1, plate_h, hole_h);
    try std.testing.expect(cut_h != 0);
    defer solid_free(cut_h);

    const cut_solid = solid_brep_store.getPtr(cut_h).?;
    const tri_count = cut_solid.indices.items.len / 3;
    try std.testing.expect(tri_count > 100);

    var wall_near_hole: usize = 0;
    for (0..tri_count) |t| {
        const p0 = cut_solid.vertices.items[cut_solid.indices.items[t * 3 + 0]];
        const p1 = cut_solid.vertices.items[cut_solid.indices.items[t * 3 + 1]];
        const p2 = cut_solid.vertices.items[cut_solid.indices.items[t * 3 + 2]];
        const tri_n = p1.sub(p0).cross(p2.sub(p0)).normalize();
        const cx = (p0.x + p1.x + p2.x) / 3.0;
        const cy = (p0.y + p1.y + p2.y) / 3.0;
        const cz = (p0.z + p1.z + p2.z) / 3.0;
        const r = @sqrt((cx - 20.0) * (cx - 20.0) + cy * cy);

        // Top and bottom flat cap triangles must NOT cover the interior of the hole!
        if (@abs(tri_n.z) > 0.99 and (cz > 9.9 or cz < 0.1)) {
            try std.testing.expect(r >= 4.90);
        }
        if (cz > 1.0 and cz < 9.0 and @abs(r - 5.0) < 0.8) {
            wall_near_hole += 1;
        }
    }
    try std.testing.expect(wall_near_hole > 0);
}

test "BrepBvh signed distance matches brute-force linear B-Rep scan across probe points" {
    const allocator = std.testing.allocator;
    const outer_pts = [_]ProfileEdgeSample2D{
        .{ .u = -30.0, .v = -20.0, .curve_hash = 1 },
        .{ .u = 30.0, .v = -20.0, .curve_hash = 2 },
        .{ .u = 30.0, .v = 20.0, .curve_hash = 3 },
        .{ .u = -30.0, .v = 20.0, .curve_hash = 4 },
    };
    var hole_pts: [24]ProfileEdgeSample2D = undefined;
    for (0..24) |i| {
        const t = (@as(f64, @floatFromInt(i)) / 24.0) * 2.0 * std.math.pi;
        hole_pts[i] = .{ .u = 7.0 * @cos(t), .v = 7.0 * @sin(t), .curve_hash = 10 };
    }
    const holes = [_]ProfileLoop2D{.{
        .wire_id = "hole",
        .is_hole = true,
        .points = &hole_pts,
    }};
    const steps = [_]TrajectoryStep{
        .{ .v = 0.0, .translation = Vec3d.init(0.0, 0.0, 0.0), .axis = Vec3d.init(0.0, 0.0, 1.0), .angle_rad = 0.0 },
        .{ .v = 1.0, .translation = Vec3d.init(0.0, 0.0, 12.0), .axis = Vec3d.init(0.0, 0.0, 1.0), .angle_rad = 0.0 },
    };
    const box_h = try sweepProfileLoopsSE3(
        allocator,
        201,
        202,
        Vec3d.init(0.0, 0.0, 0.0),
        Vec3d.init(1.0, 0.0, 0.0),
        Vec3d.init(0.0, 1.0, 0.0),
        .{ .wire_id = "outer", .is_hole = false, .points = &outer_pts },
        &holes,
        &steps,
        true,
    );
    defer solid_free(box_h);

    const brep = solid_brep_store.getPtr(box_h).?;
    const bvh = brep.getOrBuildBvh().?;

    var seed: u64 = 0x5EED_BEEF_1234_5678;
    for (0..50) |_| {
        seed = seed *% 6364136223846793005 +% 1442695040888963407;
        const ux = @as(f64, @floatFromInt((seed >> 16) & 0xFFFF)) / 65535.0;
        seed = seed *% 6364136223846793005 +% 1442695040888963407;
        const uy = @as(f64, @floatFromInt((seed >> 16) & 0xFFFF)) / 65535.0;
        seed = seed *% 6364136223846793005 +% 1442695040888963407;
        const uz = @as(f64, @floatFromInt((seed >> 16) & 0xFFFF)) / 65535.0;
        const pt = Vec3d.init(-35.0 + 70.0 * ux, -25.0 + 50.0 * uy, -3.0 + 18.0 * uz);
        const d_lin = evalPointInBrepMeshLinear(brep, pt);
        const d_bvh = bvh.evalSignedDist(pt);
        try std.testing.expectApproxEqAbs(d_lin, d_bvh, 1e-12);
    }
}

test "Boolean seam short-edge collapse eliminates >20:1 needles while preserving Euler-Poincare invariants" {
    const allocator = std.testing.allocator;

    // Closed watertight unit cube [-5, 5]^3 built with extruded XY square
    const sq = [_]ProfileEdgeSample2D{
        .{ .u = -5.0, .v = -5.0, .curve_hash = 1 },
        .{ .u = 5.0, .v = -5.0, .curve_hash = 2 },
        .{ .u = 5.0, .v = 5.0, .curve_hash = 3 },
        .{ .u = -5.0, .v = 5.0, .curve_hash = 4 },
    };
    const steps = [_]TrajectoryStep{
        .{ .v = 0.0, .translation = Vec3d.init(0.0, 0.0, -5.0), .axis = Vec3d.init(0.0, 0.0, 1.0), .angle_rad = 0.0 },
        .{ .v = 1.0, .translation = Vec3d.init(0.0, 0.0, 5.0), .axis = Vec3d.init(0.0, 0.0, 1.0), .angle_rad = 0.0 },
    };
    const h = try sweepProfileLoopsSE3(
        allocator,
        301,
        302,
        Vec3d.init(0.0, 0.0, 0.0),
        Vec3d.init(1.0, 0.0, 0.0),
        Vec3d.init(0.0, 1.0, 0.0),
        .{ .wire_id = "outer", .is_hole = false, .points = &sq },
        &[_]ProfileLoop2D{},
        &steps,
        true,
    );
    defer solid_free(h);

    const brep = solid_brep_store.getPtr(h).?;
    const orig_vol = brep.computeEnclosedVolume();
    try std.testing.expectApproxEqAbs(@as(f64, 1000.0), orig_vol, 1e-3);

    // Pick a top (+Z) face triangle (a, b, c) and split its planar edge (a, b) close to `a` (offset 0.05 on length 10 -> AR > 40!)
    var split_t: ?usize = null;
    for (0..brep.indices.items.len / 3) |t| {
        const idx0 = brep.indices.items[t * 3 + 0];
        const idx1 = brep.indices.items[t * 3 + 1];
        const idx2 = brep.indices.items[t * 3 + 2];
        const n = brep.vertices.items[idx1].sub(brep.vertices.items[idx0]).cross(brep.vertices.items[idx2].sub(brep.vertices.items[idx0])).normalize();
        if (n.z > 0.99) {
            split_t = t;
            break;
        }
    }
    const target_t = split_t.?;
    const ia = brep.indices.items[target_t * 3 + 0];
    const ib = brep.indices.items[target_t * 3 + 1];
    const ic = brep.indices.items[target_t * 3 + 2];
    const pa = brep.vertices.items[ia];
    const pb = brep.vertices.items[ib];
    const pc = brep.vertices.items[ic];
    const pm = pa.add(pb.sub(pa).scale(0.004)); // very close to `pa` -> needle AR >> 20!

    // Insert interior vertex m shifted slightly along in-face diagonal inside (a,b,c) so all 3 split sub-tris are strictly interior
    const interior_m = pa.scale(0.992).add(pb.scale(0.004)).add(pc.scale(0.004));
    _ = pm;
    const im: u32 = @intCast(brep.vertices.items.len);
    try brep.vertices.append(allocator, interior_m);
    try brep.normals.append(allocator, Vec3d.init(0.0, 0.0, 1.0));
    const tid_t = brep.triangle_to_topo_id.items[target_t];
    const curv_t = brep.getCurvature(target_t);

    // Replace target_t with (ia, ib, im) and append (ib, ic, im) and (ic, ia, im) — preserves V-E+F=2, introduces extreme needles!
    brep.indices.items[target_t * 3 + 2] = im;
    try brep.addTriangle(ib, ic, im, tid_t, curv_t);
    try brep.addTriangle(ic, ia, im, tid_t, curv_t);

    var pre_needles: usize = 0;
    for (0..brep.indices.items.len / 3) |t| {
        const p0 = brep.vertices.items[brep.indices.items[t * 3 + 0]];
        const p1 = brep.vertices.items[brep.indices.items[t * 3 + 1]];
        const p2 = brep.vertices.items[brep.indices.items[t * 3 + 2]];
        if (triAspectRatio(p0, p1, p2) > 20.0) pre_needles += 1;
    }
    try std.testing.expect(pre_needles >= 2);

    try collapseAndRetriangulateCsgSeams(brep, allocator);

    var post_needles: usize = 0;
    for (0..brep.indices.items.len / 3) |t| {
        const p0 = brep.vertices.items[brep.indices.items[t * 3 + 0]];
        const p1 = brep.vertices.items[brep.indices.items[t * 3 + 1]];
        const p2 = brep.vertices.items[brep.indices.items[t * 3 + 2]];
        if (triAspectRatio(p0, p1, p2) > 20.0) post_needles += 1;
    }
    try std.testing.expectEqual(@as(usize, 0), post_needles);

    var v_map = std.AutoHashMap(u64, u32).init(allocator);
    defer v_map.deinit();
    var e_map = std.AutoHashMap(u64, u32).init(allocator);
    defer e_map.deinit();
    var pids = try allocator.alloc(u32, brep.vertices.items.len);
    defer allocator.free(pids);
    var v_cnt: u32 = 0;
    for (brep.vertices.items, 0..) |vp, vi| {
        const pk = hashPosOnlyKey(vp);
        const gop = try v_map.getOrPut(pk);
        if (!gop.found_existing) {
            gop.value_ptr.* = v_cnt;
            v_cnt += 1;
        }
        pids[vi] = gop.value_ptr.*;
    }
    // Check active vertices (excluding orphaned unreferenced vertices left by collapse)
    var v_active = std.AutoHashMap(u32, void).init(allocator);
    defer v_active.deinit();
    const f_cnt = brep.indices.items.len / 3;
    for (0..f_cnt) |t| {
        const c = [3]u32{
            pids[brep.indices.items[t * 3 + 0]],
            pids[brep.indices.items[t * 3 + 1]],
            pids[brep.indices.items[t * 3 + 2]],
        };
        inline for (c) |cv| try v_active.put(cv, {});
        inline for ([3][2]u32{ .{ c[0], c[1] }, .{ c[1], c[2] }, .{ c[2], c[0] } }) |e| {
            const ek = makeUndirectedEdgeKey(e[0], e[1]);
            const gop = try e_map.getOrPut(ek);
            if (gop.found_existing) gop.value_ptr.* += 1 else gop.value_ptr.* = 1;
        }
    }
    var open_e: usize = 0;
    var nm_e: usize = 0;
    var it_inv = e_map.valueIterator();
    while (it_inv.next()) |cnt| {
        if (cnt.* == 1) open_e += 1 else if (cnt.* > 2) nm_e += 1;
    }
    const euler_chi: i64 = @as(i64, @intCast(v_active.count())) - @as(i64, @intCast(e_map.count())) + @as(i64, @intCast(f_cnt));
    try std.testing.expectEqual(@as(usize, 0), open_e);
    try std.testing.expectEqual(@as(usize, 0), nm_e);
    try std.testing.expectEqual(@as(i64, 2), euler_chi);
    try std.testing.expectApproxEqAbs(orig_vol, brep.computeEnclosedVolume(), 1e-4);
}

test "B-Rep degenerate contact guards classify coplanar overlap, tangent contact, and vertex touch" {
    const allocator = std.testing.allocator;
    const steps_z = [_]TrajectoryStep{
        .{ .v = 0.0, .translation = Vec3d.init(0.0, 0.0, 0.0), .axis = Vec3d.init(0.0, 0.0, 1.0), .angle_rad = 0.0 },
        .{ .v = 1.0, .translation = Vec3d.init(0.0, 0.0, 10.0), .axis = Vec3d.init(0.0, 0.0, 1.0), .angle_rad = 0.0 },
    };

    const box_a_pts = [_]ProfileEdgeSample2D{
        .{ .u = 0.0, .v = 0.0, .curve_hash = 1 },
        .{ .u = 10.0, .v = 0.0, .curve_hash = 2 },
        .{ .u = 10.0, .v = 10.0, .curve_hash = 3 },
        .{ .u = 0.0, .v = 10.0, .curve_hash = 4 },
    };
    const h_a = try sweepProfileLoopsSE3(
        allocator, 401, 402,
        Vec3d.init(0, 0, 0), Vec3d.init(1, 0, 0), Vec3d.init(0, 1, 0),
        .{ .wire_id = "a", .is_hole = false, .points = &box_a_pts }, &[_]ProfileLoop2D{}, &steps_z, true,
    );
    defer solid_free(h_a);
    const mesh_a = solid_brep_store.getPtr(h_a).?;

    // 1. Face-to-face coplanar touching box: x in [10, 20], y in [0, 10], z in [0, 10]
    const box_cop_pts = [_]ProfileEdgeSample2D{
        .{ .u = 10.0, .v = 0.0, .curve_hash = 1 },
        .{ .u = 20.0, .v = 0.0, .curve_hash = 2 },
        .{ .u = 20.0, .v = 10.0, .curve_hash = 3 },
        .{ .u = 10.0, .v = 10.0, .curve_hash = 4 },
    };
    const h_cop = try sweepProfileLoopsSE3(
        allocator, 403, 404,
        Vec3d.init(0, 0, 0), Vec3d.init(1, 0, 0), Vec3d.init(0, 1, 0),
        .{ .wire_id = "cop", .is_hole = false, .points = &box_cop_pts }, &[_]ProfileLoop2D{}, &steps_z, true,
    );
    defer solid_free(h_cop);
    try std.testing.expectEqual(DegenerateContactKind.coplanar_overlap, detectDegenerateBooleanContact(mesh_a, solid_brep_store.getPtr(h_cop).?, 0));
    try std.testing.expectEqual(@as(u64, 0), solid_boolean(2, h_a, h_cop));
    try std.testing.expectEqual(ERR_BOOLEAN_COPLANAR, last_brep_status);

    // 2. Cylinder tangent to x = 10 plane: center (15, 5), radius 5 (vertex at theta=pi lies at exact (10, 5))
    var cyl_pts: [32]ProfileEdgeSample2D = undefined;
    for (0..32) |i| {
        const th = (@as(f64, @floatFromInt(i)) / 32.0) * 2.0 * std.math.pi;
        cyl_pts[i] = .{ .u = 15.0 + 5.0 * @cos(th), .v = 5.0 + 5.0 * @sin(th), .curve_hash = 5 };
    }
    const h_cyl = try sweepProfileLoopsSE3(
        allocator, 405, 406,
        Vec3d.init(0, 0, 0), Vec3d.init(1, 0, 0), Vec3d.init(0, 1, 0),
        .{ .wire_id = "cyl", .is_hole = false, .points = &cyl_pts }, &[_]ProfileLoop2D{}, &steps_z, true,
    );
    defer solid_free(h_cyl);
    try std.testing.expectEqual(DegenerateContactKind.tangent_contact, detectDegenerateBooleanContact(mesh_a, solid_brep_store.getPtr(h_cyl).?, 0));

    // 3. Zero-thickness corner touch: box [10,20] x [10,20] x [10,20] touching only at (10, 10, 10)
    const box_v_pts = [_]ProfileEdgeSample2D{
        .{ .u = 10.0, .v = 10.0, .curve_hash = 1 },
        .{ .u = 20.0, .v = 10.0, .curve_hash = 2 },
        .{ .u = 20.0, .v = 20.0, .curve_hash = 3 },
        .{ .u = 10.0, .v = 20.0, .curve_hash = 4 },
    };
    const steps_top = [_]TrajectoryStep{
        .{ .v = 0.0, .translation = Vec3d.init(0.0, 0.0, 10.0), .axis = Vec3d.init(0.0, 0.0, 1.0), .angle_rad = 0.0 },
        .{ .v = 1.0, .translation = Vec3d.init(0.0, 0.0, 20.0), .axis = Vec3d.init(0.0, 0.0, 1.0), .angle_rad = 0.0 },
    };
    const h_vtx = try sweepProfileLoopsSE3(
        allocator, 407, 408,
        Vec3d.init(0, 0, 0), Vec3d.init(1, 0, 0), Vec3d.init(0, 1, 0),
        .{ .wire_id = "vtx", .is_hole = false, .points = &box_v_pts }, &[_]ProfileLoop2D{}, &steps_top, true,
    );
    defer solid_free(h_vtx);
    try std.testing.expectEqual(DegenerateContactKind.vertex_touch, detectDegenerateBooleanContact(mesh_a, solid_brep_store.getPtr(h_vtx).?, 0));

    // 4. Penetrating through-hole cylinder centered at (5, 5), radius 2 -> valid (.none)
    var inner_pts: [24]ProfileEdgeSample2D = undefined;
    for (0..24) |i| {
        const th = (@as(f64, @floatFromInt(i)) / 24.0) * 2.0 * std.math.pi;
        inner_pts[i] = .{ .u = 5.0 + 2.0 * @cos(th), .v = 5.0 + 2.0 * @sin(th), .curve_hash = 6 };
    }
    const h_pen = try sweepProfileLoopsSE3(
        allocator, 409, 410,
        Vec3d.init(0, 0, 0), Vec3d.init(1, 0, 0), Vec3d.init(0, 1, 0),
        .{ .wire_id = "pen", .is_hole = false, .points = &inner_pts }, &[_]ProfileLoop2D{}, &steps_z, true,
    );
    defer solid_free(h_pen);
    try std.testing.expectEqual(DegenerateContactKind.none, detectDegenerateBooleanContact(mesh_a, solid_brep_store.getPtr(h_pen).?, 1));
}
