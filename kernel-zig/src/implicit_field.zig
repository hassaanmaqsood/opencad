const std = @import("std");
const config = @import("config.zig");
const memory = @import("memory.zig");
const autodiff = @import("autodiff.zig");
const constraint_sys = @import("constraint_sys.zig");
const surface_brep = @import("surface_brep.zig");
const nurbs = @import("geom/nurbs.zig");

pub const Vec3d = nurbs.Vec3d;
pub const Interval = autodiff.Interval;
pub const BRepSolid = surface_brep.BRepSolid;
pub const makeTopoId = surface_brep.makeTopoId;
pub const SUBSHAPE_FACE = surface_brep.SUBSHAPE_FACE;

pub const ERR_IMPLICIT_EMPTY_DOMAIN: u32 = 0x0501;
pub const ERR_IMPLICIT_GRAD_ZERO: u32 = 0x0502;
pub const ERR_FUEL_EXCEEDED: u32 = 0x0511;

pub var active_octree_depth: u5 = config.RuntimeConfig.defaults().default_octree_depth;
pub var active_qef_reg: f64 = config.RuntimeConfig.defaults().default_qef_reg;
pub var last_implicit_status: u32 = 0;
pub var last_pruned_nodes: usize = 0;
pub var last_evaluated_leaves: usize = 0;
pub var last_domain_clipped_corners: usize = 0;
pub var last_singularities_filtered: usize = 0;
pub var last_folds_before_repair: usize = 0;
pub var last_folds_after_repair: usize = 0;
pub var last_tape_shortened_ops: usize = 0;
pub var last_adaptive_leaves: usize = 0;
pub var last_thin_sheet_triggered: bool = false;

pub const ImplicitSolid = struct {
    solid_id: u32,
    scalar_expr_h: u64,
    bbox_min: Vec3d,
    bbox_max: Vec3d,
    octree_depth: u5 = config.RuntimeConfig.defaults().default_octree_depth,
    qef_reg: f64 = config.RuntimeConfig.defaults().default_qef_reg,
};

pub const PeriodicTemplate = struct {
    positions: []f32,
    positions_f64: []f64 = &.{},
    normals: []f32,
    indices: []u32,
    instances: []f32, // [tx, ty, tz, t_scale] x inst_cnt
    instances_f64: []f64 = &.{},
    allocator: std.mem.Allocator,

    pub fn deinit(self: *PeriodicTemplate) void {
        self.allocator.free(self.positions);
        if (self.positions_f64.len > 0) self.allocator.free(self.positions_f64);
        self.allocator.free(self.normals);
        self.allocator.free(self.indices);
        self.allocator.free(self.instances);
        if (self.instances_f64.len > 0) self.allocator.free(self.instances_f64);
    }
};

pub const PeriodicInstancePack = struct {
    templates: std.ArrayList(PeriodicTemplate) = .empty,
    total_tris: u64 = 0,
    total_verts: u64 = 0,
    bbox: [6]f64 = .{ 0.0, 0.0, 0.0, 0.0, 0.0, 0.0 },
    allocator: std.mem.Allocator,

    pub fn deinit(self: *PeriodicInstancePack) void {
        for (self.templates.items) |*t| t.deinit();
        self.templates.deinit(self.allocator);
    }
};

var next_implicit_id: u32 = 1;
pub var implicit_store: std.AutoHashMap(u64, ImplicitSolid) = std.AutoHashMap(u64, ImplicitSolid).init(memory.persistent_allocator);
pub var periodic_pack_store: std.AutoHashMap(u64, PeriodicInstancePack) = std.AutoHashMap(u64, PeriodicInstancePack).init(memory.persistent_allocator);

pub fn freeImplicitSolid(handle: u64) void {
    if (implicit_store.fetchRemove(handle)) |kv| {
        autodiff.expr_free(kv.value.scalar_expr_h);
    }
    if (periodic_pack_store.fetchRemove(handle)) |pkv| {
        var pack = pkv.value;
        pack.deinit();
    }
    surface_brep.solid_free(handle);
}

/// 18-bit-per-axis grid key (54 bits total), leaving 10 free bits for component/corner tagging.
fn packGridKey(ix: usize, iy: usize, iz: usize) u64 {
    return (@as(u64, @intCast(ix)) << 36) | (@as(u64, @intCast(iy)) << 18) | @as(u64, @intCast(iz));
}

/// Solves the 3x3 symmetric positive semi-definite QEF system A * u = rhs
/// using exact cyclic Jacobi eigendecomposition A = V * Lambda * V^T and
/// truncated SVD pseudoinverse (Schaefer & Warren Dual Contouring).
/// Returns the numerical rank (1 = smooth face, 2 = sharp crease/ridge, 3 = corner)
/// and writes the minimum-norm least-squares displacement into `u_out`.
fn solveQefSvd3x3(A: *const [9]f64, rhs: *const [3]f64, svd_tol: f64, reg: f64, u_out: *[3]f64) u8 {
    var m = [3][3]f64{
        .{ A[0], A[1], A[2] },
        .{ A[3], A[4], A[5] },
        .{ A[6], A[7], A[8] },
    };
    var v = [3][3]f64{
        .{ 1.0, 0.0, 0.0 },
        .{ 0.0, 1.0, 0.0 },
        .{ 0.0, 0.0, 1.0 },
    };

    // Cyclic Jacobi iterations to diagonalize symmetric 3x3 matrix m
    for (0..15) |_| {
        const a01 = @abs(m[0][1]);
        const a02 = @abs(m[0][2]);
        const a12 = @abs(m[1][2]);
        var p: usize = 0;
        var q: usize = 1;
        var max_off = a01;
        if (a02 > max_off) {
            p = 0;
            q = 2;
            max_off = a02;
        }
        if (a12 > max_off) {
            p = 1;
            q = 2;
            max_off = a12;
        }
        if (max_off < 1e-13) break;

        const app = m[p][p];
        const aqq = m[q][q];
        const apq = m[p][q];
        const tau = (aqq - app) / (2.0 * apq);
        const t = if (tau >= 0.0)
            1.0 / (tau + @sqrt(1.0 + tau * tau))
        else
            -1.0 / (-tau + @sqrt(1.0 + tau * tau));
        const c = 1.0 / @sqrt(1.0 + t * t);
        const s = t * c;

        m[p][p] = app - t * apq;
        m[q][q] = aqq + t * apq;
        m[p][q] = 0.0;
        m[q][p] = 0.0;

        const r: usize = 3 - p - q;
        const arp = m[r][p];
        const arq = m[r][q];
        m[r][p] = c * arp - s * arq;
        m[p][r] = m[r][p];
        m[r][q] = s * arp + c * arq;
        m[q][r] = m[r][q];

        for (0..3) |i| {
            const vip = v[i][p];
            const viq = v[i][q];
            v[i][p] = c * vip - s * viq;
            v[i][q] = s * vip + c * viq;
        }
    }

    const e0 = @max(0.0, m[0][0]);
    const e1 = @max(0.0, m[1][1]);
    const e2 = @max(0.0, m[2][2]);
    const e_max = @max(e0, @max(e1, e2));
    if (e_max < 1e-12 or std.math.isNan(e_max)) {
        u_out.* = .{ 0.0, 0.0, 0.0 };
        return 0;
    }

    const cutoff = svd_tol * e_max;
    const eigs = [3]f64{ e0, e1, e2 };
    var rank: u8 = 0;
    var u = [3]f64{ 0.0, 0.0, 0.0 };
    const eff_reg = @max(reg, 1e-8);

    for (0..3) |i| {
        const lam = eigs[i];
        if (lam > cutoff) {
            rank += 1;
            const v_dot_rhs = v[0][i] * rhs[0] + v[1][i] * rhs[1] + v[2][i] * rhs[2];
            const inv_lam = lam / (lam * lam + eff_reg * eff_reg);
            const scale = inv_lam * v_dot_rhs;
            u[0] += scale * v[0][i];
            u[1] += scale * v[1][i];
            u[2] += scale * v[2][i];
        }
    }

    if (std.math.isNan(u[0]) or std.math.isNan(u[1]) or std.math.isNan(u[2])) {
        u_out.* = .{ 0.0, 0.0, 0.0 };
        return 0;
    }
    u_out.* = u;
    return rank;
}

/// Clips displacement ray `origin + s * u` (s in [0, 1]) to remain inside `[box_min, box_max]`
/// without distorting the direction vector `u`.
fn clipRayToBox(origin: Vec3d, u: Vec3d, box_min: Vec3d, box_max: Vec3d) Vec3d {
    var s: f64 = 1.0;
    if (u.x > 1e-12 and origin.x + u.x > box_max.x) {
        s = @min(s, @max(0.0, (box_max.x - origin.x) / u.x));
    } else if (u.x < -1e-12 and origin.x + u.x < box_min.x) {
        s = @min(s, @max(0.0, (box_min.x - origin.x) / u.x));
    }
    if (u.y > 1e-12 and origin.y + u.y > box_max.y) {
        s = @min(s, @max(0.0, (box_max.y - origin.y) / u.y));
    } else if (u.y < -1e-12 and origin.y + u.y < box_min.y) {
        s = @min(s, @max(0.0, (box_min.y - origin.y) / u.y));
    }
    if (u.z > 1e-12 and origin.z + u.z > box_max.z) {
        s = @min(s, @max(0.0, (box_max.z - origin.z) / u.z));
    } else if (u.z < -1e-12 and origin.z + u.z < box_min.z) {
        s = @min(s, @max(0.0, (box_min.z - origin.z) / u.z));
    }
    return origin.add(u.scale(s));
}

/// Implements solid_implicit_field using adaptive Octree Interval Arithmetic pruning
/// and Manifold QEF Dual Contouring driven by exact analytical Dual-Number gradients (§3.2, §8.3).
pub fn solid_implicit_field(
    scalar_expr_h: u64,
    bbox_ptr: [*]const f64,
) u64 {
    return solid_implicit_field_WithParams(scalar_expr_h, bbox_ptr, active_octree_depth, active_qef_reg);
}

pub fn solid_implicit_field_WithParams(
    scalar_expr_h: u64,
    bbox_ptr: [*]const f64,
    octree_depth: u5,
    qef_reg: f64,
) u64 {
    const default_repair: usize = if (config.runtime.fold_repair_enabled) config.runtime.fold_repair_iters else 0;
    return solid_implicit_field_WithOptions(scalar_expr_h, bbox_ptr, octree_depth, qef_reg, default_repair);
}

pub fn solid_implicit_field_WithOptions(
    scalar_expr_h: u64,
    bbox_ptr: [*]const f64,
    octree_depth: u5,
    qef_reg: f64,
    fold_repair_iters: usize,
) u64 {
    return solid_implicit_field_Adaptive(scalar_expr_h, bbox_ptr, octree_depth, octree_depth, 0.0, qef_reg, fold_repair_iters);
}

pub fn solid_implicit_field_Adaptive(
    scalar_expr_h: u64,
    bbox_ptr: [*]const f64,
    min_depth_in: u5,
    max_depth_in: u5,
    adapt_tol_in: f64,
    qef_reg: f64,
    fold_repair_iters: usize,
) u64 {
    const alloc = memory.persistent_allocator;
    const solid_id = next_implicit_id;
    next_implicit_id += 1;

    const b_min = Vec3d.init(bbox_ptr[0], bbox_ptr[1], bbox_ptr[2]);
    const b_max = Vec3d.init(bbox_ptr[3], bbox_ptr[4], bbox_ptr[5]);

    const min_depth: u5 = if (min_depth_in >= config.runtime.min_octree_depth and min_depth_in <= config.runtime.max_octree_depth)
        min_depth_in
    else
        config.runtime.default_octree_depth;
    const adapt_tol: f64 = if (adapt_tol_in > 0.0 and std.math.isFinite(adapt_tol_in)) adapt_tol_in else 0.0;
    // Adaptive octree safely permits up to depth 8 (256^3 effective crease resolution) with a hard node cap
    const max_depth: u5 = if (adapt_tol > 0.0)
        @intCast(std.math.clamp(@as(u32, max_depth_in), @as(u32, min_depth), 8))
    else
        min_depth;
    const reg: f64 = if (qef_reg > 0.0) qef_reg else config.runtime.default_qef_reg;
    const clamped_repair_iters: usize = @min(fold_repair_iters, 16);

    const solid = ImplicitSolid{
        .solid_id = solid_id,
        .scalar_expr_h = scalar_expr_h,
        .bbox_min = b_min,
        .bbox_max = b_max,
        .octree_depth = max_depth,
        .qef_reg = reg,
    };

    // Rule 4: bits [63:62] == 0b10 for Implicit / SDF Solids
    const handle: u64 = (@as(u64, 0b10) << 62) | @as(u64, solid_id);
    implicit_store.put(handle, solid) catch return 0;

    last_implicit_status = 0;
    last_thin_sheet_triggered = false;
    if (adapt_tol > 0.0 and max_depth > min_depth) {
        meshImplicitSolidAdaptiveOctree(handle, solid_id, scalar_expr_h, b_min, b_max, min_depth, max_depth, adapt_tol, reg, clamped_repair_iters, alloc);
    } else {
        meshImplicitSolidOctree(handle, solid_id, scalar_expr_h, b_min, b_max, min_depth, reg, clamped_repair_iters, alloc);
    }
    if (last_implicit_status != 0) {
        _ = implicit_store.remove(handle);
        surface_brep.solid_free(handle);
        return 0;
    }

    return handle;
}

const OctreeContext = struct {
    const EdgeCrossing = struct {
        pos: Vec3d,
        nrm: Vec3d,
    };

    expr_h: u64,
    expr_ptr: ?*const autodiff.Expression,
    tape_pool: []autodiff.Instruction = &.{},
    has_div: bool,
    solid_id: u32,
    b_min: Vec3d,
    b_max: Vec3d,
    domain_min: Vec3d,
    domain_max: Vec3d,
    dx: f64,
    dy: f64,
    dz: f64,
    max_depth: u5,
    grid_nx: usize,
    grid_ny: usize,
    grid_nz: usize,
    flat_ny: usize,
    flat_nz: usize,
    use_flat_corners: bool,
    corner_vals: []f64,
    corner_valid: []bool,
    use_flat_cells: bool = false,
    flat_cell_comp: []u32 = &.{},
    qef_reg: f64,
    alloc: std.mem.Allocator,
    corner_cache: std.AutoHashMap(u64, f64),
    edge_cache: std.AutoHashMap(u64, EdgeCrossing),
    cell_processed: std.AutoHashMap(u64, void),
    cell_comp_vert_map: std.AutoHashMap(u64, u32),
    cell_corner_comp: std.AutoHashMap(u64, u32),
    vert_qef_rank: std.ArrayList(u8),
    active_leaves: std.ArrayList([3]usize),
    brep: *BRepSolid,
    pruned_nodes: usize = 0,
    evaluated_leaves: usize = 0,
    domain_clipped_corners: usize = 0,
    singularities_filtered: usize = 0,
    thin_sheet_missed_cells: usize = 0,
    thin_sheet_opposing_cells: usize = 0,
    grad_zero_detected: bool = false,
    any_negative_sampled: bool = false,
    clip_prune_expr: ?*const autodiff.Expression = null,
    clip_prune_pad: f64 = 0.0,
    smooth_medial_mode: bool = false,
    reg_tape_opt: ?autodiff.reg_tape.RegTape = null,
    hoisted_plan: ?autodiff.slice_eval.HoistedPlan = null,

    fn initKeeterPipeline(self: *OctreeContext) void {
        const ep = self.expr_ptr orelse return;
        if (self.reg_tape_opt != null) return;
        var dag = autodiff.dag.SsaDag.fromExpression(self.alloc, ep) catch return;
        defer dag.deinit();
        const dom = [3][2]f64{
            .{ self.domain_min.x, self.domain_max.x },
            .{ self.domain_min.y, self.domain_max.y },
            .{ self.domain_min.z, self.domain_max.z },
        };
        autodiff.rewrite.optimizeDag(self.alloc, &dag, dom) catch {};
        const l_alg = autodiff.rewrite.computeLipschitzBound(self.alloc, &dag, dom) catch 1.0;
        var rt = autodiff.reg_tape.compileFromDag(self.alloc, &dag, 32) catch return;
        rt.l_alg = l_alg;
        const plan = autodiff.slice_eval.HoistedPlan.build(self.alloc, rt.clauses) catch {
            rt.deinit();
            return;
        };
        self.reg_tape_opt = rt;
        self.hoisted_plan = plan;
    }

    fn deinitKeeterPipeline(self: *OctreeContext) void {
        if (self.hoisted_plan) |*hp| {
            hp.deinit();
            self.hoisted_plan = null;
        }
        if (self.reg_tape_opt) |*rt| {
            rt.deinit();
            self.reg_tape_opt = null;
        }
    }

    inline fn cellDiag(self: *const OctreeContext) f64 {
        return @max(1e-12, @sqrt(self.dx * self.dx + self.dy * self.dy + self.dz * self.dz));
    }

    fn domainBoxSdf(self: *const OctreeContext, x: f64, y: f64, z: f64) f64 {
        const dx_lo = self.domain_min.x - x;
        const dx_hi = x - self.domain_max.x;
        const dy_lo = self.domain_min.y - y;
        const dy_hi = y - self.domain_max.y;
        const dz_lo = self.domain_min.z - z;
        const dz_hi = z - self.domain_max.z;
        return @max(@max(dx_lo, dx_hi), @max(@max(dy_lo, dy_hi), @max(dz_lo, dz_hi)));
    }

    fn domainBoxNormal(self: *const OctreeContext, x: f64, y: f64, z: f64) Vec3d {
        const dx_lo = self.domain_min.x - x;
        const dx_hi = x - self.domain_max.x;
        const dy_lo = self.domain_min.y - y;
        const dy_hi = y - self.domain_max.y;
        const dz_lo = self.domain_min.z - z;
        const dz_hi = z - self.domain_max.z;
        var best = dx_lo;
        var nrm = Vec3d.init(-1.0, 0.0, 0.0);
        if (dx_hi > best) {
            best = dx_hi;
            nrm = Vec3d.init(1.0, 0.0, 0.0);
        }
        if (dy_lo > best) {
            best = dy_lo;
            nrm = Vec3d.init(0.0, -1.0, 0.0);
        }
        if (dy_hi > best) {
            best = dy_hi;
            nrm = Vec3d.init(0.0, 1.0, 0.0);
        }
        if (dz_lo > best) {
            best = dz_lo;
            nrm = Vec3d.init(0.0, 0.0, -1.0);
        }
        if (dz_hi > best) {
            nrm = Vec3d.init(0.0, 0.0, 1.0);
        }
        return nrm;
    }

    inline fn evalScalarExpr(self: *const OctreeContext, x: f64, y: f64, z: f64) f64 {
        if (self.expr_ptr) |ep| {
            return ep.evalScalar(&[3]f64{ x, y, z });
        }
        return autodiff.expr_eval(self.expr_h, &[3]f64{ x, y, z }, 3, null);
    }

    inline fn evalGradExpr(self: *const OctreeContext, x: f64, y: f64, z: f64, out_grad: *[3]f64) f64 {
        if (self.expr_ptr) |ep| {
            return ep.evalGrad3(x, y, z, out_grad);
        }
        return autodiff.expr_eval(self.expr_h, &[3]f64{ x, y, z }, 3, out_grad);
    }

    /// Evaluates the raw scalar field and filters removable 0/0 coordinate singularities
    /// (such as a polar-axis division singularity where a point evaluates <= 0 or NaN while
    /// all 4 tightly-spaced orthogonal XY neighbors at `singularity_probe_delta_mm` jump above
    /// `singularity_neighbor_threshold`), without ever perturbing genuine thin sharp ridges.
    fn evalRawFiltered(self: *OctreeContext, x: f64, y: f64, z: f64) f64 {
        var raw_val = self.evalScalarExpr(x, y, z);
        if (std.math.isNan(raw_val) or (self.has_div and raw_val <= 0.0)) {
            const delta = config.runtime.singularity_probe_delta_mm;
            const thresh = config.runtime.singularity_neighbor_threshold;
            const f_xp = self.evalScalarExpr(x + delta, y, z);
            if (f_xp > thresh) {
                const f_xm = self.evalScalarExpr(x - delta, y, z);
                if (f_xm > thresh) {
                    const f_yp = self.evalScalarExpr(x, y + delta, z);
                    if (f_yp > thresh) {
                        const f_ym = self.evalScalarExpr(x, y - delta, z);
                        if (f_ym > thresh) {
                            raw_val = 0.25 * (f_xp + f_xm + f_yp + f_ym);
                            self.singularities_filtered += 1;
                        }
                    }
                }
            }
        }
        return raw_val;
    }

    fn evalBoundedPoint(self: *OctreeContext, x: f64, y: f64, z: f64) f64 {
        const raw_val = self.evalRawFiltered(x, y, z);
        const d_dom = self.domainBoxSdf(x, y, z);
        return @max(raw_val, d_dom);
    }

    /// Evaluates 4 points simultaneously via SIMD4 `evalScalarBatch4` + domain box clipping.
    fn evalBoundedBatch4(
        self: *OctreeContext,
        xs: [4]f64,
        ys: [4]f64,
        zs: [4]f64,
        count: usize,
    ) [4]f64 {
        var out = [4]f64{ 0, 0, 0, 0 };
        if (self.expr_ptr) |ep| {
            const raw_arr: [4]f64 = ep.evalScalarBatch4(
                @Vector(4, f64){ xs[0], xs[1], xs[2], xs[3] },
                @Vector(4, f64){ ys[0], ys[1], ys[2], ys[3] },
                @Vector(4, f64){ zs[0], zs[1], zs[2], zs[3] },
            );
            for (0..count) |i| {
                var raw_val = raw_arr[i];
                if (std.math.isNan(raw_val) or (self.has_div and raw_val <= 0.0)) {
                    raw_val = self.evalRawFiltered(xs[i], ys[i], zs[i]);
                }
                const d_dom = self.domainBoxSdf(xs[i], ys[i], zs[i]);
                if (raw_val < 0.0 and d_dom > 0.0) self.domain_clipped_corners += 1;
                const val = @max(raw_val, d_dom);
                if (val <= 0.0) self.any_negative_sampled = true;
                out[i] = val;
            }
            return out;
        }
        for (0..count) |i| {
            out[i] = self.evalBoundedPoint(xs[i], ys[i], zs[i]);
        }
        return out;
    }

    fn evalCorner(self: *OctreeContext, ix: usize, iy: usize, iz: usize) f64 {
        if (self.use_flat_corners) {
            const flat_idx = (ix * self.flat_ny + iy) * self.flat_nz + iz;
            if (self.corner_valid[flat_idx]) return self.corner_vals[flat_idx];

            const x = self.b_min.x + @as(f64, @floatFromInt(ix)) * self.dx;
            const y = self.b_min.y + @as(f64, @floatFromInt(iy)) * self.dy;
            const z = self.b_min.z + @as(f64, @floatFromInt(iz)) * self.dz;
            const raw_val = self.evalRawFiltered(x, y, z);
            const d_dom = self.domainBoxSdf(x, y, z);
            if (raw_val < 0.0 and d_dom > 0.0) {
                self.domain_clipped_corners += 1;
            }
            const val = @max(raw_val, d_dom);
            if (val <= 0.0) self.any_negative_sampled = true;
            self.corner_valid[flat_idx] = true;
            self.corner_vals[flat_idx] = val;
            return val;
        }

        const key = packGridKey(ix, iy, iz);
        if (self.corner_cache.get(key)) |v| return v;

        const x = self.b_min.x + @as(f64, @floatFromInt(ix)) * self.dx;
        const y = self.b_min.y + @as(f64, @floatFromInt(iy)) * self.dy;
        const z = self.b_min.z + @as(f64, @floatFromInt(iz)) * self.dz;
        const raw_val = self.evalRawFiltered(x, y, z);
        const d_dom = self.domainBoxSdf(x, y, z);
        if (raw_val < 0.0 and d_dom > 0.0) {
            self.domain_clipped_corners += 1;
        }
        const val = @max(raw_val, d_dom);
        if (val <= 0.0) self.any_negative_sampled = true;
        self.corner_cache.put(key, val) catch {};
        return val;
    }

    fn cornerPos(self: *const OctreeContext, ix: usize, iy: usize, iz: usize) Vec3d {
        return Vec3d.init(
            self.b_min.x + @as(f64, @floatFromInt(ix)) * self.dx,
            self.b_min.y + @as(f64, @floatFromInt(iy)) * self.dy,
            self.b_min.z + @as(f64, @floatFromInt(iz)) * self.dz,
        );
    }

    /// Finds exact zero-crossing along edge [p_a, p_b] via SIMD4 5-way N-ary bracket narrowing
    /// (3 SIMD4 batches = 125x narrowing) followed by safeguarded secant/bisection polish.
    fn findEdgeZeroCrossing(self: *OctreeContext, p_a: Vec3d, p_b: Vec3d, f_a: f64, f_b: f64) Vec3d {
        const cd = self.cellDiag();
        const cd2 = cd * cd;
        if (@abs(f_a) < 1e-12 * cd) return p_a;
        if (@abs(f_b) < 1e-12 * cd) return p_b;

        var lo_p = p_a;
        var hi_p = p_b;
        var lo_f = f_a;
        var hi_f = f_b;

        if (self.expr_ptr != null and !self.smooth_medial_mode) {
            // Single SIMD4 5-way N-ary step narrows the bracket 5x in 1 batched call before fast secant polish
            const dp = hi_p.sub(lo_p);
            if (dp.normSq() >= 1e-16 * cd2) {
                const ts = [4]f64{ 0.2, 0.4, 0.6, 0.8 };
                const xs = [4]f64{ lo_p.x + ts[0] * dp.x, lo_p.x + ts[1] * dp.x, lo_p.x + ts[2] * dp.x, lo_p.x + ts[3] * dp.x };
                const ys = [4]f64{ lo_p.y + ts[0] * dp.y, lo_p.y + ts[1] * dp.y, lo_p.y + ts[2] * dp.y, lo_p.y + ts[3] * dp.y };
                const zs = [4]f64{ lo_p.z + ts[0] * dp.z, lo_p.z + ts[1] * dp.z, lo_p.z + ts[2] * dp.z, lo_p.z + ts[3] * dp.z };
                const fs = self.evalBoundedBatch4(xs, ys, zs, 4);

                const lo_neg = lo_f <= 0.0;
                var prev_p = lo_p;
                var prev_f = lo_f;
                var narrowed = false;
                for (0..4) |k| {
                    const cur_p = Vec3d.init(xs[k], ys[k], zs[k]);
                    const cur_f = fs[k];
                    if (@abs(cur_f) < 1e-9 * cd) return cur_p;
                    if ((cur_f <= 0.0) != lo_neg) {
                        lo_p = prev_p;
                        lo_f = prev_f;
                        hi_p = cur_p;
                        hi_f = cur_f;
                        narrowed = true;
                        break;
                    }
                    prev_p = cur_p;
                    prev_f = cur_f;
                }
                if (!narrowed) {
                    lo_p = prev_p;
                    lo_f = prev_f;
                }
            }
        }

        const polish_iters: usize = if (self.smooth_medial_mode) 4 else if (self.expr_ptr != null) 6 else 12;
        const stop_f: f64 = if (self.smooth_medial_mode) 1e-6 * cd else 1e-9 * cd;
        for (0..polish_iters) |iter| {
            const denom = hi_f - lo_f;
            var t: f64 = if (@abs(denom) > 1e-15) -lo_f / denom else 0.5;
            if (t <= 0.002 or t >= 0.998 or (iter % 4 == 3)) {
                t = 0.5;
            }
            const mid_p = Vec3d.init(
                lo_p.x + t * (hi_p.x - lo_p.x),
                lo_p.y + t * (hi_p.y - lo_p.y),
                lo_p.z + t * (hi_p.z - lo_p.z),
            );
            const mid_f = self.evalBoundedPoint(mid_p.x, mid_p.y, mid_p.z);
            if (@abs(mid_f) < stop_f or hi_p.sub(lo_p).normSq() < 1e-16 * cd2) return mid_p;
            if ((lo_f <= 0.0 and mid_f <= 0.0) or (lo_f > 0.0 and mid_f > 0.0)) {
                lo_p = mid_p;
                lo_f = mid_f;
            } else {
                hi_p = mid_p;
                hi_f = mid_f;
            }
        }

        const denom = hi_f - lo_f;
        const t = if (@abs(denom) > 1e-15) std.math.clamp(-lo_f / denom, 0.0, 1.0) else 0.5;
        return Vec3d.init(
            lo_p.x + t * (hi_p.x - lo_p.x),
            lo_p.y + t * (hi_p.y - lo_p.y),
            lo_p.z + t * (hi_p.z - lo_p.z),
        );
    }

    /// Evaluates surface normal at `pk`, nudging slightly along `(pb - pa)` on exact min/max ties
    /// (Omega-style) while still returning null for genuine zero-gradient degenerate sheets (e.g. x^5).
    fn evalSurfaceNormalWithTieNudge(self: *OctreeContext, pk: Vec3d, pa: Vec3d, pb: Vec3d, out_grad: *[3]f64) ?Vec3d {
        if (self.evalSurfaceNormalAt(pk, out_grad)) |n| return n;
        const d = pb.sub(pa).scale(1e-4);
        var g1: [3]f64 = undefined;
        var g2: [3]f64 = undefined;
        const n1 = self.evalSurfaceNormalAt(pk.add(d), &g1);
        const n2 = self.evalSurfaceNormalAt(pk.sub(d), &g2);
        if (n1 != null and n2 != null) {
            const sum = n1.?.add(n2.?);
            if (sum.normSq() > 1e-12) {
                out_grad.* = .{ g1[0] + g2[0], g1[1] + g2[1], g1[2] + g2[2] };
                return sum.normalize();
            }
            out_grad.* = g1;
            return n1.?;
        }
        if (n1) |v1| {
            out_grad.* = g1;
            return v1;
        }
        if (n2) |v2| {
            out_grad.* = g2;
            return v2;
        }
        return null;
    }

    fn evalSurfaceNormalAt(self: *OctreeContext, p: Vec3d, out_grad: *[3]f64) ?Vec3d {
        const raw_f = self.evalGradExpr(p.x, p.y, p.z, out_grad);
        const d_dom = self.domainBoxSdf(p.x, p.y, p.z);
        if (d_dom > raw_f + 1e-5 * self.cellDiag()) {
            const dn = self.domainBoxNormal(p.x, p.y, p.z);
            out_grad.* = .{ dn.x, dn.y, dn.z };
            return dn;
        }
        const grad_norm = @sqrt(out_grad[0] * out_grad[0] + out_grad[1] * out_grad[1] + out_grad[2] * out_grad[2]);
        if (grad_norm < 1e-12 or std.math.isNan(grad_norm)) {
            return null;
        }
        return Vec3d.init(out_grad[0] / grad_norm, out_grad[1] / grad_norm, out_grad[2] / grad_norm);
    }

    /// Solves the QEF + Active-Crease Multi-Plane Gauss-Newton + Surface-Newton vertex for one
    /// manifold component of a leaf cell and appends it to `self.brep`.
    fn solveComponentVertex(
        self: *OctreeContext,
        cell_min: Vec3d,
        cell_max: Vec3d,
        edge_pts: []const Vec3d,
        edge_nrms: []const Vec3d,
    ) u32 {
        const crossing_count = edge_pts.len;
        var mass_pt = Vec3d.zero();
        var avg_nrm = Vec3d.zero();
        for (0..crossing_count) |k| {
            mass_pt = mass_pt.add(edge_pts[k]);
            avg_nrm = avg_nrm.add(edge_nrms[k]);
        }
        const inv_k = 1.0 / @as(f64, @floatFromInt(crossing_count));
        mass_pt = mass_pt.scale(inv_k);
        avg_nrm = avg_nrm.normalize();

        // Assemble unregularized 3x3 QEF normal matrix A = sum_k n_k * n_k^T and rhs = sum_k (n_k . (p_k - mass_pt)) * n_k
        var A = [9]f64{ 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0 };
        var rhs = [3]f64{ 0.0, 0.0, 0.0 };

        for (0..crossing_count) |k| {
            const nk = edge_nrms[k];
            const d = nk.dot(edge_pts[k].sub(mass_pt));

            A[0] += nk.x * nk.x;
            A[1] += nk.x * nk.y;
            A[2] += nk.x * nk.z;
            A[3] += nk.y * nk.x;
            A[4] += nk.y * nk.y;
            A[5] += nk.y * nk.z;
            A[6] += nk.z * nk.x;
            A[7] += nk.z * nk.y;
            A[8] += nk.z * nk.z;

            rhs[0] += d * nk.x;
            rhs[1] += d * nk.y;
            rhs[2] += d * nk.z;
        }

        var u_sol = [3]f64{ 0.0, 0.0, 0.0 };
        const qef_rank = solveQefSvd3x3(&A, &rhs, config.runtime.qef_svd_tol, self.qef_reg, &u_sol);

        // Expand trust margin on Rank >= 2 sharp creases so ridge apices lying just across a cell
        // face are not chopped underground inside the solid.
        const m_fac: f64 = if (qef_rank >= 2) config.runtime.qef_crease_trust_margin else config.runtime.qef_smooth_trust_margin;
        const margin = Vec3d.init(m_fac * self.dx, m_fac * self.dy, m_fac * self.dz);
        const box_min = cell_min.sub(margin);
        const box_max = cell_max.add(margin);

        const clamp_min = Vec3d.init(
            @max(box_min.x, self.domain_min.x),
            @max(box_min.y, self.domain_min.y),
            @max(box_min.z, self.domain_min.z),
        );
        const clamp_max = Vec3d.init(
            @min(box_max.x, self.domain_max.x),
            @min(box_max.y, self.domain_max.y),
            @min(box_max.z, self.domain_max.z),
        );

        const u_vec = Vec3d.init(u_sol[0], u_sol[1], u_sol[2]);
        var dual_v = clipRayToBox(mass_pt, u_vec, clamp_min, clamp_max);
        dual_v = Vec3d.init(
            std.math.clamp(dual_v.x, clamp_min.x, clamp_max.x),
            std.math.clamp(dual_v.y, clamp_min.y, clamp_max.y),
            std.math.clamp(dual_v.z, clamp_min.z, clamp_max.z),
        );

        // On Rank >= 2 sharp creases, run multi-plane active-crease Gauss-Newton re-linearization
        // by probing each crossing branch from dual_v so curved ridges snap onto BOTH intersecting
        // surfaces simultaneously instead of sliding sideways onto a single face.
        if (!self.smooth_medial_mode and qef_rank >= 2 and config.runtime.qef_crease_gauss_newton_iters > 0) {
            for (0..config.runtime.qef_crease_gauss_newton_iters) |_| {
                var A2 = [9]f64{ 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0 };
                var r2 = [3]f64{ 0.0, 0.0, 0.0 };
                var used: usize = 0;

                for (0..crossing_count) |ki| {
                    const dir_k = edge_pts[ki].sub(dual_v);
                    const dir_len = dir_k.length();
                    const probe_p = if (dir_len > 1e-4)
                        dual_v.add(dir_k.scale(@min(0.04, 0.5 * dir_len) / dir_len))
                    else
                        edge_pts[ki];

                    var gk: [3]f64 = undefined;
                    const rf = self.evalGradExpr(probe_p.x, probe_p.y, probe_p.z, &gk);
                    const dd = self.domainBoxSdf(probe_p.x, probe_p.y, probe_p.z);

                    var nk: Vec3d = undefined;
                    var fk: f64 = undefined;
                    if (dd > rf + 1e-5) {
                        nk = self.domainBoxNormal(probe_p.x, probe_p.y, probe_p.z);
                        fk = dd;
                    } else {
                        const gn = @sqrt(gk[0] * gk[0] + gk[1] * gk[1] + gk[2] * gk[2]);
                        if (gn < 1e-9 or std.math.isNan(gn)) continue;
                        nk = Vec3d.init(gk[0] / gn, gk[1] / gn, gk[2] / gn);
                        fk = rf / gn;
                    }

                    const rhs_d = nk.dot(probe_p.sub(dual_v)) - fk;
                    A2[0] += nk.x * nk.x;
                    A2[1] += nk.x * nk.y;
                    A2[2] += nk.x * nk.z;
                    A2[3] += nk.y * nk.x;
                    A2[4] += nk.y * nk.y;
                    A2[5] += nk.y * nk.z;
                    A2[6] += nk.z * nk.x;
                    A2[7] += nk.z * nk.y;
                    A2[8] += nk.z * nk.z;

                    r2[0] += rhs_d * nk.x;
                    r2[1] += rhs_d * nk.y;
                    r2[2] += rhs_d * nk.z;
                    used += 1;
                }
                if (used < 2) break;

                var du = [3]f64{ 0.0, 0.0, 0.0 };
                _ = solveQefSvd3x3(&A2, &r2, config.runtime.qef_svd_tol, self.qef_reg, &du);
                const step_v = Vec3d.init(du[0], du[1], du[2]);
                if (step_v.length() < 1e-6 * self.cellDiag()) break;
                dual_v = clipRayToBox(dual_v, step_v, clamp_min, clamp_max);
            }
        }

        // Damped Newton-Gradient projection onto exact F(x,y,z) = 0 level set (preserving cell + domain bounds).
        // On Rank >= 2 vertices that already landed tightly on the crease (|cur_f| < fallback_tol), skip
        // single-gradient Newton so it cannot slide the vertex sideways off the ridge.
        const cd = self.cellDiag();
        const max_step = 0.35 * @max(self.dx, @max(self.dy, self.dz));
        var cur_f = self.evalBoundedPoint(dual_v.x, dual_v.y, dual_v.z);
        const newton_trigger: f64 = if (self.smooth_medial_mode)
            1e-5 * cd
        else if (qef_rank >= 2)
            config.runtime.qef_crease_surface_fallback_tol * @max(cd, 1e-9)
        else
            1e-9 * cd;
        const max_newton_iters: usize = if (self.smooth_medial_mode)
            @min(config.runtime.qef_surface_newton_iters, 3)
        else
            config.runtime.qef_surface_newton_iters;
        const newton_stop: f64 = if (self.smooth_medial_mode) 1e-6 * cd else 1e-9 * cd;

        if (@abs(cur_f) >= newton_trigger) {
            for (0..max_newton_iters) |_| {
                if (@abs(cur_f) < newton_stop) break;
                var g_step: [3]f64 = undefined;
                const raw_f_v = self.evalGradExpr(dual_v.x, dual_v.y, dual_v.z, &g_step);
                const d_dom_v = self.domainBoxSdf(dual_v.x, dual_v.y, dual_v.z);

                // If on the domain cap boundary but raw_f != 0 near the rim, project along raw_f gradient
                // tangent to the domain boundary so curved cylinder/torus rims sit on exact F_raw = 0.
                const target_f = if (d_dom_v >= -1e-4 * cd and @abs(raw_f_v) < 0.5 * @max(self.dx, self.dy)) raw_f_v else cur_f;
                if (d_dom_v > raw_f_v + 1e-5 * cd and @abs(raw_f_v) >= 0.5 * @max(self.dx, self.dy)) {
                    const dn = self.domainBoxNormal(dual_v.x, dual_v.y, dual_v.z);
                    g_step = .{ dn.x, dn.y, dn.z };
                }

                const g_sq = g_step[0] * g_step[0] + g_step[1] * g_step[1] + g_step[2] * g_step[2];
                if (g_sq < 1e-18 or std.math.isNan(g_sq)) break;

                var alpha = target_f / g_sq;
                const step_len = @abs(alpha) * @sqrt(g_sq);
                if (step_len > max_step) {
                    alpha *= (max_step / step_len);
                }

                const step_vec = Vec3d.init(-alpha * g_step[0], -alpha * g_step[1], -alpha * g_step[2]);
                var next_v = dual_v.add(step_vec);
                next_v = Vec3d.init(
                    std.math.clamp(next_v.x, clamp_min.x, clamp_max.x),
                    std.math.clamp(next_v.y, clamp_min.y, clamp_max.y),
                    std.math.clamp(next_v.z, clamp_min.z, clamp_max.z),
                );
                const next_f = self.evalBoundedPoint(next_v.x, next_v.y, next_v.z);
                if (@abs(next_f) <= @abs(cur_f) + 1e-7 * @max(cd, 1e-9)) {
                    dual_v = next_v;
                    cur_f = next_f;
                } else {
                    break;
                }
            }
        }

        // Snap vertices belonging to domain-box boundary caps onto bit-exact domain planes
        // so adjacent coplanar caps share exact f64 coordinates with zero 1e-10 QEF tilt.
        const snap_edge_tol = 1e-9 * cd;
        const snap_vert_tol = 1e-5 * cd;
        var has_dom_face = [6]bool{ false, false, false, false, false, false };
        for (0..crossing_count) |ki| {
            const ep = edge_pts[ki];
            if (@abs(ep.x - self.domain_min.x) <= snap_edge_tol) has_dom_face[0] = true;
            if (@abs(ep.x - self.domain_max.x) <= snap_edge_tol) has_dom_face[1] = true;
            if (@abs(ep.y - self.domain_min.y) <= snap_edge_tol) has_dom_face[2] = true;
            if (@abs(ep.y - self.domain_max.y) <= snap_edge_tol) has_dom_face[3] = true;
            if (@abs(ep.z - self.domain_min.z) <= snap_edge_tol) has_dom_face[4] = true;
            if (@abs(ep.z - self.domain_max.z) <= snap_edge_tol) has_dom_face[5] = true;
        }
        if (has_dom_face[0] and @abs(dual_v.x - self.domain_min.x) <= snap_vert_tol) dual_v.x = self.domain_min.x;
        if (has_dom_face[1] and @abs(dual_v.x - self.domain_max.x) <= snap_vert_tol) dual_v.x = self.domain_max.x;
        if (has_dom_face[2] and @abs(dual_v.y - self.domain_min.y) <= snap_vert_tol) dual_v.y = self.domain_min.y;
        if (has_dom_face[3] and @abs(dual_v.y - self.domain_max.y) <= snap_vert_tol) dual_v.y = self.domain_max.y;
        if (has_dom_face[4] and @abs(dual_v.z - self.domain_min.z) <= snap_vert_tol) dual_v.z = self.domain_min.z;
        if (has_dom_face[5] and @abs(dual_v.z - self.domain_max.z) <= snap_vert_tol) dual_v.z = self.domain_max.z;

        // Compute final vertex normal: on Rank >= 2 creases, use the balanced average of crossing normals
        // so adjacent face normals are not biased toward whichever side of the crease dual_v landed on.
        var v_grad: [3]f64 = undefined;
        const final_nrm = if (!self.smooth_medial_mode and qef_rank >= 2)
            avg_nrm
        else if (self.evalSurfaceNormalAt(dual_v, &v_grad)) |n|
            n
        else
            avg_nrm;

        const v_idx: u32 = @intCast(self.brep.vertices.items.len);
        self.brep.vertices.append(self.alloc, dual_v) catch return 0;
        self.brep.normals.append(self.alloc, final_nrm) catch return 0;
        self.vert_qef_rank.append(self.alloc, qef_rank) catch return 0;
        return v_idx;
    }

    fn processLeafCell(self: *OctreeContext, ix: usize, iy: usize, iz: usize) void {
        const cell_key = packGridKey(ix, iy, iz);
        const flat_cell_idx = if (self.use_flat_cells) (ix * self.grid_ny + iy) * self.grid_nz + iz else 0;
        if (self.use_flat_cells) {
            if (self.flat_cell_comp[flat_cell_idx] != std.math.maxInt(u32)) return;
            self.flat_cell_comp[flat_cell_idx] = 0;
        } else {
            if (self.cell_processed.contains(cell_key)) return;
            self.cell_processed.put(cell_key, {}) catch return;
        }

        self.evaluated_leaves += 1;

        const c_coords = [8][3]usize{
            .{ ix, iy, iz },
            .{ ix + 1, iy, iz },
            .{ ix, iy + 1, iz },
            .{ ix + 1, iy + 1, iz },
            .{ ix, iy, iz + 1 },
            .{ ix + 1, iy, iz + 1 },
            .{ ix, iy + 1, iz + 1 },
            .{ ix + 1, iy + 1, iz + 1 },
        };

        var c_vals: [8]f64 = undefined;
        const cmin_arr = [3]f64{
            self.b_min.x + @as(f64, @floatFromInt(ix)) * self.dx,
            self.b_min.y + @as(f64, @floatFromInt(iy)) * self.dy,
            self.b_min.z + @as(f64, @floatFromInt(iz)) * self.dz,
        };
        const cmax_arr = [3]f64{
            self.b_min.x + @as(f64, @floatFromInt(ix + 1)) * self.dx,
            self.b_min.y + @as(f64, @floatFromInt(iy + 1)) * self.dy,
            self.b_min.z + @as(f64, @floatFromInt(iz + 1)) * self.dz,
        };
        // Batch-evaluate any uncached corners via SIMD4 when flat corner array is active
        if (self.use_flat_corners and self.expr_ptr != null) {
            var miss_k: [8]usize = undefined;
            var miss_flat: [8]usize = undefined;
            var miss_n: usize = 0;
            for (0..8) |k| {
                const fi = (c_coords[k][0] * self.flat_ny + c_coords[k][1]) * self.flat_nz + c_coords[k][2];
                if (self.corner_valid[fi]) {
                    c_vals[k] = self.corner_vals[fi];
                } else {
                    miss_k[miss_n] = k;
                    miss_flat[miss_n] = fi;
                    miss_n += 1;
                }
            }
            var off: usize = 0;
            while (off < miss_n) : (off += 4) {
                const cnt = @min(4, miss_n - off);
                var xs = [4]f64{ 0, 0, 0, 0 };
                var ys = [4]f64{ 0, 0, 0, 0 };
                var zs = [4]f64{ 0, 0, 0, 0 };
                for (0..cnt) |j| {
                    const cc = c_coords[miss_k[off + j]];
                    xs[j] = self.b_min.x + @as(f64, @floatFromInt(cc[0])) * self.dx;
                    ys[j] = self.b_min.y + @as(f64, @floatFromInt(cc[1])) * self.dy;
                    zs[j] = self.b_min.z + @as(f64, @floatFromInt(cc[2])) * self.dz;
                }
                const res = self.evalBoundedBatch4(xs, ys, zs, cnt);
                for (0..cnt) |j| {
                    const fi = miss_flat[off + j];
                    self.corner_valid[fi] = true;
                    self.corner_vals[fi] = res[j];
                    c_vals[miss_k[off + j]] = res[j];
                }
            }
        } else if (!self.has_div and !self.smooth_medial_mode and self.reg_tape_opt != null and self.hoisted_plan != null and self.hoisted_plan.?.can_use_simd) {
            // Tier 2: 1D axis-hoisted f32x4 SIMD corner evaluator with exact f64 safeguard near F=0
            const rt = &self.reg_tape_opt.?;
            const hp = &self.hoisted_plan.?;
            const sg_eps = 1e-3 * @max(1.0, rt.l_alg * self.cellDiag());
            var raw8: [8]f64 = undefined;
            autodiff.slice_eval.evalCell8CornersTier2(rt, hp, cmin_arr, cmax_arr, &raw8, sg_eps);
            for (0..8) |k| {
                const key = packGridKey(c_coords[k][0], c_coords[k][1], c_coords[k][2]);
                if (self.corner_cache.get(key)) |cached_v| {
                    c_vals[k] = cached_v;
                } else {
                    const px = if ((k & 1) != 0) cmax_arr[0] else cmin_arr[0];
                    const py = if ((k & 2) != 0) cmax_arr[1] else cmin_arr[1];
                    const pz = if ((k & 4) != 0) cmax_arr[2] else cmin_arr[2];
                    const d_dom = self.domainBoxSdf(px, py, pz);
                    const rv = raw8[k];
                    if (rv < 0.0 and d_dom > 0.0) self.domain_clipped_corners += 1;
                    const val = @max(rv, d_dom);
                    if (val <= 0.0) self.any_negative_sampled = true;
                    self.corner_cache.put(key, val) catch {};
                    c_vals[k] = val;
                }
            }
        } else {
            for (0..8) |k| {
                c_vals[k] = self.evalCorner(c_coords[k][0], c_coords[k][1], c_coords[k][2]);
            }
        }

        var any_pos = false;
        var any_neg = false;
        for (c_vals) |v| {
            if (v > 0.0) any_pos = true else any_neg = true;
        }

        const cell_min = self.cornerPos(ix, iy, iz);
        const cell_max = self.cornerPos(ix + 1, iy + 1, iz + 1);

        if (!(any_pos and any_neg)) {
            if (!self.smooth_medial_mode and any_pos and !any_neg and self.max_depth < 6) {
                const c_mid = cell_min.add(cell_max).scale(0.5);
                if (self.evalBoundedPoint(c_mid.x, c_mid.y, c_mid.z) <= 0.0) {
                    self.thin_sheet_missed_cells += 1;
                }
            }
            return;
        }

        // 12 cube edges (pairs of corner indices 0..7)
        const edges = [12][2]usize{
            .{ 0, 1 }, .{ 2, 3 }, .{ 4, 5 }, .{ 6, 7 }, // X-axis edges
            .{ 0, 2 }, .{ 1, 3 }, .{ 4, 6 }, .{ 5, 7 }, // Y-axis edges
            .{ 0, 4 }, .{ 1, 5 }, .{ 2, 6 }, .{ 3, 7 }, // Z-axis edges
        };

        // Manifold Dual Contouring: partition inside (<= 0) corners into cube-edge connected components
        // so + - + - checkerboard saddle/crest faces never collapse into 4-manifold bowtie pinch edges.
        var comp_of_corner = [8]u3{ 0, 0, 0, 0, 0, 0, 0, 0 };
        var visited = [8]bool{ false, false, false, false, false, false, false, false };
        var comp_count: u3 = 0;

        for (0..8) |start_k| {
            if (c_vals[start_k] <= 0.0 and !visited[start_k]) {
                var stack: [8]usize = undefined;
                var sp: usize = 0;
                stack[sp] = start_k;
                sp += 1;
                visited[start_k] = true;
                comp_of_corner[start_k] = comp_count;
                while (sp > 0) {
                    sp -= 1;
                    const cur = stack[sp];
                    for (edges) |e| {
                        const nb: ?usize = if (e[0] == cur) e[1] else if (e[1] == cur) e[0] else null;
                        if (nb) |n_idx| {
                            if (c_vals[n_idx] <= 0.0 and !visited[n_idx]) {
                                visited[n_idx] = true;
                                comp_of_corner[n_idx] = comp_count;
                                stack[sp] = n_idx;
                                sp += 1;
                            }
                        }
                    }
                }
                comp_count += 1;
            }
        }
        if (comp_count == 0) return;

        var packed_comp: u32 = 0;
        for (0..8) |k| {
            packed_comp |= @as(u32, comp_of_corner[k]) << @as(u5, @intCast(k * 3));
        }
        if (self.use_flat_cells) {
            self.flat_cell_comp[flat_cell_idx] = packed_comp;
        } else {
            self.cell_corner_comp.put(cell_key, packed_comp) catch return;
        }

        var emitted_any = false;

        for (0..comp_count) |ci| {
            var edge_pts: [12]Vec3d = undefined;
            var edge_nrms: [12]Vec3d = undefined;
            var crossing_count: usize = 0;

            for (edges, 0..) |e, ei| {
                const fa = c_vals[e[0]];
                const fb = c_vals[e[1]];
                if ((fa <= 0.0 and fb > 0.0) or (fa > 0.0 and fb <= 0.0)) {
                    const neg_corner = if (fa <= 0.0) e[0] else e[1];
                    if (comp_of_corner[neg_corner] != @as(u3, @intCast(ci))) continue;

                    const axis: u2 = @intCast(ei / 4);
                    const c_lo = c_coords[e[0]];
                    const edge_key = (packGridKey(c_lo[0], c_lo[1], c_lo[2]) << 2) | @as(u64, axis);
                    if (self.edge_cache.get(edge_key)) |cached| {
                        edge_pts[crossing_count] = cached.pos;
                        edge_nrms[crossing_count] = cached.nrm;
                        crossing_count += 1;
                    } else {
                        const pa = self.cornerPos(c_lo[0], c_lo[1], c_lo[2]);
                        const pb = self.cornerPos(c_coords[e[1]][0], c_coords[e[1]][1], c_coords[e[1]][2]);
                        const pk = self.findEdgeZeroCrossing(pa, pb, fa, fb);

                        var grad: [3]f64 = undefined;
                        const nk = self.evalSurfaceNormalWithTieNudge(pk, pa, pb, &grad) orelse {
                            // CDML §8.1 & §13.1: Reject fields with ||grad F|| < 1e-12 on the zero isosurface
                            self.grad_zero_detected = true;
                            return;
                        };

                        self.edge_cache.put(edge_key, .{ .pos = pk, .nrm = nk }) catch {};
                        edge_pts[crossing_count] = pk;
                        edge_nrms[crossing_count] = nk;
                        crossing_count += 1;
                    }
                }
            }

            if (crossing_count == 0) continue;
            if (!self.smooth_medial_mode and self.max_depth < 6 and crossing_count >= 2) {
                var has_opp = false;
                for (0..crossing_count) |a_k| {
                    for (a_k + 1..crossing_count) |b_k| {
                        if (edge_nrms[a_k].dot(edge_nrms[b_k]) < -0.35) {
                            has_opp = true;
                            break;
                        }
                    }
                    if (has_opp) break;
                }
                if (has_opp) self.thin_sheet_opposing_cells += 1;
            }
            const v_idx = self.solveComponentVertex(cell_min, cell_max, edge_pts[0..crossing_count], edge_nrms[0..crossing_count]);
            self.cell_comp_vert_map.put((cell_key << 3) | @as(u64, @intCast(ci)), v_idx) catch return;
            emitted_any = true;
        }

        if (emitted_any) {
            if (self.active_leaves.items.len >= config.runtime.max_active_leaves) {
                config.noteBudgetClamped("max_active_leaves cap reached during implicit dual contouring");
                return;
            }
            self.active_leaves.append(self.alloc, .{ ix, iy, iz }) catch return;
        }
    }

    fn getOrCreateCellVertForCorner(self: *OctreeContext, ix: usize, iy: usize, iz: usize, local_neg_corner: usize) ?u32 {
        if (ix >= self.grid_nx or iy >= self.grid_ny or iz >= self.grid_nz) return null;
        const cell_key = packGridKey(ix, iy, iz);
        const packed_comp: u32 = if (self.use_flat_cells) blk: {
            const flat_cell_idx = (ix * self.grid_ny + iy) * self.grid_nz + iz;
            if (self.flat_cell_comp[flat_cell_idx] == std.math.maxInt(u32)) {
                self.processLeafCell(ix, iy, iz);
            }
            break :blk self.flat_cell_comp[flat_cell_idx];
        } else blk: {
            if (!self.cell_processed.contains(cell_key)) {
                self.processLeafCell(ix, iy, iz);
            }
            break :blk self.cell_corner_comp.get(cell_key) orelse 0;
        };
        const comp: u3 = @intCast((packed_comp >> @as(u5, @intCast(local_neg_corner * 3))) & 0x7);
        return self.cell_comp_vert_map.get((cell_key << 3) | @as(u64, comp));
    }

    fn subdivideOctree(self: *OctreeContext, depth: u5, ix: usize, iy: usize, iz: usize, tape_off: usize) void {
        if (self.grad_zero_detected) return;
        if (!config.consumeFuel(1)) {
            last_implicit_status = ERR_FUEL_EXCEEDED;
            return;
        }
        if (self.active_leaves.items.len >= config.runtime.max_active_leaves) {
            config.noteBudgetClamped("max_active_leaves cap reached during octree subdivision");
            return;
        }

        const scale: usize = @as(usize, 1) << (self.max_depth - depth);
        const sx0 = ix * scale;
        const sy0 = iy * scale;
        const sz0 = iz * scale;
        if (sx0 >= self.grid_nx or sy0 >= self.grid_ny or sz0 >= self.grid_nz) return;

        const sx1 = @min(self.grid_nx, (ix + 1) * scale);
        const sy1 = @min(self.grid_ny, (iy + 1) * scale);
        const sz1 = @min(self.grid_nz, (iz + 1) * scale);

        const x0 = self.b_min.x + @as(f64, @floatFromInt(sx0)) * self.dx;
        const y0 = self.b_min.y + @as(f64, @floatFromInt(sy0)) * self.dy;
        const z0 = self.b_min.z + @as(f64, @floatFromInt(sz0)) * self.dz;
        const x1 = self.b_min.x + @as(f64, @floatFromInt(sx1)) * self.dx;
        const y1 = self.b_min.y + @as(f64, @floatFromInt(sy1)) * self.dy;
        const z1 = self.b_min.z + @as(f64, @floatFromInt(sz1)) * self.dz;

        // Evaluate guaranteed Interval Arithmetic bounds [F_min, F_max] AND shorten RPN sub-tape (§3.2, §8.3)
        const box_intervals = [3]Interval{
            Interval.init(x0, x1),
            Interval.init(y0, y1),
            Interval.init(z0, z1),
        };
        var shortened_expr: autodiff.Expression = undefined;
        var next_tape_off = tape_off;
        var use_shortened = false;
        const ia_bounds = if (self.expr_ptr) |ep| blk: {
            if (tape_off + ep.instructions.len <= self.tape_pool.len) {
                const sr = ep.evalIntervalAndShorten(&box_intervals, self.tape_pool[tape_off .. tape_off + ep.instructions.len]);
                if (sr.len > 0 and sr.len <= ep.instructions.len) {
                    shortened_expr = .{ .instructions = self.tape_pool[tape_off .. tape_off + sr.len], .allocator = ep.allocator };
                    next_tape_off = tape_off + sr.len;
                    use_shortened = true;
                    if (sr.len < ep.instructions.len) last_tape_shortened_ops += (ep.instructions.len - sr.len);
                }
                break :blk sr.interval;
            }
            break :blk ep.evalInterval(&box_intervals);
        } else autodiff.expr_eval_interval(self.expr_h, &box_intervals);
        const raw_bounds = if (depth <= 3 and self.reg_tape_opt != null) blk: {
            const af_iv = autodiff.slice_eval.evalRegTapeAffine(&self.reg_tape_opt.?, &box_intervals);
            const lo = @max(ia_bounds.min, af_iv.min);
            const hi = @min(ia_bounds.max, af_iv.max);
            break :blk if (lo <= hi and std.math.isFinite(lo) and std.math.isFinite(hi)) Interval.init(lo, hi) else ia_bounds;
        } else ia_bounds;

        // Intersect interval bounds with exact <domain> bounding box interval [d_dom_min, d_dom_max]
        const dx_min = @max(self.domain_min.x - x1, x0 - self.domain_max.x);
        const dy_min = @max(self.domain_min.y - y1, y0 - self.domain_max.y);
        const dz_min = @max(self.domain_min.z - z1, z0 - self.domain_max.z);
        const d_dom_min = @max(dx_min, @max(dy_min, dz_min));

        const dx_max = @max(self.domain_min.x - x0, x1 - self.domain_max.x);
        const dy_max = @max(self.domain_min.y - y0, y1 - self.domain_max.y);
        const dz_max = @max(self.domain_min.z - z0, z1 - self.domain_max.z);
        const d_dom_max = @max(dx_max, @max(dy_max, dz_max));

        const f_min = @max(raw_bounds.min, d_dom_min);
        const f_max = @max(raw_bounds.max, d_dom_max);

        if (f_min <= 0.0) self.any_negative_sampled = true;

        const tau: f64 = 1e-9 * @min(1.0, self.cellDiag());
        if (f_min > tau or f_max < -tau) {
            // O(1) Interval Arithmetic octree pruning: cell does not straddle F = 0!
            self.pruned_nodes += 1;
            return;
        }

        if (self.clip_prune_expr) |ce| {
            const clip_iv = ce.evalInterval(&box_intervals);
            if (clip_iv.min > self.clip_prune_pad) {
                self.pruned_nodes += 1;
                return;
            }
        }

        const prev_expr = self.expr_ptr;
        if (use_shortened) self.expr_ptr = &shortened_expr;
        defer self.expr_ptr = prev_expr;

        if (depth == self.max_depth) {
            self.processLeafCell(sx0, sy0, sz0);
            return;
        }

        // Recurse into 8 children octants using shortened tape
        const next_d: u5 = depth + 1;
        for (0..2) |oz| {
            for (0..2) |oy| {
                for (0..2) |ox| {
                    self.subdivideOctree(next_d, ix * 2 + ox, iy * 2 + oy, iz * 2 + oz, next_tape_off);
                }
            }
        }
    }

    /// Emits a quad split using isosurface-faithful diagonal selection + anti-collinear-ridge-needle tie breaking.
    fn emitQuad(self: *OctreeContext, face_id: surface_brep.TopoId, v0: u32, v1: u32, v2: u32, v3: u32, flip: bool) void {
        const brep = self.brep;
        const alloc = self.alloc;
        const p0 = brep.vertices.items[v0];
        const p1 = brep.vertices.items[v1];
        const p2 = brep.vertices.items[v2];
        const p3 = brep.vertices.items[v3];

        // Evaluate normals for Diagonal Split A (connecting v0 and v2)
        const nA1 = if (!flip) (p1.sub(p0)).cross(p2.sub(p0)) else (p2.sub(p0)).cross(p1.sub(p0));
        const nA2 = if (!flip) (p2.sub(p0)).cross(p3.sub(p0)) else (p3.sub(p0)).cross(p2.sub(p0));
        const lenA1 = nA1.length();
        const lenA2 = nA2.length();
        const cosA = if (lenA1 > 1e-12 and lenA2 > 1e-12) nA1.dot(nA2) / (lenA1 * lenA2) else nA1.dot(nA2);

        // Evaluate normals for Diagonal Split B (connecting v1 and v3)
        const nB1 = if (!flip) (p1.sub(p0)).cross(p3.sub(p0)) else (p3.sub(p0)).cross(p1.sub(p0));
        const nB2 = if (!flip) (p2.sub(p1)).cross(p3.sub(p1)) else (p3.sub(p1)).cross(p2.sub(p1));
        const lenB1 = nB1.length();
        const lenB2 = nB2.length();
        const cosB = if (lenB1 > 1e-12 and lenB2 > 1e-12) nB1.dot(nB2) / (lenB1 * lenB2) else nB1.dot(nB2);

        const r0 = self.vert_qef_rank.items[v0];
        const r1 = self.vert_qef_rank.items[v1];
        const r2 = self.vert_qef_rank.items[v2];
        const r3 = self.vert_qef_rank.items[v3];
        const crease_diag_a = (r0 >= 2 and r2 >= 2);
        const crease_diag_b = (r1 >= 2 and r3 >= 2);

        const choose_b = if (cosA <= -0.05 and cosB > 0.0)
            true
        else if (cosB <= -0.05 and cosA > 0.0)
            false
        else if (crease_diag_a != crease_diag_b) blk: {
            const qA = @min(surface_brep.triQuality3D(p0, p1, p2), surface_brep.triQuality3D(p0, p2, p3));
            const qB = @min(surface_brep.triQuality3D(p0, p1, p3), surface_brep.triQuality3D(p1, p2, p3));
            const cd = @max(self.cellDiag(), 1e-9);
            const mA = p0.add(p2).scale(0.5);
            const mB = p1.add(p3).scale(0.5);
            const errA = @abs(self.evalBoundedPoint(mA.x, mA.y, mA.z));
            const errB = @abs(self.evalBoundedPoint(mB.x, mB.y, mB.z));
            if (crease_diag_a and qA >= 0.04 and cosA > -0.1 and errA <= errB + 0.025 * cd) {
                break :blk false;
            }
            if (crease_diag_b and qB >= 0.04 and cosB > -0.1 and errB <= errA + 0.025 * cd) {
                break :blk true;
            }
            const cA1 = p0.add(p1).add(p2).scale(1.0 / 3.0);
            const cA2 = p0.add(p2).add(p3).scale(1.0 / 3.0);
            const cB1 = p0.add(p1).add(p3).scale(1.0 / 3.0);
            const cB2 = p1.add(p2).add(p3).scale(1.0 / 3.0);
            const totA = @max(errA, @max(@abs(self.evalBoundedPoint(cA1.x, cA1.y, cA1.z)), @abs(self.evalBoundedPoint(cA2.x, cA2.y, cA2.z))));
            const totB = @max(errB, @max(@abs(self.evalBoundedPoint(cB1.x, cB1.y, cB1.z)), @abs(self.evalBoundedPoint(cB2.x, cB2.y, cB2.z))));
            if (@abs(totB - totA) > config.runtime.quad_isosurface_tie_tol) break :blk (totB < totA);
            break :blk (qB > qA);
        } else if (cosA > 0.995 and cosB > 0.995 and
            r0 < 2 and r1 < 2 and r2 < 2 and r3 < 2)
        blk: {
            const qA = @min(surface_brep.triQuality3D(p0, p1, p2), surface_brep.triQuality3D(p0, p2, p3));
            const qB = @min(surface_brep.triQuality3D(p0, p1, p3), surface_brep.triQuality3D(p1, p2, p3));
            if (@abs(qB - qA) > config.runtime.quad_quality_tie_tol) {
                break :blk (qB > qA);
            }
            const d02_sq = p2.sub(p0).normSq();
            const d13_sq = p3.sub(p1).normSq();
            break :blk (d13_sq < d02_sq);
        } else blk: {
            // Isosurface-faithful diagonal selection:
            // Compare |F| at candidate diagonal midpoints & triangle centroids so a quad straddling a
            // 90° crease ALWAYS splits along the ridge (|F| ~ 0) rather than gouging across it!
            const mA = p0.add(p2).scale(0.5);
            const mB = p1.add(p3).scale(0.5);
            const cA1 = p0.add(p1).add(p2).scale(1.0 / 3.0);
            const cA2 = p0.add(p2).add(p3).scale(1.0 / 3.0);
            const cB1 = p0.add(p1).add(p3).scale(1.0 / 3.0);
            const cB2 = p1.add(p2).add(p3).scale(1.0 / 3.0);

            const errA = @max(
                @abs(self.evalBoundedPoint(mA.x, mA.y, mA.z)),
                @max(@abs(self.evalBoundedPoint(cA1.x, cA1.y, cA1.z)), @abs(self.evalBoundedPoint(cA2.x, cA2.y, cA2.z))),
            );
            const errB = @max(
                @abs(self.evalBoundedPoint(mB.x, mB.y, mB.z)),
                @max(@abs(self.evalBoundedPoint(cB1.x, cB1.y, cB1.z)), @abs(self.evalBoundedPoint(cB2.x, cB2.y, cB2.z))),
            );

            if (@abs(errB - errA) > config.runtime.quad_isosurface_tie_tol) {
                break :blk (errB < errA);
            }

            // Near-surface tie (including 3 collinear ridge vertices!): maximize min triangle quality Q
            // so we never connect 3 collinear ridge vertices into a needle triangle with an erratic normal.
            const qA = @min(surface_brep.triQuality3D(p0, p1, p2), surface_brep.triQuality3D(p0, p2, p3));
            const qB = @min(surface_brep.triQuality3D(p0, p1, p3), surface_brep.triQuality3D(p1, p2, p3));
            if (@abs(qB - qA) > config.runtime.quad_quality_tie_tol) {
                break :blk (qB > qA);
            }

            const d02_sq = p2.sub(p0).normSq();
            const d13_sq = p3.sub(p1).normSq();
            break :blk (d13_sq < d02_sq);
        };

        if (brep.indices.items.len / 3 + 2 > config.runtime.max_output_triangles) {
            config.noteBudgetClamped("max_output_triangles cap reached during dual contouring quad emission");
            return;
        }

        if (choose_b) {
            if (!flip) {
                brep.indices.appendSlice(alloc, &[_]u32{ v0, v1, v3 }) catch return;
                brep.triangle_to_topo_id.append(alloc, face_id) catch return;
                brep.indices.appendSlice(alloc, &[_]u32{ v1, v2, v3 }) catch return;
                brep.triangle_to_topo_id.append(alloc, face_id) catch return;
            } else {
                brep.indices.appendSlice(alloc, &[_]u32{ v0, v3, v1 }) catch return;
                brep.triangle_to_topo_id.append(alloc, face_id) catch return;
                brep.indices.appendSlice(alloc, &[_]u32{ v1, v3, v2 }) catch return;
                brep.triangle_to_topo_id.append(alloc, face_id) catch return;
            }
        } else {
            if (!flip) {
                brep.indices.appendSlice(alloc, &[_]u32{ v0, v1, v2 }) catch return;
                brep.triangle_to_topo_id.append(alloc, face_id) catch return;
                brep.indices.appendSlice(alloc, &[_]u32{ v0, v2, v3 }) catch return;
                brep.triangle_to_topo_id.append(alloc, face_id) catch return;
            } else {
                brep.indices.appendSlice(alloc, &[_]u32{ v0, v2, v1 }) catch return;
                brep.triangle_to_topo_id.append(alloc, face_id) catch return;
                brep.indices.appendSlice(alloc, &[_]u32{ v0, v3, v2 }) catch return;
                brep.triangle_to_topo_id.append(alloc, face_id) catch return;
            }
        }
    }

    /// Conformal post-DC sharp-edge ridge recovery pass:
    /// When a sub-voxel sharp ridge passes between grid lines, two adjacent Rank-1 cells on distinct
    /// faces (`n_u . n_v < sharp_edge_recovery_cos_threshold`) connect directly across the corner so
    /// their shared edge midpoint plunges inside the solid (`|F(mid)| > sharp_edge_recovery_sdf_tol`).
    /// Splitting both incident triangles conformally at the exact 2-plane tangent intersection recovers
    /// the sharp ridge while strictly preserving 2-manifold watertightness (`openE = 0`, `nonManE = 0`).
    fn recoverSubVoxelSharpEdges(self: *OctreeContext, face_id: surface_brep.TopoId) void {
        if (!config.runtime.sharp_edge_recovery_enabled) return;
        const brep = self.brep;
        const alloc = self.alloc;

        const EdgeRef = struct {
            t0: usize,
            e0: u8,
            t1: usize = std.math.maxInt(usize),
            e1: u8 = 0,
            count: u8 = 1,
        };

        var edge_map = std.AutoHashMap(u64, EdgeRef).init(alloc);
        defer edge_map.deinit();

        for (0..2) |_| {
            const tri_count = brep.indices.items.len / 3;
            if (tri_count < 4) return;

            edge_map.clearRetainingCapacity();
            for (0..tri_count) |t| {
                const tv = [3]u32{
                    brep.indices.items[t * 3 + 0],
                    brep.indices.items[t * 3 + 1],
                    brep.indices.items[t * 3 + 2],
                };
                for (0..3) |ei| {
                    const ek = surface_brep.makeEdgeKey(tv[ei], tv[(ei + 1) % 3]);
                    if (edge_map.getPtr(ek)) |ref| {
                        if (ref.count == 1) {
                            ref.t1 = t;
                            ref.e1 = @intCast(ei);
                        }
                        ref.count +|= 1;
                    } else {
                        edge_map.put(ek, .{ .t0 = t, .e0 = @intCast(ei) }) catch return;
                    }
                }
            }

            var tri_locked = alloc.alloc(bool, tri_count) catch return;
            defer alloc.free(tri_locked);
            @memset(tri_locked, false);

            var split_any = false;
            var it = edge_map.iterator();
            while (it.next()) |entry| {
                const ref = entry.value_ptr.*;
                if (ref.count != 2) continue;
                if (tri_locked[ref.t0] or tri_locked[ref.t1]) continue;

                const t0_v = [3]u32{
                    brep.indices.items[ref.t0 * 3 + 0],
                    brep.indices.items[ref.t0 * 3 + 1],
                    brep.indices.items[ref.t0 * 3 + 2],
                };
                const t1_v = [3]u32{
                    brep.indices.items[ref.t1 * 3 + 0],
                    brep.indices.items[ref.t1 * 3 + 1],
                    brep.indices.items[ref.t1 * 3 + 2],
                };

                const u = t0_v[ref.e0];
                const v = t0_v[(ref.e0 + 1) % 3];
                const opp0 = t0_v[(ref.e0 + 2) % 3];

                const nb_u = t1_v[ref.e1];
                const nb_v = t1_v[(ref.e1 + 1) % 3];
                if (nb_u != v or nb_v != u) continue;
                const opp1 = t1_v[(ref.e1 + 2) % 3];
                if (opp0 == opp1 or opp0 == u or opp0 == v or opp1 == u or opp1 == v) continue;

                const cd = self.cellDiag();
                const pu = brep.vertices.items[u];
                const pv = brep.vertices.items[v];
                const edge_len = pv.sub(pu).length();
                if (edge_len < 1e-4 * cd) continue;

                const mid = pu.add(pv).scale(0.5);
                const mid_err = @abs(self.evalBoundedPoint(mid.x, mid.y, mid.z));
                if (mid_err <= config.runtime.sharp_edge_recovery_sdf_tol * @max(cd, 1e-9)) continue;

                // Evaluate analytical surface normals on the two smooth branches at u and v
                var gu: [3]f64 = undefined;
                var gv: [3]f64 = undefined;
                const nu = self.evalSurfaceNormalAt(pu, &gu) orelse continue;
                const nv = self.evalSurfaceNormalAt(pv, &gv) orelse continue;
                const cos_uv = nu.dot(nv);
                if (cos_uv >= config.runtime.sharp_edge_recovery_cos_threshold or cos_uv <= -0.95) continue;

                // Exact closed-form 2-plane intersection closest to `mid`:
                //   nu . (x - pu) = 0  and  nv . (x - pv) = 0
                const denom = 1.0 - cos_uv * cos_uv;
                if (denom < 0.08) continue;
                const d1 = nu.dot(pu.sub(mid));
                const d2 = nv.dot(pv.sub(mid));
                const a1 = (d1 - cos_uv * d2) / denom;
                const a2 = (d2 - cos_uv * d1) / denom;
                var disp = nu.scale(a1).add(nv.scale(a2));
                const max_disp = 0.75 * edge_len;
                if (disp.length() > max_disp) {
                    disp = disp.scale(max_disp / disp.length());
                }

                var p_ridge = mid.add(disp);
                p_ridge = Vec3d.init(
                    std.math.clamp(p_ridge.x, self.domain_min.x, self.domain_max.x),
                    std.math.clamp(p_ridge.y, self.domain_min.y, self.domain_max.y),
                    std.math.clamp(p_ridge.z, self.domain_min.z, self.domain_max.z),
                );

                // Reject smooth curved surfaces before Newton polishing:
                // On any smooth cylinder/sphere chord, the 2-plane intersection sits outside the
                // curve so its unpolished |F(p_ridge)| >= mid_err, whereas a true sharp ridge lands
                // right on the crease with |F(p_ridge)| << 0.35 * mid_err.
                const two_plane_err = @abs(self.evalBoundedPoint(p_ridge.x, p_ridge.y, p_ridge.z));
                if (two_plane_err >= 0.35 * mid_err) continue;

                // Double-guard normal discontinuity across the candidate crease edge
                const pa_probe = p_ridge.add(pu.sub(p_ridge).scale(0.08));
                const pb_probe = p_ridge.add(pv.sub(p_ridge).scale(0.08));
                var ga_probe: [3]f64 = undefined;
                var gb_probe: [3]f64 = undefined;
                if (self.evalSurfaceNormalAt(pa_probe, &ga_probe)) |na_probe| {
                    if (self.evalSurfaceNormalAt(pb_probe, &gb_probe)) |nb_probe| {
                        if (na_probe.dot(nb_probe) > 0.85) continue;
                    }
                }

                // Polish onto F = 0 if slightly off due to curved faces
                var cur_f = self.evalBoundedPoint(p_ridge.x, p_ridge.y, p_ridge.z);
                if (@abs(cur_f) > 0.015 * cd) {
                    for (0..3) |_| {
                        var gr: [3]f64 = undefined;
                        const nr = self.evalSurfaceNormalAt(p_ridge, &gr) orelse break;
                        const g_len = @sqrt(gr[0] * gr[0] + gr[1] * gr[1] + gr[2] * gr[2]);
                        if (g_len < 1e-12) break;
                        var step_d = cur_f / g_len;
                        if (@abs(step_d) > 0.25 * edge_len) step_d = std.math.copysign(0.25 * edge_len, step_d);
                        var cand = p_ridge.add(nr.scale(-step_d));
                        cand = Vec3d.init(
                            std.math.clamp(cand.x, self.domain_min.x, self.domain_max.x),
                            std.math.clamp(cand.y, self.domain_min.y, self.domain_max.y),
                            std.math.clamp(cand.z, self.domain_min.z, self.domain_max.z),
                        );
                        const cand_f = self.evalBoundedPoint(cand.x, cand.y, cand.z);
                        if (@abs(cand_f) <= @abs(cur_f)) {
                            p_ridge = cand;
                            cur_f = cand_f;
                        } else break;
                    }
                }

                // Require substantial geometric error reduction and tight on-surface convergence
                if (@abs(cur_f) >= 0.35 * mid_err or @abs(cur_f) > 0.025 * @max(cd, 1e-9)) continue;

                // Validate orientation and quality of all 4 child triangles before committing split
                const p_opp0 = brep.vertices.items[opp0];
                const p_opp1 = brep.vertices.items[opp1];

                const old_n0 = pv.sub(pu).cross(p_opp0.sub(pu));
                const old_n1 = pu.sub(pv).cross(p_opp1.sub(pv));
                const new_n0a = p_ridge.sub(pu).cross(p_opp0.sub(pu));
                const new_n0b = pv.sub(p_ridge).cross(p_opp0.sub(p_ridge));
                const new_n1a = p_ridge.sub(pv).cross(p_opp1.sub(pv));
                const new_n1b = pu.sub(p_ridge).cross(p_opp1.sub(p_ridge));

                const area_eps = 1e-10 * cd * cd;
                if (new_n0a.length() < area_eps or new_n0b.length() < area_eps or new_n1a.length() < area_eps or new_n1b.length() < area_eps) continue;
                if (new_n0a.dot(old_n0) <= 0.0 or new_n0b.dot(old_n0) <= 0.0) continue;
                if (new_n1a.dot(old_n1) <= 0.0 or new_n1b.dot(old_n1) <= 0.0) continue;

                const min_child_q = @min(
                    @min(surface_brep.triQuality3D(pu, p_ridge, p_opp0), surface_brep.triQuality3D(p_ridge, pv, p_opp0)),
                    @min(surface_brep.triQuality3D(pv, p_ridge, p_opp1), surface_brep.triQuality3D(p_ridge, pu, p_opp1)),
                );
                if (min_child_q < 0.14) continue;

                const w_idx: u32 = @intCast(brep.vertices.items.len);
                const ridge_nrm = nu.add(nv).normalize();
                brep.vertices.append(alloc, p_ridge) catch return;
                brep.normals.append(alloc, ridge_nrm) catch return;
                self.vert_qef_rank.append(alloc, 2) catch return;

                // Replace t0 = (u, v, opp0) -> (u, w, opp0) + append (w, v, opp0)
                // Replace t1 = (v, u, opp1) -> (v, w, opp1) + append (w, u, opp1)
                brep.indices.items[ref.t0 * 3 + 0] = u;
                brep.indices.items[ref.t0 * 3 + 1] = w_idx;
                brep.indices.items[ref.t0 * 3 + 2] = opp0;

                brep.indices.items[ref.t1 * 3 + 0] = v;
                brep.indices.items[ref.t1 * 3 + 1] = w_idx;
                brep.indices.items[ref.t1 * 3 + 2] = opp1;

                brep.indices.appendSlice(alloc, &[_]u32{ w_idx, v, opp0 }) catch return;
                brep.triangle_to_topo_id.append(alloc, face_id) catch return;
                brep.indices.appendSlice(alloc, &[_]u32{ w_idx, u, opp1 }) catch return;
                brep.triangle_to_topo_id.append(alloc, face_id) catch return;

                tri_locked[ref.t0] = true;
                tri_locked[ref.t1] = true;
                split_any = true;
            }

            if (!split_any) break;
        }
    }

    /// Projects point `p_start` onto the bounded zero isosurface F(x) = 0 via damped Newton's method
    /// while clamping total displacement from `p_orig` to `max_move`.
    fn projectPointOntoZeroSet(self: *OctreeContext, p_start: Vec3d, p_orig: Vec3d, max_move: f64) Vec3d {
        var x = p_start;
        const max_step = 0.5 * max_move;
        const fx_tol = 1e-5 * @max(self.cellDiag(), 1e-9);
        for (0..14) |_| {
            const fx = self.evalBoundedPoint(x.x, x.y, x.z);
            if (!std.math.isFinite(fx) or @abs(fx) < fx_tol) break;
            var g: [3]f64 = undefined;
            const n_opt = self.evalSurfaceNormalAt(x, &g);
            if (n_opt == null) break;
            const g2 = g[0] * g[0] + g[1] * g[1] + g[2] * g[2];
            if (!(g2 > 1e-18) or !std.math.isFinite(g2)) break;
            var step = fx / g2;
            const g_len = @sqrt(g2);
            const move_len = @abs(step) * g_len;
            if (move_len > max_step and move_len > 1e-15) {
                step *= max_step / move_len;
            }
            const next = Vec3d.init(
                x.x - step * g[0],
                x.y - step * g[1],
                x.z - step * g[2],
            );
            if (!std.math.isFinite(next.x) or !std.math.isFinite(next.y) or !std.math.isFinite(next.z)) break;
            x = next;
        }
        const delta = x.sub(p_orig);
        const d_len = delta.length();
        if (d_len > max_move and d_len > 1e-15) {
            return p_orig.add(delta.scale(max_move / d_len));
        }
        return x;
    }

    /// Evaluates whether triangle (pa, pb, pc) is a backward fold (N · ∇F(c) < 0 near F = 0).
    fn isBackwardFoldTri(self: *OctreeContext, pa: Vec3d, pb: Vec3d, pc: Vec3d, cell_span: f64) bool {
        const n_geom = pb.sub(pa).cross(pc.sub(pa));
        const n_len = n_geom.length();
        if (!(n_len > 1e-14)) return false;
        const c = pa.add(pb).add(pc).scale(1.0 / 3.0);
        const fc = self.evalBoundedPoint(c.x, c.y, c.z);
        if (!std.math.isFinite(fc) or @abs(fc) > 0.85 * cell_span) return false;
        var g: [3]f64 = undefined;
        const n_field = self.evalSurfaceNormalAt(c, &g) orelse return false;
        return (n_geom.dot(n_field) / n_len) < -0.02;
    }

    /// Evaluates local backward-fold count, worst N·∇F alignment, min triangle quality, and needle-edge
    /// violation for the incident triangle star of vertex `v` when placed at `pos`.
    fn evalVertexStar(
        self: *OctreeContext,
        v: u32,
        pos: Vec3d,
        tri_list: []const u32,
        cell_span: f64,
        min_edge_tol: f64,
    ) struct { folds: usize, min_dot: f64, min_q: f64, has_needle: bool } {
        const brep = self.brep;
        var folds: usize = 0;
        var min_dot: f64 = 1.0;
        var min_q: f64 = 1.0;
        var has_needle = false;
        for (tri_list) |ti| {
            const idx0 = brep.indices.items[ti * 3 + 0];
            const idx1 = brep.indices.items[ti * 3 + 1];
            const idx2 = brep.indices.items[ti * 3 + 2];
            const p0 = if (idx0 == v) pos else brep.vertices.items[idx0];
            const p1 = if (idx1 == v) pos else brep.vertices.items[idx1];
            const p2 = if (idx2 == v) pos else brep.vertices.items[idx2];
            const l0 = p1.sub(p0).length();
            const l1 = p2.sub(p1).length();
            const l2 = p0.sub(p2).length();
            if (@min(l0, @min(l1, l2)) < min_edge_tol) has_needle = true;
            const q = surface_brep.triQuality3D(p0, p1, p2);
            if (q < min_q) min_q = q;
            const n_geom = p1.sub(p0).cross(p2.sub(p0));
            const n_len = n_geom.length();
            if (n_len > 1e-14) {
                const c = p0.add(p1).add(p2).scale(1.0 / 3.0);
                const fc = self.evalBoundedPoint(c.x, c.y, c.z);
                if (std.math.isFinite(fc) and @abs(fc) <= 0.85 * cell_span) {
                    var g: [3]f64 = undefined;
                    if (self.evalSurfaceNormalAt(c, &g)) |n_field| {
                        const d = n_geom.dot(n_field) / n_len;
                        if (d < min_dot) min_dot = d;
                        if (d < -0.02) folds += 1;
                    }
                }
            }
        }
        return .{ .folds = folds, .min_dot = min_dot, .min_q = min_q, .has_needle = has_needle };
    }

    /// P0: Field-guided fold & needle repair (f64 exact-AD adaptation of Omega's mdc-repair).
    /// Uses a vertex-normal pre-filter on pass 0 + dirty-triangle tracking on subsequent passes
    /// so clean triangles are never re-evaluated, keeping overhead < 2% while unwinding 1-vertex
    /// and 2-vertex pleats without altering 2-manifold mesh topology.
    fn repairFoldedAndNeedleTriangles(self: *OctreeContext, max_iters: usize) void {
        last_folds_before_repair = 0;
        last_folds_after_repair = 0;
        if (max_iters == 0) return;

        const brep = self.brep;
        const alloc = self.alloc;
        const v_count = brep.vertices.items.len;
        const tri_count = brep.indices.items.len / 3;
        if (v_count < 4 or tri_count < 4) return;

        // 1. Build compact CSR vertex -> incident triangle adjacency + mean edge length
        const tri_offsets = alloc.alloc(usize, v_count + 1) catch return;
        defer alloc.free(tri_offsets);
        @memset(tri_offsets, 0);

        var edge_len_sum: f64 = 0.0;
        var initial_area: f64 = 0.0;
        for (0..tri_count) |t| {
            const idx0 = brep.indices.items[t * 3 + 0];
            const idx1 = brep.indices.items[t * 3 + 1];
            const idx2 = brep.indices.items[t * 3 + 2];
            tri_offsets[idx0 + 1] += 1;
            tri_offsets[idx1 + 1] += 1;
            tri_offsets[idx2 + 1] += 1;
            const p0 = brep.vertices.items[idx0];
            const p1 = brep.vertices.items[idx1];
            const p2 = brep.vertices.items[idx2];
            edge_len_sum += p1.sub(p0).length() + p2.sub(p1).length() + p0.sub(p2).length();
            initial_area += 0.5 * p1.sub(p0).cross(p2.sub(p0)).length();
        }
        const mean_edge = edge_len_sum / @as(f64, @floatFromInt(tri_count * 3));
        if (!(mean_edge > 1e-9)) return;
        const cell_span = @max(self.dx, @max(self.dy, self.dz));
        const min_edge_tol = config.runtime.fold_repair_needle_fraction * mean_edge;
        const qef_weight = config.runtime.fold_repair_qef_weight;

        for (0..v_count) |i| tri_offsets[i + 1] += tri_offsets[i];
        const total_refs = tri_offsets[v_count];
        const tri_adj = alloc.alloc(u32, total_refs) catch return;
        defer alloc.free(tri_adj);
        const tri_cursor = alloc.alloc(usize, v_count) catch return;
        defer alloc.free(tri_cursor);
        @memcpy(tri_cursor, tri_offsets[0..v_count]);

        for (0..tri_count) |t| {
            const ti: u32 = @intCast(t);
            const idx0 = brep.indices.items[t * 3 + 0];
            const idx1 = brep.indices.items[t * 3 + 1];
            const idx2 = brep.indices.items[t * 3 + 2];
            tri_adj[tri_cursor[idx0]] = ti;
            tri_cursor[idx0] += 1;
            tri_adj[tri_cursor[idx1]] = ti;
            tri_cursor[idx1] += 1;
            tri_adj[tri_cursor[idx2]] = ti;
            tri_cursor[idx2] += 1;
        }

        const tri_is_fold = alloc.alloc(bool, tri_count) catch return;
        defer alloc.free(tri_is_fold);
        @memset(tri_is_fold, false);
        const tri_is_needle = alloc.alloc(bool, tri_count) catch return;
        defer alloc.free(tri_is_needle);
        @memset(tri_is_needle, false);
        const tri_dirty = alloc.alloc(bool, tri_count) catch return;
        defer alloc.free(tri_dirty);
        @memset(tri_dirty, true);

        const bad_verts = alloc.alloc(bool, v_count) catch return;
        defer alloc.free(bad_verts);
        const moved_verts = alloc.alloc(bool, v_count) catch return;
        defer alloc.free(moved_verts);
        @memset(moved_verts, false);

        const best_verts = alloc.alloc(Vec3d, v_count) catch return;
        defer alloc.free(best_verts);
        @memcpy(best_verts, brep.vertices.items);
        var best_folds: usize = std.math.maxInt(usize);

        var ring_buf: [64]u32 = undefined;

        for (0..max_iters) |pass| {
            @memset(bad_verts, false);
            var fold_count: usize = 0;
            var needle_count: usize = 0;
            var cur_area: f64 = 0.0;

            for (0..tri_count) |t| {
                const idx0 = brep.indices.items[t * 3 + 0];
                const idx1 = brep.indices.items[t * 3 + 1];
                const idx2 = brep.indices.items[t * 3 + 2];
                const p0 = brep.vertices.items[idx0];
                const p1 = brep.vertices.items[idx1];
                const p2 = brep.vertices.items[idx2];
                const n_geom = p1.sub(p0).cross(p2.sub(p0));
                const n_len = n_geom.length();
                cur_area += 0.5 * n_len;

                if (tri_dirty[t]) {
                    tri_dirty[t] = false;
                    const l0 = p1.sub(p0).length();
                    const l1 = p2.sub(p1).length();
                    const l2 = p0.sub(p2).length();
                    tri_is_needle[t] = (@min(l0, @min(l1, l2)) < min_edge_tol) or (surface_brep.triQuality3D(p0, p1, p2) < 0.05);

                    // Fast pass-0 pre-filter: skip exact Dual3 eval when geometric normal strongly
                    // agrees with all three analytic vertex normals (eliminates ~98% of AD calls).
                    var needs_field_check = (pass > 0) or (n_len <= 1e-14);
                    if (!needs_field_check) {
                        const avg_vn = brep.normals.items[idx0].add(brep.normals.items[idx1]).add(brep.normals.items[idx2]);
                        const vn_len = avg_vn.length();
                        if (vn_len < 1e-9 or (n_geom.dot(avg_vn) / (n_len * vn_len)) < 0.45) {
                            needs_field_check = true;
                        }
                    }
                    tri_is_fold[t] = if (needs_field_check) self.isBackwardFoldTri(p0, p1, p2, cell_span) else false;
                }

                if (tri_is_fold[t]) {
                    fold_count += 1;
                    bad_verts[idx0] = true;
                    bad_verts[idx1] = true;
                    bad_verts[idx2] = true;
                } else if (tri_is_needle[t]) {
                    needle_count += 1;
                    bad_verts[idx0] = true;
                    bad_verts[idx1] = true;
                    bad_verts[idx2] = true;
                }
            }

            if (pass == 0) {
                last_folds_before_repair = fold_count;
                best_folds = fold_count;
            } else if (fold_count < best_folds and cur_area <= initial_area * 1.03) {
                best_folds = fold_count;
                @memcpy(best_verts, brep.vertices.items);
            }

            if (fold_count == 0 and needle_count == 0) {
                last_folds_after_repair = 0;
                break;
            }

            var any_moved = false;
            const max_move = 1.5 * mean_edge;
            for (0..v_count) |vi| {
                if (!bad_verts[vi]) continue;
                const v: u32 = @intCast(vi);
                const tris = tri_adj[tri_offsets[vi]..tri_offsets[vi + 1]];
                if (tris.len == 0) continue;

                // Gather unique 1-ring neighbor indices
                var ring_len: usize = 0;
                for (tris) |ti| {
                    const tv = [3]u32{
                        brep.indices.items[ti * 3 + 0],
                        brep.indices.items[ti * 3 + 1],
                        brep.indices.items[ti * 3 + 2],
                    };
                    for (tv) |cand_u| {
                        if (cand_u == v) continue;
                        var dup = false;
                        for (ring_buf[0..ring_len]) |ex| {
                            if (ex == cand_u) {
                                dup = true;
                                break;
                            }
                        }
                        if (!dup and ring_len < ring_buf.len) {
                            ring_buf[ring_len] = cand_u;
                            ring_len += 1;
                        }
                    }
                }
                if (ring_len < 3) continue;

                const p_orig = brep.vertices.items[vi];
                const before_star = self.evalVertexStar(v, p_orig, tris, cell_span, min_edge_tol);
                if (before_star.folds == 0 and !before_star.has_needle and before_star.min_q >= 0.05) continue;

                // Compute 1-ring centroid + regularized 1-ring tangent-plane QEF
                var p_bar = Vec3d.zero();
                for (ring_buf[0..ring_len]) |u| {
                    p_bar = p_bar.add(brep.vertices.items[u]);
                }
                p_bar = p_bar.scale(1.0 / @as(f64, @floatFromInt(ring_len)));

                var A = [9]f64{ 0, 0, 0, 0, 0, 0, 0, 0, 0 };
                var rhs = [3]f64{ 0, 0, 0 };
                var valid_planes: usize = 0;
                for (ring_buf[0..ring_len]) |u| {
                    const pu = brep.vertices.items[u];
                    var g: [3]f64 = undefined;
                    const nu = self.evalSurfaceNormalAt(pu, &g) orelse continue;
                    const d = nu.dot(pu.sub(p_bar));
                    A[0] += nu.x * nu.x;
                    A[1] += nu.x * nu.y;
                    A[2] += nu.x * nu.z;
                    A[3] += nu.y * nu.x;
                    A[4] += nu.y * nu.y;
                    A[5] += nu.y * nu.z;
                    A[6] += nu.z * nu.x;
                    A[7] += nu.z * nu.y;
                    A[8] += nu.z * nu.z;
                    rhs[0] += d * nu.x;
                    rhs[1] += d * nu.y;
                    rhs[2] += d * nu.z;
                    valid_planes += 1;
                }

                var cand_qef = p_bar;
                if (valid_planes >= 3 and qef_weight > 0.0) {
                    var u_qef = [3]f64{ 0, 0, 0 };
                    const rank = solveQefSvd3x3(&A, &rhs, config.runtime.qef_svd_tol, self.qef_reg, &u_qef);
                    if (rank > 0) {
                        var dv = Vec3d.init(u_qef[0], u_qef[1], u_qef[2]);
                        const dv_len = dv.length();
                        if (dv_len > mean_edge and dv_len > 1e-15) {
                            dv = dv.scale(mean_edge / dv_len);
                        }
                        cand_qef = p_bar.add(dv.scale(qef_weight));
                    }
                }

                const cand_a = self.projectPointOntoZeroSet(cand_qef, p_orig, max_move);
                const star_a = self.evalVertexStar(v, cand_a, tris, cell_span, min_edge_tol);

                var chosen = p_orig;
                var chosen_star = before_star;

                const a_improves = (!star_a.has_needle or before_star.has_needle) and
                    (star_a.folds < chosen_star.folds or
                    (star_a.folds == chosen_star.folds and (star_a.min_dot > chosen_star.min_dot + 0.04 or star_a.min_q > chosen_star.min_q + 0.01)));
                if (a_improves) {
                    chosen = cand_a;
                    chosen_star = star_a;
                }

                // Fallback candidate: pure 1-ring centroid projected onto F = 0
                if (chosen_star.folds > 0) {
                    const cand_b = self.projectPointOntoZeroSet(p_bar, p_orig, max_move);
                    const star_b = self.evalVertexStar(v, cand_b, tris, cell_span, min_edge_tol);
                    const b_improves = (!star_b.has_needle or before_star.has_needle) and
                        (star_b.folds < chosen_star.folds or
                        (star_b.folds == chosen_star.folds and (star_b.min_dot > chosen_star.min_dot + 0.04 or star_b.min_q > chosen_star.min_q + 0.01)));
                    if (b_improves) {
                        chosen = cand_b;
                        chosen_star = star_b;
                    }
                }

                if (chosen.sub(p_orig).normSq() > 1e-16 * cell_span * cell_span) {
                    brep.vertices.items[vi] = chosen;
                    moved_verts[vi] = true;
                    any_moved = true;
                    for (tris) |ti| tri_dirty[ti] = true;
                }
            }

            if (!any_moved) break;
        }

        // Final fold count (re-evaluating only dirty triangles) & best-pass commit
        var final_folds: usize = 0;
        var final_area: f64 = 0.0;
        for (0..tri_count) |t| {
            const p0 = brep.vertices.items[brep.indices.items[t * 3 + 0]];
            const p1 = brep.vertices.items[brep.indices.items[t * 3 + 1]];
            const p2 = brep.vertices.items[brep.indices.items[t * 3 + 2]];
            final_area += 0.5 * p1.sub(p0).cross(p2.sub(p0)).length();
            if (tri_dirty[t]) {
                tri_dirty[t] = false;
                tri_is_fold[t] = self.isBackwardFoldTri(p0, p1, p2, cell_span);
            }
            if (tri_is_fold[t]) final_folds += 1;
        }
        if (final_folds <= best_folds and final_area <= initial_area * 1.03) {
            best_folds = final_folds;
        } else {
            @memcpy(brep.vertices.items, best_verts);
        }
        last_folds_after_repair = best_folds;

        // Refresh analytical normals on any vertices moved by fold repair
        for (0..v_count) |vi| {
            if (!moved_verts[vi]) continue;
            var g: [3]f64 = undefined;
            if (self.evalSurfaceNormalAt(brep.vertices.items[vi], &g)) |nrm| {
                brep.normals.items[vi] = nrm;
            }
        }
    }

    /// Post-DC 2-manifold crease-alignment edge flips and link-condition-guarded short-edge needle collapses:
    /// eliminates off-ridge sawtooth diagonal spurs and degenerate/needle facets while strictly preserving
    /// Euler characteristic, openE == 0, and nonManE == 0.
    fn alignSharpCreasesAndCollapseNeedles(self: *OctreeContext) void {
        const brep = self.brep;
        const alloc = self.alloc;
        const cd = @max(self.cellDiag(), 1e-9);
        const area_eps = 1e-11 * cd * cd;

        const EdgeAdj = struct {
            t0: usize,
            e0: u8,
            t1: usize = std.math.maxInt(usize),
            e1: u8 = 0,
            count: u8 = 1,
        };
        var emap = std.AutoHashMap(u64, EdgeAdj).init(alloc);
        defer emap.deinit();

        for (0..2) |_| {
            // --- Pass 1: Manifold Crease-Alignment, Sawtooth Smoothing & Obtuse-Cap Edge Flips ---
            for (0..3) |_| {
                const tri_count = brep.indices.items.len / 3;
                if (tri_count < 4) break;

                emap.clearRetainingCapacity();
                emap.ensureTotalCapacity(@intCast(@min(tri_count * 2, 400_000))) catch return;
                for (0..tri_count) |t| {
                    const tv = [3]u32{
                        brep.indices.items[t * 3 + 0],
                        brep.indices.items[t * 3 + 1],
                        brep.indices.items[t * 3 + 2],
                    };
                    if (tv[0] == tv[1] or tv[1] == tv[2] or tv[2] == tv[0]) continue;
                    for (0..3) |ei| {
                        const ek = surface_brep.makeEdgeKey(tv[ei], tv[(ei + 1) % 3]);
                        const gop = emap.getOrPut(ek) catch return;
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

                const locked = alloc.alloc(bool, tri_count) catch return;
                defer alloc.free(locked);
                @memset(locked, false);

                var flipped_new_edges = std.AutoHashMap(u64, void).init(alloc);
                defer flipped_new_edges.deinit();

                var flipped_any = false;
                var it = emap.iterator();
                while (it.next()) |entry| {
                    const adj = entry.value_ptr.*;
                    if (adj.count != 2 or locked[adj.t0] or locked[adj.t1]) continue;

                    const tv0 = [3]u32{
                        brep.indices.items[adj.t0 * 3 + 0],
                        brep.indices.items[adj.t0 * 3 + 1],
                        brep.indices.items[adj.t0 * 3 + 2],
                    };
                    const tv1 = [3]u32{
                        brep.indices.items[adj.t1 * 3 + 0],
                        brep.indices.items[adj.t1 * 3 + 1],
                        brep.indices.items[adj.t1 * 3 + 2],
                    };
                    const u = tv0[adj.e0];
                    const v = tv0[(adj.e0 + 1) % 3];
                    const opp0 = tv0[(adj.e0 + 2) % 3];
                    if (tv1[adj.e1] != v or tv1[(adj.e1 + 1) % 3] != u) continue;
                    const opp1 = tv1[(adj.e1 + 2) % 3];
                    if (opp0 == opp1 or opp0 == u or opp0 == v or opp1 == u or opp1 == v) continue;
                    const new_ek = surface_brep.makeEdgeKey(opp0, opp1);
                    if (emap.contains(new_ek) or flipped_new_edges.contains(new_ek)) continue;

                    const pu = brep.vertices.items[u];
                    const pv = brep.vertices.items[v];
                    const pa = brep.vertices.items[opp0];
                    const pb = brep.vertices.items[opp1];

                    const n0 = pv.sub(pu).cross(pa.sub(pu));
                    const n1 = pu.sub(pv).cross(pb.sub(pv));
                    const l0 = n0.length();
                    const l1 = n1.length();
                    if (!(l0 > 1e-14 and l1 > 1e-14)) continue;
                    const cos_uv = n0.dot(n1) / (l0 * l1);

                    // Candidate flipped triangles: t0' = (u, opp1, opp0), t1' = (v, opp0, opp1)
                    const na = pb.sub(pu).cross(pa.sub(pu));
                    const nb = pa.sub(pv).cross(pb.sub(pv));
                    const la = na.length();
                    const lb = nb.length();
                    if (!(la > area_eps and lb > area_eps)) continue;

                    // Ensure consistent orientation matching local surface without folding over
                    const n_sum = n0.scale(1.0 / l0).add(n1.scale(1.0 / l1));
                    const cos_ab = na.dot(nb) / (la * lb);
                    if (cos_uv > -0.25) {
                        if (na.dot(n_sum) <= 0.0 or nb.dot(n_sum) <= 0.0) continue;
                    } else {
                        const m0_ok = na.dot(n0) > 0.0 or na.dot(n1) > 0.0;
                        const m1_ok = nb.dot(n0) > 0.0 or nb.dot(n1) > 0.0;
                        if (!m0_ok or !m1_ok) continue;
                    }

                    const ar_old = @max(surface_brep.triAspectRatio(pu, pv, pa), surface_brep.triAspectRatio(pv, pu, pb));
                    const ar_new = @max(surface_brep.triAspectRatio(pu, pb, pa), surface_brep.triAspectRatio(pv, pa, pb));
                    const q_old = @min(surface_brep.triQuality3D(pu, pv, pa), surface_brep.triQuality3D(pv, pu, pb));
                    const q_new = @min(surface_brep.triQuality3D(pu, pb, pa), surface_brep.triQuality3D(pv, pa, pb));

                    const ru = if (u < self.vert_qef_rank.items.len) self.vert_qef_rank.items[u] else 0;
                    const rv = if (v < self.vert_qef_rank.items.len) self.vert_qef_rank.items[v] else 0;
                    const ra = if (opp0 < self.vert_qef_rank.items.len) self.vert_qef_rank.items[opp0] else 0;
                    const rb = if (opp1 < self.vert_qef_rank.items.len) self.vert_qef_rank.items[opp1] else 0;

                    const mid_uv = pu.add(pv).scale(0.5);
                    const mid_ab = pa.add(pb).scale(0.5);
                    const err_uv = @abs(self.evalBoundedPoint(mid_uv.x, mid_uv.y, mid_uv.z));
                    const err_ab = @abs(self.evalBoundedPoint(mid_ab.x, mid_ab.y, mid_ab.z));

                    const uv_len = pv.sub(pu).length();
                    const max_t0_edge = @max(uv_len, @max(pa.sub(pv).length(), pu.sub(pa).length()));
                    const max_t1_edge = @max(uv_len, @max(pb.sub(pu).length(), pv.sub(pb).length()));
                    const uv_is_longest = uv_len >= 0.94 * @min(max_t0_edge, max_t1_edge);

                    const quality_safe = (ar_new <= @max(ar_old * 1.05, 14.0)) and (q_new >= @min(0.08, q_old * 0.85));
                    const aligns_crease = quality_safe and (ra >= 2 and rb >= 2 and (ru < 2 or rv < 2)) and
                        err_ab <= err_uv + 0.015 * cd;
                    const reduces_sdf_err = quality_safe and (err_uv > 0.02 * cd and err_ab < 0.4 * err_uv);
                    const smooths_sawtooth = quality_safe and (cos_uv > 0.40 and cos_uv < 0.906 and
                        cos_ab > @max(0.89, cos_uv + 0.06) and err_ab <= err_uv + 0.01 * cd);
                    const fixes_obtuse_cap = (ar_old > 14.0 and uv_is_longest and cos_uv > 0.65 and
                        ar_new < ar_old * 0.75 and err_ab <= err_uv + 0.02 * cd);
                    const fixes_sliver = (cos_uv > 0.92 and cos_ab > 0.92 and q_old < 0.12 and q_new > q_old + 0.03);

                    if (aligns_crease or reduces_sdf_err or smooths_sawtooth or fixes_obtuse_cap or fixes_sliver) {
                        brep.indices.items[adj.t0 * 3 + 0] = u;
                        brep.indices.items[adj.t0 * 3 + 1] = opp1;
                        brep.indices.items[adj.t0 * 3 + 2] = opp0;
                        brep.indices.items[adj.t1 * 3 + 0] = v;
                        brep.indices.items[adj.t1 * 3 + 1] = opp0;
                        brep.indices.items[adj.t1 * 3 + 2] = opp1;
                        flipped_new_edges.put(new_ek, {}) catch {};
                        locked[adj.t0] = true;
                        locked[adj.t1] = true;
                        flipped_any = true;
                    }
                }
                if (!flipped_any) break;
            }

            // --- Pass 2: Link-Condition-Guarded Short-Edge Needle Collapse (up to 4 passes) ---
            for (0..4) |_| {
            const v_count = brep.vertices.items.len;
            const tri_count = brep.indices.items.len / 3;
            if (v_count < 4 or tri_count < 8) break;

            const tri_offsets = alloc.alloc(usize, v_count + 1) catch return;
            defer alloc.free(tri_offsets);
            @memset(tri_offsets, 0);
            for (0..tri_count) |t| {
                inline for (0..3) |k| {
                    tri_offsets[brep.indices.items[t * 3 + k] + 1] += 1;
                }
            }
            for (0..v_count) |i| tri_offsets[i + 1] += tri_offsets[i];
            const total_refs = tri_offsets[v_count];
            const tri_adj = alloc.alloc(u32, total_refs) catch return;
            defer alloc.free(tri_adj);
            const tri_cursor = alloc.alloc(usize, v_count) catch return;
            defer alloc.free(tri_cursor);
            @memcpy(tri_cursor, tri_offsets[0..v_count]);
            for (0..tri_count) |t| {
                const ti: u32 = @intCast(t);
                inline for (0..3) |k| {
                    const vi = brep.indices.items[t * 3 + k];
                    tri_adj[tri_cursor[vi]] = ti;
                    tri_cursor[vi] += 1;
                }
            }

            const tri_dead = alloc.alloc(bool, tri_count) catch return;
            defer alloc.free(tri_dead);
            @memset(tri_dead, false);
            const vert_locked = alloc.alloc(bool, v_count) catch return;
            defer alloc.free(vert_locked);
            @memset(vert_locked, false);

            var collapsed_any = false;
            var ring_u: [64]u32 = undefined;
            var ring_v: [64]u32 = undefined;

            for (0..tri_count) |t| {
                if (tri_dead[t]) continue;
                const idx0 = brep.indices.items[t * 3 + 0];
                const idx1 = brep.indices.items[t * 3 + 1];
                const idx2 = brep.indices.items[t * 3 + 2];
                if (idx0 == idx1 or idx1 == idx2 or idx2 == idx0) continue;

                const p0 = brep.vertices.items[idx0];
                const p1 = brep.vertices.items[idx1];
                const p2 = brep.vertices.items[idx2];
                const ar = surface_brep.triAspectRatio(p0, p1, p2);
                if (ar <= 15.0) continue;

                const e_lens = [3]f64{ p1.sub(p0).length(), p2.sub(p1).length(), p0.sub(p2).length() };
                const e_uv = [3][2]u32{ .{ idx0, idx1 }, .{ idx1, idx2 }, .{ idx2, idx0 } };
                var min_e: usize = 0;
                if (e_lens[1] < e_lens[min_e]) min_e = 1;
                if (e_lens[2] < e_lens[min_e]) min_e = 2;
                const l_max = @max(e_lens[0], @max(e_lens[1], e_lens[2]));
                if (e_lens[min_e] > 0.35 * l_max) continue;

                const u = e_uv[min_e][0];
                const v = e_uv[min_e][1];
                if (vert_locked[u] or vert_locked[v]) continue;

                const tris_u = tri_adj[tri_offsets[u]..tri_offsets[u + 1]];
                const tris_v = tri_adj[tri_offsets[v]..tri_offsets[v + 1]];

                var shared_tris: [4]u32 = undefined;
                var shared_cnt: usize = 0;
                var any_dead_in_star = false;
                var nu_len: usize = 0;
                for (tris_u) |tu| {
                    if (tri_dead[tu]) {
                        any_dead_in_star = true;
                        break;
                    }
                    const tv = [3]u32{ brep.indices.items[tu * 3], brep.indices.items[tu * 3 + 1], brep.indices.items[tu * 3 + 2] };
                    var has_v = false;
                    for (tv) |w| {
                        if (w == v) has_v = true;
                        if (w != u and w != v) {
                            var dup = false;
                            for (ring_u[0..nu_len]) |ex| {
                                if (ex == w) {
                                    dup = true;
                                    break;
                                }
                            }
                            if (!dup and nu_len < ring_u.len) {
                                ring_u[nu_len] = w;
                                nu_len += 1;
                            }
                        }
                    }
                    if (has_v) {
                        if (shared_cnt < shared_tris.len) shared_tris[shared_cnt] = tu;
                        shared_cnt += 1;
                    }
                }
                if (any_dead_in_star or shared_cnt != 2 or nu_len < 3) continue;

                var nv_len: usize = 0;
                for (tris_v) |tv_i| {
                    if (tri_dead[tv_i]) {
                        any_dead_in_star = true;
                        break;
                    }
                    const tv = [3]u32{ brep.indices.items[tv_i * 3], brep.indices.items[tv_i * 3 + 1], brep.indices.items[tv_i * 3 + 2] };
                    for (tv) |w| {
                        if (w != u and w != v) {
                            var dup = false;
                            for (ring_v[0..nv_len]) |ex| {
                                if (ex == w) {
                                    dup = true;
                                    break;
                                }
                            }
                            if (!dup and nv_len < ring_v.len) {
                                ring_v[nv_len] = w;
                                nv_len += 1;
                            }
                        }
                    }
                }
                if (any_dead_in_star or nv_len < 3) continue;

                // Link condition: |N(u) \cap N(v)| == 2 guarantees strict 2-manifold collapse
                var link_inter_cnt: usize = 0;
                for (ring_u[0..nu_len]) |wu| {
                    for (ring_v[0..nv_len]) |wv| {
                        if (wu == wv) link_inter_cnt += 1;
                    }
                }
                if (link_inter_cnt != 2) continue;

                const pu = brep.vertices.items[u];
                const pv = brep.vertices.items[v];
                const ru = if (u < self.vert_qef_rank.items.len) self.vert_qef_rank.items[u] else 0;
                const rv = if (v < self.vert_qef_rank.items.len) self.vert_qef_rank.items[v] else 0;

                var keep: u32 = u;
                var drop: u32 = v;
                var p_target = pu;
                if (rv > ru) {
                    keep = v;
                    drop = u;
                    p_target = pv;
                } else if (ru == rv) {
                    const fu = @abs(self.evalBoundedPoint(pu.x, pu.y, pu.z));
                    const fv = @abs(self.evalBoundedPoint(pv.x, pv.y, pv.z));
                    if (fv < fu) {
                        keep = v;
                        drop = u;
                        p_target = pv;
                    }
                }

                // Validate orientation, positive area, and improved aspect ratio across surviving ring
                var star_ok = true;
                for ([2][]const u32{ tris_u, tris_v }) |star_tris| {
                    for (star_tris) |ts| {
                        if (ts == shared_tris[0] or ts == shared_tris[1]) continue;
                        const tv = [3]u32{ brep.indices.items[ts * 3], brep.indices.items[ts * 3 + 1], brep.indices.items[ts * 3 + 2] };
                        const oa = brep.vertices.items[tv[0]];
                        const ob = brep.vertices.items[tv[1]];
                        const oc = brep.vertices.items[tv[2]];
                        const old_n = ob.sub(oa).cross(oc.sub(oa));
                        const old_l = old_n.length();
                        const old_ar = surface_brep.triAspectRatio(oa, ob, oc);

                        const na_p = if (tv[0] == u or tv[0] == v) p_target else oa;
                        const nb_p = if (tv[1] == u or tv[1] == v) p_target else ob;
                        const nc_p = if (tv[2] == u or tv[2] == v) p_target else oc;
                        const new_n = nb_p.sub(na_p).cross(nc_p.sub(na_p));
                        const new_l = new_n.length();
                        if (!(new_l > area_eps)) {
                            star_ok = false;
                            break;
                        }
                        if (old_l > area_eps and (old_n.dot(new_n) / (old_l * new_l)) < 0.25) {
                            star_ok = false;
                            break;
                        }
                        const new_ar = surface_brep.triAspectRatio(na_p, nb_p, nc_p);
                        if (new_ar > @max(old_ar * 1.15, 16.0)) {
                            star_ok = false;
                            break;
                        }
                    }
                    if (!star_ok) break;
                }
                if (!star_ok) continue;

                brep.vertices.items[keep] = p_target;
                tri_dead[shared_tris[0]] = true;
                tri_dead[shared_tris[1]] = true;
                for (tris_v) |ts| {
                    if (tri_dead[ts]) continue;
                    inline for (0..3) |k| {
                        if (brep.indices.items[ts * 3 + k] == drop) brep.indices.items[ts * 3 + k] = keep;
                    }
                }
                for (tris_u) |ts| {
                    if (tri_dead[ts]) continue;
                    inline for (0..3) |k| {
                        if (brep.indices.items[ts * 3 + k] == drop) brep.indices.items[ts * 3 + k] = keep;
                    }
                }

                vert_locked[u] = true;
                vert_locked[v] = true;
                for (ring_u[0..nu_len]) |w| vert_locked[w] = true;
                for (ring_v[0..nv_len]) |w| vert_locked[w] = true;
                collapsed_any = true;
            }

            if (!collapsed_any) break;

            var write_t: usize = 0;
            const has_tids = brep.triangle_to_topo_id.items.len == tri_count;
            for (0..tri_count) |t| {
                if (tri_dead[t]) continue;
                brep.indices.items[write_t * 3 + 0] = brep.indices.items[t * 3 + 0];
                brep.indices.items[write_t * 3 + 1] = brep.indices.items[t * 3 + 1];
                brep.indices.items[write_t * 3 + 2] = brep.indices.items[t * 3 + 2];
                if (has_tids) {
                    brep.triangle_to_topo_id.items[write_t] = brep.triangle_to_topo_id.items[t];
                }
                write_t += 1;
            }
                brep.indices.items.len = write_t * 3;
                if (has_tids) brep.triangle_to_topo_id.items.len = write_t;
            }
        }
    }
};

fn cleanManifoldNeedlesAndSlivers(
    alloc: std.mem.Allocator,
    brep: *BRepSolid,
    cd: f64,
    pinned_verts: ?[]const bool,
) void {
    const area_eps = 1e-11 * @max(cd * cd, 1e-12);
    const has_tids = brep.triangle_to_topo_id.items.len == brep.indices.items.len / 3;
    const has_curv = brep.triangle_curvatures.items.len == brep.indices.items.len / 3;

    const EdgeAdj = struct {
        t0: usize,
        e0: u8,
        t1: usize = std.math.maxInt(usize),
        e1: u8 = 0,
        count: u8 = 1,
    };
    var emap = std.AutoHashMap(u64, EdgeAdj).init(alloc);
    defer emap.deinit();

    for (0..3) |_| {
        // --- Pass A: Manifold Sliver & Sawtooth Edge Flips (up to 4 inner passes) ---
        for (0..4) |_| {
            const tri_count = brep.indices.items.len / 3;
            if (tri_count < 4) break;

            emap.clearRetainingCapacity();
            emap.ensureTotalCapacity(@intCast(@min(tri_count * 2, 400_000))) catch return;
            for (0..tri_count) |t| {
                const tv = [3]u32{
                    brep.indices.items[t * 3 + 0],
                    brep.indices.items[t * 3 + 1],
                    brep.indices.items[t * 3 + 2],
                };
                if (tv[0] == tv[1] or tv[1] == tv[2] or tv[2] == tv[0]) continue;
                inline for (0..3) |ei| {
                    const ek = surface_brep.makeEdgeKey(tv[ei], tv[(ei + 1) % 3]);
                    const gop = emap.getOrPut(ek) catch return;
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

            const locked = alloc.alloc(bool, tri_count) catch return;
            defer alloc.free(locked);
            @memset(locked, false);

            var flipped_new_edges = std.AutoHashMap(u64, void).init(alloc);
            defer flipped_new_edges.deinit();

            var flipped_any = false;
            var it = emap.iterator();
            while (it.next()) |entry| {
                const adj = entry.value_ptr.*;
                if (adj.count != 2 or locked[adj.t0] or locked[adj.t1]) continue;

                const tv0 = [3]u32{
                    brep.indices.items[adj.t0 * 3 + 0],
                    brep.indices.items[adj.t0 * 3 + 1],
                    brep.indices.items[adj.t0 * 3 + 2],
                };
                const tv1 = [3]u32{
                    brep.indices.items[adj.t1 * 3 + 0],
                    brep.indices.items[adj.t1 * 3 + 1],
                    brep.indices.items[adj.t1 * 3 + 2],
                };
                const u = tv0[adj.e0];
                const v = tv0[(adj.e0 + 1) % 3];
                const opp0 = tv0[(adj.e0 + 2) % 3];
                if (tv1[adj.e1] != v or tv1[(adj.e1 + 1) % 3] != u) continue;
                const opp1 = tv1[(adj.e1 + 2) % 3];
                if (opp0 == opp1 or opp0 == u or opp0 == v or opp1 == u or opp1 == v) continue;
                if (has_tids and !std.meta.eql(brep.triangle_to_topo_id.items[adj.t0], brep.triangle_to_topo_id.items[adj.t1])) continue;
                const new_ek = surface_brep.makeEdgeKey(opp0, opp1);
                if (emap.contains(new_ek) or flipped_new_edges.contains(new_ek)) continue;

                const pu = brep.vertices.items[u];
                const pv = brep.vertices.items[v];
                const pa = brep.vertices.items[opp0];
                const pb = brep.vertices.items[opp1];

                const n0 = pv.sub(pu).cross(pa.sub(pu));
                const n1 = pu.sub(pv).cross(pb.sub(pv));
                const l0 = n0.length();
                const l1 = n1.length();
                if (!(l0 > 1e-14 and l1 > 1e-14)) continue;
                const cos_uv = n0.dot(n1) / (l0 * l1);
                const ref_n = if (l0 >= l1) n0 else n1;
                const ref_l = @max(l0, l1);

                const ar_old = @max(surface_brep.triAspectRatio(pu, pv, pa), surface_brep.triAspectRatio(pv, pu, pb));
                const ar_new = @max(surface_brep.triAspectRatio(pu, pb, pa), surface_brep.triAspectRatio(pv, pa, pb));

                const uv_len = pv.sub(pu).length();
                const max_t0_edge = @max(uv_len, @max(pa.sub(pv).length(), pu.sub(pa).length()));
                const max_t1_edge = @max(uv_len, @max(pb.sub(pu).length(), pv.sub(pb).length()));
                const uv_is_longest = uv_len >= 0.90 * @min(max_t0_edge, max_t1_edge);
                if (cos_uv < 0.40 and !(ar_old > 30.0 and uv_is_longest)) continue;

                // Candidate flipped triangles: t0' = (u, opp1, opp0), t1' = (v, opp0, opp1)
                const na = pb.sub(pu).cross(pa.sub(pu));
                const nb = pa.sub(pv).cross(pb.sub(pv));
                const la = na.length();
                const lb = nb.length();
                if (!(la > area_eps and lb > area_eps)) continue;

                const n_sum = n0.scale(1.0 / l0).add(n1.scale(1.0 / l1));
                if (na.dot(n_sum) <= 0.25 * la * n_sum.length() or nb.dot(n_sum) <= 0.25 * lb * n_sum.length()) continue;
                if (na.dot(ref_n) <= 0.25 * la * ref_l or nb.dot(ref_n) <= 0.25 * lb * ref_l) continue;
                const cos_ab = na.dot(nb) / (la * lb);

                const fixes_needle = (ar_old > 12.0 and uv_is_longest and cos_uv > 0.55 and cos_ab > 0.55 and ar_new < ar_old * 0.72);
                const fixes_sawtooth = (cos_uv < 0.906 and cos_ab > @max(0.90, cos_uv + 0.08) and ar_new <= @max(ar_old * 1.05, 14.0));
                const fixes_extreme_cap = (ar_old > 30.0 and uv_is_longest and cos_ab > 0.80 and ar_new < ar_old * 0.55 and ar_new < 30.0);

                if (fixes_needle or fixes_sawtooth or fixes_extreme_cap) {
                    brep.indices.items[adj.t0 * 3 + 0] = u;
                    brep.indices.items[adj.t0 * 3 + 1] = opp1;
                    brep.indices.items[adj.t0 * 3 + 2] = opp0;
                    brep.indices.items[adj.t1 * 3 + 0] = v;
                    brep.indices.items[adj.t1 * 3 + 1] = opp0;
                    brep.indices.items[adj.t1 * 3 + 2] = opp1;
                    flipped_new_edges.put(new_ek, {}) catch {};
                    locked[adj.t0] = true;
                    locked[adj.t1] = true;
                    flipped_any = true;
                }
            }
            if (!flipped_any) break;
        }

        // --- Pass B: Link-Condition-Guarded Short-Edge Needle Collapse (up to 6 inner passes) ---
        for (0..6) |_| {
            const v_count = brep.vertices.items.len;
            const tri_count = brep.indices.items.len / 3;
            if (v_count < 4 or tri_count < 8) break;

            const tri_offsets = alloc.alloc(usize, v_count + 1) catch return;
            defer alloc.free(tri_offsets);
            @memset(tri_offsets, 0);
            for (0..tri_count) |t| {
                inline for (0..3) |k| {
                    tri_offsets[brep.indices.items[t * 3 + k] + 1] += 1;
                }
            }
            for (0..v_count) |i| tri_offsets[i + 1] += tri_offsets[i];
            const total_refs = tri_offsets[v_count];
            const tri_adj = alloc.alloc(u32, total_refs) catch return;
            defer alloc.free(tri_adj);
            const tri_cursor = alloc.alloc(usize, v_count) catch return;
            defer alloc.free(tri_cursor);
            @memcpy(tri_cursor, tri_offsets[0..v_count]);
            for (0..tri_count) |t| {
                const ti: u32 = @intCast(t);
                inline for (0..3) |k| {
                    const vi = brep.indices.items[t * 3 + k];
                    tri_adj[tri_cursor[vi]] = ti;
                    tri_cursor[vi] += 1;
                }
            }

            const tri_dead = alloc.alloc(bool, tri_count) catch return;
            defer alloc.free(tri_dead);
            @memset(tri_dead, false);
            const vert_locked = alloc.alloc(bool, v_count) catch return;
            defer alloc.free(vert_locked);
            @memset(vert_locked, false);

            var collapsed_any = false;
            var ring_u: [64]u32 = undefined;
            var ring_v: [64]u32 = undefined;

            for (0..tri_count) |t| {
                if (tri_dead[t]) continue;
                const idx0 = brep.indices.items[t * 3 + 0];
                const idx1 = brep.indices.items[t * 3 + 1];
                const idx2 = brep.indices.items[t * 3 + 2];
                if (idx0 == idx1 or idx1 == idx2 or idx2 == idx0) continue;

                const p0 = brep.vertices.items[idx0];
                const p1 = brep.vertices.items[idx1];
                const p2 = brep.vertices.items[idx2];
                const e_lens = [3]f64{ p1.sub(p0).length(), p2.sub(p1).length(), p0.sub(p2).length() };
                const e_uv = [3][2]u32{ .{ idx0, idx1 }, .{ idx1, idx2 }, .{ idx2, idx0 } };
                var min_e: usize = 0;
                if (e_lens[1] < e_lens[min_e]) min_e = 1;
                if (e_lens[2] < e_lens[min_e]) min_e = 2;
                const e_min = e_lens[min_e];
                const l_max = @max(e_lens[0], @max(e_lens[1], e_lens[2]));
                const ar = surface_brep.triAspectRatio(p0, p1, p2);
                if (ar <= 15.0 and e_min >= 0.03 * cd) continue;
                const ratio_lim_b: f64 = if (ar > 25.0) 0.46 else 0.42;
                if (e_min > ratio_lim_b * l_max) continue;

                const u = e_uv[min_e][0];
                const v = e_uv[min_e][1];
                if (vert_locked[u] or vert_locked[v]) continue;

                const tris_u = tri_adj[tri_offsets[u]..tri_offsets[u + 1]];
                const tris_v = tri_adj[tri_offsets[v]..tri_offsets[v + 1]];

                var shared_tris: [4]u32 = undefined;
                var shared_opp: [4]u32 = undefined;
                var shared_cnt: usize = 0;
                var dir_fwd = false;
                var dir_rev = false;
                var any_dead_in_star = false;
                var nu_len: usize = 0;
                for (tris_u) |tu| {
                    if (tri_dead[tu]) {
                        any_dead_in_star = true;
                        break;
                    }
                    const tv = [3]u32{ brep.indices.items[tu * 3], brep.indices.items[tu * 3 + 1], brep.indices.items[tu * 3 + 2] };
                    inline for (0..3) |ek| {
                        const ea = tv[ek];
                        const eb = tv[(ek + 1) % 3];
                        if ((ea == u and eb == v) or (ea == v and eb == u)) {
                            if (ea == u and eb == v) dir_fwd = true;
                            if (ea == v and eb == u) dir_rev = true;
                            if (shared_cnt < shared_tris.len) {
                                shared_tris[shared_cnt] = tu;
                                shared_opp[shared_cnt] = tv[(ek + 2) % 3];
                            }
                            shared_cnt += 1;
                        }
                    }
                    for (tv) |w| {
                        if (w != u and w != v) {
                            var dup = false;
                            for (ring_u[0..nu_len]) |ex| {
                                if (ex == w) {
                                    dup = true;
                                    break;
                                }
                            }
                            if (!dup and nu_len < ring_u.len) {
                                ring_u[nu_len] = w;
                                nu_len += 1;
                            }
                        }
                    }
                }
                if (any_dead_in_star or shared_cnt != 2 or !dir_fwd or !dir_rev or shared_opp[0] == shared_opp[1]) continue;

                var nv_len: usize = 0;
                for (tris_v) |tv_i| {
                    if (tri_dead[tv_i]) {
                        any_dead_in_star = true;
                        break;
                    }
                    const tv = [3]u32{ brep.indices.items[tv_i * 3], brep.indices.items[tv_i * 3 + 1], brep.indices.items[tv_i * 3 + 2] };
                    for (tv) |w| {
                        if (w != u and w != v) {
                            var dup = false;
                            for (ring_v[0..nv_len]) |ex| {
                                if (ex == w) {
                                    dup = true;
                                    break;
                                }
                            }
                            if (!dup and nv_len < ring_v.len) {
                                ring_v[nv_len] = w;
                                nv_len += 1;
                            }
                        }
                    }
                }
                if (any_dead_in_star or (nu_len < 3 and nv_len < 3)) continue;

                var link_inter_cnt: usize = 0;
                for (ring_u[0..nu_len]) |wu| {
                    for (ring_v[0..nv_len]) |wv| {
                        if (wu == wv) link_inter_cnt += 1;
                    }
                }
                if (link_inter_cnt != 2) continue;

                // 1-simplex Link condition: Lk_1(u) \intersect Lk_1(v) == \emptyset (reject iff BOTH {u,opp0,opp1} and {v,opp0,opp1} exist)
                var has_u_opp = false;
                for (tris_u) |tu| {
                    const tv = [3]u32{ brep.indices.items[tu * 3], brep.indices.items[tu * 3 + 1], brep.indices.items[tu * 3 + 2] };
                    const has0 = tv[0] == shared_opp[0] or tv[1] == shared_opp[0] or tv[2] == shared_opp[0];
                    const has1 = tv[0] == shared_opp[1] or tv[1] == shared_opp[1] or tv[2] == shared_opp[1];
                    if (has0 and has1) {
                        has_u_opp = true;
                        break;
                    }
                }
                var has_v_opp = false;
                if (has_u_opp) {
                    for (tris_v) |tv_i| {
                        const tv = [3]u32{ brep.indices.items[tv_i * 3], brep.indices.items[tv_i * 3 + 1], brep.indices.items[tv_i * 3 + 2] };
                        const has0 = tv[0] == shared_opp[0] or tv[1] == shared_opp[0] or tv[2] == shared_opp[0];
                        const has1 = tv[0] == shared_opp[1] or tv[1] == shared_opp[1] or tv[2] == shared_opp[1];
                        if (has0 and has1) {
                            has_v_opp = true;
                            break;
                        }
                    }
                }
                if (has_u_opp and has_v_opp) continue;

                const computeFeatureRank = struct {
                    fn r(
                        b: *const BRepSolid,
                        inc: []const u32,
                        ht: bool,
                        pin: ?[]const bool,
                        vi: u32,
                    ) u8 {
                        if (pin) |pv_arr| {
                            if (vi < pv_arr.len and pv_arr[vi]) return 4;
                        }
                        var ref_n = Vec3d.zero();
                        var has_n = false;
                        var ref_tid: ?surface_brep.TopoId = null;
                        var multi_tid = false;
                        var min_dot: f64 = 1.0;
                        for (inc) |ti| {
                            const tv = [3]u32{ b.indices.items[ti * 3], b.indices.items[ti * 3 + 1], b.indices.items[ti * 3 + 2] };
                            const fnrm = b.vertices.items[tv[1]].sub(b.vertices.items[tv[0]]).cross(b.vertices.items[tv[2]].sub(b.vertices.items[tv[0]]));
                            const fl = fnrm.length();
                            if (fl > 1e-14) {
                                const un = fnrm.scale(1.0 / fl);
                                if (!has_n) {
                                    ref_n = un;
                                    has_n = true;
                                } else {
                                    const d = ref_n.dot(un);
                                    if (d < min_dot) min_dot = d;
                                }
                            }
                            if (ht) {
                                const tid = b.triangle_to_topo_id.items[ti];
                                if (ref_tid == null) {
                                    ref_tid = tid;
                                } else if (!std.meta.eql(ref_tid.?, tid)) {
                                    multi_tid = true;
                                }
                            }
                        }
                        if (multi_tid) return 3;
                        if (min_dot < 0.85) return 2;
                        return 1;
                    }
                }.r;

                const rank_u = computeFeatureRank(brep, tris_u, has_tids, pinned_verts, u);
                const rank_v = computeFeatureRank(brep, tris_v, has_tids, pinned_verts, v);
                if (rank_u >= 4 and rank_v >= 4) continue;

                const canCollapse = struct {
                    fn check(
                        b: *const BRepSolid,
                        keep_v: u32,
                        drop_v: u32,
                        drop_tris: []const u32,
                        skip0: u32,
                        skip1: u32,
                        pin: ?[]const bool,
                        k_rank: u8,
                        d_rank: u8,
                        a_eps: f64,
                        cell_d: f64,
                        edge_min: f64,
                        needle_ar: f64,
                    ) bool {
                        if (pin) |pv_arr| {
                            if (drop_v < pv_arr.len and pv_arr[drop_v]) return false;
                        }
                        if (d_rank > k_rank) return false;
                        const p_keep = b.vertices.items[keep_v];
                        const max_dev = if (edge_min < 0.05 * cell_d) 0.025 * cell_d else 0.008 * cell_d;
                        for (drop_tris) |ts| {
                            if (ts == skip0 or ts == skip1) continue;
                            const tv = [3]u32{ b.indices.items[ts * 3], b.indices.items[ts * 3 + 1], b.indices.items[ts * 3 + 2] };
                            const oa = b.vertices.items[tv[0]];
                            const ob = b.vertices.items[tv[1]];
                            const oc = b.vertices.items[tv[2]];
                            const old_n = ob.sub(oa).cross(oc.sub(oa));
                            const old_l = old_n.length();
                            const old_ar = surface_brep.triAspectRatio(oa, ob, oc);

                            const na_p = if (tv[0] == drop_v) p_keep else oa;
                            const nb_p = if (tv[1] == drop_v) p_keep else ob;
                            const nc_p = if (tv[2] == drop_v) p_keep else oc;
                            const new_n = nb_p.sub(na_p).cross(nc_p.sub(na_p));
                            const new_l = new_n.length();
                            if (!(new_l > a_eps)) return false;
                            if (old_l > a_eps) {
                                const dot_min: f64 = if (edge_min < 0.015 * cell_d and old_ar > 30.0) 0.10 else 0.45;
                                if ((old_n.dot(new_n) / (old_l * new_l)) < dot_min) return false;
                                if (@abs(p_keep.sub(oa).dot(old_n)) > max_dev * old_l) return false;
                            }
                            const new_ar = surface_brep.triAspectRatio(na_p, nb_p, nc_p);
                            if (new_ar > @max(old_ar * 1.02, 18.0) and !(new_ar < 0.5 * needle_ar)) return false;
                        }
                        return true;
                    }
                }.check;

                var keep: u32 = u;
                var drop: u32 = v;
                var ok = canCollapse(brep, u, v, tris_v, shared_tris[0], shared_tris[1], pinned_verts, rank_u, rank_v, area_eps, cd, e_min, ar);
                if (!ok) {
                    ok = canCollapse(brep, v, u, tris_u, shared_tris[0], shared_tris[1], pinned_verts, rank_v, rank_u, area_eps, cd, e_min, ar);
                    if (ok) {
                        keep = v;
                        drop = u;
                    }
                }
                if (!ok) continue;

                tri_dead[shared_tris[0]] = true;
                tri_dead[shared_tris[1]] = true;
                const remapped_star = if (drop == v) tris_v else tris_u;
                for (remapped_star) |ts| {
                    if (tri_dead[ts]) continue;
                    inline for (0..3) |k| {
                        if (brep.indices.items[ts * 3 + k] == drop) brep.indices.items[ts * 3 + k] = keep;
                    }
                }

                vert_locked[u] = true;
                vert_locked[v] = true;
                for (ring_u[0..nu_len]) |w| vert_locked[w] = true;
                for (ring_v[0..nv_len]) |w| vert_locked[w] = true;
                collapsed_any = true;
            }

            if (!collapsed_any) break;

            var write_t: usize = 0;
            for (0..tri_count) |t| {
                if (tri_dead[t]) continue;
                brep.indices.items[write_t * 3 + 0] = brep.indices.items[t * 3 + 0];
                brep.indices.items[write_t * 3 + 1] = brep.indices.items[t * 3 + 1];
                brep.indices.items[write_t * 3 + 2] = brep.indices.items[t * 3 + 2];
                if (has_tids) {
                    brep.triangle_to_topo_id.items[write_t] = brep.triangle_to_topo_id.items[t];
                }
                if (has_curv) {
                    brep.triangle_curvatures.items[write_t] = brep.triangle_curvatures.items[t];
                }
                write_t += 1;
            }
            brep.indices.items.len = write_t * 3;
            if (has_tids) brep.triangle_to_topo_id.items.len = write_t;
            if (has_curv) brep.triangle_curvatures.items.len = write_t;
        }
    }
}

fn compactUnusedVertices(alloc: std.mem.Allocator, brep: *BRepSolid) void {
    const n_v = brep.vertices.items.len;
    if (n_v == 0 or brep.indices.items.len == 0) return;
    const remap = alloc.alloc(u32, n_v) catch return;
    defer alloc.free(remap);
    @memset(remap, std.math.maxInt(u32));
    for (brep.indices.items) |vi| {
        if (vi < n_v) remap[vi] = 0;
    }
    var write_v: u32 = 0;
    const has_nrm = brep.normals.items.len == n_v;
    for (0..n_v) |vi| {
        if (remap[vi] == 0) {
            remap[vi] = write_v;
            brep.vertices.items[write_v] = brep.vertices.items[vi];
            if (has_nrm) brep.normals.items[write_v] = brep.normals.items[vi];
            write_v += 1;
        }
    }
    if (write_v == n_v) return;
    brep.vertices.items.len = write_v;
    if (has_nrm) brep.normals.items.len = write_v;
    for (brep.indices.items) |*idx| {
        if (idx.* < n_v) idx.* = remap[idx.*];
    }
}

fn domainBoxSdfVec(b_min: Vec3d, b_max: Vec3d, p: Vec3d) f64 {
    const dx_lo = b_min.x - p.x;
    const dx_hi = p.x - b_max.x;
    const dy_lo = b_min.y - p.y;
    const dy_hi = p.y - b_max.y;
    const dz_lo = b_min.z - p.z;
    const dz_hi = p.z - b_max.z;
    return @max(@max(dx_lo, dx_hi), @max(@max(dy_lo, dy_hi), @max(dz_lo, dz_hi)));
}

const ValGrad = struct { val: f64, grad: Vec3d };

fn domainBoxGradVec(b_min: Vec3d, b_max: Vec3d, p: Vec3d) ValGrad {
    const dx_lo = b_min.x - p.x;
    const dx_hi = p.x - b_max.x;
    const dy_lo = b_min.y - p.y;
    const dy_hi = p.y - b_max.y;
    const dz_lo = b_min.z - p.z;
    const dz_hi = p.z - b_max.z;
    var best = dx_lo;
    var nrm = Vec3d.init(-1.0, 0.0, 0.0);
    if (dx_hi > best) {
        best = dx_hi;
        nrm = Vec3d.init(1.0, 0.0, 0.0);
    }
    if (dy_lo > best) {
        best = dy_lo;
        nrm = Vec3d.init(0.0, -1.0, 0.0);
    }
    if (dy_hi > best) {
        best = dy_hi;
        nrm = Vec3d.init(0.0, 1.0, 0.0);
    }
    if (dz_lo > best) {
        best = dz_lo;
        nrm = Vec3d.init(0.0, 0.0, -1.0);
    }
    if (dz_hi > best) {
        best = dz_hi;
        nrm = Vec3d.init(0.0, 0.0, 1.0);
    }
    return .{ .val = best, .grad = nrm };
}

fn evalClipEff(clip_opt: ?*const autodiff.Expression, b_min: Vec3d, b_max: Vec3d, p: Vec3d) f64 {
    const d_dom = domainBoxSdfVec(b_min, b_max, p);
    if (clip_opt) |ce| {
        const cv = ce.evalScalar(&[3]f64{ p.x, p.y, p.z });
        return @max(d_dom, cv);
    }
    return d_dom;
}

fn evalClipEffGrad(clip_opt: ?*const autodiff.Expression, b_min: Vec3d, b_max: Vec3d, p: Vec3d, fd_eps: f64) ValGrad {
    const dom = domainBoxGradVec(b_min, b_max, p);
    if (clip_opt) |ce| {
        var cg: [3]f64 = undefined;
        const cv = ce.evalGrad3(p.x, p.y, p.z, &cg);
        if (dom.val >= cv) return dom;
        var g = Vec3d.init(cg[0], cg[1], cg[2]);
        if (g.length() < 1e-12 or !std.math.isFinite(g.x) or !std.math.isFinite(g.y) or !std.math.isFinite(g.z)) {
            const h = @max(1e-9, fd_eps);
            const inv2h = 0.5 / h;
            const gx = (evalClipEff(clip_opt, b_min, b_max, Vec3d.init(p.x + h, p.y, p.z)) -
                evalClipEff(clip_opt, b_min, b_max, Vec3d.init(p.x - h, p.y, p.z))) * inv2h;
            const gy = (evalClipEff(clip_opt, b_min, b_max, Vec3d.init(p.x, p.y + h, p.z)) -
                evalClipEff(clip_opt, b_min, b_max, Vec3d.init(p.x, p.y - h, p.z))) * inv2h;
            const gz = (evalClipEff(clip_opt, b_min, b_max, Vec3d.init(p.x, p.y, p.z + h)) -
                evalClipEff(clip_opt, b_min, b_max, Vec3d.init(p.x, p.y, p.z - h))) * inv2h;
            g = Vec3d.init(gx, gy, gz);
        }
        return .{ .val = cv, .grad = g };
    }
    return dom;
}

fn evalHalfThickAndGrad(
    h_expr: *const autodiff.Expression,
    eps_expr_opt: ?*const autodiff.Expression,
    p: Vec3d,
) struct { h_eff: f64, grad: Vec3d } {
    var gh = [3]f64{ 0.0, 0.0, 0.0 };
    const h_val = if (h_expr.instructions.len == 1 and h_expr.instructions[0] == .Const)
        h_expr.instructions[0].Const
    else
        h_expr.evalGrad3(p.x, p.y, p.z, &gh);

    var eps_val: f64 = 0.0;
    var ge = [3]f64{ 0.0, 0.0, 0.0 };
    if (eps_expr_opt) |ee| {
        if (ee.instructions.len == 1 and ee.instructions[0] == .Const) {
            eps_val = ee.instructions[0].Const;
        } else {
            eps_val = ee.evalGrad3(p.x, p.y, p.z, &ge);
        }
    }
    const h_sq = h_val * h_val - eps_val * eps_val;
    if (!(h_sq > 0.0) or !std.math.isFinite(h_sq)) {
        return .{ .h_eff = 0.0, .grad = Vec3d.zero() };
    }
    const h_eff = @sqrt(h_sq);
    if (gh[0] == 0.0 and gh[1] == 0.0 and gh[2] == 0.0 and ge[0] == 0.0 and ge[1] == 0.0 and ge[2] == 0.0) {
        return .{ .h_eff = h_eff, .grad = Vec3d.zero() };
    }
    const inv_he = 1.0 / @max(1e-18, h_eff);
    return .{
        .h_eff = h_eff,
        .grad = Vec3d.init(
            (h_val * gh[0] - eps_val * ge[0]) * inv_he,
            (h_val * gh[1] - eps_val * ge[1]) * inv_he,
            (h_val * gh[2] - eps_val * ge[2]) * inv_he,
        ),
    };
}

const Offset1D = struct {
    fn pushSheet(
        p: Vec3d,
        n_dir: Vec3d,
        delta0: f64,
        sign: f64,
        g_e: *const autodiff.Expression,
        h_e: *const autodiff.Expression,
        eps_e_opt: ?*const autodiff.Expression,
    ) Vec3d {
        const dir = n_dir.scale(sign);
        if (!(delta0 > 0.0) or !std.math.isFinite(delta0)) return p;
        var s = delta0;
        const s_lo = 0.1 * delta0;
        const s_hi = 3.0 * delta0;
        for (0..2) |_| {
            const q = p.add(dir.scale(s));
            var gg: [3]f64 = undefined;
            const gv = g_e.evalGrad3(q.x, q.y, q.z, &gg);
            const ht = evalHalfThickAndGrad(h_e, eps_e_opt, q);
            const f_res = gv - sign * ht.h_eff;
            if (@abs(f_res) <= 1e-4 * @max(ht.h_eff, 1e-9)) break;
            const grad_f = Vec3d.init(gg[0], gg[1], gg[2]).sub(ht.grad.scale(sign));
            const df_ds = grad_f.dot(dir);
            if (@abs(df_ds) < 1e-12) break;
            s = std.math.clamp(s - f_res / df_ds, s_lo, s_hi);
        }
        return p.add(dir.scale(s));
    }
};

const PrismClipContext = struct {
    brep: *BRepSolid,
    remap: []u32,
    is_sbnd: ?*std.ArrayList(bool) = null,
    cuts: *std.AutoHashMap(u64, u32),
    rim_cuts: ?*std.AutoHashMap(u64, u32) = null,
    p_pos: []const Vec3d,
    p_nrm: []const Vec3d,
    bv: []const f64,
    g_e: *const autodiff.Expression,
    h_e: *const autodiff.Expression,
    eps_opt: ?*const autodiff.Expression,
    c_opt: ?*const autodiff.Expression,
    d_min: Vec3d,
    d_max: Vec3d,
    cd: f64,
    alloc: std.mem.Allocator,

    fn mapInside(self: *PrismClipContext, pk: u32) !u32 {
        if (self.remap[pk] != std.math.maxInt(u32)) return self.remap[pk];
        const idx: u32 = @intCast(self.brep.vertices.items.len);
        try self.brep.vertices.append(self.alloc, self.p_pos[pk]);
        try self.brep.normals.append(self.alloc, self.p_nrm[pk]);
        if (self.is_sbnd) |sb| try sb.append(self.alloc, false);
        self.remap[pk] = idx;
        return idx;
    }

    fn cutEdge(self: *PrismClipContext, va: u32, vb: u32, for_rim: bool) !u32 {
        const lo = @min(va, vb);
        const hi = @max(va, vb);
        const key = (@as(u64, lo) << 32) | @as(u64, hi);

        if (for_rim) {
            if (self.rim_cuts) |rc| {
                if (rc.get(key)) |ex| return ex;
            }
        } else {
            if (self.cuts.get(key)) |ex| return ex;
        }

        const same_sheet = ((va & 1) == (vb & 1));
        var p: Vec3d = undefined;
        var have_p = false;
        if (for_rim) {
            if (self.cuts.get(key)) |sheet_idx| {
                p = self.brep.vertices.items[sheet_idx];
                have_p = true;
            }
        }

        const a_in = (self.bv[va] <= 0.0);
        const pin = if (a_in) self.p_pos[va] else self.p_pos[vb];
        const pout = if (a_in) self.p_pos[vb] else self.p_pos[va];
        const edge_len = @max(1e-12 * self.cd, pout.sub(pin).length());

        if (!have_p) {
            var t0: f64 = 0.0;
            var t1: f64 = 1.0;
            for (0..16) |_| {
                const tm = 0.5 * (t0 + t1);
                const pm = pin.add(pout.sub(pin).scale(tm));
                if (evalClipEff(self.c_opt, self.d_min, self.d_max, pm) <= 0.0) {
                    t0 = tm;
                } else {
                    t1 = tm;
                }
            }
            p = pin.add(pout.sub(pin).scale(0.5 * (t0 + t1)));
            const p_bisect = p;

            if (same_sheet) {
                const sign: f64 = if ((va & 1) == 0) 1.0 else -1.0;
                const max_step = 0.35 * edge_len;
                for (0..4) |_| {
                    var gg: [3]f64 = undefined;
                    const gv = self.g_e.evalGrad3(p.x, p.y, p.z, &gg);
                    const ht = evalHalfThickAndGrad(self.h_e, self.eps_opt, p);
                    const f1 = gv - sign * ht.h_eff;
                    const g1 = Vec3d.init(gg[0], gg[1], gg[2]).sub(ht.grad.scale(sign));

                    const bg = evalClipEffGrad(self.c_opt, self.d_min, self.d_max, p, 1e-5 * self.cd);
                    const g2 = bg.grad;
                    const m11 = g1.normSq();
                    const m12 = g1.dot(g2);
                    const m22 = g2.normSq();
                    const det = m11 * m22 - m12 * m12;
                    if (!(m11 > 1e-24) or !(m22 > 1e-24) or !(det > 1e-16 * m11 * m22)) break;

                    const a1 = (m22 * (-f1) - m12 * (-bg.val)) / det;
                    const a2 = (-m12 * (-f1) + m11 * (-bg.val)) / det;
                    var dp = g1.scale(a1).add(g2.scale(a2));
                    const dp_len = dp.length();
                    if (!std.math.isFinite(dp_len)) break;
                    if (dp_len > max_step) dp = dp.scale(max_step / dp_len);
                    const cand_p = p.add(dp);
                    if (cand_p.sub(p_bisect).length() > 0.75 * self.cd) break;
                    p = cand_p;
                }
            }
            for (0..3) |_| {
                const bg = evalClipEffGrad(self.c_opt, self.d_min, self.d_max, p, 1e-5 * self.cd);
                if (@abs(bg.val) <= 1e-7 * @min(self.cd, edge_len)) break;
                const g2 = bg.grad.normSq();
                if (!(g2 > 1e-24)) break;
                var push = bg.grad.scale(-bg.val / g2);
                if (push.length() > 0.75 * self.cd) push = push.scale((0.75 * self.cd) / push.length());
                const cand_p = p.add(push);
                if (cand_p.sub(p_bisect).length() > 0.75 * self.cd) break;
                p = cand_p;
            }
        }

        var nrm = self.p_nrm[va].add(self.p_nrm[vb]);
        if (!for_rim and same_sheet) {
            const sign: f64 = if ((va & 1) == 0) 1.0 else -1.0;
            var gf: [3]f64 = undefined;
            _ = self.g_e.evalGrad3(p.x, p.y, p.z, &gf);
            const gfv = Vec3d.init(gf[0], gf[1], gf[2]).scale(sign);
            if (gfv.normSq() > 1e-24) nrm = gfv;
        } else {
            const bg = evalClipEffGrad(self.c_opt, self.d_min, self.d_max, p, 1e-5 * self.cd);
            if (bg.grad.normSq() > 1e-24) nrm = bg.grad;
        }

        if (nrm.normSq() > 1e-24) {
            nrm = nrm.normalize();
        } else {
            nrm = Vec3d.init(0.0, 0.0, 1.0);
        }

        const idx: u32 = @intCast(self.brep.vertices.items.len);
        try self.brep.vertices.append(self.alloc, p);
        try self.brep.normals.append(self.alloc, nrm);
        if (self.is_sbnd) |sb| try sb.append(self.alloc, same_sheet and !for_rim);
        if (for_rim) {
            if (self.rim_cuts) |rc| try rc.put(key, idx);
        } else {
            try self.cuts.put(key, idx);
        }
        return idx;
    }

    fn emitTri(self: *PrismClipContext, v0: u32, v1: u32, v2: u32, tid: surface_brep.TopoId) !void {
        if (v0 == v1 or v1 == v2 or v2 == v0) return;
        try self.brep.indices.appendSlice(self.alloc, &[_]u32{ v0, v1, v2 });
        try self.brep.triangle_to_topo_id.append(self.alloc, tid);
    }

    fn clipSheetTri(self: *PrismClipContext, va: u32, vb: u32, vc: u32, tid: surface_brep.TopoId) !void {
        const ina = (self.bv[va] <= 0.0);
        const inb = (self.bv[vb] <= 0.0);
        const inc = (self.bv[vc] <= 0.0);
        const in_cnt: usize = @as(usize, @intFromBool(ina)) + @as(usize, @intFromBool(inb)) + @as(usize, @intFromBool(inc));

        if (in_cnt == 0) {
            return;
        } else if (in_cnt == 3) {
            try self.emitTri(try self.mapInside(va), try self.mapInside(vb), try self.mapInside(vc), tid);
        } else if (in_cnt == 1) {
            const rot: [3]u32 = if (ina) .{ va, vb, vc } else if (inb) .{ vb, vc, va } else .{ vc, va, vb };
            try self.emitTri(try self.mapInside(rot[0]), try self.cutEdge(rot[0], rot[1], false), try self.cutEdge(rot[0], rot[2], false), tid);
        } else {
            const rot: [3]u32 = if (!inc) .{ va, vb, vc } else if (!ina) .{ vb, vc, va } else .{ vc, va, vb };
            const m0 = try self.mapInside(rot[0]);
            const m1 = try self.mapInside(rot[1]);
            const c12 = try self.cutEdge(rot[1], rot[2], false);
            const c02 = try self.cutEdge(rot[0], rot[2], false);
            try self.emitTri(m0, m1, c12, tid);
            try self.emitTri(m0, c12, c02, tid);
        }
    }

    fn clipTetCap(self: *PrismClipContext, q: [4]u32, tid: surface_brep.TopoId) !void {
        var in_arr: [4]u8 = undefined;
        var out_arr: [4]u8 = undefined;
        var in_n: usize = 0;
        var out_n: usize = 0;
        for (0..4) |k| {
            if (self.bv[q[k]] <= 0.0) {
                in_arr[in_n] = @intCast(k);
                in_n += 1;
            } else {
                out_arr[out_n] = @intCast(k);
                out_n += 1;
            }
        }
        if (in_n == 0 or in_n == 4) return;
        const split_rim = (self.rim_cuts != null);

        if (in_n == 1) {
            const ki = in_arr[0];
            const o0 = out_arr[0];
            var o1 = out_arr[1];
            var o2 = out_arr[2];
            if ((ki % 2) == 1) {
                const tmp = o1;
                o1 = o2;
                o2 = tmp;
            }
            const c0 = try self.cutEdge(q[ki], q[o0], split_rim);
            const c1 = try self.cutEdge(q[ki], q[o1], split_rim);
            const c2 = try self.cutEdge(q[ki], q[o2], split_rim);
            try self.emitTri(c0, c1, c2, tid);
        } else if (in_n == 3) {
            const ko = out_arr[0];
            const in0 = in_arr[0];
            var in1 = in_arr[1];
            var in2 = in_arr[2];
            if (((3 - ko) % 2) == 1) {
                const tmp = in1;
                in1 = in2;
                in2 = tmp;
            }
            const c0 = try self.cutEdge(q[in0], q[ko], split_rim);
            const c1 = try self.cutEdge(q[in1], q[ko], split_rim);
            const c2 = try self.cutEdge(q[in2], q[ko], split_rim);
            try self.emitTri(c0, c1, c2, tid);
        } else {
            const ka = in_arr[0];
            const kb = in_arr[1];
            var kc = out_arr[0];
            var kd = out_arr[1];
            const inv: usize = @as(usize, @intFromBool(ka > kc)) +
                @as(usize, @intFromBool(ka > kd)) +
                @as(usize, @intFromBool(kb > kc)) +
                @as(usize, @intFromBool(kb > kd));
            if ((inv % 2) == 1) {
                const tmp = kc;
                kc = kd;
                kd = tmp;
            }
            const cAC = try self.cutEdge(q[ka], q[kc], split_rim);
            const cAD = try self.cutEdge(q[ka], q[kd], split_rim);
            const cBD = try self.cutEdge(q[kb], q[kd], split_rim);
            const cBC = try self.cutEdge(q[kb], q[kc], split_rim);
            try self.emitTri(cAC, cAD, cBD, tid);
            try self.emitTri(cAC, cBD, cBC, tid);
        }
    }

    fn canonicalLess3D(a: Vec3d, b: Vec3d) bool {
        const dx = b.x - a.x;
        if (@abs(dx) > 1e-9) return dx > 0.0;
        const dy = b.y - a.y;
        if (@abs(dy) > 1e-9) return dy > 0.0;
        return (b.z - a.z) > 0.0;
    }

    fn clipPrism(self: *PrismClipContext, va: u32, vb: u32, vc: u32, sheet_tid: surface_brep.TopoId, rim_tid: surface_brep.TopoId) !void {
        if (va == vb or vb == vc or vc == va) return;
        const p_ids = [6]u32{ 2 * va, 2 * vb, 2 * vc, 2 * va + 1, 2 * vb + 1, 2 * vc + 1 };
        var in_cnt: usize = 0;
        for (p_ids) |pk| {
            if (self.bv[pk] <= 0.0) in_cnt += 1;
        }
        if (in_cnt == 0) return;

        if (in_cnt == 6) {
            const tp0 = try self.mapInside(2 * va);
            const tp1 = try self.mapInside(2 * vb);
            const tp2 = try self.mapInside(2 * vc);
            try self.emitTri(tp0, tp1, tp2, sheet_tid);

            const bt0 = try self.mapInside(2 * va + 1);
            const bt1 = try self.mapInside(2 * vb + 1);
            const bt2 = try self.mapInside(2 * vc + 1);
            try self.emitTri(bt0, bt2, bt1, sheet_tid);
            return;
        }

        try self.clipSheetTri(2 * va, 2 * vb, 2 * vc, sheet_tid);
        try self.clipSheetTri(2 * va + 1, 2 * vc + 1, 2 * vb + 1, sheet_tid);

        const pa = self.p_pos[2 * va];
        const pb = self.p_pos[2 * vb];
        const pc = self.p_pos[2 * vc];
        const r: [3]u32 = if (canonicalLess3D(pa, pb) and canonicalLess3D(pa, pc))
            .{ va, vb, vc }
        else if (canonicalLess3D(pb, pc))
            .{ vb, vc, va }
        else
            .{ vc, va, vb };
        const b0 = 2 * r[0] + 1;
        const b1 = 2 * r[1] + 1;
        const b2 = 2 * r[2] + 1;
        const t0 = 2 * r[0];
        const t1 = 2 * r[1];
        const t2 = 2 * r[2];

        const tets: [3][4]u32 = if (canonicalLess3D(self.p_pos[2 * r[1]], self.p_pos[2 * r[2]]))
            .{ .{ b0, b1, b2, t2 }, .{ b0, b1, t2, t1 }, .{ b0, t1, t2, t0 } }
        else
            .{ .{ b0, b1, b2, t1 }, .{ b0, t1, b2, t2 }, .{ b0, t1, t2, t0 } };

        for (tets) |tet| {
            try self.clipTetCap(tet, rim_tid);
        }
    }
};

const PeriodicPeriod = struct {
    px: f64,
    py: f64,
    pz: f64,
};

fn detectPeriodicField(g_expr: *const autodiff.Expression, b_min: Vec3d, b_max: Vec3d) ?PeriodicPeriod {
    const SymVal = union(enum) {
        constant: f64,
        affine: struct { axis: u2, scale: f64 },
        other: void,
    };
    var stack: [256]SymVal = undefined;
    var sp: usize = 0;
    var min_w = [3]f64{ std.math.inf(f64), std.math.inf(f64), std.math.inf(f64) };

    for (g_expr.instructions) |inst| {
        const arity = inst.inputArity();
        if (sp < arity) return null;
        switch (inst) {
            .Const => |c| {
                if (sp >= stack.len) return null;
                stack[sp] = .{ .constant = c };
                sp += 1;
            },
            .Var => |vi| {
                if (sp >= stack.len) return null;
                stack[sp] = if (vi <= 2) .{ .affine = .{ .axis = @intCast(vi), .scale = 1.0 } } else .other;
                sp += 1;
            },
            .Add => {
                const b = stack[sp - 1];
                const a = stack[sp - 2];
                sp -= 2;
                var res: SymVal = .other;
                if (a == .constant and b == .constant) {
                    res = .{ .constant = a.constant + b.constant };
                } else if (a == .constant and b == .affine) {
                    res = b;
                } else if (b == .constant and a == .affine) {
                    res = a;
                } else if (a == .affine and b == .affine and a.affine.axis == b.affine.axis) {
                    res = .{ .affine = .{ .axis = a.affine.axis, .scale = a.affine.scale + b.affine.scale } };
                }
                stack[sp] = res;
                sp += 1;
            },
            .Sub => {
                const b = stack[sp - 1];
                const a = stack[sp - 2];
                sp -= 2;
                var res: SymVal = .other;
                if (a == .constant and b == .constant) {
                    res = .{ .constant = a.constant - b.constant };
                } else if (a == .constant and b == .affine) {
                    res = .{ .affine = .{ .axis = b.affine.axis, .scale = -b.affine.scale } };
                } else if (b == .constant and a == .affine) {
                    res = a;
                } else if (a == .affine and b == .affine and a.affine.axis == b.affine.axis) {
                    res = .{ .affine = .{ .axis = a.affine.axis, .scale = a.affine.scale - b.affine.scale } };
                }
                stack[sp] = res;
                sp += 1;
            },
            .Mul => {
                const b = stack[sp - 1];
                const a = stack[sp - 2];
                sp -= 2;
                var res: SymVal = .other;
                if (a == .constant and b == .constant) {
                    res = .{ .constant = a.constant * b.constant };
                } else if (a == .constant and b == .affine) {
                    res = .{ .affine = .{ .axis = b.affine.axis, .scale = a.constant * b.affine.scale } };
                } else if (b == .constant and a == .affine) {
                    res = .{ .affine = .{ .axis = a.affine.axis, .scale = b.constant * a.affine.scale } };
                }
                stack[sp] = res;
                sp += 1;
            },
            .Div => {
                const b = stack[sp - 1];
                const a = stack[sp - 2];
                sp -= 2;
                var res: SymVal = .other;
                if (a == .constant and b == .constant and @abs(b.constant) > 1e-18) {
                    res = .{ .constant = a.constant / b.constant };
                } else if (a == .affine and b == .constant and @abs(b.constant) > 1e-18) {
                    res = .{ .affine = .{ .axis = a.affine.axis, .scale = a.affine.scale / b.constant } };
                }
                stack[sp] = res;
                sp += 1;
            },
            .Sin, .Cos => {
                const a = stack[sp - 1];
                sp -= 1;
                if (a == .affine and @abs(a.affine.scale) > 1e-9 and std.math.isFinite(a.affine.scale)) {
                    min_w[a.affine.axis] = @min(min_w[a.affine.axis], @abs(a.affine.scale));
                }
                stack[sp] = .other;
                sp += 1;
            },
            .FoldTri => {
                const per = stack[sp - 1];
                const a = stack[sp - 2];
                sp -= 2;
                if (per == .constant and a == .affine and @abs(per.constant) > 1e-9 and @abs(a.affine.scale) > 1e-9) {
                    const p_ax = @abs(per.constant) / @abs(a.affine.scale);
                    const w_eq = (2.0 * std.math.pi) / p_ax;
                    min_w[a.affine.axis] = @min(min_w[a.affine.axis], w_eq);
                }
                stack[sp] = .other;
                sp += 1;
            },
            else => {
                sp -= arity;
                if (sp >= stack.len) return null;
                stack[sp] = .other;
                sp += 1;
            },
        }
    }

    for (min_w) |w| {
        if (!std.math.isFinite(w) or !(w > 1e-9)) return null;
    }

    const px = (2.0 * std.math.pi) / min_w[0];
    const py = (2.0 * std.math.pi) / min_w[1];
    const pz = (2.0 * std.math.pi) / min_w[2];
    const span_x = @max(1e-12, b_max.x - b_min.x);
    const span_y = @max(1e-12, b_max.y - b_min.y);
    const span_z = @max(1e-12, b_max.z - b_min.z);
    if (@max(span_x / px, @max(span_y / py, span_z / pz)) < 1.75) return null;

    // Numerically verify exact translation invariance along all 3 period vectors on 32 interior points
    var idx_p: usize = 0;
    while (idx_p < 32) : (idx_p += 1) {
        const fx = @as(f64, @floatFromInt((idx_p * 7 + 3) % 32)) / 32.0;
        const fy = @as(f64, @floatFromInt((idx_p * 13 + 5) % 32)) / 32.0;
        const fz = @as(f64, @floatFromInt((idx_p * 19 + 11) % 32)) / 32.0;
        const p = Vec3d.init(b_min.x + fx * span_x, b_min.y + fy * span_y, b_min.z + fz * span_z);
        const g0 = g_expr.evalScalar(&[3]f64{ p.x, p.y, p.z });
        if (!std.math.isFinite(g0)) return null;
        const tol = 1e-7 * @max(1.0, @abs(g0));
        if (@abs(g_expr.evalScalar(&[3]f64{ p.x + px, p.y, p.z }) - g0) > tol) return null;
        if (@abs(g_expr.evalScalar(&[3]f64{ p.x, p.y + py, p.z }) - g0) > tol) return null;
        if (@abs(g_expr.evalScalar(&[3]f64{ p.x, p.y, p.z + pz }) - g0) > tol) return null;
    }

    return .{ .px = px, .py = py, .pz = pz };
}

const UnitMedialVert = struct {
    pos: Vec3d,
    nrm: Vec3d,
    inv_glen: f64,
};

const UnitMedialTri = struct {
    v: [3]u32,
    s: [3][3]i8,
};

const PeriodicMedialCell = struct {
    verts: std.ArrayList(UnitMedialVert) = .empty,
    tris: std.ArrayList(UnitMedialTri) = .empty,
    unit_area_over_g: f64 = 0.0,
    unit_z_moment_over_g: f64 = 0.0,
    px: f64,
    py: f64,
    pz: f64,
    n_u: usize,
    alloc: std.mem.Allocator,

    fn deinit(self: *PeriodicMedialCell) void {
        self.verts.deinit(self.alloc);
        self.tris.deinit(self.alloc);
    }
};

fn extractPeriodicMedialCell(
    g_expr: *const autodiff.Expression,
    per: PeriodicPeriod,
    n_u: usize,
    qef_reg: f64,
    alloc: std.mem.Allocator,
) !PeriodicMedialCell {
    var cell = PeriodicMedialCell{
        .px = per.px,
        .py = per.py,
        .pz = per.pz,
        .n_u = n_u,
        .alloc = alloc,
    };
    errdefer cell.deinit();

    const dux = per.px / @as(f64, @floatFromInt(n_u));
    const duy = per.py / @as(f64, @floatFromInt(n_u));
    const duz = per.pz / @as(f64, @floatFromInt(n_u));
    const cd = @max(1e-12, @sqrt(dux * dux + duy * duy + duz * duz));
    const cd2 = cd * cd;

    const total_corners = n_u * n_u * n_u;
    const corner_vals = try alloc.alloc(f64, total_corners);
    defer alloc.free(corner_vals);

    var ci: usize = 0;
    while (ci < total_corners) {
        const cnt = @min(4, total_corners - ci);
        var xs = [4]f64{ 0, 0, 0, 0 };
        var ys = [4]f64{ 0, 0, 0, 0 };
        var zs = [4]f64{ 0, 0, 0, 0 };
        for (0..cnt) |j| {
            const idx = ci + j;
            const iz = idx % n_u;
            const iy = (idx / n_u) % n_u;
            const ix = idx / (n_u * n_u);
            xs[j] = @as(f64, @floatFromInt(ix)) * dux;
            ys[j] = @as(f64, @floatFromInt(iy)) * duy;
            zs[j] = @as(f64, @floatFromInt(iz)) * duz;
        }
        const res: [4]f64 = g_expr.evalScalarBatch4(
            @Vector(4, f64){ xs[0], xs[1], xs[2], xs[3] },
            @Vector(4, f64){ ys[0], ys[1], ys[2], ys[3] },
            @Vector(4, f64){ zs[0], zs[1], zs[2], zs[3] },
        );
        for (0..cnt) |j| corner_vals[ci + j] = res[j];
        ci += cnt;
    }

    const EdgeCross = struct { valid: bool = false, pos: Vec3d = Vec3d.zero(), nrm: Vec3d = Vec3d.zero() };
    const edge_cross = try alloc.alloc(EdgeCross, total_corners * 3);
    defer alloc.free(edge_cross);
    @memset(edge_cross, EdgeCross{});

    // Up to 4 manifold components per cell, plus packed component map for corners 0..7
    const cell_comp_vert = try alloc.alloc(u32, total_corners * 4);
    defer alloc.free(cell_comp_vert);
    @memset(cell_comp_vert, std.math.maxInt(u32));
    const cell_packed_comp = try alloc.alloc(u32, total_corners);
    defer alloc.free(cell_packed_comp);
    @memset(cell_packed_comp, 0);

    const edges = [12][2]usize{
        .{ 0, 1 }, .{ 2, 3 }, .{ 4, 5 }, .{ 6, 7 },
        .{ 0, 2 }, .{ 1, 3 }, .{ 4, 6 }, .{ 5, 7 },
        .{ 0, 4 }, .{ 1, 5 }, .{ 2, 6 }, .{ 3, 7 },
    };
    const axis_dirs = [3]Vec3d{
        Vec3d.init(dux, 0.0, 0.0),
        Vec3d.init(0.0, duy, 0.0),
        Vec3d.init(0.0, 0.0, duz),
    };

    const stop_f = 1e-6 * cd;
    for (0..n_u) |ix| {
        for (0..n_u) |iy| {
            for (0..n_u) |iz| {
                const cell_idx = (ix * n_u + iy) * n_u + iz;
                const c_coords = [8][3]usize{
                    .{ ix, iy, iz },
                    .{ ix + 1, iy, iz },
                    .{ ix, iy + 1, iz },
                    .{ ix + 1, iy + 1, iz },
                    .{ ix, iy, iz + 1 },
                    .{ ix + 1, iy, iz + 1 },
                    .{ ix, iy + 1, iz + 1 },
                    .{ ix + 1, iy + 1, iz + 1 },
                };
                var c_vals: [8]f64 = undefined;
                var any_pos = false;
                var any_neg = false;
                for (0..8) |k| {
                    const wx = c_coords[k][0] % n_u;
                    const wy = c_coords[k][1] % n_u;
                    const wz = c_coords[k][2] % n_u;
                    const v = corner_vals[(wx * n_u + wy) * n_u + wz];
                    c_vals[k] = v;
                    if (v > 0.0) any_pos = true else any_neg = true;
                }
                if (!(any_pos and any_neg)) continue;

                var comp_of_corner = [8]u3{ 0, 0, 0, 0, 0, 0, 0, 0 };
                var visited = [8]bool{ false, false, false, false, false, false, false, false };
                var comp_count: u3 = 0;
                for (0..8) |start_k| {
                    if (c_vals[start_k] <= 0.0 and !visited[start_k] and comp_count < 4) {
                        var stack: [8]usize = undefined;
                        var sp: usize = 0;
                        stack[sp] = start_k;
                        sp += 1;
                        visited[start_k] = true;
                        comp_of_corner[start_k] = comp_count;
                        while (sp > 0) {
                            sp -= 1;
                            const cur = stack[sp];
                            for (edges) |e| {
                                const nb: ?usize = if (e[0] == cur) e[1] else if (e[1] == cur) e[0] else null;
                                if (nb) |n_idx| {
                                    if (c_vals[n_idx] <= 0.0 and !visited[n_idx]) {
                                        visited[n_idx] = true;
                                        comp_of_corner[n_idx] = comp_count;
                                        stack[sp] = n_idx;
                                        sp += 1;
                                    }
                                }
                            }
                        }
                        comp_count += 1;
                    }
                }
                if (comp_count == 0) continue;

                var packed_c: u32 = 0;
                for (0..8) |k| packed_c |= @as(u32, comp_of_corner[k]) << @as(u5, @intCast(k * 3));
                cell_packed_comp[cell_idx] = packed_c;

                const cell_min = Vec3d.init(@as(f64, @floatFromInt(ix)) * dux, @as(f64, @floatFromInt(iy)) * duy, @as(f64, @floatFromInt(iz)) * duz);
                const cell_max = Vec3d.init(@as(f64, @floatFromInt(ix + 1)) * dux, @as(f64, @floatFromInt(iy + 1)) * duy, @as(f64, @floatFromInt(iz + 1)) * duz);

                for (0..comp_count) |comp_i| {
                    var edge_pts: [12]Vec3d = undefined;
                    var edge_nrms: [12]Vec3d = undefined;
                    var crossing_count: usize = 0;

                    for (edges, 0..) |e, ei| {
                        const fa = c_vals[e[0]];
                        const fb = c_vals[e[1]];
                        if (!((fa <= 0.0 and fb > 0.0) or (fa > 0.0 and fb <= 0.0))) continue;
                        const neg_corner = if (fa <= 0.0) e[0] else e[1];
                        if (comp_of_corner[neg_corner] != @as(u3, @intCast(comp_i))) continue;

                        const axis: usize = ei / 4;
                        const cc0 = c_coords[e[0]];
                        const wx = cc0[0] % n_u;
                        const wy = cc0[1] % n_u;
                        const wz = cc0[2] % n_u;
                        const e_slot = ((wx * n_u + wy) * n_u + wz) * 3 + axis;

                        if (!edge_cross[e_slot].valid) {
                            const pa = Vec3d.init(@as(f64, @floatFromInt(wx)) * dux, @as(f64, @floatFromInt(wy)) * duy, @as(f64, @floatFromInt(wz)) * duz);
                            const pb = pa.add(axis_dirs[axis]);
                            var lo_p = pa;
                            var hi_p = pb;
                            var lo_f = fa;
                            var hi_f = fb;
                            var pk = pa.add(pb).scale(0.5);
                            if (@abs(fa) < 1e-12 * cd) {
                                pk = pa;
                            } else if (@abs(fb) < 1e-12 * cd) {
                                pk = pb;
                            } else {
                                for (0..4) |iter| {
                                    const denom = hi_f - lo_f;
                                    var t: f64 = if (@abs(denom) > 1e-15) -lo_f / denom else 0.5;
                                    if (t <= 0.002 or t >= 0.998 or (iter % 4 == 3)) t = 0.5;
                                    const mid_p = Vec3d.init(
                                        lo_p.x + t * (hi_p.x - lo_p.x),
                                        lo_p.y + t * (hi_p.y - lo_p.y),
                                        lo_p.z + t * (hi_p.z - lo_p.z),
                                    );
                                    const mid_f = g_expr.evalScalar(&[3]f64{ mid_p.x, mid_p.y, mid_p.z });
                                    pk = mid_p;
                                    if (@abs(mid_f) < stop_f or hi_p.sub(lo_p).normSq() < 1e-16 * cd2) break;
                                    if ((lo_f <= 0.0 and mid_f <= 0.0) or (lo_f > 0.0 and mid_f > 0.0)) {
                                        lo_p = mid_p;
                                        lo_f = mid_f;
                                    } else {
                                        hi_p = mid_p;
                                        hi_f = mid_f;
                                    }
                                }
                            }
                            var gg: [3]f64 = undefined;
                            _ = g_expr.evalGrad3(pk.x, pk.y, pk.z, &gg);
                            var gv = Vec3d.init(gg[0], gg[1], gg[2]);
                            if (gv.normSq() < 1e-24) {
                                const nudge = pb.sub(pa).scale(1e-4);
                                var g1: [3]f64 = undefined;
                                var g2: [3]f64 = undefined;
                                _ = g_expr.evalGrad3(pk.x + nudge.x, pk.y + nudge.y, pk.z + nudge.z, &g1);
                                _ = g_expr.evalGrad3(pk.x - nudge.x, pk.y - nudge.y, pk.z - nudge.z, &g2);
                                gv = Vec3d.init(g1[0] + g2[0], g1[1] + g2[1], g1[2] + g2[2]);
                            }
                            if (gv.normSq() < 1e-24) return error.DegenerateGradient;
                            edge_cross[e_slot] = .{ .valid = true, .pos = pk, .nrm = gv.normalize() };
                        }

                        const off = Vec3d.init(
                            if (cc0[0] == n_u) per.px else 0.0,
                            if (cc0[1] == n_u) per.py else 0.0,
                            if (cc0[2] == n_u) per.pz else 0.0,
                        );
                        edge_pts[crossing_count] = edge_cross[e_slot].pos.add(off);
                        edge_nrms[crossing_count] = edge_cross[e_slot].nrm;
                        crossing_count += 1;
                    }
                    if (crossing_count == 0) continue;

                    var mass_pt = Vec3d.zero();
                    var avg_nrm = Vec3d.zero();
                    for (0..crossing_count) |k| {
                        mass_pt = mass_pt.add(edge_pts[k]);
                        avg_nrm = avg_nrm.add(edge_nrms[k]);
                    }
                    mass_pt = mass_pt.scale(1.0 / @as(f64, @floatFromInt(crossing_count)));
                    avg_nrm = avg_nrm.normalize();

                    var A = [9]f64{ 0, 0, 0, 0, 0, 0, 0, 0, 0 };
                    var rhs = [3]f64{ 0, 0, 0 };
                    for (0..crossing_count) |k| {
                        const nk = edge_nrms[k];
                        const d = nk.dot(edge_pts[k].sub(mass_pt));
                        A[0] += nk.x * nk.x;
                        A[1] += nk.x * nk.y;
                        A[2] += nk.x * nk.z;
                        A[3] += nk.y * nk.x;
                        A[4] += nk.y * nk.y;
                        A[5] += nk.y * nk.z;
                        A[6] += nk.z * nk.x;
                        A[7] += nk.z * nk.y;
                        A[8] += nk.z * nk.z;
                        rhs[0] += d * nk.x;
                        rhs[1] += d * nk.y;
                        rhs[2] += d * nk.z;
                    }
                    var u_sol = [3]f64{ 0, 0, 0 };
                    const qef_rank = solveQefSvd3x3(&A, &rhs, config.runtime.qef_svd_tol, qef_reg, &u_sol);
                    const m_fac: f64 = if (qef_rank >= 2) config.runtime.qef_crease_trust_margin else config.runtime.qef_smooth_trust_margin;
                    const margin = Vec3d.init(m_fac * dux, m_fac * duy, m_fac * duz);
                    const clamp_min = cell_min.sub(margin);
                    const clamp_max = cell_max.add(margin);

                    var dual_v = clipRayToBox(mass_pt, Vec3d.init(u_sol[0], u_sol[1], u_sol[2]), clamp_min, clamp_max);
                    dual_v = Vec3d.init(
                        std.math.clamp(dual_v.x, clamp_min.x, clamp_max.x),
                        std.math.clamp(dual_v.y, clamp_min.y, clamp_max.y),
                        std.math.clamp(dual_v.z, clamp_min.z, clamp_max.z),
                    );

                    var cur_f = g_expr.evalScalar(&[3]f64{ dual_v.x, dual_v.y, dual_v.z });
                    const max_step = 0.35 * @max(dux, @max(duy, duz));
                    if (@abs(cur_f) >= 1e-5 * cd) {
                        for (0..3) |_| {
                            if (@abs(cur_f) < 1e-6 * cd) break;
                            var g_step: [3]f64 = undefined;
                            _ = g_expr.evalGrad3(dual_v.x, dual_v.y, dual_v.z, &g_step);
                            const g_sq = g_step[0] * g_step[0] + g_step[1] * g_step[1] + g_step[2] * g_step[2];
                            if (g_sq < 1e-18 or std.math.isNan(g_sq)) break;
                            var alpha = cur_f / g_sq;
                            const step_len = @abs(alpha) * @sqrt(g_sq);
                            if (step_len > max_step) alpha *= (max_step / step_len);
                            var next_v = dual_v.sub(Vec3d.init(alpha * g_step[0], alpha * g_step[1], alpha * g_step[2]));
                            next_v = Vec3d.init(
                                std.math.clamp(next_v.x, clamp_min.x, clamp_max.x),
                                std.math.clamp(next_v.y, clamp_min.y, clamp_max.y),
                                std.math.clamp(next_v.z, clamp_min.z, clamp_max.z),
                            );
                            const next_f = g_expr.evalScalar(&[3]f64{ next_v.x, next_v.y, next_v.z });
                            if (@abs(next_f) <= @abs(cur_f) + 1e-7 * @max(cd, 1e-9)) {
                                dual_v = next_v;
                                cur_f = next_f;
                            } else break;
                        }
                    }

                    var gf: [3]f64 = undefined;
                    _ = g_expr.evalGrad3(dual_v.x, dual_v.y, dual_v.z, &gf);
                    const gv_fin = Vec3d.init(gf[0], gf[1], gf[2]);
                    const gn_fin = gv_fin.length();
                    const fin_nrm = if (gn_fin > 1e-12 and std.math.isFinite(gn_fin)) gv_fin.scale(1.0 / gn_fin) else avg_nrm;
                    const inv_gl = if (gn_fin > 1e-12 and std.math.isFinite(gn_fin)) 1.0 / gn_fin else 1.0;

                    const v_idx: u32 = @intCast(cell.verts.items.len);
                    try cell.verts.append(alloc, .{ .pos = dual_v, .nrm = fin_nrm, .inv_glen = inv_gl });
                    cell_comp_vert[cell_idx * 4 + comp_i] = v_idx;
                }
            }
        }
    }

    const VertexRef = struct { v: u32, sx: i8, sy: i8, sz: i8 };
    const lookupVert = struct {
        fn get(
            cx: usize,
            cy: usize,
            cz: usize,
            sx: i8,
            sy: i8,
            sz: i8,
            local_neg: usize,
            nu: usize,
            ccv: []const u32,
            cpc: []const u32,
        ) ?VertexRef {
            const c_slot = (cx * nu + cy) * nu + cz;
            const comp: usize = @intCast((cpc[c_slot] >> @as(u5, @intCast(local_neg * 3))) & 0x7);
            if (comp >= 4) return null;
            const v = ccv[c_slot * 4 + comp];
            if (v == std.math.maxInt(u32)) return null;
            return .{ .v = v, .sx = sx, .sy = sy, .sz = sz };
        }
    }.get;

    const emitQuadCell = struct {
        fn emit(c_out: *PeriodicMedialCell, r0: VertexRef, r1: VertexRef, r2: VertexRef, r3: VertexRef, flip: bool) !void {
            const refs = if (flip) [4]VertexRef{ r0, r3, r2, r1 } else [4]VertexRef{ r0, r1, r2, r3 };
            const posOf = struct {
                fn p(c: *const PeriodicMedialCell, r: VertexRef) Vec3d {
                    return c.verts.items[r.v].pos.add(Vec3d.init(
                        @as(f64, @floatFromInt(r.sx)) * c.px,
                        @as(f64, @floatFromInt(r.sy)) * c.py,
                        @as(f64, @floatFromInt(r.sz)) * c.pz,
                    ));
                }
            }.p;
            const p0 = posOf(c_out, refs[0]);
            const p1 = posOf(c_out, refs[1]);
            const p2 = posOf(c_out, refs[2]);
            const p3 = posOf(c_out, refs[3]);

            const nA1 = (p1.sub(p0)).cross(p2.sub(p0));
            const nA2 = (p2.sub(p0)).cross(p3.sub(p0));
            const cosA = if (nA1.length() > 1e-12 and nA2.length() > 1e-12) nA1.dot(nA2) / (nA1.length() * nA2.length()) else nA1.dot(nA2);
            const nB1 = (p1.sub(p0)).cross(p3.sub(p0));
            const nB2 = (p2.sub(p1)).cross(p3.sub(p1));
            const cosB = if (nB1.length() > 1e-12 and nB2.length() > 1e-12) nB1.dot(nB2) / (nB1.length() * nB2.length()) else nB1.dot(nB2);

            const choose_b = if (cosA <= -0.05 and cosB > 0.0)
                true
            else if (cosB <= -0.05 and cosA > 0.0)
                false
            else blk: {
                const qA = @min(surface_brep.triQuality3D(p0, p1, p2), surface_brep.triQuality3D(p0, p2, p3));
                const qB = @min(surface_brep.triQuality3D(p0, p1, p3), surface_brep.triQuality3D(p1, p2, p3));
                break :blk (qB > qA);
            };

            if (!choose_b) {
                try c_out.tris.append(c_out.alloc, .{ .v = .{ refs[0].v, refs[1].v, refs[2].v }, .s = .{ .{ refs[0].sx, refs[0].sy, refs[0].sz }, .{ refs[1].sx, refs[1].sy, refs[1].sz }, .{ refs[2].sx, refs[2].sy, refs[2].sz } } });
                try c_out.tris.append(c_out.alloc, .{ .v = .{ refs[0].v, refs[2].v, refs[3].v }, .s = .{ .{ refs[0].sx, refs[0].sy, refs[0].sz }, .{ refs[2].sx, refs[2].sy, refs[2].sz }, .{ refs[3].sx, refs[3].sy, refs[3].sz } } });
            } else {
                try c_out.tris.append(c_out.alloc, .{ .v = .{ refs[0].v, refs[1].v, refs[3].v }, .s = .{ .{ refs[0].sx, refs[0].sy, refs[0].sz }, .{ refs[1].sx, refs[1].sy, refs[1].sz }, .{ refs[3].sx, refs[3].sy, refs[3].sz } } });
                try c_out.tris.append(c_out.alloc, .{ .v = .{ refs[1].v, refs[2].v, refs[3].v }, .s = .{ .{ refs[1].sx, refs[1].sy, refs[1].sz }, .{ refs[2].sx, refs[2].sy, refs[2].sz }, .{ refs[3].sx, refs[3].sy, refs[3].sz } } });
            }
        }
    }.emit;

    for (0..n_u) |ix| {
        for (0..n_u) |iy| {
            for (0..n_u) |iz| {
                const f0 = corner_vals[(ix * n_u + iy) * n_u + iz];

                // X-edge -> (ix+1) % n_u
                const nx1 = (ix + 1) % n_u;
                const fx = corner_vals[(nx1 * n_u + iy) * n_u + iz];
                if ((f0 <= 0.0 and fx > 0.0) or (f0 > 0.0 and fx <= 0.0)) {
                    const neg_x: usize = if (f0 <= 0.0) 0 else 1;
                    const pym = if (iy == 0) n_u - 1 else iy - 1;
                    const pzm = if (iz == 0) n_u - 1 else iz - 1;
                    const sy: i8 = if (iy == 0) -1 else 0;
                    const sz: i8 = if (iz == 0) -1 else 0;
                    const r0 = lookupVert(ix, pym, pzm, 0, sy, sz, neg_x + 2 * 1 + 4 * 1, n_u, cell_comp_vert, cell_packed_comp);
                    const r1 = lookupVert(ix, iy, pzm, 0, 0, sz, neg_x + 2 * 0 + 4 * 1, n_u, cell_comp_vert, cell_packed_comp);
                    const r2 = lookupVert(ix, iy, iz, 0, 0, 0, neg_x + 2 * 0 + 4 * 0, n_u, cell_comp_vert, cell_packed_comp);
                    const r3 = lookupVert(ix, pym, iz, 0, sy, 0, neg_x + 2 * 1 + 4 * 0, n_u, cell_comp_vert, cell_packed_comp);
                    if (r0 != null and r1 != null and r2 != null and r3 != null) {
                        try emitQuadCell(&cell, r0.?, r1.?, r2.?, r3.?, f0 > 0.0);
                    }
                }

                // Y-edge -> (iy+1) % n_u
                const ny1 = (iy + 1) % n_u;
                const fy = corner_vals[(ix * n_u + ny1) * n_u + iz];
                if ((f0 <= 0.0 and fy > 0.0) or (f0 > 0.0 and fy <= 0.0)) {
                    const neg_y: usize = if (f0 <= 0.0) 0 else 1;
                    const pxm = if (ix == 0) n_u - 1 else ix - 1;
                    const pzm = if (iz == 0) n_u - 1 else iz - 1;
                    const sx: i8 = if (ix == 0) -1 else 0;
                    const sz: i8 = if (iz == 0) -1 else 0;
                    const r0 = lookupVert(pxm, iy, pzm, sx, 0, sz, 1 + 2 * neg_y + 4 * 1, n_u, cell_comp_vert, cell_packed_comp);
                    const r1 = lookupVert(pxm, iy, iz, sx, 0, 0, 1 + 2 * neg_y + 4 * 0, n_u, cell_comp_vert, cell_packed_comp);
                    const r2 = lookupVert(ix, iy, iz, 0, 0, 0, 0 + 2 * neg_y + 4 * 0, n_u, cell_comp_vert, cell_packed_comp);
                    const r3 = lookupVert(ix, iy, pzm, 0, 0, sz, 0 + 2 * neg_y + 4 * 1, n_u, cell_comp_vert, cell_packed_comp);
                    if (r0 != null and r1 != null and r2 != null and r3 != null) {
                        try emitQuadCell(&cell, r0.?, r1.?, r2.?, r3.?, f0 > 0.0);
                    }
                }

                // Z-edge -> (iz+1) % n_u
                const nz1 = (iz + 1) % n_u;
                const fz = corner_vals[(ix * n_u + iy) * n_u + nz1];
                if ((f0 <= 0.0 and fz > 0.0) or (f0 > 0.0 and fz <= 0.0)) {
                    const neg_z: usize = if (f0 <= 0.0) 0 else 1;
                    const pxm = if (ix == 0) n_u - 1 else ix - 1;
                    const pym = if (iy == 0) n_u - 1 else iy - 1;
                    const sx: i8 = if (ix == 0) -1 else 0;
                    const sy: i8 = if (iy == 0) -1 else 0;
                    const r0 = lookupVert(pxm, pym, iz, sx, sy, 0, 1 + 2 * 1 + 4 * neg_z, n_u, cell_comp_vert, cell_packed_comp);
                    const r1 = lookupVert(ix, pym, iz, 0, sy, 0, 0 + 2 * 1 + 4 * neg_z, n_u, cell_comp_vert, cell_packed_comp);
                    const r2 = lookupVert(ix, iy, iz, 0, 0, 0, 0 + 2 * 0 + 4 * neg_z, n_u, cell_comp_vert, cell_packed_comp);
                    const r3 = lookupVert(pxm, iy, iz, sx, 0, 0, 1 + 2 * 0 + 4 * neg_z, n_u, cell_comp_vert, cell_packed_comp);
                    if (r0 != null and r1 != null and r2 != null and r3 != null) {
                        try emitQuadCell(&cell, r0.?, r1.?, r2.?, r3.?, f0 > 0.0);
                    }
                }
            }
        }
    }

    // Precompute unit-cell integral of 1/||grad g|| dA and linear z-moment for exact O(1) interior volume
    for (cell.tris.items) |tr| {
        const p0 = cell.verts.items[tr.v[0]].pos.add(Vec3d.init(@as(f64, @floatFromInt(tr.s[0][0])) * per.px, @as(f64, @floatFromInt(tr.s[0][1])) * per.py, @as(f64, @floatFromInt(tr.s[0][2])) * per.pz));
        const p1 = cell.verts.items[tr.v[1]].pos.add(Vec3d.init(@as(f64, @floatFromInt(tr.s[1][0])) * per.px, @as(f64, @floatFromInt(tr.s[1][1])) * per.py, @as(f64, @floatFromInt(tr.s[1][2])) * per.pz));
        const p2 = cell.verts.items[tr.v[2]].pos.add(Vec3d.init(@as(f64, @floatFromInt(tr.s[2][0])) * per.px, @as(f64, @floatFromInt(tr.s[2][1])) * per.py, @as(f64, @floatFromInt(tr.s[2][2])) * per.pz));
        const area = 0.5 * (p1.sub(p0)).cross(p2.sub(p0)).length();
        const avg_ig = (cell.verts.items[tr.v[0]].inv_glen + cell.verts.items[tr.v[1]].inv_glen + cell.verts.items[tr.v[2]].inv_glen) / 3.0;
        const cz = (p0.z + p1.z + p2.z) / 3.0 - 0.5 * per.pz;
        cell.unit_area_over_g += area * avg_ig;
        cell.unit_z_moment_over_g += area * avg_ig * cz;
    }

    return cell;
}

const CellCoord = [3]i32;

fn classifyCellBox(
    kx0: i32,
    kx1: i32,
    ky0: i32,
    ky1: i32,
    kz0: i32,
    kz1: i32,
    per: PeriodicPeriod,
    clip_opt: ?*const autodiff.Expression,
    b_min: Vec3d,
    b_max: Vec3d,
    pad_lo: Vec3d,
    pad_hi: Vec3d,
    interior: *std.ArrayList(CellCoord),
    boundary: *std.ArrayList(CellCoord),
    alloc: std.mem.Allocator,
) !void {
    if (kx0 > kx1 or ky0 > ky1 or kz0 > kz1) return;

    const x0 = @as(f64, @floatFromInt(kx0)) * per.px;
    const x1 = @as(f64, @floatFromInt(kx1 + 1)) * per.px;
    const y0 = @as(f64, @floatFromInt(ky0)) * per.py;
    const y1 = @as(f64, @floatFromInt(ky1 + 1)) * per.py;
    const z0 = @as(f64, @floatFromInt(kz0)) * per.pz;
    const z1 = @as(f64, @floatFromInt(kz1 + 1)) * per.pz;

    const ex0 = x0 - pad_lo.x;
    const ex1 = x1 + pad_hi.x;
    const ey0 = y0 - pad_lo.y;
    const ey1 = y1 + pad_hi.y;
    const ez0 = z0 - pad_lo.z;
    const ez1 = z1 + pad_hi.z;

    const dx_min = @max(b_min.x - ex1, ex0 - b_max.x);
    const dy_min = @max(b_min.y - ey1, ey0 - b_max.y);
    const dz_min = @max(b_min.z - ez1, ez0 - b_max.z);
    const d_dom_min = @max(dx_min, @max(dy_min, dz_min));

    const dx_max = @max(b_min.x - ex0, ex1 - b_max.x);
    const dy_max = @max(b_min.y - ey0, ey1 - b_max.y);
    const dz_max = @max(b_min.z - ez0, ez1 - b_max.z);
    const d_dom_max = @max(dx_max, @max(dy_max, dz_max));

    var c_min = d_dom_min;
    var c_max = d_dom_max;
    if (clip_opt) |ce| {
        const ivs = [3]Interval{ Interval.init(ex0, ex1), Interval.init(ey0, ey1), Interval.init(ez0, ez1) };
        const civ = ce.evalInterval(&ivs);
        c_min = @max(c_min, civ.min);
        c_max = @max(c_max, civ.max);
    }

    if (c_min > 0.0) return;

    const nx_c = kx1 - kx0 + 1;
    const ny_c = ky1 - ky0 + 1;
    const nz_c = kz1 - kz0 + 1;

    if (c_max < 0.0) {
        var kx = kx0;
        while (kx <= kx1) : (kx += 1) {
            var ky = ky0;
            while (ky <= ky1) : (ky += 1) {
                var kz = kz0;
                while (kz <= kz1) : (kz += 1) {
                    try interior.append(alloc, .{ kx, ky, kz });
                }
            }
        }
        return;
    }

    if (nx_c == 1 and ny_c == 1 and nz_c == 1) {
        try boundary.append(alloc, .{ kx0, ky0, kz0 });
        return;
    }

    // Split along longest cell dimension
    if (nx_c >= ny_c and nx_c >= nz_c) {
        const mid = kx0 + @divFloor(nx_c - 1, 2);
        try classifyCellBox(kx0, mid, ky0, ky1, kz0, kz1, per, clip_opt, b_min, b_max, pad_lo, pad_hi, interior, boundary, alloc);
        try classifyCellBox(mid + 1, kx1, ky0, ky1, kz0, kz1, per, clip_opt, b_min, b_max, pad_lo, pad_hi, interior, boundary, alloc);
    } else if (ny_c >= nz_c) {
        const mid = ky0 + @divFloor(ny_c - 1, 2);
        try classifyCellBox(kx0, kx1, ky0, mid, kz0, kz1, per, clip_opt, b_min, b_max, pad_lo, pad_hi, interior, boundary, alloc);
        try classifyCellBox(kx0, kx1, mid + 1, ky1, kz0, kz1, per, clip_opt, b_min, b_max, pad_lo, pad_hi, interior, boundary, alloc);
    } else {
        const mid = kz0 + @divFloor(nz_c - 1, 2);
        try classifyCellBox(kx0, kx1, ky0, ky1, kz0, mid, per, clip_opt, b_min, b_max, pad_lo, pad_hi, interior, boundary, alloc);
        try classifyCellBox(kx0, kx1, ky0, ky1, mid + 1, kz1, per, clip_opt, b_min, b_max, pad_lo, pad_hi, interior, boundary, alloc);
    }
}

fn tryMeshPeriodicThinShell(
    handle: u64,
    solid_id: u32,
    cand: *const autodiff.ThinShellDecomp,
    b_min: Vec3d,
    b_max: Vec3d,
    best_med_t: f64,
    qef_reg: f64,
    alloc: std.mem.Allocator,
) bool {
    const per = detectPeriodicField(&cand.g_expr, b_min, b_max) orelse return false;
    const clip_opt: ?*const autodiff.Expression = if (cand.clip_expr) |*ce| ce else null;
    const eps_opt: ?*const autodiff.Expression = if (cand.eps_expr) |*ee| ee else null;

    const max_p = @max(per.px, @max(per.py, per.pz));
    const pad_hi = Vec3d.init(2.5 * best_med_t, 2.5 * best_med_t, 2.5 * best_med_t);
    const pad_lo = Vec3d.init(
        0.16 * per.px + 2.5 * best_med_t,
        0.16 * per.py + 2.5 * best_med_t,
        0.16 * per.pz + 2.5 * best_med_t,
    );

    const kx0: i32 = @intFromFloat(@floor((b_min.x - pad_hi.x) / per.px));
    const kx1: i32 = @intFromFloat(@floor((b_max.x + pad_lo.x) / per.px));
    const ky0: i32 = @intFromFloat(@floor((b_min.y - pad_hi.y) / per.py));
    const ky1: i32 = @intFromFloat(@floor((b_max.y + pad_lo.y) / per.py));
    const kz0: i32 = @intFromFloat(@floor((b_min.z - pad_hi.z) / per.pz));
    const kz1: i32 = @intFromFloat(@floor((b_max.z + pad_lo.z) / per.pz));

    var interior_cells: std.ArrayList(CellCoord) = .empty;
    defer interior_cells.deinit(alloc);
    var boundary_cells: std.ArrayList(CellCoord) = .empty;
    defer boundary_cells.deinit(alloc);

    classifyCellBox(kx0, kx1, ky0, ky1, kz0, kz1, per, clip_opt, b_min, b_max, pad_lo, pad_hi, &interior_cells, &boundary_cells, alloc) catch return false;
    const total_active = interior_cells.items.len + boundary_cells.items.len;
    if (total_active == 0) return false;

    const n_u: usize = if (total_active <= 32) 16 else if (total_active <= 128) 10 else 8;
    var ucell = extractPeriodicMedialCell(&cand.g_expr, per, n_u, qef_reg, alloc) catch return false;
    defer ucell.deinit();

    const uv_cnt = ucell.verts.items.len;
    const ut_cnt = ucell.tris.items.len;
    if (uv_cnt < 3 or ut_cnt == 0) return false;

    // Step 2B opposing-sheet self-merge check on the extracted unit cell
    {
        var checked: usize = 0;
        var failed: usize = 0;
        const stride = @max(@as(usize, 1), uv_cnt / 48);
        var pi: usize = 0;
        const c_mid = b_min.add(b_max).scale(0.5);
        while (pi < uv_cnt and checked < 48) : (pi += stride) {
            const v_pt = ucell.verts.items[pi].pos;
            const n_hat = ucell.verts.items[pi].nrm;
            const g_len = 1.0 / @max(1e-12, ucell.verts.items[pi].inv_glen);
            const ht = evalHalfThickAndGrad(&cand.h_expr, eps_opt, Vec3d.init(c_mid.x + v_pt.x, c_mid.y + v_pt.y, c_mid.z + v_pt.z));
            if (!(ht.h_eff > 0.0)) continue;

            const d_probe = 1.15 * (ht.h_eff * ucell.verts.items[pi].inv_glen);
            const p_p = v_pt.add(n_hat.scale(d_probe));
            const p_m = v_pt.add(n_hat.scale(-d_probe));
            var gp: [3]f64 = undefined;
            var gm: [3]f64 = undefined;
            const vp = cand.g_expr.evalGrad3(p_p.x, p_p.y, p_p.z, &gp);
            const vm = cand.g_expr.evalGrad3(p_m.x, p_m.y, p_m.z, &gm);
            const gp_v = Vec3d.init(gp[0], gp[1], gp[2]);
            const gm_v = Vec3d.init(gm[0], gm[1], gm[2]);
            const gp_len = gp_v.length();
            const gm_len = gm_v.length();
            _ = g_len;

            checked += 1;
            if (vp <= 0.25 * ht.h_eff or vm >= -0.25 * ht.h_eff or
                (gp_len > 1e-12 and gp_v.dot(n_hat) < 0.20 * gp_len) or
                (gm_len > 1e-12 and gm_v.dot(n_hat) < 0.20 * gm_len))
            {
                failed += 1;
            }
        }
        if (checked > 0 and failed * 100 > checked * 15) return false;
    }

    const min_p = @min(per.px, @min(per.py, per.pz));
    const med_cd = @sqrt((per.px / @as(f64, @floatFromInt(n_u))) * (per.px / @as(f64, @floatFromInt(n_u))) +
        (per.py / @as(f64, @floatFromInt(n_u))) * (per.py / @as(f64, @floatFromInt(n_u))) +
        (per.pz / @as(f64, @floatFromInt(n_u))) * (per.pz / @as(f64, @floatFromInt(n_u))));
    const need_newton = (0.5 * best_med_t) > (0.02 * min_p);
    const face_id = makeTopoId(solid_id, SUBSHAPE_FACE, 1);
    const rim_face_id = makeTopoId(solid_id, SUBSHAPE_FACE, 2);
    const is_const_h = !cand.h_expr.usesSpatialVars() and
        (eps_opt == null or !eps_opt.?.usesSpatialVars());

    // Regime 1: <= 256 active cells (or <= 1024 for spatially graded packs so Regime 2's 8 Z-buckets don't leave seam gaps) -> single topologically welded watertight BRepSolid (openE == 0, nmE == 0)
    if (total_active <= 256 or (!is_const_h and total_active <= 1024)) {
        const GlobalKey = struct { v: u32, kx: i32, ky: i32, kz: i32 };
        var gvert_map = std.AutoHashMap(GlobalKey, u32).init(alloc);
        defer gvert_map.deinit();

        var prism_pos: std.ArrayList(Vec3d) = .empty;
        defer prism_pos.deinit(alloc);
        var prism_nrm: std.ArrayList(Vec3d) = .empty;
        defer prism_nrm.deinit(alloc);
        var b_vals: std.ArrayList(f64) = .empty;
        defer b_vals.deinit(alloc);

        const Reg1Tri = struct { v0: u32, v1: u32, v2: u32, is_bnd: bool };
        var reg1_tris: std.ArrayList(Reg1Tri) = .empty;
        defer reg1_tris.deinit(alloc);

        const tiny_b = 1e-12 * med_cd;
        const appendCellTris = struct {
            fn push(
                c: CellCoord,
                is_bnd: bool,
                uc: *const PeriodicMedialCell,
                g_e: *const autodiff.Expression,
                h_e: *const autodiff.Expression,
                eps_e: ?*const autodiff.Expression,
                c_e: ?*const autodiff.Expression,
                d_min: Vec3d,
                d_max: Vec3d,
                cd_u: f64,
                t_b: f64,
                do_newton: bool,
                gmap: *std.AutoHashMap(GlobalKey, u32),
                ppos: *std.ArrayList(Vec3d),
                pnrm: *std.ArrayList(Vec3d),
                bvs: *std.ArrayList(f64),
                tris_out: *std.ArrayList(Reg1Tri),
                al: std.mem.Allocator,
            ) !void {
                for (uc.tris.items) |tr| {
                    if (!config.consumeFuel(1)) {
                        last_implicit_status = ERR_FUEL_EXCEEDED;
                        return;
                    }
                    var gvs: [3]u32 = undefined;
                    for (0..3) |k| {
                        const gk = GlobalKey{
                            .v = tr.v[k],
                            .kx = c[0] + tr.s[k][0],
                            .ky = c[1] + tr.s[k][1],
                            .kz = c[2] + tr.s[k][2],
                        };
                        if (gmap.get(gk)) |existing| {
                            gvs[k] = existing;
                        } else {
                            const uv = uc.verts.items[gk.v];
                            const pt = uv.pos.add(Vec3d.init(
                                @as(f64, @floatFromInt(gk.kx)) * uc.px,
                                @as(f64, @floatFromInt(gk.ky)) * uc.py,
                                @as(f64, @floatFromInt(gk.kz)) * uc.pz,
                            ));
                            const ht = evalHalfThickAndGrad(h_e, eps_e, pt);
                            const delta0 = @max(1e-9 * cd_u, ht.h_eff * uv.inv_glen);
                            const pp = if (do_newton) Offset1D.pushSheet(pt, uv.nrm, delta0, 1.0, g_e, h_e, eps_e) else pt.add(uv.nrm.scale(delta0));
                            const pm = if (do_newton) Offset1D.pushSheet(pt, uv.nrm, delta0, -1.0, g_e, h_e, eps_e) else pt.add(uv.nrm.scale(-delta0));
                            var bvp = evalClipEff(c_e, d_min, d_max, pp);
                            if (@abs(bvp) < t_b) bvp = -t_b;
                            var bvm = evalClipEff(c_e, d_min, d_max, pm);
                            if (@abs(bvm) < t_b) bvm = -t_b;

                            const gid: u32 = @intCast(ppos.items.len / 2);
                            try ppos.append(al, pp);
                            try ppos.append(al, pm);
                            try pnrm.append(al, uv.nrm);
                            try pnrm.append(al, uv.nrm.scale(-1.0));
                            try bvs.append(al, bvp);
                            try bvs.append(al, bvm);
                            try gmap.put(gk, gid);
                            gvs[k] = gid;
                        }
                    }
                    try tris_out.append(al, .{ .v0 = gvs[0], .v1 = gvs[1], .v2 = gvs[2], .is_bnd = is_bnd });
                }
            }
        }.push;

        for (interior_cells.items) |c| {
            appendCellTris(c, false, &ucell, &cand.g_expr, &cand.h_expr, eps_opt, clip_opt, b_min, b_max, med_cd, tiny_b, need_newton, &gvert_map, &prism_pos, &prism_nrm, &b_vals, &reg1_tris, alloc) catch return false;
        }
        for (boundary_cells.items) |c| {
            appendCellTris(c, true, &ucell, &cand.g_expr, &cand.h_expr, eps_opt, clip_opt, b_min, b_max, med_cd, tiny_b, need_newton, &gvert_map, &prism_pos, &prism_nrm, &b_vals, &reg1_tris, alloc) catch return false;
        }

        const total_prism_v = prism_pos.items.len;
        if (total_prism_v == 0 or reg1_tris.items.len == 0) return false;

        var brep = BRepSolid.init(alloc, solid_id);
        errdefer brep.deinit();

        const vert_remap = alloc.alloc(u32, total_prism_v) catch return false;
        defer alloc.free(vert_remap);
        @memset(vert_remap, std.math.maxInt(u32));

        var is_sbnd: std.ArrayList(bool) = .empty;
        defer is_sbnd.deinit(alloc);
        var cuts = std.AutoHashMap(u64, u32).init(alloc);
        defer cuts.deinit();

        var clip_ctx = PrismClipContext{
            .brep = &brep,
            .remap = vert_remap,
            .is_sbnd = &is_sbnd,
            .cuts = &cuts,
            .p_pos = prism_pos.items,
            .p_nrm = prism_nrm.items,
            .bv = b_vals.items,
            .g_e = &cand.g_expr,
            .h_e = &cand.h_expr,
            .eps_opt = eps_opt,
            .c_opt = clip_opt,
            .d_min = b_min,
            .d_max = b_max,
            .cd = med_cd,
            .alloc = alloc,
        };

        for (reg1_tris.items) |rt| {
            if (!rt.is_bnd) {
                const tp0 = clip_ctx.mapInside(2 * rt.v0) catch return false;
                const tp1 = clip_ctx.mapInside(2 * rt.v1) catch return false;
                const tp2 = clip_ctx.mapInside(2 * rt.v2) catch return false;
                clip_ctx.emitTri(tp0, tp1, tp2, face_id) catch return false;
                const bt0 = clip_ctx.mapInside(2 * rt.v0 + 1) catch return false;
                const bt1 = clip_ctx.mapInside(2 * rt.v1 + 1) catch return false;
                const bt2 = clip_ctx.mapInside(2 * rt.v2 + 1) catch return false;
                clip_ctx.emitTri(bt0, bt2, bt1, face_id) catch return false;
            } else {
                clip_ctx.clipPrism(rt.v0, rt.v1, rt.v2, face_id, rim_face_id) catch return false;
            }
        }

        cleanManifoldNeedlesAndSlivers(alloc, &brep, med_cd, null);

        const out_v_cnt = brep.vertices.items.len;
        if (out_v_cnt < 3 or brep.indices.items.len == 0) return false;

        const accum_n = alloc.alloc(Vec3d, out_v_cnt) catch return false;
        defer alloc.free(accum_n);
        @memset(accum_n, Vec3d.zero());
        const out_tri_cnt = brep.indices.items.len / 3;
        for (0..out_tri_cnt) |t| {
            const a = brep.indices.items[t * 3 + 0];
            const b = brep.indices.items[t * 3 + 1];
            const c = brep.indices.items[t * 3 + 2];
            const fnrm = brep.vertices.items[b].sub(brep.vertices.items[a]).cross(brep.vertices.items[c].sub(brep.vertices.items[a]));
            accum_n[a] = accum_n[a].add(fnrm);
            accum_n[b] = accum_n[b].add(fnrm);
            accum_n[c] = accum_n[c].add(fnrm);
        }
        for (0..out_v_cnt) |vi| {
            if (vi >= is_sbnd.items.len or !is_sbnd.items[vi]) continue;
            if (accum_n[vi].normSq() > 1e-24) {
                brep.normals.items[vi] = accum_n[vi].normalize();
            }
        }
        compactUnusedVertices(alloc, &brep);

        brep.is_exact_medial_shell = true;
        surface_brep.solid_brep_store.put(handle, brep) catch return false;
        last_thin_sheet_triggered = true;
        last_folds_before_repair = 0;
        last_folds_after_repair = 0;
        return true;
    }

    // Regime 2: > 128 active cells -> hybrid GPU-instanced templates + conformal boundary clipping
    const LocalKey = struct { v: u32, sx: i8, sy: i8, sz: i8 };
    var ulocal_map = std.AutoHashMap(LocalKey, u32).init(alloc);
    defer ulocal_map.deinit();
    var ulocal_pts: std.ArrayList(Vec3d) = .empty;
    defer ulocal_pts.deinit(alloc);
    var ulocal_nrms: std.ArrayList(Vec3d) = .empty;
    defer ulocal_nrms.deinit(alloc);
    var ulocal_ig: std.ArrayList(f64) = .empty;
    defer ulocal_ig.deinit(alloc);
    var ulocal_tris: std.ArrayList([3]u32) = .empty;
    defer ulocal_tris.deinit(alloc);

    for (ucell.tris.items) |tr| {
        var tv: [3]u32 = undefined;
        for (0..3) |k| {
            const lk = LocalKey{ .v = tr.v[k], .sx = tr.s[k][0], .sy = tr.s[k][1], .sz = tr.s[k][2] };
            if (ulocal_map.get(lk)) |ex_id| {
                tv[k] = ex_id;
            } else {
                const uv = ucell.verts.items[lk.v];
                const lp = uv.pos.add(Vec3d.init(
                    @as(f64, @floatFromInt(lk.sx)) * per.px,
                    @as(f64, @floatFromInt(lk.sy)) * per.py,
                    @as(f64, @floatFromInt(lk.sz)) * per.pz,
                ));
                const nid: u32 = @intCast(ulocal_pts.items.len);
                ulocal_pts.append(alloc, lp) catch return false;
                ulocal_nrms.append(alloc, uv.nrm) catch return false;
                ulocal_ig.append(alloc, uv.inv_glen) catch return false;
                ulocal_map.put(lk, nid) catch return false;
                tv[k] = nid;
            }
        }
        ulocal_tris.append(alloc, tv) catch return false;
    }

    const lv_cnt = ulocal_pts.items.len;
    const lt_cnt = ulocal_tris.items.len;
    if (lv_cnt < 3 or lt_cnt == 0) return false;

    var pack = PeriodicInstancePack{ .allocator = alloc };
    errdefer pack.deinit();

    var comp_brep = BRepSolid.init(alloc, solid_id);
    errdefer comp_brep.deinit();

    var exact_vol: f64 = 0.0;
    var g_bmin = Vec3d.init(1e30, 1e30, 1e30);
    var g_bmax = Vec3d.init(-1e30, -1e30, -1e30);

    // Evaluate thickness range across interior + boundary cell centers for optional Z/spatial bucketing
    var h_min: f64 = 1e30;
    var h_max: f64 = -1e30;

    const evalCellCenterH = struct {
        fn get(c: CellCoord, p_dim: PeriodicPeriod, he: *const autodiff.Expression, ee: ?*const autodiff.Expression) struct { h: f64, gz: f64 } {
            const cc = Vec3d.init(
                (@as(f64, @floatFromInt(c[0])) + 0.5) * p_dim.px,
                (@as(f64, @floatFromInt(c[1])) + 0.5) * p_dim.py,
                (@as(f64, @floatFromInt(c[2])) + 0.5) * p_dim.pz,
            );
            const ht = evalHalfThickAndGrad(he, ee, cc);
            return .{ .h = ht.h_eff, .gz = ht.grad.z };
        }
    }.get;

    for (interior_cells.items) |c| {
        const ch = evalCellCenterH(c, per, &cand.h_expr, eps_opt);
        if (ch.h < h_min) h_min = ch.h;
        if (ch.h > h_max) h_max = ch.h;
        exact_vol += 2.0 * (ch.h * ucell.unit_area_over_g + ch.gz * ucell.unit_z_moment_over_g);
    }
    for (boundary_cells.items) |c| {
        const ch = evalCellCenterH(c, per, &cand.h_expr, eps_opt);
        if (ch.h < h_min) h_min = ch.h;
        if (ch.h > h_max) h_max = ch.h;
    }
    if (!(h_min <= h_max)) {
        const mid = b_min.add(b_max).scale(0.5);
        const hm = evalHalfThickAndGrad(&cand.h_expr, eps_opt, mid).h_eff;
        h_min = hm;
        h_max = hm;
    }

    const num_t_buckets: usize = if (is_const_h or (h_max - h_min) <= 0.02 * @max(1e-12, h_max)) 1 else 8;

    // Filter GPU-rendered interior cells ONLY when mega-scale (> 8192 interior cells) via 3-shell 6-neighbor BFS
    var render_interior: std.ArrayList(CellCoord) = .empty;
    defer render_interior.deinit(alloc);
    if (interior_cells.items.len <= 8192) {
        render_interior.appendSlice(alloc, interior_cells.items) catch return false;
    } else {
        var int_set = std.AutoHashMap(CellCoord, void).init(alloc);
        defer int_set.deinit();
        for (interior_cells.items) |ic| {
            int_set.put(ic, {}) catch return false;
        }
        var visited_int = std.AutoHashMap(CellCoord, void).init(alloc);
        defer visited_int.deinit();
        var frontier: std.ArrayList(CellCoord) = .empty;
        defer frontier.deinit(alloc);
        var next_frontier: std.ArrayList(CellCoord) = .empty;
        defer next_frontier.deinit(alloc);
        frontier.appendSlice(alloc, boundary_cells.items) catch return false;

        const dirs = [6][3]i32{
            .{ 1, 0, 0 }, .{ -1, 0, 0 },
            .{ 0, 1, 0 }, .{ 0, -1, 0 },
            .{ 0, 0, 1 }, .{ 0, 0, -1 },
        };
        for (0..3) |_| {
            next_frontier.clearRetainingCapacity();
            for (frontier.items) |fc| {
                for (dirs) |d| {
                    const nb = CellCoord{ fc[0] + d[0], fc[1] + d[1], fc[2] + d[2] };
                    if (int_set.contains(nb) and !visited_int.contains(nb)) {
                        visited_int.put(nb, {}) catch return false;
                        render_interior.append(alloc, nb) catch return false;
                        next_frontier.append(alloc, nb) catch return false;
                    }
                }
            }
            std.mem.swap(std.ArrayList(CellCoord), &frontier, &next_frontier);
        }
    }

    // Build Interior PeriodicTemplate(s) per thickness bucket (using unclipped unit cell)
    if (render_interior.items.len > 0) {
        var bucket_insts: [8]std.ArrayList(f32) = .{ .empty, .empty, .empty, .empty, .empty, .empty, .empty, .empty };
        defer for (&bucket_insts) |*bi| bi.deinit(alloc);
        var bucket_insts_f64: [8]std.ArrayList(f64) = .{ .empty, .empty, .empty, .empty, .empty, .empty, .empty, .empty };
        defer for (&bucket_insts_f64) |*bi| bi.deinit(alloc);

        for (render_interior.items) |ic| {
            const ch = evalCellCenterH(ic, per, &cand.h_expr, eps_opt);
            const b_idx: usize = if (num_t_buckets <= 1) 0 else @min(num_t_buckets - 1, @as(usize, @intFromFloat(@floor(((ch.h - h_min) / @max(1e-18, h_max - h_min)) * @as(f64, @floatFromInt(num_t_buckets)) * 0.9999))));
            const tx_d: f64 = @as(f64, @floatFromInt(ic[0])) * per.px;
            const ty_d: f64 = @as(f64, @floatFromInt(ic[1])) * per.py;
            const tz_d: f64 = @as(f64, @floatFromInt(ic[2])) * per.pz;
            const tx: f32 = @floatCast(tx_d);
            const ty: f32 = @floatCast(ty_d);
            const tz: f32 = @floatCast(tz_d);
            bucket_insts[b_idx].appendSlice(alloc, &[_]f32{ tx, ty, tz, 1.0 }) catch return false;
            bucket_insts_f64[b_idx].appendSlice(alloc, &[_]f64{ tx_d, ty_d, tz_d, 1.0 }) catch return false;
        }

        for (0..num_t_buckets) |bi| {
            if (bucket_insts[bi].items.len == 0) continue;
            const h_bucket = if (num_t_buckets <= 1)
                0.5 * (h_min + h_max)
            else
                h_min + (@as(f64, @floatFromInt(bi)) + 0.5) / @as(f64, @floatFromInt(num_t_buckets)) * (h_max - h_min);

            const pos_arr = alloc.alloc(f32, 2 * lv_cnt * 3) catch return false;
            errdefer alloc.free(pos_arr);
            const pos_arr_f64 = alloc.alloc(f64, 2 * lv_cnt * 3) catch return false;
            errdefer alloc.free(pos_arr_f64);
            const nrm_arr = alloc.alloc(f32, 2 * lv_cnt * 3) catch return false;
            errdefer alloc.free(nrm_arr);
            const idx_arr = alloc.alloc(u32, 2 * lt_cnt * 3) catch return false;
            errdefer alloc.free(idx_arr);

            var tpl_min = Vec3d.init(1e30, 1e30, 1e30);
            var tpl_max = Vec3d.init(-1e30, -1e30, -1e30);
            for (0..lv_cnt) |vi| {
                const pt = ulocal_pts.items[vi];
                const nm = ulocal_nrms.items[vi];
                const d_s = @max(1e-9 * med_cd, h_bucket * ulocal_ig.items[vi]);
                const pp = if (need_newton and is_const_h)
                    Offset1D.pushSheet(pt, nm, d_s, 1.0, &cand.g_expr, &cand.h_expr, eps_opt)
                else
                    pt.add(nm.scale(d_s));
                const pm = if (need_newton and is_const_h)
                    Offset1D.pushSheet(pt, nm, d_s, -1.0, &cand.g_expr, &cand.h_expr, eps_opt)
                else
                    pt.add(nm.scale(-d_s));

                const i_p = vi * 3;
                pos_arr[i_p + 0] = @floatCast(pp.x);
                pos_arr[i_p + 1] = @floatCast(pp.y);
                pos_arr[i_p + 2] = @floatCast(pp.z);
                pos_arr_f64[i_p + 0] = pp.x;
                pos_arr_f64[i_p + 1] = pp.y;
                pos_arr_f64[i_p + 2] = pp.z;
                nrm_arr[i_p + 0] = @floatCast(nm.x);
                nrm_arr[i_p + 1] = @floatCast(nm.y);
                nrm_arr[i_p + 2] = @floatCast(nm.z);

                const i_m = (lv_cnt + vi) * 3;
                pos_arr[i_m + 0] = @floatCast(pm.x);
                pos_arr[i_m + 1] = @floatCast(pm.y);
                pos_arr[i_m + 2] = @floatCast(pm.z);
                pos_arr_f64[i_m + 0] = pm.x;
                pos_arr_f64[i_m + 1] = pm.y;
                pos_arr_f64[i_m + 2] = pm.z;
                nrm_arr[i_m + 0] = @floatCast(-nm.x);
                nrm_arr[i_m + 1] = @floatCast(-nm.y);
                nrm_arr[i_m + 2] = @floatCast(-nm.z);

                for ([2]Vec3d{ pp, pm }) |q| {
                    if (q.x < tpl_min.x) tpl_min.x = q.x;
                    if (q.y < tpl_min.y) tpl_min.y = q.y;
                    if (q.z < tpl_min.z) tpl_min.z = q.z;
                    if (q.x > tpl_max.x) tpl_max.x = q.x;
                    if (q.y > tpl_max.y) tpl_max.y = q.y;
                    if (q.z > tpl_max.z) tpl_max.z = q.z;
                }
            }
            for (0..lt_cnt) |ti| {
                const tv = ulocal_tris.items[ti];
                idx_arr[ti * 3 + 0] = tv[0];
                idx_arr[ti * 3 + 1] = tv[1];
                idx_arr[ti * 3 + 2] = tv[2];
                const mi = (lt_cnt + ti) * 3;
                const lvc: u32 = @intCast(lv_cnt);
                idx_arr[mi + 0] = lvc + tv[0];
                idx_arr[mi + 1] = lvc + tv[2];
                idx_arr[mi + 2] = lvc + tv[1];
            }

            const inst_slice = bucket_insts[bi].toOwnedSlice(alloc) catch return false;
            errdefer alloc.free(inst_slice);
            const inst_slice_f64 = bucket_insts_f64[bi].toOwnedSlice(alloc) catch return false;
            errdefer alloc.free(inst_slice_f64);
            const inst_cnt = inst_slice.len / 4;
            var ii: usize = 0;
            while (ii < inst_cnt) : (ii += 1) {
                const tx: f64 = inst_slice_f64[ii * 4 + 0];
                const ty: f64 = inst_slice_f64[ii * 4 + 1];
                const tz: f64 = inst_slice_f64[ii * 4 + 2];
                g_bmin.x = @min(g_bmin.x, tx + tpl_min.x);
                g_bmin.y = @min(g_bmin.y, ty + tpl_min.y);
                g_bmin.z = @min(g_bmin.z, tz + tpl_min.z);
                g_bmax.x = @max(g_bmax.x, tx + tpl_max.x);
                g_bmax.y = @max(g_bmax.y, ty + tpl_max.y);
                g_bmax.z = @max(g_bmax.z, tz + tpl_max.z);
            }

            pack.templates.append(alloc, .{
                .positions = pos_arr,
                .positions_f64 = pos_arr_f64,
                .normals = nrm_arr,
                .indices = idx_arr,
                .instances = inst_slice,
                .instances_f64 = inst_slice_f64,
                .allocator = alloc,
            }) catch return false;
            pack.total_verts += @as(u64, 2 * lv_cnt) * inst_cnt;
            pack.total_tris += @as(u64, 2 * lt_cnt) * inst_cnt;
        }
    }

    // Build Boundary Templates (capped at 512 unique non-empty clip signatures, spilling arbitrary curved cells into comp_brep)
    const max_bnd_templates: usize = 512;
    const BndTemplateRec = struct {
        sig_exact: [27]f64,
        h_ref: f64,
        pack_tpl_idx: usize,
        min_pt: Vec3d,
        max_pt: Vec3d,
        local_vol: f64,
        is_empty: bool = false,
        insts: std.ArrayList(f32) = .empty,
        insts_f64: std.ArrayList(f64) = .empty,
    };
    var bnd_recs: std.ArrayList(BndTemplateRec) = .empty;
    defer {
        for (bnd_recs.items) |*br| {
            br.insts.deinit(alloc);
            br.insts_f64.deinit(alloc);
        }
        bnd_recs.deinit(alloc);
    }
    var bnd_sig_map = std.AutoHashMap(u64, usize).init(alloc);
    defer bnd_sig_map.deinit();
    var non_empty_bnd_tpls: usize = 0;

    var u_min = Vec3d.init(1e30, 1e30, 1e30);
    var u_max = Vec3d.init(-1e30, -1e30, -1e30);
    for (ulocal_pts.items) |lp| {
        if (lp.x < u_min.x) u_min.x = lp.x;
        if (lp.y < u_min.y) u_min.y = lp.y;
        if (lp.z < u_min.z) u_min.z = lp.z;
        if (lp.x > u_max.x) u_max.x = lp.x;
        if (lp.y > u_max.y) u_max.y = lp.y;
        if (lp.z > u_max.z) u_max.z = lp.z;
    }
    const sig_off = @min(0.15 * min_p, 2.0 * best_med_t);
    const s_lo = u_min.sub(Vec3d.init(sig_off, sig_off, sig_off));
    const s_hi = u_max.add(Vec3d.init(sig_off, sig_off, sig_off));
    const s_mid = s_lo.add(s_hi).scale(0.5);
    var sig_pts: [27][3]f64 = undefined;
    {
        const sx_vals = [3]f64{ s_lo.x, s_mid.x, s_hi.x };
        const sy_vals = [3]f64{ s_lo.y, s_mid.y, s_hi.y };
        const sz_vals = [3]f64{ s_lo.z, s_mid.z, s_hi.z };
        var si: usize = 0;
        for (sx_vals) |vx| {
            for (sy_vals) |vy| {
                for (sz_vals) |vz| {
                    sig_pts[si] = .{ vx, vy, vz };
                    si += 1;
                }
            }
        }
    }

    const p_pos_cell = alloc.alloc(Vec3d, 2 * lv_cnt) catch return false;
    defer alloc.free(p_pos_cell);
    const p_nrm_cell = alloc.alloc(Vec3d, 2 * lv_cnt) catch return false;
    defer alloc.free(p_nrm_cell);
    const bv_cell = alloc.alloc(f64, 2 * lv_cnt) catch return false;
    defer alloc.free(bv_cell);
    const remap_cell = alloc.alloc(u32, 2 * lv_cnt) catch return false;
    defer alloc.free(remap_cell);
    const tiny_b = 1e-12 * med_cd;

    const b_sig_scale = 1e6 / max_p;
    const sig_tol = 1e-7 * max_p;

    var cuts_cell = std.AutoHashMap(u64, u32).init(alloc);
    defer cuts_cell.deinit();
    var rim_cuts_cell = std.AutoHashMap(u64, u32).init(alloc);
    defer rim_cuts_cell.deinit();
    var cell_brep = BRepSolid.init(alloc, solid_id);
    defer cell_brep.deinit();

    for (boundary_cells.items) |bc| {
        const origin = Vec3d.init(
            @as(f64, @floatFromInt(bc[0])) * per.px,
            @as(f64, @floatFromInt(bc[1])) * per.py,
            @as(f64, @floatFromInt(bc[2])) * per.pz,
        );
        const ch = evalCellCenterH(bc, per, &cand.h_expr, eps_opt);
        const b_idx: usize = if (num_t_buckets <= 1) 0 else @min(num_t_buckets - 1, @as(usize, @intFromFloat(@floor(((ch.h - h_min) / @max(1e-18, h_max - h_min)) * @as(f64, @floatFromInt(num_t_buckets)) * 0.9999))));
        const h_bucket = if (num_t_buckets <= 1)
            0.5 * (h_min + h_max)
        else
            h_min + (@as(f64, @floatFromInt(b_idx)) + 0.5) / @as(f64, @floatFromInt(num_t_buckets)) * (h_max - h_min);

        var sig_vals: [27]f64 = undefined;
        var sig_q: [28]i64 = undefined;
        for (0..27) |si| {
            const sp_pt = Vec3d.init(
                origin.x + sig_pts[si][0],
                origin.y + sig_pts[si][1],
                origin.z + sig_pts[si][2],
            );
            const bv = std.math.clamp(evalClipEff(clip_opt, b_min, b_max, sp_pt), -0.45 * max_p, 0.45 * max_p);
            sig_vals[si] = bv;
            sig_q[si] = @intFromFloat(@round(bv * b_sig_scale));
        }
        sig_q[27] = @intCast(b_idx);
        const sig_hash = std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(&sig_q));

        var matched_rec: ?usize = null;
        if (bnd_sig_map.get(sig_hash)) |cand_rec| {
            const br = &bnd_recs.items[cand_rec];
            var eq = true;
            for (0..27) |si| {
                if (@abs(br.sig_exact[si] - sig_vals[si]) > sig_tol) {
                    eq = false;
                    break;
                }
            }
            if (eq) {
                matched_rec = cand_rec;
            }
        }

        if (matched_rec) |r_idx| {
            const br = &bnd_recs.items[r_idx];
            if (br.is_empty) continue;
            br.insts.appendSlice(alloc, &[_]f32{ @floatCast(origin.x), @floatCast(origin.y), @floatCast(origin.z), 1.0 }) catch return false;
            br.insts_f64.appendSlice(alloc, &[_]f64{ origin.x, origin.y, origin.z, 1.0 }) catch return false;
            g_bmin.x = @min(g_bmin.x, origin.x + br.min_pt.x);
            g_bmin.y = @min(g_bmin.y, origin.y + br.min_pt.y);
            g_bmin.z = @min(g_bmin.z, origin.z + br.min_pt.z);
            g_bmax.x = @max(g_bmax.x, origin.x + br.max_pt.x);
            g_bmax.y = @max(g_bmax.y, origin.y + br.max_pt.y);
            g_bmax.z = @max(g_bmax.z, origin.z + br.max_pt.z);
            exact_vol += br.local_vol * (ch.h / @max(1e-18, br.h_ref));
            continue;
        }

        // Clip this boundary cell via shared Dompierre 3-Tet PrismClipContext
        for (0..lv_cnt) |vi| {
            const pt = origin.add(ulocal_pts.items[vi]);
            const nm = ulocal_nrms.items[vi];
            const delta0 = @max(1e-9 * med_cd, (if (need_newton) evalHalfThickAndGrad(&cand.h_expr, eps_opt, pt).h_eff else h_bucket) * ulocal_ig.items[vi]);
            const pp = if (need_newton) Offset1D.pushSheet(pt, nm, delta0, 1.0, &cand.g_expr, &cand.h_expr, eps_opt) else pt.add(nm.scale(delta0));
            const pm = if (need_newton) Offset1D.pushSheet(pt, nm, delta0, -1.0, &cand.g_expr, &cand.h_expr, eps_opt) else pt.add(nm.scale(-delta0));
            p_pos_cell[2 * vi] = pp;
            p_pos_cell[2 * vi + 1] = pm;
            p_nrm_cell[2 * vi] = nm;
            p_nrm_cell[2 * vi + 1] = nm.scale(-1.0);
            var bvp = evalClipEff(clip_opt, b_min, b_max, pp);
            if (@abs(bvp) < tiny_b) bvp = -tiny_b;
            bv_cell[2 * vi] = bvp;
            var bvm = evalClipEff(clip_opt, b_min, b_max, pm);
            if (@abs(bvm) < tiny_b) bvm = -tiny_b;
            bv_cell[2 * vi + 1] = bvm;
        }

        cell_brep.vertices.clearRetainingCapacity();
        cell_brep.normals.clearRetainingCapacity();
        cell_brep.indices.clearRetainingCapacity();
        cell_brep.triangle_to_topo_id.clearRetainingCapacity();
        cell_brep.triangle_curvatures.clearRetainingCapacity();
        @memset(remap_cell, std.math.maxInt(u32));
        cuts_cell.clearRetainingCapacity();
        rim_cuts_cell.clearRetainingCapacity();

        var c_ctx = PrismClipContext{
            .brep = &cell_brep,
            .remap = remap_cell,
            .is_sbnd = null,
            .cuts = &cuts_cell,
            .rim_cuts = &rim_cuts_cell,
            .p_pos = p_pos_cell,
            .p_nrm = p_nrm_cell,
            .bv = bv_cell,
            .g_e = &cand.g_expr,
            .h_e = &cand.h_expr,
            .eps_opt = eps_opt,
            .c_opt = clip_opt,
            .d_min = b_min,
            .d_max = b_max,
            .cd = med_cd,
            .alloc = alloc,
        };

        for (0..lt_cnt) |ti| {
            const tv = ulocal_tris.items[ti];
            c_ctx.clipPrism(tv[0], tv[1], tv[2], face_id, rim_face_id) catch return false;
        }

        const cb_vc = cell_brep.vertices.items.len;
        const cb_tc = cell_brep.indices.items.len / 3;
        if (cb_vc < 3 or cb_tc == 0) {
            const rec_idx = bnd_recs.items.len;
            bnd_recs.append(alloc, .{
                .sig_exact = sig_vals,
                .h_ref = h_bucket,
                .pack_tpl_idx = 0,
                .min_pt = Vec3d.zero(),
                .max_pt = Vec3d.zero(),
                .local_vol = 0.0,
                .is_empty = true,
            }) catch return false;
            bnd_sig_map.put(sig_hash, rec_idx) catch return false;
            continue;
        }

        // Estimate clipped shell volume accurately via sheet surface area * (h_eff / ||grad g||)
        var cell_vol: f64 = 0.0;
        var lmin = Vec3d.init(1e30, 1e30, 1e30);
        var lmax = Vec3d.init(-1e30, -1e30, -1e30);
        for (0..cb_tc) |t| {
            if (cell_brep.triangle_to_topo_id.items[t].words[0] == face_id.words[0]) {
                const p0 = cell_brep.vertices.items[cell_brep.indices.items[t * 3 + 0]];
                const p1 = cell_brep.vertices.items[cell_brep.indices.items[t * 3 + 1]];
                const p2 = cell_brep.vertices.items[cell_brep.indices.items[t * 3 + 2]];
                const area = 0.5 * (p1.sub(p0)).cross(p2.sub(p0)).length();
                const mc = p0.add(p1).add(p2).scale(1.0 / 3.0);
                var gg: [3]f64 = undefined;
                _ = cand.g_expr.evalGrad3(mc.x, mc.y, mc.z, &gg);
                const gl = @sqrt(gg[0] * gg[0] + gg[1] * gg[1] + gg[2] * gg[2]);
                if (gl > 1e-12 and std.math.isFinite(gl)) {
                    const hm = evalHalfThickAndGrad(&cand.h_expr, eps_opt, mc).h_eff;
                    cell_vol += area * (hm / gl);
                }
            }
        }
        exact_vol += cell_vol;

        if (non_empty_bnd_tpls < max_bnd_templates) {
            const p_arr = alloc.alloc(f32, cb_vc * 3) catch return false;
            errdefer alloc.free(p_arr);
            const p_arr_f64 = alloc.alloc(f64, cb_vc * 3) catch return false;
            errdefer alloc.free(p_arr_f64);
            const n_arr = alloc.alloc(f32, cb_vc * 3) catch return false;
            errdefer alloc.free(n_arr);
            const i_arr = alloc.alloc(u32, cb_tc * 3) catch return false;
            errdefer alloc.free(i_arr);

            for (0..cb_vc) |vi| {
                const lp = cell_brep.vertices.items[vi].sub(origin);
                const ln = cell_brep.normals.items[vi];
                p_arr[vi * 3 + 0] = @floatCast(lp.x);
                p_arr[vi * 3 + 1] = @floatCast(lp.y);
                p_arr[vi * 3 + 2] = @floatCast(lp.z);
                p_arr_f64[vi * 3 + 0] = lp.x;
                p_arr_f64[vi * 3 + 1] = lp.y;
                p_arr_f64[vi * 3 + 2] = lp.z;
                n_arr[vi * 3 + 0] = @floatCast(ln.x);
                n_arr[vi * 3 + 1] = @floatCast(ln.y);
                n_arr[vi * 3 + 2] = @floatCast(ln.z);
                if (lp.x < lmin.x) lmin.x = lp.x;
                if (lp.y < lmin.y) lmin.y = lp.y;
                if (lp.z < lmin.z) lmin.z = lp.z;
                if (lp.x > lmax.x) lmax.x = lp.x;
                if (lp.y > lmax.y) lmax.y = lp.y;
                if (lp.z > lmax.z) lmax.z = lp.z;
            }
            @memcpy(i_arr, cell_brep.indices.items);

            g_bmin.x = @min(g_bmin.x, origin.x + lmin.x);
            g_bmin.y = @min(g_bmin.y, origin.y + lmin.y);
            g_bmin.z = @min(g_bmin.z, origin.z + lmin.z);
            g_bmax.x = @max(g_bmax.x, origin.x + lmax.x);
            g_bmax.y = @max(g_bmax.y, origin.y + lmax.y);
            g_bmax.z = @max(g_bmax.z, origin.z + lmax.z);

            const rec_idx = bnd_recs.items.len;
            const tpl_idx = pack.templates.items.len;
            pack.templates.append(alloc, .{
                .positions = p_arr,
                .positions_f64 = p_arr_f64,
                .normals = n_arr,
                .indices = i_arr,
                .instances = &.{},
                .instances_f64 = &.{},
                .allocator = alloc,
            }) catch return false;

            var rec = BndTemplateRec{
                .sig_exact = sig_vals,
                .h_ref = h_bucket,
                .pack_tpl_idx = tpl_idx,
                .min_pt = lmin,
                .max_pt = lmax,
                .local_vol = cell_vol,
                .is_empty = false,
            };
            rec.insts.appendSlice(alloc, &[_]f32{ @floatCast(origin.x), @floatCast(origin.y), @floatCast(origin.z), 1.0 }) catch return false;
            rec.insts_f64.appendSlice(alloc, &[_]f64{ origin.x, origin.y, origin.z, 1.0 }) catch return false;
            bnd_recs.append(alloc, rec) catch return false;
            bnd_sig_map.put(sig_hash, rec_idx) catch return false;
            non_empty_bnd_tpls += 1;
        } else {
            // Spillover for arbitrarily curved wings/skins beyond template cap: append directly to comp_brep
            const v_base: u32 = @intCast(comp_brep.vertices.items.len);
            for (0..cb_vc) |vi| {
                const wp = cell_brep.vertices.items[vi];
                comp_brep.vertices.append(alloc, wp) catch return false;
                comp_brep.normals.append(alloc, cell_brep.normals.items[vi]) catch return false;
                if (wp.x < g_bmin.x) g_bmin.x = wp.x;
                if (wp.y < g_bmin.y) g_bmin.y = wp.y;
                if (wp.z < g_bmin.z) g_bmin.z = wp.z;
                if (wp.x > g_bmax.x) g_bmax.x = wp.x;
                if (wp.y > g_bmax.y) g_bmax.y = wp.y;
                if (wp.z > g_bmax.z) g_bmax.z = wp.z;
            }
            for (0..cb_tc) |t| {
                comp_brep.addTriangle(
                    v_base + cell_brep.indices.items[t * 3 + 0],
                    v_base + cell_brep.indices.items[t * 3 + 1],
                    v_base + cell_brep.indices.items[t * 3 + 2],
                    cell_brep.triangle_to_topo_id.items[t],
                    .{},
                ) catch return false;
            }
        }
    }

    // Finalize boundary template instance slices
    for (bnd_recs.items) |*br| {
        if (br.is_empty) continue;
        const inst_slice = br.insts.toOwnedSlice(alloc) catch return false;
        errdefer alloc.free(inst_slice);
        const inst_slice_f64 = br.insts_f64.toOwnedSlice(alloc) catch return false;
        const inst_cnt = inst_slice.len / 4;
        var tpl = &pack.templates.items[br.pack_tpl_idx];
        tpl.instances = inst_slice;
        tpl.instances_f64 = inst_slice_f64;
        pack.total_verts += @as(u64, tpl.positions.len / 3) * inst_cnt;
        pack.total_tris += @as(u64, tpl.indices.len / 3) * inst_cnt;
    }

    if (pack.total_tris == 0 and comp_brep.indices.items.len == 0) return false;

    if (g_bmin.x > g_bmax.x) {
        g_bmin = b_min;
        g_bmax = b_max;
    }
    pack.bbox = .{ g_bmin.x, g_bmin.y, g_bmin.z, g_bmax.x, g_bmax.y, g_bmax.z };

    comp_brep.is_exact_medial_shell = true;
    comp_brep.exact_volume_override = exact_vol;

    periodic_pack_store.put(handle, pack) catch {
        pack.deinit();
        return false;
    };
    surface_brep.solid_brep_store.put(handle, comp_brep) catch {
        if (periodic_pack_store.fetchRemove(handle)) |pkv| {
            var p = pkv.value;
            p.deinit();
        }
        return false;
    };
    last_thin_sheet_triggered = true;
    last_folds_before_repair = 0;
    last_folds_after_repair = 0;
    return true;
}

/// Exact scale-invariant Medial-Surface Dual-Offset Shell Mesher.
/// For sub-voxel thin shells `|g| <= h_eff` clipped to `B_eff <= 0`, extracts the single-sided
/// medial surface `g(x) = 0` at `O(1)` resolution, clips canonically to `B_eff <= 0`, and offsets
/// both sheets (`+h_eff` and `-h_eff`) with watertight rim cap quads (`openE == 0`, `nmE == 0`),
/// handling infinitesimal thicknesses (`1e-6 mm`) and arbitrarily large domains cleanly.
fn tryMeshMedialOffsetShell(
    handle: u64,
    solid_id: u32,
    expr_h: u64,
    b_min: Vec3d,
    b_max: Vec3d,
    max_depth: u5,
    qef_reg: f64,
    alloc: std.mem.Allocator,
) bool {
    const expr_ptr = autodiff.getExpressionPtr(expr_h) orelse return false;
    const cands = expr_ptr.extractThinShellCandidates(alloc) catch return false;
    defer {
        for (cands) |*c| c.deinit();
        alloc.free(cands);
    }
    if (cands.len == 0) return false;

    const span_x = @max(1e-12, b_max.x - b_min.x);
    const span_y = @max(1e-12, b_max.y - b_min.y);
    const span_z = @max(1e-12, b_max.z - b_min.z);
    const base_n_f = @as(f64, @floatFromInt(@as(usize, 1) << max_depth));
    const base_cd = @max(1e-12, @sqrt((span_x / base_n_f) * (span_x / base_n_f) + (span_y / base_n_f) * (span_y / base_n_f) + (span_z / base_n_f) * (span_z / base_n_f)));

    // 1. Select candidate whose median physical thickness t_phys = 2 * h_eff / ||grad g||
    //    is sub-voxel (< 1.6 * base_cell_diag) inside the clip envelope, and measure tangent turning
    //    angle to auto-size medial resolution for high-frequency lattices.
    var best_cand_idx: ?usize = null;
    var best_med_t: f64 = 1.6 * base_cd;
    var best_q25_cos: f64 = 1.0;
    const base_dx_step = @max(span_x, @max(span_y, span_z)) / base_n_f;

    for (cands, 0..) |*cand, ci| {
        const clip_opt: ?*const autodiff.Expression = if (cand.clip_expr) |*ce| ce else null;
        const eps_opt: ?*const autodiff.Expression = if (cand.eps_expr) |*ee| ee else null;

        var near_ts: [343]f64 = undefined;
        var near_cnt: usize = 0;
        var all_ts: [343]f64 = undefined;
        var all_cnt: usize = 0;
        var cos_turns: [343]f64 = undefined;
        var cos_cnt: usize = 0;

        for (0..7) |ix| {
            const fx = (@as(f64, @floatFromInt(ix)) + 0.5) / 7.0;
            const px = b_min.x + fx * span_x;
            for (0..7) |iy| {
                const fy = (@as(f64, @floatFromInt(iy)) + 0.5) / 7.0;
                const py = b_min.y + fy * span_y;
                for (0..7) |iz| {
                    const fz = (@as(f64, @floatFromInt(iz)) + 0.5) / 7.0;
                    const pz = b_min.z + fz * span_z;
                    const pt = Vec3d.init(px, py, pz);
                    if (evalClipEff(clip_opt, b_min, b_max, pt) > 0.5 * base_cd) continue;

                    var gg: [3]f64 = undefined;
                    const g_val = cand.g_expr.evalGrad3(px, py, pz, &gg);
                    const g_len = @sqrt(gg[0] * gg[0] + gg[1] * gg[1] + gg[2] * gg[2]);
                    if (!(g_len > 1e-12) or !std.math.isFinite(g_len) or !std.math.isFinite(g_val)) continue;

                    const ht = evalHalfThickAndGrad(&cand.h_expr, eps_opt, pt);
                    if (!(ht.h_eff > 0.0)) continue;

                    const t_phys = 2.0 * ht.h_eff / g_len;
                    if (!std.math.isFinite(t_phys) or t_phys <= 0.0) continue;

                    all_ts[all_cnt] = t_phys;
                    all_cnt += 1;
                    if (@abs(g_val) <= @max(2.5 * ht.h_eff, 0.75 * base_cd * g_len)) {
                        near_ts[near_cnt] = t_phys;
                        near_cnt += 1;

                        const n1 = Vec3d.init(gg[0] / g_len, gg[1] / g_len, gg[2] / g_len);
                        const ref_ax = if (@abs(n1.x) < 0.8) Vec3d.init(1.0, 0.0, 0.0) else Vec3d.init(0.0, 1.0, 0.0);
                        const t_hat = ref_ax.cross(n1).normalize();
                        const p2 = pt.add(t_hat.scale(base_dx_step));
                        var gg2: [3]f64 = undefined;
                        _ = cand.g_expr.evalGrad3(p2.x, p2.y, p2.z, &gg2);
                        const gv2 = Vec3d.init(gg2[0], gg2[1], gg2[2]);
                        const g2_len = gv2.length();
                        if (g2_len > 1e-12 and std.math.isFinite(g2_len)) {
                            cos_turns[cos_cnt] = n1.dot(gv2.scale(1.0 / g2_len));
                            cos_cnt += 1;
                        }
                    }
                }
            }
        }

        const sel_slice = if (near_cnt > 0) near_ts[0..near_cnt] else all_ts[0..all_cnt];
        if (sel_slice.len == 0) continue;
        std.sort.pdq(f64, sel_slice, {}, std.sort.asc(f64));
        const med_t = sel_slice[sel_slice.len / 2];
        if (med_t > 0.0 and med_t < best_med_t) {
            best_med_t = med_t;
            best_cand_idx = ci;
            if (cos_cnt > 0) {
                std.sort.pdq(f64, cos_turns[0..cos_cnt], {}, std.sort.asc(f64));
                best_q25_cos = cos_turns[cos_cnt / 4];
            } else {
                best_q25_cos = 1.0;
            }
        }
    }

    const chosen_ci = best_cand_idx orelse return false;
    const cand = &cands[chosen_ci];
    const clip_opt: ?*const autodiff.Expression = if (cand.clip_expr) |*ce| ce else null;
    const eps_opt: ?*const autodiff.Expression = if (cand.eps_expr) |*ee| ee else null;

    // 1B. Scale-unlimited periodic unit-cell extraction + hybrid GPU-instanced / boundary-clipped lattices
    if (tryMeshPeriodicThinShell(handle, solid_id, cand, b_min, b_max, best_med_t, qef_reg, alloc)) {
        return true;
    }

    // 2. Extract single-sided 2-manifold medial surface g(x) = 0 on uniform DC grid
    //    padded strictly outside [b_min, b_max] so grid-boundary quads get clipped cleanly by B_eff.
    var d_med: u5 = @min(max_depth, 6);
    const min_span = @min(span_x, @min(span_y, span_z));
    const allow_tile = (d_med < 6) and (config.runtime.max_anisotropic_axis_multiplier > 1);
    const thresh = config.runtime.anisotropic_aspect_threshold;
    var rx: usize = if (allow_tile)
        (if (config.runtime.max_anisotropic_axis_multiplier >= 4 and (span_x / min_span) >= 2.0 * thresh) 4 else if ((span_x / min_span) >= thresh) 2 else 1)
    else
        1;
    var ry: usize = if (allow_tile)
        (if (config.runtime.max_anisotropic_axis_multiplier >= 4 and (span_y / min_span) >= 2.0 * thresh) 4 else if ((span_y / min_span) >= thresh) 2 else 1)
    else
        1;
    var rz: usize = if (allow_tile)
        (if (config.runtime.max_anisotropic_axis_multiplier >= 4 and (span_z / min_span) >= 2.0 * thresh) 4 else if ((span_z / min_span) >= thresh) 2 else 1)
    else
        1;

    var custom_iso_n: ?usize = null;
    if (rx == 1 and ry == 1 and rz == 1 and max_depth == 5) {
        if (best_q25_cos < 0.55) {
            d_med = 6;
            custom_iso_n = 40;
        } else if (best_q25_cos < 0.86) {
            d_med = 6;
            custom_iso_n = 36;
        }
    }

    const base_n: usize = @as(usize, 1) << d_med;
    const base_cells = base_n * base_n * base_n;
    while (rx * ry * rz * base_cells > config.runtime.max_anisotropic_grid_cells) {
        const cx = if (rx > 1) span_x / @as(f64, @floatFromInt(rx)) else 1e30;
        const cy = if (ry > 1) span_y / @as(f64, @floatFromInt(ry)) else 1e30;
        const cz = if (rz > 1) span_z / @as(f64, @floatFromInt(rz)) else 1e30;
        if (cx <= cy and cx <= cz and rx > 1) {
            rx /= 2;
        } else if (cy <= cx and cy <= cz and ry > 1) {
            ry /= 2;
        } else if (rz > 1) {
            rz /= 2;
        } else break;
    }

    const nx: usize = if (custom_iso_n) |cn| cn else rx * base_n;
    const ny: usize = if (custom_iso_n) |cn| cn else ry * base_n;
    const nz: usize = if (custom_iso_n) |cn| cn else rz * base_n;

    // Tighten padding dynamically (~2 cells per side) to maximize interior resolution
    const raw_dx_est = span_x / @as(f64, @floatFromInt(if (nx > 6) nx - 4 else nx));
    const raw_dy_est = span_y / @as(f64, @floatFromInt(if (ny > 6) ny - 4 else ny));
    const raw_dz_est = span_z / @as(f64, @floatFromInt(if (nz > 6) nz - 4 else nz));
    const min_raw_d = @max(1e-12, @min(raw_dx_est, @min(raw_dy_est, raw_dz_est)));
    const pad_c: f64 = if (nx > 8 and ny > 8 and nz > 8)
        @min(3.0, @max(2.25, 1.25 + 2.0 * best_med_t / min_raw_d))
    else
        1.75;

    const int_nx = @max(1.0, @as(f64, @floatFromInt(nx)) - 2.0 * pad_c);
    const int_ny = @max(1.0, @as(f64, @floatFromInt(ny)) - 2.0 * pad_c);
    const int_nz = @max(1.0, @as(f64, @floatFromInt(nz)) - 2.0 * pad_c);
    const raw_dx = span_x / int_nx;
    const raw_dy = span_y / int_ny;
    const raw_dz = span_z / int_nz;

    const pad_min = Vec3d.init(
        b_min.x - (pad_c + 0.00137) * raw_dx,
        b_min.y - (pad_c + 0.00173) * raw_dy,
        b_min.z - (pad_c + 0.00197) * raw_dz,
    );
    const pad_max = Vec3d.init(
        b_max.x + (pad_c + 0.00291) * raw_dx,
        b_max.y + (pad_c + 0.00311) * raw_dy,
        b_max.z + (pad_c + 0.00271) * raw_dz,
    );
    const med_dx = (pad_max.x - pad_min.x) / @as(f64, @floatFromInt(nx));
    const med_dy = (pad_max.y - pad_min.y) / @as(f64, @floatFromInt(ny));
    const med_dz = (pad_max.z - pad_min.z) / @as(f64, @floatFromInt(nz));
    const med_cd = @max(1e-12, @sqrt(med_dx * med_dx + med_dy * med_dy + med_dz * med_dz));

    var med_brep = BRepSolid.init(alloc, solid_id);
    defer med_brep.deinit();

    {
        const c_ny = ny + 1;
        const c_nz = nz + 1;
        const total_corners = (nx + 1) * c_ny * c_nz;
        const est_flat_bytes: u64 = @as(u64, total_corners) * 13;
    const want_flat = total_corners <= 320_000 and est_flat_bytes <= config.runtime.max_wasm_memory_bytes / 4;
        const corner_vals: []f64 = if (want_flat) alloc.alloc(f64, total_corners) catch &.{} else &.{};
        defer if (corner_vals.len > 0) alloc.free(corner_vals);
        const corner_valid: []bool = if (want_flat) alloc.alloc(bool, total_corners) catch &.{} else &.{};
        defer if (corner_valid.len > 0) alloc.free(corner_valid);
        if (corner_valid.len > 0) @memset(corner_valid, false);
        const use_flat_corners = want_flat and corner_vals.len == total_corners and corner_valid.len == total_corners;

        const total_cells = nx * ny * nz;
        const want_flat_cells = total_cells <= 320_000;
        const flat_cell_comp: []u32 = if (want_flat_cells) alloc.alloc(u32, total_cells) catch &.{} else &.{};
        defer if (flat_cell_comp.len > 0) alloc.free(flat_cell_comp);
        if (flat_cell_comp.len > 0) @memset(flat_cell_comp, std.math.maxInt(u32));
        const use_flat_cells = want_flat_cells and flat_cell_comp.len == total_cells;

        const tape_pool_len = cand.g_expr.instructions.len * (@as(usize, d_med) + 2);
        const tape_pool: []autodiff.Instruction = if (tape_pool_len > 0) alloc.alloc(autodiff.Instruction, tape_pool_len) catch &.{} else &.{};
        defer if (tape_pool.len > 0) alloc.free(tape_pool);

        var med_ctx = OctreeContext{
            .expr_h = 0,
            .expr_ptr = &cand.g_expr,
            .tape_pool = tape_pool,
            .has_div = cand.g_expr.hasDivOp(),
            .solid_id = solid_id,
            .b_min = pad_min,
            .b_max = pad_max,
            .domain_min = Vec3d.init(-1e30, -1e30, -1e30),
            .domain_max = Vec3d.init(1e30, 1e30, 1e30),
            .dx = med_dx,
            .dy = med_dy,
            .dz = med_dz,
            .max_depth = d_med,
            .grid_nx = nx,
            .grid_ny = ny,
            .grid_nz = nz,
            .flat_ny = c_ny,
            .flat_nz = c_nz,
            .use_flat_corners = use_flat_corners,
            .corner_vals = corner_vals,
            .corner_valid = corner_valid,
            .use_flat_cells = use_flat_cells,
            .flat_cell_comp = flat_cell_comp,
            .qef_reg = qef_reg,
            .alloc = alloc,
            .corner_cache = std.AutoHashMap(u64, f64).init(alloc),
            .edge_cache = std.AutoHashMap(u64, OctreeContext.EdgeCrossing).init(alloc),
            .cell_processed = std.AutoHashMap(u64, void).init(alloc),
            .cell_comp_vert_map = std.AutoHashMap(u64, u32).init(alloc),
            .cell_corner_comp = std.AutoHashMap(u64, u32).init(alloc),
            .vert_qef_rank = .empty,
            .active_leaves = .empty,
            .brep = &med_brep,
            .clip_prune_expr = clip_opt,
            .clip_prune_pad = @max(3.0 * med_cd, 2.5 * best_med_t),
            .smooth_medial_mode = true,
        };
        defer med_ctx.corner_cache.deinit();
        defer med_ctx.edge_cache.deinit();
        defer med_ctx.cell_processed.deinit();
        defer med_ctx.cell_comp_vert_map.deinit();
        defer med_ctx.cell_corner_comp.deinit();
        defer med_ctx.vert_qef_rank.deinit(alloc);
        defer med_ctx.active_leaves.deinit(alloc);

        for (0..rz) |tz| {
            for (0..ry) |ty| {
                for (0..rx) |tx| {
                    med_ctx.subdivideOctree(0, tx, ty, tz, 0);
                }
            }
        }
        if (med_ctx.grad_zero_detected) return false;

        const med_face_id = makeTopoId(solid_id, SUBSHAPE_FACE, 1);
        const leaf_count = med_ctx.active_leaves.items.len;
        for (0..leaf_count) |leaf_i| {
            const leaf = med_ctx.active_leaves.items[leaf_i];
            const ix = leaf[0];
            const iy = leaf[1];
            const iz = leaf[2];

            if (iy > 0 and iz > 0) {
                const f0 = med_ctx.evalCorner(ix, iy, iz);
                const f1 = med_ctx.evalCorner(ix + 1, iy, iz);
                if ((f0 <= 0.0 and f1 > 0.0) or (f0 > 0.0 and f1 <= 0.0)) {
                    const neg_x: usize = if (f0 <= 0.0) 0 else 1;
                    const c0 = med_ctx.getOrCreateCellVertForCorner(ix, iy - 1, iz - 1, neg_x + 2 * 1 + 4 * 1);
                    const c1 = med_ctx.getOrCreateCellVertForCorner(ix, iy, iz - 1, neg_x + 2 * 0 + 4 * 1);
                    const c2 = med_ctx.getOrCreateCellVertForCorner(ix, iy, iz, neg_x + 2 * 0 + 4 * 0);
                    const c3 = med_ctx.getOrCreateCellVertForCorner(ix, iy - 1, iz, neg_x + 2 * 1 + 4 * 0);
                    if (c0 != null and c1 != null and c2 != null and c3 != null) {
                        med_ctx.emitQuad(med_face_id, c0.?, c1.?, c2.?, c3.?, f0 > 0.0);
                    }
                }
            }

            if (ix > 0 and iz > 0) {
                const f0 = med_ctx.evalCorner(ix, iy, iz);
                const f1 = med_ctx.evalCorner(ix, iy + 1, iz);
                if ((f0 <= 0.0 and f1 > 0.0) or (f0 > 0.0 and f1 <= 0.0)) {
                    const neg_y: usize = if (f0 <= 0.0) 0 else 1;
                    const c0 = med_ctx.getOrCreateCellVertForCorner(ix - 1, iy, iz - 1, 1 + 2 * neg_y + 4 * 1);
                    const c1 = med_ctx.getOrCreateCellVertForCorner(ix - 1, iy, iz, 1 + 2 * neg_y + 4 * 0);
                    const c2 = med_ctx.getOrCreateCellVertForCorner(ix, iy, iz, 0 + 2 * neg_y + 4 * 0);
                    const c3 = med_ctx.getOrCreateCellVertForCorner(ix, iy, iz - 1, 0 + 2 * neg_y + 4 * 1);
                    if (c0 != null and c1 != null and c2 != null and c3 != null) {
                        med_ctx.emitQuad(med_face_id, c0.?, c1.?, c2.?, c3.?, f0 > 0.0);
                    }
                }
            }

            if (ix > 0 and iy > 0) {
                const f0 = med_ctx.evalCorner(ix, iy, iz);
                const f1 = med_ctx.evalCorner(ix, iy, iz + 1);
                if ((f0 <= 0.0 and f1 > 0.0) or (f0 > 0.0 and f1 <= 0.0)) {
                    const neg_z: usize = if (f0 <= 0.0) 0 else 1;
                    const c0 = med_ctx.getOrCreateCellVertForCorner(ix - 1, iy - 1, iz, 1 + 2 * 1 + 4 * neg_z);
                    const c1 = med_ctx.getOrCreateCellVertForCorner(ix, iy - 1, iz, 0 + 2 * 1 + 4 * neg_z);
                    const c2 = med_ctx.getOrCreateCellVertForCorner(ix, iy, iz, 0 + 2 * 0 + 4 * neg_z);
                    const c3 = med_ctx.getOrCreateCellVertForCorner(ix - 1, iy, iz, 1 + 2 * 0 + 4 * neg_z);
                    if (c0 != null and c1 != null and c2 != null and c3 != null) {
                        med_ctx.emitQuad(med_face_id, c0.?, c1.?, c2.?, c3.?, f0 > 0.0);
                    }
                }
            }
        }
        last_pruned_nodes = med_ctx.pruned_nodes;
        last_evaluated_leaves = med_ctx.evaluated_leaves;
    }

    const med_v_count = med_brep.vertices.items.len;
    const med_tri_count = med_brep.indices.items.len / 3;
    if (med_v_count < 3 or med_tri_count == 0) return false;

    // 2B. Safety check: abort to standard DC if opposing offset sheets would self-merge/collide
    var checked: usize = 0;
    var failed: usize = 0;
    const stride = @max(@as(usize, 1), med_v_count / 64);
    var probe_vi: usize = 0;
    while (probe_vi < med_v_count and checked < 64) : (probe_vi += stride) {
        const pt = med_brep.vertices.items[probe_vi];
        if (evalClipEff(clip_opt, b_min, b_max, pt) > 0.0) continue;
        var gg: [3]f64 = undefined;
        _ = cand.g_expr.evalGrad3(pt.x, pt.y, pt.z, &gg);
        const g_len = @sqrt(gg[0] * gg[0] + gg[1] * gg[1] + gg[2] * gg[2]);
        if (!(g_len > 1e-12) or !std.math.isFinite(g_len)) continue;
        const ht = evalHalfThickAndGrad(&cand.h_expr, eps_opt, pt);
        if (!(ht.h_eff > 0.0)) continue;

        const n_hat = Vec3d.init(gg[0] / g_len, gg[1] / g_len, gg[2] / g_len);
        const d_probe = 1.15 * (ht.h_eff / g_len);
        const p_plus = pt.add(n_hat.scale(d_probe));
        const p_minus = pt.add(n_hat.scale(-d_probe));
        var gp: [3]f64 = undefined;
        var gm: [3]f64 = undefined;
        const vp = cand.g_expr.evalGrad3(p_plus.x, p_plus.y, p_plus.z, &gp);
        const vm = cand.g_expr.evalGrad3(p_minus.x, p_minus.y, p_minus.z, &gm);
        const gp_v = Vec3d.init(gp[0], gp[1], gp[2]);
        const gm_v = Vec3d.init(gm[0], gm[1], gm[2]);
        const gp_len = gp_v.length();
        const gm_len = gm_v.length();

        checked += 1;
        if (vp <= 0.25 * ht.h_eff or vm >= -0.25 * ht.h_eff or
            (gp_len > 1e-12 and gp_v.dot(n_hat) < 0.20 * gp_len) or
            (gm_len > 1e-12 and gm_v.dot(n_hat) < 0.20 * gm_len))
        {
            failed += 1;
        }
    }
    if (checked > 0 and failed * 100 > checked * 15) {
        return false;
    }

    // Compute area-weighted medial vertex normals for crease fallback
    const med_v_nrm = alloc.alloc(Vec3d, med_v_count) catch return false;
    defer alloc.free(med_v_nrm);
    @memset(med_v_nrm, Vec3d.zero());
    for (0..med_tri_count) |t| {
        const va = med_brep.indices.items[t * 3 + 0];
        const vb = med_brep.indices.items[t * 3 + 1];
        const vc = med_brep.indices.items[t * 3 + 2];
        const pa = med_brep.vertices.items[va];
        const pb = med_brep.vertices.items[vb];
        const pc = med_brep.vertices.items[vc];
        const fnrm = pb.sub(pa).cross(pc.sub(pa));
        med_v_nrm[va] = med_v_nrm[va].add(fnrm);
        med_v_nrm[vb] = med_v_nrm[vb].add(fnrm);
        med_v_nrm[vc] = med_v_nrm[vc].add(fnrm);
    }
    for (0..med_v_count) |vi| {
        if (med_v_nrm[vi].normSq() > 1e-24) {
            med_v_nrm[vi] = med_v_nrm[vi].normalize();
        } else {
            med_v_nrm[vi] = med_brep.normals.items[vi];
        }
    }

    // 3. Offset EVERY padded medial vertex FIRST into a closed prism slab (p_plus at 2*vi, p_minus at 2*vi+1)
    const prism_pos = alloc.alloc(Vec3d, 2 * med_v_count) catch return false;
    defer alloc.free(prism_pos);
    const prism_nrm = alloc.alloc(Vec3d, 2 * med_v_count) catch return false;
    defer alloc.free(prism_nrm);
    const b_vals = alloc.alloc(f64, 2 * med_v_count) catch return false;
    defer alloc.free(b_vals);

    const tiny_b = 1e-12 * med_cd;
    const far_pad_thresh = 2.5 * best_med_t + 1.5 * med_cd;
    for (0..med_v_count) |vi| {
        const pt = med_brep.vertices.items[vi];
        const b_med = evalClipEff(clip_opt, b_min, b_max, pt);
        if (b_med > far_pad_thresh) {
            prism_pos[2 * vi] = pt;
            prism_pos[2 * vi + 1] = pt;
            prism_nrm[2 * vi] = med_v_nrm[vi];
            prism_nrm[2 * vi + 1] = med_v_nrm[vi].scale(-1.0);
            b_vals[2 * vi] = b_med;
            b_vals[2 * vi + 1] = b_med;
            continue;
        }
        var gg: [3]f64 = undefined;
        _ = cand.g_expr.evalGrad3(pt.x, pt.y, pt.z, &gg);
        const gv = Vec3d.init(gg[0], gg[1], gg[2]);
        const g_len = gv.length();
        const m_nrm = med_v_nrm[vi];
        const n_hat = if (g_len > 1e-12 and std.math.isFinite(g_len) and (gv.dot(m_nrm) / g_len) > 0.7)
            gv.scale(1.0 / g_len)
        else if (m_nrm.normSq() > 1e-24)
            m_nrm.normalize()
        else
            Vec3d.init(0.0, 0.0, 1.0);

        const ht = evalHalfThickAndGrad(&cand.h_expr, eps_opt, pt);
        const denom_g = if (g_len > 1e-12) g_len else 1.0;
        const delta0 = @max(1e-9 * med_cd, ht.h_eff / denom_g);

        const p_plus = Offset1D.pushSheet(pt, n_hat, delta0, 1.0, &cand.g_expr, &cand.h_expr, eps_opt);
        const p_minus = Offset1D.pushSheet(pt, n_hat, delta0, -1.0, &cand.g_expr, &cand.h_expr, eps_opt);

        prism_pos[2 * vi] = p_plus;
        prism_nrm[2 * vi] = n_hat;
        prism_pos[2 * vi + 1] = p_minus;
        prism_nrm[2 * vi + 1] = n_hat.scale(-1.0);

        var bv_p = evalClipEff(clip_opt, b_min, b_max, p_plus);
        if (@abs(bv_p) < tiny_b) bv_p = -tiny_b;
        b_vals[2 * vi] = bv_p;

        var bv_m = evalClipEff(clip_opt, b_min, b_max, p_minus);
        if (@abs(bv_m) < tiny_b) bv_m = -tiny_b;
        b_vals[2 * vi + 1] = bv_m;
    }

    // 4. Conformal Dompierre 3-Tet Prism Clipping against B_eff(x) <= 0
    var brep = BRepSolid.init(alloc, solid_id);
    errdefer brep.deinit();

    const vert_remap = alloc.alloc(u32, 2 * med_v_count) catch return false;
    defer alloc.free(vert_remap);
    @memset(vert_remap, std.math.maxInt(u32));

    var is_sheet_bnd_vert: std.ArrayList(bool) = .empty;
    defer is_sheet_bnd_vert.deinit(alloc);

    var edge_cut_map = std.AutoHashMap(u64, u32).init(alloc);
    defer edge_cut_map.deinit();

    const face_id = makeTopoId(solid_id, SUBSHAPE_FACE, 1);
    const rim_face_id = makeTopoId(solid_id, SUBSHAPE_FACE, 2);

    var clip_ctx = PrismClipContext{
        .brep = &brep,
        .remap = vert_remap,
        .is_sbnd = &is_sheet_bnd_vert,
        .cuts = &edge_cut_map,
        .p_pos = prism_pos,
        .p_nrm = prism_nrm,
        .bv = b_vals,
        .g_e = &cand.g_expr,
        .h_e = &cand.h_expr,
        .eps_opt = eps_opt,
        .c_opt = clip_opt,
        .d_min = b_min,
        .d_max = b_max,
        .cd = med_cd,
        .alloc = alloc,
    };

    for (0..med_tri_count) |t| {
        const va = med_brep.indices.items[t * 3 + 0];
        const vb = med_brep.indices.items[t * 3 + 1];
        const vc = med_brep.indices.items[t * 3 + 2];
        clip_ctx.clipPrism(va, vb, vc, face_id, rim_face_id) catch return false;
    }

    cleanManifoldNeedlesAndSlivers(alloc, &brep, med_cd, null);

    const out_v_cnt = brep.vertices.items.len;
    if (out_v_cnt < 3 or brep.indices.items.len == 0) return false;

    // Polish vertex normals on sheet-boundary shared vertices while preserving exact ±n̂ on interior
    // sheet vertices and exact ∇B_eff on cut rim interior vertices
    const accum_n = alloc.alloc(Vec3d, out_v_cnt) catch return false;
    defer alloc.free(accum_n);
    @memset(accum_n, Vec3d.zero());
    const out_tri_cnt = brep.indices.items.len / 3;
    for (0..out_tri_cnt) |t| {
        const idx0 = brep.indices.items[t * 3 + 0];
        const idx1 = brep.indices.items[t * 3 + 1];
        const idx2 = brep.indices.items[t * 3 + 2];
        const fnrm = brep.vertices.items[idx1].sub(brep.vertices.items[idx0]).cross(brep.vertices.items[idx2].sub(brep.vertices.items[idx0]));
        accum_n[idx0] = accum_n[idx0].add(fnrm);
        accum_n[idx1] = accum_n[idx1].add(fnrm);
        accum_n[idx2] = accum_n[idx2].add(fnrm);
    }
    for (0..out_v_cnt) |vi| {
        if (vi >= is_sheet_bnd_vert.items.len or !is_sheet_bnd_vert.items[vi]) continue;
        if (accum_n[vi].normSq() > 1e-24) {
            brep.normals.items[vi] = accum_n[vi].normalize();
        }
    }
    compactUnusedVertices(alloc, &brep);

    brep.is_exact_medial_shell = true;
    surface_brep.solid_brep_store.put(handle, brep) catch return false;
    last_thin_sheet_triggered = true;
    last_folds_before_repair = 0;
    last_folds_after_repair = 0;
    return true;
}

fn meshImplicitSolidOctree(
    handle: u64,
    solid_id: u32,
    expr_h: u64,
    b_min: Vec3d,
    b_max: Vec3d,
    max_depth: u5,
    qef_reg: f64,
    fold_repair_iters: usize,
    alloc: std.mem.Allocator,
) void {
    if (tryMeshMedialOffsetShell(handle, solid_id, expr_h, b_min, b_max, max_depth, qef_reg, alloc)) {
        return;
    }
    const base_n: usize = @as(usize, 1) << max_depth;

    // Aspect-balanced root tiling: when a domain is anisotropic, tile up to
    // `max_anisotropic_axis_multiplier` (<= 4) root octrees along the long axes so leaf voxels stay
    // well-resolved on elongated models/combs without exceeding `max_anisotropic_grid_cells`.
    const span_x = @max(1e-9, b_max.x - b_min.x);
    const span_y = @max(1e-9, b_max.y - b_min.y);
    const span_z = @max(1e-9, b_max.z - b_min.z);
    const min_span = @min(span_x, @min(span_y, span_z));
    const allow_tile = (max_depth < 6) and (config.runtime.max_anisotropic_axis_multiplier > 1);
    const thresh = config.runtime.anisotropic_aspect_threshold;
    var rx: usize = if (allow_tile)
        (if (config.runtime.max_anisotropic_axis_multiplier >= 4 and (span_x / min_span) >= 2.0 * thresh) 4 else if ((span_x / min_span) >= thresh) 2 else 1)
    else
        1;
    var ry: usize = if (allow_tile)
        (if (config.runtime.max_anisotropic_axis_multiplier >= 4 and (span_y / min_span) >= 2.0 * thresh) 4 else if ((span_y / min_span) >= thresh) 2 else 1)
    else
        1;
    var rz: usize = if (allow_tile)
        (if (config.runtime.max_anisotropic_axis_multiplier >= 4 and (span_z / min_span) >= 2.0 * thresh) 4 else if ((span_z / min_span) >= thresh) 2 else 1)
    else
        1;

    const base_cells = base_n * base_n * base_n;
    while (rx * ry * rz * base_cells > config.runtime.max_anisotropic_grid_cells) {
        const cx = if (rx > 1) span_x / @as(f64, @floatFromInt(rx)) else 1e30;
        const cy = if (ry > 1) span_y / @as(f64, @floatFromInt(ry)) else 1e30;
        const cz = if (rz > 1) span_z / @as(f64, @floatFromInt(rz)) else 1e30;
        if (cx <= cy and cx <= cz and rx > 1) {
            rx /= 2;
        } else if (cy <= cx and cy <= cz and ry > 1) {
            ry /= 2;
        } else if (rz > 1) {
            rz /= 2;
        } else break;
    }

    const nx: usize = rx * base_n;
    const ny: usize = ry * base_n;
    const nz: usize = rz * base_n;

    // Pad domain by 1 raw cell per axis so domain boundary planes become well-conditioned interior crossings.
    const raw_dx = span_x / @as(f64, @floatFromInt(nx));
    const raw_dy = span_y / @as(f64, @floatFromInt(ny));
    const raw_dz = span_z / @as(f64, @floatFromInt(nz));

    const pad_min = Vec3d.init(b_min.x - raw_dx, b_min.y - raw_dy, b_min.z - raw_dz);
    const pad_max = Vec3d.init(b_max.x + raw_dx, b_max.y + raw_dy, b_max.z + raw_dz);

    const dx = (pad_max.x - pad_min.x) / @as(f64, @floatFromInt(nx));
    const dy = (pad_max.y - pad_min.y) / @as(f64, @floatFromInt(ny));
    const dz = (pad_max.z - pad_min.z) / @as(f64, @floatFromInt(nz));

    const c_ny = ny + 1;
    const c_nz = nz + 1;
    const total_corners = (nx + 1) * c_ny * c_nz;
    const est_flat_bytes: u64 = @as(u64, total_corners) * 13;
    const want_flat = total_corners <= 320_000 and est_flat_bytes <= config.runtime.max_wasm_memory_bytes / 4;
    const corner_vals: []f64 = if (want_flat) alloc.alloc(f64, total_corners) catch &.{} else &.{};
    defer if (corner_vals.len > 0) alloc.free(corner_vals);
    const corner_valid: []bool = if (want_flat) alloc.alloc(bool, total_corners) catch &.{} else &.{};
    defer if (corner_valid.len > 0) alloc.free(corner_valid);
    if (corner_valid.len > 0) @memset(corner_valid, false);
    const use_flat_corners = want_flat and corner_vals.len == total_corners and corner_valid.len == total_corners;
    const total_cells = nx * ny * nz;
    const want_flat_cells = total_cells <= 320_000;
    const flat_cell_comp: []u32 = if (want_flat_cells) alloc.alloc(u32, total_cells) catch &.{} else &.{};
    defer if (flat_cell_comp.len > 0) alloc.free(flat_cell_comp);
    if (flat_cell_comp.len > 0) @memset(flat_cell_comp, std.math.maxInt(u32));
    const use_flat_cells = want_flat_cells and flat_cell_comp.len == total_cells;

    const expr_ptr = autodiff.getExpressionPtr(expr_h);
    const has_div = if (expr_ptr) |ep| ep.hasDivOp() else true;
    const tape_pool_len: usize = if (expr_ptr) |ep| ep.instructions.len * (@as(usize, max_depth) + 2) else 0;
    const tape_pool: []autodiff.Instruction = if (tape_pool_len > 0) alloc.alloc(autodiff.Instruction, tape_pool_len) catch &.{} else &.{};
    defer if (tape_pool.len > 0) alloc.free(tape_pool);
    last_tape_shortened_ops = 0;

    var brep = BRepSolid.init(alloc, solid_id);

    var ctx = OctreeContext{
        .expr_h = expr_h,
        .expr_ptr = expr_ptr,
        .tape_pool = tape_pool,
        .has_div = has_div,
        .solid_id = solid_id,
        .b_min = pad_min,
        .b_max = pad_max,
        .domain_min = b_min,
        .domain_max = b_max,
        .dx = dx,
        .dy = dy,
        .dz = dz,
        .max_depth = max_depth,
        .grid_nx = nx,
        .grid_ny = ny,
        .grid_nz = nz,
        .flat_ny = c_ny,
        .flat_nz = c_nz,
        .use_flat_corners = use_flat_corners,
        .corner_vals = corner_vals,
        .corner_valid = corner_valid,
        .use_flat_cells = use_flat_cells,
        .flat_cell_comp = flat_cell_comp,
        .qef_reg = qef_reg,
        .alloc = alloc,
        .corner_cache = std.AutoHashMap(u64, f64).init(alloc),
        .edge_cache = std.AutoHashMap(u64, OctreeContext.EdgeCrossing).init(alloc),
        .cell_processed = std.AutoHashMap(u64, void).init(alloc),
        .cell_comp_vert_map = std.AutoHashMap(u64, u32).init(alloc),
        .cell_corner_comp = std.AutoHashMap(u64, u32).init(alloc),
        .vert_qef_rank = .empty,
        .active_leaves = .empty,
        .brep = &brep,
    };
    defer ctx.corner_cache.deinit();
    defer ctx.edge_cache.deinit();
    defer ctx.cell_processed.deinit();
    defer ctx.cell_comp_vert_map.deinit();
    defer ctx.cell_corner_comp.deinit();
    defer ctx.vert_qef_rank.deinit(alloc);
    defer ctx.active_leaves.deinit(alloc);
    ctx.initKeeterPipeline();
    defer ctx.deinitKeeterPipeline();

    // 1. Adaptive Octree subdivision with Interval Arithmetic pruning + tape shortening across root tiles
    for (0..rz) |tz| {
        for (0..ry) |ty| {
            for (0..rx) |tx| {
                ctx.subdivideOctree(0, tx, ty, tz, 0);
            }
        }
    }

    last_pruned_nodes = ctx.pruned_nodes;
    last_evaluated_leaves = ctx.evaluated_leaves;
    last_domain_clipped_corners = ctx.domain_clipped_corners;
    last_singularities_filtered = ctx.singularities_filtered;

    if (config.fuel_exhausted or last_implicit_status == ERR_FUEL_EXCEEDED) {
        last_implicit_status = ERR_FUEL_EXCEEDED;
        brep.deinit();
        return;
    }

    if (ctx.grad_zero_detected) {
        last_implicit_status = ERR_IMPLICIT_GRAD_ZERO;
        brep.deinit();
        return;
    }

    // Automatic sub-voxel thin-sheet recovery for general non-abs_smooth fields: if coarse uniform
    // corners missed thin walls or trapped opposing front/back faces inside single voxels, retry
    // cleanly at uniform max_depth + 1 (capped at 6) so watertight openE == 0 is preserved.
    if (max_depth < 6 and (ctx.thin_sheet_missed_cells >= 2 or ctx.thin_sheet_opposing_cells >= 16)) {
        last_thin_sheet_triggered = true;
        brep.deinit();
        const fine_d: u5 = @intCast(@min(@as(u32, max_depth) + 1, 6));
        meshImplicitSolidOctree(handle, solid_id, expr_h, b_min, b_max, fine_d, qef_reg, fold_repair_iters, alloc);
        return;
    }

    const face_id = makeTopoId(solid_id, SUBSHAPE_FACE, 1);

    // 2. Connect manifold dual vertices across sign-changing interior grid edges along +X, +Y, +Z.
    //    Each incident cell is queried by the local corner index (0..7) of the edge's NEGATIVE endpoint
    //    so disjoint inside components never merge into 4-manifold bowtie pinch edges.
    const leaf_count = ctx.active_leaves.items.len;
    for (0..leaf_count) |leaf_i| {
        if (!config.consumeFuel(1)) {
            last_implicit_status = ERR_FUEL_EXCEEDED;
            brep.deinit();
            return;
        }
        if (brep.indices.items.len / 3 >= config.runtime.max_output_triangles) {
            config.noteBudgetClamped("max_output_triangles cap reached in octree dual contouring");
            break;
        }
        const leaf = ctx.active_leaves.items[leaf_i];
        const ix = leaf[0];
        const iy = leaf[1];
        const iz = leaf[2];

        // +X edge at (ix..ix+1, iy, iz), shared by cells (ix, iy-1, iz-1), (ix, iy, iz-1), (ix, iy, iz), (ix, iy-1, iz)
        if (iy > 0 and iz > 0) {
            const f0 = ctx.evalCorner(ix, iy, iz);
            const f1 = ctx.evalCorner(ix + 1, iy, iz);
            if ((f0 <= 0.0 and f1 > 0.0) or (f0 > 0.0 and f1 <= 0.0)) {
                const neg_x: usize = if (f0 <= 0.0) 0 else 1;
                const c0 = ctx.getOrCreateCellVertForCorner(ix, iy - 1, iz - 1, neg_x + 2 * 1 + 4 * 1);
                const c1 = ctx.getOrCreateCellVertForCorner(ix, iy, iz - 1, neg_x + 2 * 0 + 4 * 1);
                const c2 = ctx.getOrCreateCellVertForCorner(ix, iy, iz, neg_x + 2 * 0 + 4 * 0);
                const c3 = ctx.getOrCreateCellVertForCorner(ix, iy - 1, iz, neg_x + 2 * 1 + 4 * 0);
                if (c0 != null and c1 != null and c2 != null and c3 != null) {
                    ctx.emitQuad(face_id, c0.?, c1.?, c2.?, c3.?, f0 > 0.0);
                }
            }
        }

        // +Y edge at (ix, iy..iy+1, iz), shared by cells (ix-1, iy, iz-1), (ix-1, iy, iz), (ix, iy, iz), (ix, iy, iz-1)
        if (ix > 0 and iz > 0) {
            const f0 = ctx.evalCorner(ix, iy, iz);
            const f1 = ctx.evalCorner(ix, iy + 1, iz);
            if ((f0 <= 0.0 and f1 > 0.0) or (f0 > 0.0 and f1 <= 0.0)) {
                const neg_y: usize = if (f0 <= 0.0) 0 else 1;
                const c0 = ctx.getOrCreateCellVertForCorner(ix - 1, iy, iz - 1, 1 + 2 * neg_y + 4 * 1);
                const c1 = ctx.getOrCreateCellVertForCorner(ix - 1, iy, iz, 1 + 2 * neg_y + 4 * 0);
                const c2 = ctx.getOrCreateCellVertForCorner(ix, iy, iz, 0 + 2 * neg_y + 4 * 0);
                const c3 = ctx.getOrCreateCellVertForCorner(ix, iy, iz - 1, 0 + 2 * neg_y + 4 * 1);
                if (c0 != null and c1 != null and c2 != null and c3 != null) {
                    ctx.emitQuad(face_id, c0.?, c1.?, c2.?, c3.?, f0 > 0.0);
                }
            }
        }

        // +Z edge at (ix, iy, iz..iz+1), shared by cells (ix-1, iy-1, iz), (ix, iy-1, iz), (ix, iy, iz), (ix-1, iy, iz)
        if (ix > 0 and iy > 0) {
            const f0 = ctx.evalCorner(ix, iy, iz);
            const f1 = ctx.evalCorner(ix, iy, iz + 1);
            if ((f0 <= 0.0 and f1 > 0.0) or (f0 > 0.0 and f1 <= 0.0)) {
                const neg_z: usize = if (f0 <= 0.0) 0 else 1;
                const c0 = ctx.getOrCreateCellVertForCorner(ix - 1, iy - 1, iz, 1 + 2 * 1 + 4 * neg_z);
                const c1 = ctx.getOrCreateCellVertForCorner(ix, iy - 1, iz, 0 + 2 * 1 + 4 * neg_z);
                const c2 = ctx.getOrCreateCellVertForCorner(ix, iy, iz, 0 + 2 * 0 + 4 * neg_z);
                const c3 = ctx.getOrCreateCellVertForCorner(ix - 1, iy, iz, 1 + 2 * 0 + 4 * neg_z);
                if (c0 != null and c1 != null and c2 != null and c3 != null) {
                    ctx.emitQuad(face_id, c0.?, c1.?, c2.?, c3.?, f0 > 0.0);
                }
            }
        }
    }

    // 2B. Conformal sharp-edge ridge recovery on any remaining sub-voxel bevel edges
    ctx.recoverSubVoxelSharpEdges(face_id);

    // 2C. P0 Field-guided fold & needle repair (f64 exact-AD mdc-repair)
    ctx.repairFoldedAndNeedleTriangles(fold_repair_iters);

    // 2D. 2-manifold crease-alignment flips and link-condition needle collapses
    ctx.alignSharpCreasesAndCollapseNeedles();

    surface_brep.solid_brep_store.put(handle, brep) catch {};
}

const ADAPT_INVALID_VERT: u32 = std.math.maxInt(u32);
const ADAPT_MAX_NODES: usize = 120_000;

const AdaptNode = struct {
    is_leaf: bool = true,
    depth: u5 = 0,
    corner_mask: u8 = 0,
    vert_idx: u32 = ADAPT_INVALID_VERT,
    children: [8]u32 = .{ 0, 0, 0, 0, 0, 0, 0, 0 },
};

const AdaptiveOctreeBuilder = struct {
    ctx: *OctreeContext,
    nodes: std.ArrayList(AdaptNode),
    min_depth: u5,
    max_depth: u5,
    adapt_tol: f64,
    face_id: surface_brep.TopoId,
    leaf_count: usize = 0,

    fn packAdaptCornerKey(x: f64, y: f64, z: f64) u64 {
        const qx: i64 = @intFromFloat(@round(x * 1e6));
        const qy: i64 = @intFromFloat(@round(y * 1e6));
        const qz: i64 = @intFromFloat(@round(z * 1e6));
        var buf: [24]u8 = undefined;
        std.mem.writeInt(i64, buf[0..8], qx, .little);
        std.mem.writeInt(i64, buf[8..16], qy, .little);
        std.mem.writeInt(i64, buf[16..24], qz, .little);
        return std.hash.Wyhash.hash(0, &buf);
    }

    fn evalCellCorners(self: *AdaptiveOctreeBuilder, cmin: Vec3d, cmax: Vec3d, out_f: *[8]f64) u8 {
        var mask: u8 = 0;
        var miss_ci: [8]usize = undefined;
        var miss_key: [8]u64 = undefined;
        var miss_p: [8][3]f64 = undefined;
        var miss_n: usize = 0;

        for (0..8) |ci| {
            const x = if ((ci & 1) != 0) cmax.x else cmin.x;
            const y = if ((ci & 2) != 0) cmax.y else cmin.y;
            const z = if ((ci & 4) != 0) cmax.z else cmin.z;
            const ck = packAdaptCornerKey(x, y, z);
            if (self.ctx.corner_cache.get(ck)) |fv| {
                out_f[ci] = fv;
                if (fv <= 0.0) mask |= (@as(u8, 1) << @as(u3, @intCast(ci)));
            } else {
                miss_ci[miss_n] = ci;
                miss_key[miss_n] = ck;
                miss_p[miss_n] = .{ x, y, z };
                miss_n += 1;
            }
        }

        var off: usize = 0;
        while (off < miss_n) : (off += 4) {
            const cnt = @min(4, miss_n - off);
            var xs = [4]f64{ 0, 0, 0, 0 };
            var ys = [4]f64{ 0, 0, 0, 0 };
            var zs = [4]f64{ 0, 0, 0, 0 };
            for (0..cnt) |j| {
                xs[j] = miss_p[off + j][0];
                ys[j] = miss_p[off + j][1];
                zs[j] = miss_p[off + j][2];
            }
            const res = self.ctx.evalBoundedBatch4(xs, ys, zs, cnt);
            for (0..cnt) |j| {
                const ci = miss_ci[off + j];
                const fv = res[j];
                out_f[ci] = fv;
                if (fv <= 0.0) mask |= (@as(u8, 1) << @as(u3, @intCast(ci)));
                self.ctx.corner_cache.put(miss_key[off + j], fv) catch {};
            }
        }
        return mask;
    }

    fn tryBuildLeaf(self: *AdaptiveOctreeBuilder, depth: u5, cmin: Vec3d, cmax: Vec3d, mask: u8, corner_f: *const [8]f64, force_leaf: bool) ?u32 {
        if (mask == 0 or mask == 0xFF) return null;

        const edges = [12][2]usize{
            .{ 0, 1 }, .{ 2, 3 }, .{ 4, 5 }, .{ 6, 7 },
            .{ 0, 2 }, .{ 1, 3 }, .{ 4, 6 }, .{ 5, 7 },
            .{ 0, 4 }, .{ 1, 5 }, .{ 2, 6 }, .{ 3, 7 },
        };
        var edge_pts: [12]Vec3d = undefined;
        var edge_nrms: [12]Vec3d = undefined;
        var crossing_count: usize = 0;

        for (edges) |e| {
            const fa = corner_f[e[0]];
            const fb = corner_f[e[1]];
            if ((fa <= 0.0 and fb > 0.0) or (fa > 0.0 and fb <= 0.0)) {
                const pa = Vec3d.init(
                    if ((e[0] & 1) != 0) cmax.x else cmin.x,
                    if ((e[0] & 2) != 0) cmax.y else cmin.y,
                    if ((e[0] & 4) != 0) cmax.z else cmin.z,
                );
                const pb = Vec3d.init(
                    if ((e[1] & 1) != 0) cmax.x else cmin.x,
                    if ((e[1] & 2) != 0) cmax.y else cmin.y,
                    if ((e[1] & 4) != 0) cmax.z else cmin.z,
                );
                const mid_e = pa.add(pb).scale(0.5);
                const ek = packAdaptCornerKey(mid_e.x, mid_e.y, mid_e.z) ^ (@as(u64, depth) *% 0x9E3779B97F4A7C15);
                if (self.ctx.edge_cache.get(ek)) |cached| {
                    edge_pts[crossing_count] = cached.pos;
                    edge_nrms[crossing_count] = cached.nrm;
                    crossing_count += 1;
                    continue;
                }
                const pk = self.ctx.findEdgeZeroCrossing(pa, pb, fa, fb);
                var g: [3]f64 = undefined;
                const nk = self.ctx.evalSurfaceNormalWithTieNudge(pk, pa, pb, &g) orelse {
                    if (force_leaf) self.ctx.grad_zero_detected = true;
                    return null;
                };
                self.ctx.edge_cache.put(ek, .{ .pos = pk, .nrm = nk }) catch {};
                edge_pts[crossing_count] = pk;
                edge_nrms[crossing_count] = nk;
                crossing_count += 1;
            }
        }
        if (crossing_count == 0) return null;

        if (!force_leaf) {
            // Check whether cell is smooth/planar enough to stop subdividing early:
            // 1. Must have a single connected inside-corner component
            var visited: u8 = 0;
            var comps: usize = 0;
            for (0..8) |c| {
                const bit = @as(u8, 1) << @as(u3, @intCast(c));
                if ((mask & bit) != 0 and (visited & bit) == 0) {
                    comps += 1;
                    if (comps > 1) return null;
                    var q: [8]usize = undefined;
                    var qh: usize = 0;
                    var qt: usize = 0;
                    q[qt] = c;
                    qt += 1;
                    visited |= bit;
                    while (qh < qt) {
                        const cur = q[qh];
                        qh += 1;
                        inline for ([3]usize{ 1, 2, 4 }) |fl| {
                            const nb = cur ^ fl;
                            const nbit = @as(u8, 1) << @as(u3, @intCast(nb));
                            if ((mask & nbit) != 0 and (visited & nbit) == 0) {
                                visited |= nbit;
                                q[qt] = nb;
                                qt += 1;
                            }
                        }
                    }
                }
            }

            // 2. Normal spread check (reject early stop on sharp creases/corners)
            var avg_n = Vec3d.zero();
            for (0..crossing_count) |k| avg_n = avg_n.add(edge_nrms[k]);
            avg_n = avg_n.normalize();
            for (0..crossing_count) |k| {
                if (edge_nrms[k].dot(avg_n) < 0.90) return null;
            }

            // 3. Evaluate candidate QEF vertex and verify residual <= adapt_tol
            const saved_vlen = self.ctx.brep.vertices.items.len;
            const saved_rlen = self.ctx.vert_qef_rank.items.len;
            const v_idx = self.ctx.solveComponentVertex(cmin, cmax, edge_pts[0..crossing_count], edge_nrms[0..crossing_count]);
            const v_pos = self.ctx.brep.vertices.items[v_idx];
            const rank = self.ctx.vert_qef_rank.items[v_idx];
            var qef_sq: f64 = 0.0;
            for (0..crossing_count) |k| {
                const d = edge_nrms[k].dot(v_pos.sub(edge_pts[k]));
                qef_sq += d * d;
            }
            const rms = @sqrt(qef_sq / @as(f64, @floatFromInt(crossing_count)));
            const f_err = @abs(self.ctx.evalBoundedPoint(v_pos.x, v_pos.y, v_pos.z));
            if (rank >= 2 or rms > self.adapt_tol or f_err > self.adapt_tol) {
                // Roll back vertex and subdivide further
                self.ctx.brep.vertices.items.len = saved_vlen;
                self.ctx.brep.normals.items.len = saved_vlen;
                self.ctx.vert_qef_rank.items.len = saved_rlen;
                return null;
            }
            const node_idx: u32 = @intCast(self.nodes.items.len);
            self.nodes.append(self.ctx.alloc, .{
                .is_leaf = true,
                .depth = depth,
                .corner_mask = mask,
                .vert_idx = v_idx,
            }) catch return null;
            self.leaf_count += 1;
            return node_idx;
        }

        const v_idx = self.ctx.solveComponentVertex(cmin, cmax, edge_pts[0..crossing_count], edge_nrms[0..crossing_count]);
        const node_idx: u32 = @intCast(self.nodes.items.len);
        self.nodes.append(self.ctx.alloc, .{
            .is_leaf = true,
            .depth = depth,
            .corner_mask = mask,
            .vert_idx = v_idx,
        }) catch return null;
        self.leaf_count += 1;
        return node_idx;
    }

    fn buildNode(self: *AdaptiveOctreeBuilder, depth: u5, cmin: Vec3d, cmax: Vec3d, tape_off: usize) u32 {
        if (self.ctx.grad_zero_detected) return 0;
        if (!config.consumeFuel(1)) {
            last_implicit_status = ERR_FUEL_EXCEEDED;
            return 0;
        }
        if (self.leaf_count >= config.runtime.max_active_leaves) {
            config.noteBudgetClamped("max_active_leaves cap reached in adaptive octree");
            return 0;
        }
        if (self.nodes.items.len >= ADAPT_MAX_NODES + 8192) return 0;

        const box_intervals = [3]Interval{
            Interval.init(cmin.x, cmax.x),
            Interval.init(cmin.y, cmax.y),
            Interval.init(cmin.z, cmax.z),
        };
        var shortened_expr: autodiff.Expression = undefined;
        var next_tape_off = tape_off;
        var use_shortened = false;
        const ia_bounds = if (self.ctx.expr_ptr) |ep| blk: {
            if (tape_off + ep.instructions.len <= self.ctx.tape_pool.len) {
                const sr = ep.evalIntervalAndShorten(&box_intervals, self.ctx.tape_pool[tape_off .. tape_off + ep.instructions.len]);
                if (sr.len > 0 and sr.len <= ep.instructions.len) {
                    shortened_expr = .{ .instructions = self.ctx.tape_pool[tape_off .. tape_off + sr.len], .allocator = ep.allocator };
                    next_tape_off = tape_off + sr.len;
                    use_shortened = true;
                    if (sr.len < ep.instructions.len) last_tape_shortened_ops += (ep.instructions.len - sr.len);
                }
                break :blk sr.interval;
            }
            break :blk ep.evalInterval(&box_intervals);
        } else autodiff.expr_eval_interval(self.ctx.expr_h, &box_intervals);
        const raw_bounds = if (depth <= 3 and self.ctx.reg_tape_opt != null) blk: {
            const af_iv = autodiff.slice_eval.evalRegTapeAffine(&self.ctx.reg_tape_opt.?, &box_intervals);
            const lo = @max(ia_bounds.min, af_iv.min);
            const hi = @min(ia_bounds.max, af_iv.max);
            break :blk if (lo <= hi and std.math.isFinite(lo) and std.math.isFinite(hi)) Interval.init(lo, hi) else ia_bounds;
        } else ia_bounds;

        const dx_min = @max(self.ctx.domain_min.x - cmax.x, cmin.x - self.ctx.domain_max.x);
        const dy_min = @max(self.ctx.domain_min.y - cmax.y, cmin.y - self.ctx.domain_max.y);
        const dz_min = @max(self.ctx.domain_min.z - cmax.z, cmin.z - self.ctx.domain_max.z);
        const d_dom_min = @max(dx_min, @max(dy_min, dz_min));

        const dx_max = @max(self.ctx.domain_min.x - cmin.x, cmax.x - self.ctx.domain_max.x);
        const dy_max = @max(self.ctx.domain_min.y - cmin.y, cmax.y - self.ctx.domain_max.y);
        const dz_max = @max(self.ctx.domain_min.z - cmin.z, cmax.z - self.ctx.domain_max.z);
        const d_dom_max = @max(dx_max, @max(dy_max, dz_max));

        const f_min = @max(raw_bounds.min, d_dom_min);
        const f_max = @max(raw_bounds.max, d_dom_max);

        if (f_min <= 0.0) self.ctx.any_negative_sampled = true;
        const adapt_tau: f64 = 1e-9 * @min(1.0, self.ctx.cellDiag());
        if (f_min > adapt_tau or f_max < -adapt_tau) {
            self.ctx.pruned_nodes += 1;
            return 0;
        }

        const prev_expr = self.ctx.expr_ptr;
        if (use_shortened) self.ctx.expr_ptr = &shortened_expr;
        defer self.ctx.expr_ptr = prev_expr;

        if (depth >= self.min_depth or self.nodes.items.len + 16 >= ADAPT_MAX_NODES) {
            var corner_f: [8]f64 = undefined;
            const mask = self.evalCellCorners(cmin, cmax, &corner_f);
            const at_max = (depth >= self.max_depth) or (self.nodes.items.len + 16 >= ADAPT_MAX_NODES);
            if (at_max) {
                return self.tryBuildLeaf(depth, cmin, cmax, mask, &corner_f, true) orelse 0;
            }
            if (mask != 0 and mask != 0xFF) {
                var pv_ok = true;
                if (self.ctx.reg_tape_opt) |*rt| {
                    const pv = autodiff.slice_eval.checkPlantingaVegterCone(rt, &box_intervals);
                    if (!pv.acute_cone and !pv.is_crease) pv_ok = false;
                }
                if (pv_ok) {
                    if (self.tryBuildLeaf(depth, cmin, cmax, mask, &corner_f, false)) |leaf_id| {
                        return leaf_id;
                    }
                }
            }
        }

        // Reserve internal node slot before recursing
        const my_idx: u32 = @intCast(self.nodes.items.len);
        self.nodes.append(self.ctx.alloc, .{
            .is_leaf = false,
            .depth = depth,
        }) catch return 0;

        const mid = cmin.add(cmax).scale(0.5);
        var any_child = false;
        var ch: [8]u32 = .{ 0, 0, 0, 0, 0, 0, 0, 0 };
        for (0..8) |ci| {
            const sub_min = Vec3d.init(
                if ((ci & 1) != 0) mid.x else cmin.x,
                if ((ci & 2) != 0) mid.y else cmin.y,
                if ((ci & 4) != 0) mid.z else cmin.z,
            );
            const sub_max = Vec3d.init(
                if ((ci & 1) != 0) cmax.x else mid.x,
                if ((ci & 2) != 0) cmax.y else mid.y,
                if ((ci & 4) != 0) cmax.z else mid.z,
            );
            const cid = self.buildNode(depth + 1, sub_min, sub_max, next_tape_off);
            ch[ci] = cid;
            if (cid != 0) any_child = true;
        }
        if (!any_child) return 0;
        self.nodes.items[my_idx].children = ch;
        return my_idx;
    }

    inline fn childOrSelf(self: *const AdaptiveOctreeBuilder, n_idx: u32, c: usize) u32 {
        if (n_idx == 0) return 0;
        const n = self.nodes.items[n_idx];
        return if (n.is_leaf) n_idx else n.children[c];
    }

    fn cellProc(self: *AdaptiveOctreeBuilder, n_idx: u32) void {
        if (n_idx == 0) return;
        const n = self.nodes.items[n_idx];
        if (n.is_leaf) return;
        const ch = n.children;
        for (ch) |c| self.cellProc(c);

        // 12 interior faces
        const x_faces = [4][2]usize{ .{ 0, 1 }, .{ 2, 3 }, .{ 4, 5 }, .{ 6, 7 } };
        const y_faces = [4][2]usize{ .{ 0, 2 }, .{ 1, 3 }, .{ 4, 6 }, .{ 5, 7 } };
        const z_faces = [4][2]usize{ .{ 0, 4 }, .{ 1, 5 }, .{ 2, 6 }, .{ 3, 7 } };
        for (x_faces) |f| self.faceProc(ch[f[0]], ch[f[1]], 0);
        for (y_faces) |f| self.faceProc(ch[f[0]], ch[f[1]], 1);
        for (z_faces) |f| self.faceProc(ch[f[0]], ch[f[1]], 2);

        // 6 interior edges
        self.edgeProc(ch[0], ch[2], ch[6], ch[4], 0);
        self.edgeProc(ch[1], ch[3], ch[7], ch[5], 0);
        self.edgeProc(ch[0], ch[4], ch[5], ch[1], 1);
        self.edgeProc(ch[2], ch[6], ch[7], ch[3], 1);
        self.edgeProc(ch[0], ch[1], ch[3], ch[2], 2);
        self.edgeProc(ch[4], ch[5], ch[7], ch[6], 2);
    }

    fn faceProc(self: *AdaptiveOctreeBuilder, n0: u32, n1: u32, dir: u2) void {
        if (n0 == 0 or n1 == 0) return;
        if (self.nodes.items[n0].is_leaf and self.nodes.items[n1].is_leaf) return;

        if (dir == 0) {
            self.faceProc(self.childOrSelf(n0, 1), self.childOrSelf(n1, 0), 0);
            self.faceProc(self.childOrSelf(n0, 3), self.childOrSelf(n1, 2), 0);
            self.faceProc(self.childOrSelf(n0, 5), self.childOrSelf(n1, 4), 0);
            self.faceProc(self.childOrSelf(n0, 7), self.childOrSelf(n1, 6), 0);

            self.edgeProc(self.childOrSelf(n0, 1), self.childOrSelf(n0, 5), self.childOrSelf(n1, 4), self.childOrSelf(n1, 0), 1);
            self.edgeProc(self.childOrSelf(n0, 3), self.childOrSelf(n0, 7), self.childOrSelf(n1, 6), self.childOrSelf(n1, 2), 1);
            self.edgeProc(self.childOrSelf(n0, 1), self.childOrSelf(n1, 0), self.childOrSelf(n1, 2), self.childOrSelf(n0, 3), 2);
            self.edgeProc(self.childOrSelf(n0, 5), self.childOrSelf(n1, 4), self.childOrSelf(n1, 6), self.childOrSelf(n0, 7), 2);
        } else if (dir == 1) {
            self.faceProc(self.childOrSelf(n0, 2), self.childOrSelf(n1, 0), 1);
            self.faceProc(self.childOrSelf(n0, 3), self.childOrSelf(n1, 1), 1);
            self.faceProc(self.childOrSelf(n0, 6), self.childOrSelf(n1, 4), 1);
            self.faceProc(self.childOrSelf(n0, 7), self.childOrSelf(n1, 5), 1);

            self.edgeProc(self.childOrSelf(n0, 2), self.childOrSelf(n1, 0), self.childOrSelf(n1, 4), self.childOrSelf(n0, 6), 0);
            self.edgeProc(self.childOrSelf(n0, 3), self.childOrSelf(n1, 1), self.childOrSelf(n1, 5), self.childOrSelf(n0, 7), 0);
            self.edgeProc(self.childOrSelf(n0, 2), self.childOrSelf(n0, 3), self.childOrSelf(n1, 1), self.childOrSelf(n1, 0), 2);
            self.edgeProc(self.childOrSelf(n0, 6), self.childOrSelf(n0, 7), self.childOrSelf(n1, 5), self.childOrSelf(n1, 4), 2);
        } else {
            self.faceProc(self.childOrSelf(n0, 4), self.childOrSelf(n1, 0), 2);
            self.faceProc(self.childOrSelf(n0, 5), self.childOrSelf(n1, 1), 2);
            self.faceProc(self.childOrSelf(n0, 6), self.childOrSelf(n1, 2), 2);
            self.faceProc(self.childOrSelf(n0, 7), self.childOrSelf(n1, 3), 2);

            self.edgeProc(self.childOrSelf(n0, 4), self.childOrSelf(n0, 6), self.childOrSelf(n1, 2), self.childOrSelf(n1, 0), 0);
            self.edgeProc(self.childOrSelf(n0, 5), self.childOrSelf(n0, 7), self.childOrSelf(n1, 3), self.childOrSelf(n1, 1), 0);
            self.edgeProc(self.childOrSelf(n0, 4), self.childOrSelf(n1, 0), self.childOrSelf(n1, 1), self.childOrSelf(n0, 5), 1);
            self.edgeProc(self.childOrSelf(n0, 6), self.childOrSelf(n1, 2), self.childOrSelf(n1, 3), self.childOrSelf(n0, 7), 1);
        }
    }

    fn edgeProc(self: *AdaptiveOctreeBuilder, n0: u32, n1: u32, n2: u32, n3: u32, dir: u2) void {
        if (n0 == 0 or n1 == 0 or n2 == 0 or n3 == 0) return;
        const ns = [4]u32{ n0, n1, n2, n3 };
        const a0 = self.nodes.items[n0];
        const a1 = self.nodes.items[n1];
        const a2 = self.nodes.items[n2];
        const a3 = self.nodes.items[n3];

        if (a0.is_leaf and a1.is_leaf and a2.is_leaf and a3.is_leaf) {
            const verts = [4]u32{ a0.vert_idx, a1.vert_idx, a2.vert_idx, a3.vert_idx };
            for (verts) |vv| if (vv == ADAPT_INVALID_VERT) return;

            // Find deepest leaf to read the minimal shared edge sign change
            const depths = [4]u5{ a0.depth, a1.depth, a2.depth, a3.depth };
            var best_i: usize = 0;
            for (1..4) |i| {
                if (depths[i] > depths[best_i]) best_i = i;
            }
            const edge_corners = [3][4][2]u3{
                .{ .{ 6, 7 }, .{ 4, 5 }, .{ 0, 1 }, .{ 2, 3 } }, // dir == 0 (+X)
                .{ .{ 5, 7 }, .{ 1, 3 }, .{ 0, 2 }, .{ 4, 6 } }, // dir == 1 (+Y)
                .{ .{ 3, 7 }, .{ 2, 6 }, .{ 0, 4 }, .{ 1, 5 } }, // dir == 2 (+Z)
            };
            const ec = edge_corners[dir][best_i];
            const mask = self.nodes.items[ns[best_i]].corner_mask;
            const s0 = (mask & (@as(u8, 1) << ec[0])) != 0;
            const s1 = (mask & (@as(u8, 1) << ec[1])) != 0;
            if (s0 == s1) return;

            const flip = !s0;
            // Deduplicate adjacent identical coarse leaves (emits 1 triangle on mixed-depth transition, 2 for quad)
            var uniq: [4]u32 = undefined;
            var ulen: usize = 0;
            for (0..4) |i| {
                const v = verts[i];
                if (ulen == 0 or uniq[ulen - 1] != v) {
                    uniq[ulen] = v;
                    ulen += 1;
                }
            }
            if (ulen >= 2 and uniq[ulen - 1] == uniq[0]) ulen -= 1;

            if (ulen == 4) {
                self.ctx.emitQuad(self.face_id, uniq[0], uniq[1], uniq[2], uniq[3], flip);
            } else if (ulen == 3) {
                const brep = self.ctx.brep;
                const alloc = self.ctx.alloc;
                if (!flip) {
                    brep.indices.appendSlice(alloc, &[_]u32{ uniq[0], uniq[1], uniq[2] }) catch return;
                } else {
                    brep.indices.appendSlice(alloc, &[_]u32{ uniq[0], uniq[2], uniq[1] }) catch return;
                }
                brep.triangle_to_topo_id.append(alloc, self.face_id) catch return;
            }
            return;
        }

        if (dir == 0) {
            self.edgeProc(self.childOrSelf(n0, 6), self.childOrSelf(n1, 4), self.childOrSelf(n2, 0), self.childOrSelf(n3, 2), 0);
            self.edgeProc(self.childOrSelf(n0, 7), self.childOrSelf(n1, 5), self.childOrSelf(n2, 1), self.childOrSelf(n3, 3), 0);
        } else if (dir == 1) {
            self.edgeProc(self.childOrSelf(n0, 5), self.childOrSelf(n1, 1), self.childOrSelf(n2, 0), self.childOrSelf(n3, 4), 1);
            self.edgeProc(self.childOrSelf(n0, 7), self.childOrSelf(n1, 3), self.childOrSelf(n2, 2), self.childOrSelf(n3, 6), 1);
        } else {
            self.edgeProc(self.childOrSelf(n0, 3), self.childOrSelf(n1, 2), self.childOrSelf(n2, 0), self.childOrSelf(n3, 1), 2);
            self.edgeProc(self.childOrSelf(n0, 7), self.childOrSelf(n1, 6), self.childOrSelf(n2, 4), self.childOrSelf(n3, 5), 2);
        }
    }
};

fn meshImplicitSolidAdaptiveOctree(
    handle: u64,
    solid_id: u32,
    expr_h: u64,
    b_min: Vec3d,
    b_max: Vec3d,
    min_depth: u5,
    max_depth: u5,
    adapt_tol: f64,
    qef_reg: f64,
    fold_repair_iters: usize,
    alloc: std.mem.Allocator,
) void {
    if (tryMeshMedialOffsetShell(handle, solid_id, expr_h, b_min, b_max, max_depth, qef_reg, alloc)) {
        return;
    }
    const span_x = @max(1e-9, b_max.x - b_min.x);
    const span_y = @max(1e-9, b_max.y - b_min.y);
    const span_z = @max(1e-9, b_max.z - b_min.z);
    const pad_scale = 1.0 / @as(f64, @floatFromInt(@as(usize, 1) << min_depth));
    const pad_min = Vec3d.init(b_min.x - span_x * pad_scale, b_min.y - span_y * pad_scale, b_min.z - span_z * pad_scale);
    const pad_max = Vec3d.init(b_max.x + span_x * pad_scale, b_max.y + span_y * pad_scale, b_max.z + span_z * pad_scale);
    const fine_n = @as(f64, @floatFromInt(@as(usize, 1) << max_depth));

    const expr_ptr = autodiff.getExpressionPtr(expr_h);
    const has_div = if (expr_ptr) |ep| ep.hasDivOp() else true;
    const tape_pool_len: usize = if (expr_ptr) |ep| ep.instructions.len * (@as(usize, max_depth) + 2) else 0;
    const tape_pool: []autodiff.Instruction = if (tape_pool_len > 0) alloc.alloc(autodiff.Instruction, tape_pool_len) catch &.{} else &.{};
    defer if (tape_pool.len > 0) alloc.free(tape_pool);
    last_tape_shortened_ops = 0;
    last_adaptive_leaves = 0;

    var brep = BRepSolid.init(alloc, solid_id);
    var ctx = OctreeContext{
        .expr_h = expr_h,
        .expr_ptr = expr_ptr,
        .tape_pool = tape_pool,
        .has_div = has_div,
        .solid_id = solid_id,
        .b_min = pad_min,
        .b_max = pad_max,
        .domain_min = b_min,
        .domain_max = b_max,
        .dx = (pad_max.x - pad_min.x) / fine_n,
        .dy = (pad_max.y - pad_min.y) / fine_n,
        .dz = (pad_max.z - pad_min.z) / fine_n,
        .max_depth = max_depth,
        .grid_nx = @as(usize, 1) << max_depth,
        .grid_ny = @as(usize, 1) << max_depth,
        .grid_nz = @as(usize, 1) << max_depth,
        .flat_ny = 0,
        .flat_nz = 0,
        .use_flat_corners = false,
        .corner_vals = &.{},
        .corner_valid = &.{},
        .qef_reg = qef_reg,
        .alloc = alloc,
        .corner_cache = std.AutoHashMap(u64, f64).init(alloc),
        .edge_cache = std.AutoHashMap(u64, OctreeContext.EdgeCrossing).init(alloc),
        .cell_processed = std.AutoHashMap(u64, void).init(alloc),
        .cell_comp_vert_map = std.AutoHashMap(u64, u32).init(alloc),
        .cell_corner_comp = std.AutoHashMap(u64, u32).init(alloc),
        .vert_qef_rank = .empty,
        .active_leaves = .empty,
        .brep = &brep,
    };
    defer ctx.corner_cache.deinit();
    defer ctx.edge_cache.deinit();
    defer ctx.cell_processed.deinit();
    defer ctx.cell_comp_vert_map.deinit();
    defer ctx.cell_corner_comp.deinit();
    defer ctx.vert_qef_rank.deinit(alloc);
    defer ctx.active_leaves.deinit(alloc);
    ctx.initKeeterPipeline();
    defer ctx.deinitKeeterPipeline();

    const face_id = makeTopoId(solid_id, SUBSHAPE_FACE, 1);
    var builder = AdaptiveOctreeBuilder{
        .ctx = &ctx,
        .nodes = .empty,
        .min_depth = min_depth,
        .max_depth = max_depth,
        .adapt_tol = adapt_tol,
        .face_id = face_id,
    };
    defer builder.nodes.deinit(alloc);
    // Index 0 is sentinel empty node
    builder.nodes.append(alloc, .{}) catch {
        brep.deinit();
        return;
    };

    const root_idx = builder.buildNode(0, pad_min, pad_max, 0);
    last_pruned_nodes = ctx.pruned_nodes;
    last_evaluated_leaves = builder.leaf_count;
    last_adaptive_leaves = builder.leaf_count;

    if (config.fuel_exhausted or last_implicit_status == ERR_FUEL_EXCEEDED) {
        last_implicit_status = ERR_FUEL_EXCEEDED;
        brep.deinit();
        return;
    }

    if (ctx.grad_zero_detected) {
        last_implicit_status = ERR_IMPLICIT_GRAD_ZERO;
        brep.deinit();
        return;
    }

    // Automatic sub-voxel thin-sheet recovery for general non-abs_smooth fields: if coarse uniform
    // corners missed thin walls or trapped opposing front/back faces inside single voxels, retry
    // cleanly at uniform max_depth + 1 (capped at 6) so watertight openE == 0 is preserved.
    if (max_depth < 6 and (ctx.thin_sheet_missed_cells >= 2 or ctx.thin_sheet_opposing_cells >= 16)) {
        last_thin_sheet_triggered = true;
        brep.deinit();
        const fine_d: u5 = @intCast(@min(@as(u32, max_depth) + 1, 6));
        meshImplicitSolidOctree(handle, solid_id, expr_h, b_min, b_max, fine_d, qef_reg, fold_repair_iters, alloc);
        return;
    }

    if (root_idx != 0) {
        builder.cellProc(root_idx);
    }

    ctx.repairFoldedAndNeedleTriangles(fold_repair_iters);
    ctx.alignSharpCreasesAndCollapseNeedles();
    surface_brep.solid_brep_store.put(handle, brep) catch {};
}

/// Lazily populates `brep.triangle_curvatures` for an implicit solid (`0b10`) on demand
/// when a downstream probe or shell predicate explicitly reads `k_min/k_max/k_gauss/k_mean`.
pub fn ensureImplicitCurvatures(handle: u64, brep: *BRepSolid) void {
    if (brep.triangle_curvatures.items.len > 0) return;
    const solid = implicit_store.get(handle) orelse return;
    const tri_total = brep.indices.items.len / 3;
    if (tri_total == 0) return;

    const span_min = @min(
        @max(1e-9, solid.bbox_max.x - solid.bbox_min.x),
        @min(@max(1e-9, solid.bbox_max.y - solid.bbox_min.y), @max(1e-9, solid.bbox_max.z - solid.bbox_min.z)),
    );
    const grid_n = @as(f64, @floatFromInt(@as(usize, 1) << solid.octree_depth));
    const h_fd = 0.05 * (span_min / grid_n);

    brep.triangle_curvatures.ensureTotalCapacity(brep.allocator, tri_total) catch {};
    for (0..tri_total) |t| {
        const p0 = brep.vertices.items[brep.indices.items[t * 3]];
        const p1 = brep.vertices.items[brep.indices.items[t * 3 + 1]];
        const p2 = brep.vertices.items[brep.indices.items[t * 3 + 2]];
        const c = p0.add(p1).add(p2).scale(1.0 / 3.0);
        brep.triangle_curvatures.append(brep.allocator, levelSetCurvature(solid.scalar_expr_h, c, h_fd)) catch {};
    }
}

/// Curvature of the implicit surface through `p` (Goldman 2005):
///   K = gᵀ adj(H) g / |g|⁴,   H_m = (gᵀ H g − |g|² tr H) / (2 |g|³),   k_{1,2} = H_m ± sqrt(H_m² − K)
pub fn levelSetCurvature(expr_h: u64, p: Vec3d, h: f64) surface_brep.FaceCurvature {
    var g: [3]f64 = .{ 0, 0, 0 };
    _ = autodiff.expr_eval(expr_h, &[3]f64{ p.x, p.y, p.z }, 3, &g);
    var hess: [3][3]f64 = undefined;
    const base = [3]f64{ p.x, p.y, p.z };
    for (0..3) |i| {
        var xp = base;
        var xm = base;
        xp[i] += h;
        xm[i] -= h;
        var gp: [3]f64 = .{ 0, 0, 0 };
        var gm: [3]f64 = .{ 0, 0, 0 };
        _ = autodiff.expr_eval(expr_h, &xp, 3, &gp);
        _ = autodiff.expr_eval(expr_h, &xm, 3, &gm);
        for (0..3) |j| hess[i][j] = (gp[j] - gm[j]) / (2.0 * h);
    }
    // Symmetrise
    for (0..3) |i| for (i + 1..3) |j| {
        const s = 0.5 * (hess[i][j] + hess[j][i]);
        hess[i][j] = s;
        hess[j][i] = s;
    };
    const g2 = g[0] * g[0] + g[1] * g[1] + g[2] * g[2];
    if (!(g2 > 1e-24) or !std.math.isFinite(g2)) return .{};
    const gn = @sqrt(g2);

    const a = hess[0][0];
    const b = hess[0][1];
    const cc = hess[0][2];
    const d = hess[1][1];
    const e = hess[1][2];
    const f = hess[2][2];
    const A00 = d * f - e * e;
    const A11 = a * f - cc * cc;
    const A22 = a * d - b * b;
    const A01 = cc * e - b * f;
    const A02 = b * e - cc * d;
    const A12 = b * cc - a * e;
    const gadjg = g[0] * g[0] * A00 + g[1] * g[1] * A11 + g[2] * g[2] * A22 +
        2.0 * (g[0] * g[1] * A01 + g[0] * g[2] * A02 + g[1] * g[2] * A12);
    const k_gauss = gadjg / (g2 * g2);

    var gHg: f64 = 0.0;
    for (0..3) |i| for (0..3) |j| {
        gHg += g[i] * hess[i][j] * g[j];
    };
    const k_mean = (gHg - g2 * (a + d + f)) / (2.0 * g2 * gn);
    const disc = @sqrt(@max(0.0, k_mean * k_mean - k_gauss));
    if (!std.math.isFinite(k_gauss) or !std.math.isFinite(k_mean)) return .{};
    return .{ .k_min = k_mean - disc, .k_max = k_mean + disc, .k_gauss = k_gauss, .k_mean = k_mean };
}

test "levelSetCurvature: sphere K = 1/R^2, |H| = 1/R; cylinder K = 0" {
    const sph = autodiff.expr_compile("x^2 + y^2 + z^2 - 25.0", 22);
    defer autodiff.expr_free(sph);
    const ks = levelSetCurvature(sph, Vec3d.init(3.0, 0.0, 4.0), 1e-3);
    try std.testing.expectApproxEqAbs(@as(f64, 1.0 / 25.0), ks.k_gauss, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 1.0 / 5.0), @abs(ks.k_mean), 1e-6);

    const cyl = autodiff.expr_compile("x^2 + y^2 - 16.0", 16);
    defer autodiff.expr_free(cyl);
    const kc = levelSetCurvature(cyl, Vec3d.init(4.0, 0.0, 7.0), 1e-3);
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), kc.k_gauss, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 1.0 / 8.0), @abs(kc.k_mean), 1e-6);
}

test "Interval-pruned Octree Dual Contouring, QEF vertex placement, and ERR_IMPLICIT_GRAD_ZERO" {
    // 1. Sphere x^2 + y^2 + z^2 - 100 <= 0 (R = 10) inside [-15, 15]^3
    const sphere_expr = autodiff.expr_compile("x^2 + y^2 + z^2 - 100.0", 23);
    defer autodiff.expr_free(sphere_expr);

    const bbox = [_]f64{ -15.0, -15.0, -15.0, 15.0, 15.0, 15.0 };
    const h = solid_implicit_field_WithParams(sphere_expr, &bbox, 4, 1e-4);
    try std.testing.expect(h != 0);
    defer {
        _ = implicit_store.remove(h);
        if (surface_brep.solid_brep_store.fetchRemove(h)) |kv| {
            var s = kv.value;
            s.deinit();
        }
    }

    // Verify Interval Arithmetic pruned empty outer octants in O(1) time
    try std.testing.expect(last_pruned_nodes > 0);
    try std.testing.expect(last_evaluated_leaves < (16 * 16 * 16));

    // Verify QEF placed dual vertices accurately onto the sphere surface (r ~ 10.0)
    const mesh = surface_brep.solid_brep_store.getPtr(h).?;
    try std.testing.expect(mesh.vertices.items.len > 20);
    try std.testing.expect(mesh.indices.items.len > 60);

    for (mesh.vertices.items) |v| {
        const r = @sqrt(v.x * v.x + v.y * v.y + v.z * v.z);
        try std.testing.expectApproxEqAbs(@as(f64, 10.0), r, 0.35);
    }

    // 2. Degenerate zero-gradient field on zero isosurface x = 0 -> ERR_IMPLICIT_GRAD_ZERO (0x0502)
    // For F(x) = x^3 * x^2 = x^5, F(-1) = -1 < 0 and F(1) = +1 > 0, and at the zero crossing x = 0, ||grad F|| = 5*x^4 = 0 < 1e-12
    const degen_expr = autodiff.expr_compile("x^3 * x^2", 9);
    defer autodiff.expr_free(degen_expr);
    const bbox_degen = [_]f64{ -1.0, -1.0, -1.0, 1.0, 1.0, 1.0 };
    const h_degen = solid_implicit_field_WithParams(degen_expr, &bbox_degen, 3, 1e-4);
    try std.testing.expectEqual(@as(u64, 0), h_degen);
    try std.testing.expectEqual(ERR_IMPLICIT_GRAD_ZERO, last_implicit_status);
}

test "Watertight manifold twisted torus across z_c sweep (zero non-manifold pinch edges, zero buried vertices)" {
    const zc_vals = [_][]const u8{
        "r_intersect(r_intersect(abs_smooth(((sqrt(x^2 + y^2 + 1e-4) - 24.0) * x + (z - 5.0) * y) / sqrt(x^2 + y^2 + 1e-4), 1e-3) - 7.5, abs_smooth(((z - 5.0) * x - (sqrt(x^2 + y^2 + 1e-4) - 24.0) * y) / sqrt(x^2 + y^2 + 1e-4), 1e-3) - 7.5), 0.0 - z)",
        "r_intersect(r_intersect(abs_smooth(((sqrt(x^2 + y^2 + 1e-4) - 24.0) * x + (z - 8.5) * y) / sqrt(x^2 + y^2 + 1e-4), 1e-3) - 7.5, abs_smooth(((z - 8.5) * x - (sqrt(x^2 + y^2 + 1e-4) - 24.0) * y) / sqrt(x^2 + y^2 + 1e-4), 1e-3) - 7.5), 0.0 - z)",
        "r_intersect(r_intersect(abs_smooth(((sqrt(x^2 + y^2 + 1e-4) - 24.0) * x + (z - 16.0) * y) / sqrt(x^2 + y^2 + 1e-4), 1e-3) - 7.5, abs_smooth(((z - 16.0) * x - (sqrt(x^2 + y^2 + 1e-4) - 24.0) * y) / sqrt(x^2 + y^2 + 1e-4), 1e-3) - 7.5), 0.0 - z)",
    };
    const bbox = [_]f64{ -38.0, -38.0, 0.0, 38.0, 38.0, 22.0 };

    for (zc_vals, 0..) |expr_str, idx| {
        const expr_h = autodiff.expr_compile(expr_str.ptr, expr_str.len);
        const h = solid_implicit_field_WithParams(expr_h, &bbox, 4, 1e-4);
        try std.testing.expect(h != 0);
        defer freeImplicitSolid(h);

        if (idx == 2) {
            // z_c = 16.0 exceeds zmax = 22.0, so domain clipping telemetry must record capped corners
            try std.testing.expect(last_domain_clipped_corners > 0);
        }

        const mesh = surface_brep.solid_brep_store.getPtr(h).?;
        try std.testing.expect(mesh.indices.items.len > 300);

        // Verify strictly 2-manifold closed mesh (zero open edges AND zero 4-manifold pinch edges!)
        var edge_counts = std.AutoHashMap(u64, u32).init(std.testing.allocator);
        defer edge_counts.deinit();
        var t: usize = 0;
        while (t < mesh.indices.items.len) : (t += 3) {
            const tri = [3]u32{ mesh.indices.items[t], mesh.indices.items[t + 1], mesh.indices.items[t + 2] };
            for (0..3) |e| {
                const a = @min(tri[e], tri[(e + 1) % 3]);
                const b = @max(tri[e], tri[(e + 1) % 3]);
                const key = (@as(u64, a) << 32) | @as(u64, b);
                const prev = edge_counts.get(key) orelse 0;
                try edge_counts.put(key, prev + 1);
            }
        }
        var non_manifold_edges: usize = 0;
        var it = edge_counts.valueIterator();
        while (it.next()) |cnt| {
            if (cnt.* != 2) non_manifold_edges += 1;
        }
        try std.testing.expectEqual(@as(usize, 0), non_manifold_edges);
    }

    // Also verify default depth=5 twisted torus has 0 non-manifold edges and 0 vertices buried > 0.05 mm off-surface
    const expr_h5 = autodiff.expr_compile(zc_vals[1].ptr, zc_vals[1].len);
    const h5 = solid_implicit_field_WithParams(expr_h5, &bbox, 5, 1e-4);
    try std.testing.expect(h5 != 0);
    defer freeImplicitSolid(h5);
    const m5 = surface_brep.solid_brep_store.getPtr(h5).?;

    var edge_counts5 = std.AutoHashMap(u64, u32).init(std.testing.allocator);
    defer edge_counts5.deinit();
    var t5: usize = 0;
    while (t5 < m5.indices.items.len) : (t5 += 3) {
        const tri = [3]u32{ m5.indices.items[t5], m5.indices.items[t5 + 1], m5.indices.items[t5 + 2] };
        for (0..3) |e| {
            const a = @min(tri[e], tri[(e + 1) % 3]);
            const b = @max(tri[e], tri[(e + 1) % 3]);
            const key = (@as(u64, a) << 32) | @as(u64, b);
            try edge_counts5.put(key, (edge_counts5.get(key) orelse 0) + 1);
        }
    }
    var nm5: usize = 0;
    var it5 = edge_counts5.valueIterator();
    while (it5.next()) |cnt| {
        if (cnt.* != 2) nm5 += 1;
    }
    try std.testing.expectEqual(@as(usize, 0), nm5);

    for (m5.vertices.items) |v| {
        const r_xy = @sqrt(v.x * v.x + v.y * v.y + 1e-4);
        const u = r_xy - 24.0;
        const w = v.z - 8.5;
        const q1 = (u * v.x + w * v.y) / r_xy;
        const q2 = (w * v.x - u * v.y) / r_xy;
        const f_exact = @max(@max(@abs(q1) - 7.5, @abs(q2) - 7.5), -v.z);
        try std.testing.expect(@abs(f_exact) < 0.05);
    }
}

test "Coarse implicit cylinder has zero tilted wedge flaps from sharp-edge recovery" {
    const cyl_expr = autodiff.expr_compile("sqrt((x - 41.0)^2 + y^2) - 5.0", 30);
    const bbox = [_]f64{ -57.0, -57.0, -2.0, 57.0, 57.0, 16.0 };
    const h = solid_implicit_field_WithParams(cyl_expr, &bbox, 4, 1e-4);
    try std.testing.expect(h != 0);
    defer freeImplicitSolid(h);

    const mesh = surface_brep.solid_brep_store.getPtr(h).?;
    try std.testing.expect(mesh.indices.items.len > 30);

    var edge_counts = std.AutoHashMap(u64, u32).init(std.testing.allocator);
    defer edge_counts.deinit();

    var t: usize = 0;
    while (t < mesh.indices.items.len) : (t += 3) {
        const idx0 = mesh.indices.items[t];
        const idx1 = mesh.indices.items[t + 1];
        const idx2 = mesh.indices.items[t + 2];
        const tri = [3]u32{ idx0, idx1, idx2 };
        for (0..3) |e| {
            const a = @min(tri[e], tri[(e + 1) % 3]);
            const b = @max(tri[e], tri[(e + 1) % 3]);
            const key = (@as(u64, a) << 32) | @as(u64, b);
            try edge_counts.put(key, (edge_counts.get(key) orelse 0) + 1);
        }

        const p0 = mesh.vertices.items[idx0];
        const p1 = mesh.vertices.items[idx1];
        const p2 = mesh.vertices.items[idx2];
        const cz = (p0.z + p1.z + p2.z) / 3.0;
        if (cz > 0.5 and cz < 11.5) {
            const n = p1.sub(p0).cross(p2.sub(p0)).normalize();
            try std.testing.expect(@abs(n.z) < 0.05);
        }
    }

    var nm: usize = 0;
    var it = edge_counts.valueIterator();
    while (it.next()) |cnt| {
        if (cnt.* != 2) nm += 1;
    }
    try std.testing.expectEqual(@as(usize, 0), nm);
}

test "Interval-driven tape shortening and adaptive octree dual contouring (Ju walk_dual)" {
    // 1. Tape shortening: min(x - 10, x + 50) on x in [-5, 5] must prune the inactive branch
    const expr_h = autodiff.expr_compile("min(x - 10.0, x + 50.0) + (2.0 * 3.14159265)", 44);
    defer autodiff.expr_free(expr_h);
    const ep = autodiff.getExpressionPtr(expr_h).?;
    var scratch: [64]autodiff.Instruction = undefined;
    const ivs = [3]Interval{ Interval.init(-5.0, 5.0), Interval.init(-5.0, 5.0), Interval.init(-5.0, 5.0) };
    const sr = ep.evalIntervalAndShorten(&ivs, &scratch);
    try std.testing.expect(sr.len > 0 and sr.len < ep.instructions.len);
    const shortened = autodiff.Expression{ .instructions = scratch[0..sr.len], .allocator = ep.allocator };
    var g_orig: [3]f64 = undefined;
    var g_short: [3]f64 = undefined;
    const v_orig = ep.evalGrad3(1.25, 0.0, 0.0, &g_orig);
    const v_short = shortened.evalGrad3(1.25, 0.0, 0.0, &g_short);
    try std.testing.expectApproxEqAbs(v_orig, v_short, 1e-12);
    try std.testing.expectApproxEqAbs(g_orig[0], g_short[0], 1e-12);

    // 2. Adaptive octree (min_depth=3 -> max_depth=6, adapt_tol=0.02) on sphere R=10: watertight & accurate
    const sph_h = autodiff.expr_compile("sqrt(x^2 + y^2 + z^2 + 1e-6) - 10.0", 35);
    const bbox = [_]f64{ -14.0, -14.0, -14.0, 14.0, 14.0, 14.0 };
    const h = solid_implicit_field_Adaptive(sph_h, &bbox, 3, 6, 0.02, 1e-4, 4);
    try std.testing.expect(h != 0);
    defer freeImplicitSolid(h);

    const mesh = surface_brep.solid_brep_store.getPtr(h).?;
    try std.testing.expect(mesh.indices.items.len > 60);
    try std.testing.expect(last_adaptive_leaves < 64 * 64 * 64);

    // Verify 0 open edges and 0 non-manifold edges on mixed-depth adaptive octree mesh
    var edge_counts = std.AutoHashMap(u64, u32).init(std.testing.allocator);
    defer edge_counts.deinit();
    var t: usize = 0;
    while (t < mesh.indices.items.len) : (t += 3) {
        const tri = [3]u32{ mesh.indices.items[t], mesh.indices.items[t + 1], mesh.indices.items[t + 2] };
        for (0..3) |e| {
            const a = @min(tri[e], tri[(e + 1) % 3]);
            const b = @max(tri[e], tri[(e + 1) % 3]);
            const key = (@as(u64, a) << 32) | @as(u64, b);
            try edge_counts.put(key, (edge_counts.get(key) orelse 0) + 1);
        }
    }
    var nm: usize = 0;
    var it = edge_counts.valueIterator();
    while (it.next()) |cnt| {
        if (cnt.* != 2) nm += 1;
    }
    try std.testing.expectEqual(@as(usize, 0), nm);

    for (mesh.vertices.items) |v| {
        const r = @sqrt(v.x * v.x + v.y * v.y + v.z * v.z);
        try std.testing.expectApproxEqAbs(@as(f64, 10.0), r, 0.25);
    }
}

fn assertWatertightAndVolume(mesh: *const BRepSolid) !f64 {
    const tri_count = mesh.indices.items.len / 3;
    var edge_counts = std.AutoHashMap(u64, u32).init(std.testing.allocator);
    defer edge_counts.deinit();
    var signed_vol6: f64 = 0.0;
    for (0..tri_count) |t| {
        const idx0 = mesh.indices.items[t * 3 + 0];
        const idx1 = mesh.indices.items[t * 3 + 1];
        const idx2 = mesh.indices.items[t * 3 + 2];
        const p0 = mesh.vertices.items[idx0];
        const p1 = mesh.vertices.items[idx1];
        const p2 = mesh.vertices.items[idx2];
        signed_vol6 += p0.x * (p1.y * p2.z - p1.z * p2.y) + p0.y * (p1.z * p2.x - p1.x * p2.z) + p0.z * (p1.x * p2.y - p1.y * p2.x);
        const tri = [3]u32{ idx0, idx1, idx2 };
        for (0..3) |e| {
            const a = @min(tri[e], tri[(e + 1) % 3]);
            const b = @max(tri[e], tri[(e + 1) % 3]);
            const key = (@as(u64, a) << 32) | @as(u64, b);
            try edge_counts.put(key, (edge_counts.get(key) orelse 0) + 1);
        }
    }
    var nm_edges: usize = 0;
    var it = edge_counts.valueIterator();
    while (it.next()) |cnt| {
        if (cnt.* != 2) nm_edges += 1;
    }
    try std.testing.expectEqual(@as(usize, 0), nm_edges);
    try std.testing.expect(signed_vol6 > 0.0);
    return signed_vol6 / 6.0;
}

test "Medial-offset shell: thin gyroid slab (wall_t = 1.2 mm in 32 mm box) is watertight with full volume" {
    const gyroid_thin_expr =
        "r_intersect(abs_smooth(sin(2*3.141592653589793/22.0*x)*cos(2*3.141592653589793/22.0*y) + " ++
        "sin(2*3.141592653589793/22.0*y)*cos(2*3.141592653589793/22.0*z) + " ++
        "sin(2*3.141592653589793/22.0*z)*cos(2*3.141592653589793/22.0*x), 1e-4) - (0.5 * 2*3.141592653589793/22.0 * 1.2), " ++
        "r_intersect(abs_smooth(x, 1e-3) - 15.7, r_intersect(abs_smooth(y, 1e-3) - 15.7, r_intersect(-0.2 - z, z - 32.2))))";
    const expr_h = autodiff.expr_compile(gyroid_thin_expr.ptr, gyroid_thin_expr.len);
    const bbox = [_]f64{ -16.0, -16.0, -0.5, 16.0, 16.0, 32.5 };

    const h5 = solid_implicit_field_WithParams(expr_h, &bbox, 5, 1e-4);
    try std.testing.expect(h5 != 0);
    defer freeImplicitSolid(h5);

    try std.testing.expect(last_thin_sheet_triggered);
    const mesh = surface_brep.solid_brep_store.getPtr(h5).?;
    const tri_count = mesh.indices.items.len / 3;
    try std.testing.expect(tri_count > 10_000);
    const vol = try assertWatertightAndVolume(mesh);
    try std.testing.expect(vol > 3_400.0 and vol < 3_750.0);
    for (mesh.vertices.items) |v| {
        try std.testing.expect(@abs(v.x) <= 15.72 and @abs(v.y) <= 15.72);
        try std.testing.expect(v.z >= -0.22 and v.z <= 32.22);
    }
}

test "Medial-offset shell: infinitesimally thin gyroid slab (wall_t = 0.001 mm) stays watertight" {
    const gyroid_micron_expr =
        "r_intersect(abs_smooth(sin(2*3.141592653589793/22.0*x)*cos(2*3.141592653589793/22.0*y) + " ++
        "sin(2*3.141592653589793/22.0*y)*cos(2*3.141592653589793/22.0*z) + " ++
        "sin(2*3.141592653589793/22.0*z)*cos(2*3.141592653589793/22.0*x), 1e-6) - (0.5 * 2*3.141592653589793/22.0 * 0.001), " ++
        "r_intersect(abs_smooth(x, 1e-3) - 15.7, r_intersect(abs_smooth(y, 1e-3) - 15.7, r_intersect(-0.2 - z, z - 32.2))))";
    const expr_h = autodiff.expr_compile(gyroid_micron_expr.ptr, gyroid_micron_expr.len);
    const bbox = [_]f64{ -16.0, -16.0, -0.5, 16.0, 16.0, 32.5 };

    const h5 = solid_implicit_field_WithParams(expr_h, &bbox, 5, 1e-4);
    try std.testing.expect(h5 != 0);
    defer freeImplicitSolid(h5);

    try std.testing.expect(last_thin_sheet_triggered);
    const mesh = surface_brep.solid_brep_store.getPtr(h5).?;
    const vol = try assertWatertightAndVolume(mesh);
    try std.testing.expect(vol > 2.80 and vol < 3.15);
    for (mesh.vertices.items) |v| {
        try std.testing.expect(@abs(v.x) <= 15.72 and @abs(v.y) <= 15.72);
        try std.testing.expect(v.z >= -0.22 and v.z <= 32.22);
    }
}

test "Medial-offset shell: high-frequency TPMS (cell_size = 8 mm in 32 mm box) stays watertight and resolved" {
    const hf_expr =
        "r_intersect(abs_smooth(sin(2*3.141592653589793/8.0*x)*cos(2*3.141592653589793/8.0*y) + " ++
        "sin(2*3.141592653589793/8.0*y)*cos(2*3.141592653589793/8.0*z) + " ++
        "sin(2*3.141592653589793/8.0*z)*cos(2*3.141592653589793/8.0*x), 1e-4) - (0.5 * 2*3.141592653589793/8.0 * 1.2), " ++
        "r_intersect(abs_smooth(x, 1e-3) - 15.7, r_intersect(abs_smooth(y, 1e-3) - 15.7, r_intersect(-0.2 - z, z - 32.2))))";
    const expr_h = autodiff.expr_compile(hf_expr.ptr, hf_expr.len);
    const bbox = [_]f64{ -16.0, -16.0, -0.5, 16.0, 16.0, 32.5 };

    const h5 = solid_implicit_field_WithParams(expr_h, &bbox, 5, 1e-4);
    try std.testing.expect(h5 != 0);
    defer freeImplicitSolid(h5);

    try std.testing.expect(last_thin_sheet_triggered);
    const mesh = surface_brep.solid_brep_store.getPtr(h5).?;
    const vol = try assertWatertightAndVolume(mesh);
    try std.testing.expect(vol > 8_000.0 and vol < 14_000.0);
    for (mesh.vertices.items) |v| {
        try std.testing.expect(@abs(v.x) <= 15.72 and @abs(v.y) <= 15.72);
        try std.testing.expect(v.z >= -0.22 and v.z <= 32.22);
    }
}

test "Medial-offset shell: large-scale thin gyroid slab (wall_t = 0.5 mm in 1000 mm box)" {
    const gyroid_large_expr =
        "r_intersect(abs_smooth(sin(2*3.141592653589793/700.0*x)*cos(2*3.141592653589793/700.0*y) + " ++
        "sin(2*3.141592653589793/700.0*y)*cos(2*3.141592653589793/700.0*z) + " ++
        "sin(2*3.141592653589793/700.0*z)*cos(2*3.141592653589793/700.0*x), 1e-4) - (0.5 * 2*3.141592653589793/700.0 * 0.5), " ++
        "r_intersect(abs_smooth(x, 1e-3) - 495.0, r_intersect(abs_smooth(y, 1e-3) - 495.0, abs_smooth(z, 1e-3) - 495.0)))";
    const expr_h = autodiff.expr_compile(gyroid_large_expr.ptr, gyroid_large_expr.len);
    const bbox = [_]f64{ -500.0, -500.0, -500.0, 500.0, 500.0, 500.0 };

    const h5 = solid_implicit_field_WithParams(expr_h, &bbox, 5, 1e-4);
    try std.testing.expect(h5 != 0);
    defer freeImplicitSolid(h5);

    try std.testing.expect(last_thin_sheet_triggered);
    const mesh = surface_brep.solid_brep_store.getPtr(h5).?;
    const vol = try assertWatertightAndVolume(mesh);
    try std.testing.expect(vol > 1.3e6 and vol < 2.5e6);
}

test "Scale-invariant standard Dual Contouring on R = 500 mm large sphere and R = 0.005 mm micro sphere" {
    const big_expr = autodiff.expr_compile("sqrt(x^2 + y^2 + z^2 + 1e-6) - 500.0", 36);
    const big_box = [_]f64{ -600.0, -600.0, -600.0, 600.0, 600.0, 600.0 };
    const h_big = solid_implicit_field_WithParams(big_expr, &big_box, 4, 1e-4);
    try std.testing.expect(h_big != 0);
    defer freeImplicitSolid(h_big);
    const mesh_big = surface_brep.solid_brep_store.getPtr(h_big).?;
    _ = try assertWatertightAndVolume(mesh_big);
    for (mesh_big.vertices.items) |v| {
        const r = @sqrt(v.x * v.x + v.y * v.y + v.z * v.z);
        try std.testing.expectApproxEqAbs(@as(f64, 500.0), r, 10.0);
    }

    const tiny_expr = autodiff.expr_compile("sqrt(x^2 + y^2 + z^2 + 1e-14) - 0.005", 37);
    const tiny_box = [_]f64{ -0.007, -0.007, -0.007, 0.007, 0.007, 0.007 };
    const h_tiny = solid_implicit_field_WithParams(tiny_expr, &tiny_box, 4, 1e-4);
    try std.testing.expect(h_tiny != 0);
    defer freeImplicitSolid(h_tiny);
    const mesh_tiny = surface_brep.solid_brep_store.getPtr(h_tiny).?;
    _ = try assertWatertightAndVolume(mesh_tiny);
    for (mesh_tiny.vertices.items) |v| {
        const r = @sqrt(v.x * v.x + v.y * v.y + v.z * v.z);
        try std.testing.expectApproxEqAbs(@as(f64, 0.005), r, 0.0001);
    }
}

test "Periodic thin-shell Regime 1: w=128 mm, cell_size=32 mm, wall_t=0.05 mm stays watertight and exact" {
    const p128_expr =
        "r_intersect(abs_smooth(0.7*(sin(2*3.141592653589793/32.0*x)*cos(2*3.141592653589793/32.0*y) + " ++
        "sin(2*3.141592653589793/32.0*y)*cos(2*3.141592653589793/32.0*z) + " ++
        "sin(2*3.141592653589793/32.0*z)*cos(2*3.141592653589793/32.0*x)) + " ++
        "0.2*(cos(2*3.141592653589793/32.0*x)+cos(2*3.141592653589793/32.0*y)+cos(2*3.141592653589793/32.0*z)), 1e-4) - " ++
        "(0.5 * (2*3.141592653589793/32.0) * 0.05 * (1.0 + 0.25 * (z / 128.0 - 0.5))), " ++
        "r_intersect(abs_smooth(x, 1e-3) - 63.7, r_intersect(abs_smooth(y, 1e-3) - 63.7, r_intersect(-0.2 - z, z - 128.2))))";
    const expr_h = autodiff.expr_compile(p128_expr.ptr, p128_expr.len);
    const bbox = [_]f64{ -64.0, -64.0, -0.5, 64.0, 64.0, 128.5 };

    const h = solid_implicit_field_WithParams(expr_h, &bbox, 5, 1e-4);
    try std.testing.expect(h != 0);
    defer freeImplicitSolid(h);

    try std.testing.expect(last_thin_sheet_triggered);
    try std.testing.expect(!periodic_pack_store.contains(h));
    const mesh = surface_brep.solid_brep_store.getPtr(h).?;
    const vol = try assertWatertightAndVolume(mesh);
    try std.testing.expect(vol > 7_000.0 and vol < 12_500.0);
    for (mesh.vertices.items) |v| {
        try std.testing.expect(@abs(v.x) <= 63.72 and @abs(v.y) <= 63.72);
        try std.testing.expect(v.z >= -0.22 and v.z <= 128.22);
    }
}

test "Periodic thin-shell Regime 2: w=512 mm, cell_size=32 mm, wall_t=0.05 mm builds instanced pack" {
    const p512_expr =
        "r_intersect(abs_smooth(0.7*(sin(2*3.141592653589793/32.0*x)*cos(2*3.141592653589793/32.0*y) + " ++
        "sin(2*3.141592653589793/32.0*y)*cos(2*3.141592653589793/32.0*z) + " ++
        "sin(2*3.141592653589793/32.0*z)*cos(2*3.141592653589793/32.0*x)) + " ++
        "0.2*(cos(2*3.141592653589793/32.0*x)+cos(2*3.141592653589793/32.0*y)+cos(2*3.141592653589793/32.0*z)), 1e-4) - " ++
        "(0.5 * (2*3.141592653589793/32.0) * 0.05 * (1.0 + 0.25 * (z / 512.0 - 0.5))), " ++
        "r_intersect(abs_smooth(x, 1e-3) - 255.7, r_intersect(abs_smooth(y, 1e-3) - 255.7, r_intersect(-0.2 - z, z - 512.2))))";
    const expr_h = autodiff.expr_compile(p512_expr.ptr, p512_expr.len);
    const bbox = [_]f64{ -256.0, -256.0, -0.5, 256.0, 256.0, 512.5 };

    const h = solid_implicit_field_WithParams(expr_h, &bbox, 5, 1e-4);
    try std.testing.expect(h != 0);
    defer freeImplicitSolid(h);

    try std.testing.expect(last_thin_sheet_triggered);
    const pack = periodic_pack_store.getPtr(h).?;
    try std.testing.expect(pack.total_tris > 1_000_000);
    try std.testing.expect(pack.templates.items.len <= 200);
    try std.testing.expectApproxEqAbs(@as(f64, -255.7), pack.bbox[0], 0.15);
    try std.testing.expectApproxEqAbs(@as(f64, 255.7), pack.bbox[3], 0.15);
    try std.testing.expectApproxEqAbs(@as(f64, -0.2), pack.bbox[2], 0.15);
    try std.testing.expectApproxEqAbs(@as(f64, 512.2), pack.bbox[5], 0.15);
    const mesh = surface_brep.solid_brep_store.getPtr(h).?;
    try std.testing.expectEqual(@as(usize, 0), mesh.indices.items.len);
    const vol = mesh.computeEnclosedVolume();
    try std.testing.expect(vol > 450_000.0 and vol < 750_000.0);
}

test "Periodic thin-shell Regime 2: curved ellipsoid wing envelope clipping stays clean and leak-free" {
    const wing_expr =
        "r_intersect(abs_smooth(sin(2*3.141592653589793/20.0*x)*cos(2*3.141592653589793/20.0*y) + " ++
        "sin(2*3.141592653589793/20.0*y)*cos(2*3.141592653589793/20.0*z) + " ++
        "sin(2*3.141592653589793/20.0*z)*cos(2*3.141592653589793/20.0*x), 1e-4) - " ++
        "(0.5 * (2*3.141592653589793/20.0) * 0.25), " ++
        "sqrt((x / 200.0)^2 + (y / 100.0)^2 + (z / 40.0)^2 + 1e-8) - 1.0)";
    const expr_h = autodiff.expr_compile(wing_expr.ptr, wing_expr.len);
    const bbox = [_]f64{ -200.0, -100.0, -40.0, 200.0, 100.0, 40.0 };

    const h = solid_implicit_field_WithParams(expr_h, &bbox, 5, 1e-4);
    try std.testing.expect(h != 0);
    defer freeImplicitSolid(h);

    try std.testing.expect(last_thin_sheet_triggered);
    const pack = periodic_pack_store.getPtr(h).?;
    const mesh = surface_brep.solid_brep_store.getPtr(h).?;
    try std.testing.expect(pack.total_tris > 100_000);
    try std.testing.expect(mesh.computeEnclosedVolume() > 10_000.0);
}
