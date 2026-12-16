const std = @import("std");
const autodiff = @import("../autodiff.zig");
const reg_tape = @import("reg_tape.zig");

const Interval = autodiff.Interval;
const RegTape = reg_tape.RegTape;
const RegClause = reg_tape.RegClause;
const RegOp = reg_tape.RegOp;

// ============================================================================
// Tier 1: Hybrid Reduced Affine Arithmetic (AF1 intersect IA) for Depths 0-3
// ============================================================================

pub const Af1 = struct {
    c: f64,
    g: [3]f64,
    r: f64,
    lo: f64,
    hi: f64,

    pub inline fn point(v: f64) Af1 {
        return .{ .c = v, .g = .{ 0, 0, 0 }, .r = 0, .lo = v, .hi = v };
    }

    pub inline fn axisVar(iv: Interval, axis: usize) Af1 {
        const mid = 0.5 * (iv.min + iv.max);
        const half = 0.5 * (iv.max - iv.min);
        var g = [3]f64{ 0, 0, 0 };
        if (axis < 3) g[axis] = half;
        return .{
            .c = mid,
            .g = g,
            .r = if (axis < 3) 0.0 else half,
            .lo = iv.min,
            .hi = iv.max,
        };
    }

    pub inline fn toInterval(self: Af1) Interval {
        const rad = @abs(self.g[0]) + @abs(self.g[1]) + @abs(self.g[2]) + self.r;
        // Include tiny 1e-13 roundoff slack on affine reconstruction
        const af_lo = self.c - rad - 1e-13 * @max(1.0, @abs(self.c) + rad);
        const af_hi = self.c + rad + 1e-13 * @max(1.0, @abs(self.c) + rad);
        const lo = @max(self.lo, af_lo);
        const hi = @min(self.hi, af_hi);
        return if (lo <= hi) .{ .min = lo, .max = hi } else .{ .min = self.lo, .max = self.hi };
    }

    inline fn tighten(self: Af1) Af1 {
        const iv = self.toInterval();
        var out = self;
        out.lo = iv.min;
        out.hi = iv.max;
        return out;
    }

    pub fn neg(a: Af1) Af1 {
        return .{
            .c = -a.c,
            .g = .{ -a.g[0], -a.g[1], -a.g[2] },
            .r = a.r,
            .lo = -a.hi,
            .hi = -a.lo,
        };
    }

    pub fn add(a: Af1, b: Af1) Af1 {
        const ia = a.toInterval();
        const ib = b.toInterval();
        return (Af1{
            .c = a.c + b.c,
            .g = .{ a.g[0] + b.g[0], a.g[1] + b.g[1], a.g[2] + b.g[2] },
            .r = a.r + b.r,
            .lo = ia.min + ib.min,
            .hi = ia.max + ib.max,
        }).tighten();
    }

    pub fn sub(a: Af1, b: Af1) Af1 {
        return a.add(b.neg());
    }

    pub fn mul(a: Af1, b: Af1) Af1 {
        const ia = a.toInterval();
        const ib = b.toInterval();
        const iv_mul = ia.mul(ib);
        const ra = @abs(a.g[0]) + @abs(a.g[1]) + @abs(a.g[2]) + a.r;
        const rb = @abs(b.g[0]) + @abs(b.g[1]) + @abs(b.g[2]) + b.r;
        return (Af1{
            .c = a.c * b.c,
            .g = .{
                a.c * b.g[0] + b.c * a.g[0],
                a.c * b.g[1] + b.c * a.g[1],
                a.c * b.g[2] + b.c * a.g[2],
            },
            .r = @abs(a.c) * b.r + @abs(b.c) * a.r + ra * rb,
            .lo = iv_mul.min,
            .hi = iv_mul.max,
        }).tighten();
    }

    pub fn sqr(a: Af1) Af1 {
        const ia = a.toInterval();
        const iv_sq = ia.sqr();
        const ra = @abs(a.g[0]) + @abs(a.g[1]) + @abs(a.g[2]) + a.r;
        // Chebyshev/centered quadratic: (c + d)^2 = c^2 + 0.5*ra^2 + 2*c*d + [-0.5*ra^2, +0.5*ra^2] + 2*|c|*r
        const half_ra2 = 0.5 * ra * ra;
        return (Af1{
            .c = a.c * a.c + half_ra2,
            .g = .{ 2.0 * a.c * a.g[0], 2.0 * a.c * a.g[1], 2.0 * a.c * a.g[2] },
            .r = 2.0 * @abs(a.c) * a.r + half_ra2,
            .lo = iv_sq.min,
            .hi = iv_sq.max,
        }).tighten();
    }

    /// Min-range linear approximation for monotone/Lipschitz unary f with slope in [alpha, alpha] and error delta
    fn fromIaBounds(iv: Interval) Af1 {
        const mid = 0.5 * (iv.min + iv.max);
        const half = 0.5 * (iv.max - iv.min);
        return .{ .c = mid, .g = .{ 0, 0, 0 }, .r = half, .lo = iv.min, .hi = iv.max };
    }

    pub fn linearizeSin(a: Af1) Af1 {
        const iv = a.toInterval();
        const iv_sin = iv.sin();
        if (iv.max - iv.min >= std.math.pi) return fromIaBounds(iv_sin);
        const cos_c = @cos(a.c);
        const ra = @abs(a.g[0]) + @abs(a.g[1]) + @abs(a.g[2]) + a.r;
        // Taylor remainder |sin(x) - sin(c) - cos(c)*(x-c)| <= 0.5 * ra^2
        return (Af1{
            .c = @sin(a.c),
            .g = .{ cos_c * a.g[0], cos_c * a.g[1], cos_c * a.g[2] },
            .r = @abs(cos_c) * a.r + 0.5 * ra * ra,
            .lo = iv_sin.min,
            .hi = iv_sin.max,
        }).tighten();
    }

    pub fn linearizeCos(a: Af1) Af1 {
        const iv = a.toInterval();
        const iv_cos = iv.cos();
        if (iv.max - iv.min >= std.math.pi) return fromIaBounds(iv_cos);
        const neg_sin_c = -@sin(a.c);
        const ra = @abs(a.g[0]) + @abs(a.g[1]) + @abs(a.g[2]) + a.r;
        return (Af1{
            .c = @cos(a.c),
            .g = .{ neg_sin_c * a.g[0], neg_sin_c * a.g[1], neg_sin_c * a.g[2] },
            .r = @abs(neg_sin_c) * a.r + 0.5 * ra * ra,
            .lo = iv_cos.min,
            .hi = iv_cos.max,
        }).tighten();
    }

    pub fn sqrt(a: Af1) Af1 {
        const iv = a.toInterval();
        const iv_s = iv.sqrt();
        if (iv.min <= 1e-9) return fromIaBounds(iv_s);
        const s_lo = @sqrt(iv.min);
        const s_hi = @sqrt(iv.max);
        const alpha = 1.0 / (s_lo + s_hi); // secant slope
        const y0 = s_lo - alpha * iv.min;
        const y_max_err = (1.0 / (4.0 * alpha)) - y0; // max concavity gap above secant
        const err = @max(0.0, 0.5 * (y_max_err - 0.0));
        return (Af1{
            .c = alpha * a.c + y0 + err,
            .g = .{ alpha * a.g[0], alpha * a.g[1], alpha * a.g[2] },
            .r = alpha * a.r + err,
            .lo = iv_s.min,
            .hi = iv_s.max,
        }).tighten();
    }

    pub fn abs(a: Af1) Af1 {
        const iv = a.toInterval();
        if (iv.min >= 0.0) return a;
        if (iv.max <= 0.0) return a.neg();
        return fromIaBounds(iv.abs());
    }

    pub fn absSmooth(a: Af1, eps: Af1) Af1 {
        const iv = a.toInterval().absSmooth(eps.toInterval());
        const d = a.toInterval();
        if (d.min > 1e-6) {
            return a.sqr().add(eps.sqr()).sqrt();
        }
        return fromIaBounds(iv);
    }

    pub fn minOp(a: Af1, b: Af1) Af1 {
        const ia = a.toInterval();
        const ib = b.toInterval();
        if (ia.max <= ib.min) return a;
        if (ib.max <= ia.min) return b;
        // 0.5 * (a + b - |a - b|) preserves shared affine terms!
        const diff = a.sub(b);
        const sum = a.add(b);
        const res = sum.sub(diff.abs());
        const iv = ia.minOp(ib);
        return (Af1{
            .c = 0.5 * res.c,
            .g = .{ 0.5 * res.g[0], 0.5 * res.g[1], 0.5 * res.g[2] },
            .r = 0.5 * res.r,
            .lo = iv.min,
            .hi = iv.max,
        }).tighten();
    }

    pub fn maxOp(a: Af1, b: Af1) Af1 {
        const ia = a.toInterval();
        const ib = b.toInterval();
        if (ia.min >= ib.max) return a;
        if (ib.min >= ia.max) return b;
        const diff = a.sub(b);
        const sum = a.add(b);
        const res = sum.add(diff.abs());
        const iv = ia.maxOp(ib);
        return (Af1{
            .c = 0.5 * res.c,
            .g = .{ 0.5 * res.g[0], 0.5 * res.g[1], 0.5 * res.g[2] },
            .r = 0.5 * res.r,
            .lo = iv.min,
            .hi = iv.max,
        }).tighten();
    }

    pub fn rUnion(a: Af1, b: Af1) Af1 {
        const iv = a.toInterval().rUnion(b.toInterval());
        // Preserve affine correlation via a + b - sqrt(a^2 + b^2) when far from origin, intersected with exact monotone rUnion IA!
        const r_sq = a.sqr().add(b.sqr());
        const r_sq_iv = r_sq.toInterval();
        if (r_sq_iv.min > 1e-6) {
            const lin = a.add(b).sub(r_sq.sqrt());
            var out = lin;
            out.lo = @max(lin.lo, iv.min);
            out.hi = @min(lin.hi, iv.max);
            if (out.lo <= out.hi) return out.tighten();
        }
        return fromIaBounds(iv);
    }

    pub fn rIntersect(a: Af1, b: Af1) Af1 {
        const iv = a.toInterval().rIntersect(b.toInterval());
        const r_sq = a.sqr().add(b.sqr());
        const r_sq_iv = r_sq.toInterval();
        if (r_sq_iv.min > 1e-6) {
            const lin = a.add(b).add(r_sq.sqrt());
            var out = lin;
            out.lo = @max(lin.lo, iv.min);
            out.hi = @min(lin.hi, iv.max);
            if (out.lo <= out.hi) return out.tighten();
        }
        return fromIaBounds(iv);
    }
};

pub fn evalRegTapeAffine(tape: *const RegTape, vars: []const Interval) Interval {
    if (tape.clauses.len == 0) return Interval.point(0.0);
    var regs: [256]Af1 = undefined;
    var spills: [512]Af1 = undefined;
    for (tape.clauses) |cl| {
        switch (cl.op) {
            .Const => {
                const ci = cl.getConstF64Idx();
                const v: f64 = if (ci < tape.const_f64_pool.len) tape.const_f64_pool[ci] else @floatCast(cl.getConstF32());
                regs[cl.dst] = Af1.point(v);
            },
            .Var => {
                const vi = cl.imm_or_aux;
                const iv = if (vi < vars.len) vars[vi] else Interval.point(0.0);
                regs[cl.dst] = Af1.axisVar(iv, vi);
            },
            .Copy => regs[cl.dst] = regs[cl.src0],
            .Neg => regs[cl.dst] = regs[cl.src0].neg(),
            .Load => regs[cl.dst] = spills[@min(cl.imm_or_aux, spills.len - 1)],
            .Store => spills[@min(cl.imm_or_aux, spills.len - 1)] = regs[cl.src0],
            .Add => regs[cl.dst] = regs[cl.src0].add(regs[cl.src1]),
            .Sub => regs[cl.dst] = regs[cl.src0].sub(regs[cl.src1]),
            .Mul => regs[cl.dst] = regs[cl.src0].mul(regs[cl.src1]),
            .Div => regs[cl.dst] = Af1.fromIaBounds(regs[cl.src0].toInterval().div(regs[cl.src1].toInterval())),
            .Pow => regs[cl.dst] = Af1.fromIaBounds(regs[cl.src0].toInterval().pow(regs[cl.src1].toInterval())),
            .Sqr => regs[cl.dst] = regs[cl.src0].sqr(),
            .Sin => regs[cl.dst] = regs[cl.src0].linearizeSin(),
            .Cos => regs[cl.dst] = regs[cl.src0].linearizeCos(),
            .Exp => {
                const ia = regs[cl.src0].toInterval();
                regs[cl.dst] = Af1.fromIaBounds(Interval.init(@exp(std.math.clamp(ia.min, -500.0, 500.0)), @exp(std.math.clamp(ia.max, -500.0, 500.0))));
            },
            .Log => {
                const ia = regs[cl.src0].toInterval();
                regs[cl.dst] = Af1.fromIaBounds(Interval.init(@log(@max(1e-15, ia.min)), @log(@max(1e-15, ia.max))));
            },
            .Sqrt => regs[cl.dst] = regs[cl.src0].sqrt(),
            .AbsSmooth => regs[cl.dst] = regs[cl.src0].absSmooth(regs[cl.src1]),
            .Abs => regs[cl.dst] = regs[cl.src0].abs(),
            .RUnion => regs[cl.dst] = regs[cl.src0].rUnion(regs[cl.src1]),
            .RIntersect => regs[cl.dst] = regs[cl.src0].rIntersect(regs[cl.src1]),
            .RSmoothUnion => regs[cl.dst] = Af1.fromIaBounds(regs[cl.src0].toInterval().rSmoothUnion(regs[cl.src1].toInterval(), regs[cl.getSrc2()].toInterval())),
            .RSmoothIntersect => regs[cl.dst] = Af1.fromIaBounds(regs[cl.src0].toInterval().rSmoothIntersect(regs[cl.src1].toInterval(), regs[cl.getSrc2()].toInterval())),
            .FoldTri => regs[cl.dst] = Af1.fromIaBounds(regs[cl.src0].toInterval().foldTri(regs[cl.src1].toInterval())),
            .Min => regs[cl.dst] = regs[cl.src0].minOp(regs[cl.src1]),
            .Max => regs[cl.dst] = regs[cl.src0].maxOp(regs[cl.src1]),
            .Tan => regs[cl.dst] = Af1.fromIaBounds(regs[cl.src0].toInterval().tanOp()),
            .Atan2 => regs[cl.dst] = Af1.fromIaBounds(regs[cl.src0].toInterval().atan2Op(regs[cl.src1].toInterval())),
            .FieldSample => {
                const rx: u8 = @intCast((cl.imm_or_aux >> 8) & 0xFF);
                const ry: u8 = @intCast((cl.imm_or_aux >> 16) & 0xFF);
                const rz: u8 = @intCast((cl.imm_or_aux >> 24) & 0xFF);
                const slot_id: u32 = @intFromFloat(@max(0.0, regs[cl.src0].toInterval().min));
                const iv = autodiff.sampleFieldTrilinearInterval(slot_id, regs[rx].toInterval(), regs[ry].toInterval(), regs[rz].toInterval(), regs[cl.src1].toInterval());
                regs[cl.dst] = Af1.fromIaBounds(iv);
            },
            .Probe => {
                const pi = cl.imm_or_aux;
                const pv = if (pi < tape.probe_names.len) (autodiff.getProbeValue(tape.probe_names[pi]) orelse 0.0) else 0.0;
                regs[cl.dst] = Af1.point(pv);
            },
        }
    }
    return regs[tape.output_reg].toInterval();
}

// ============================================================================
// Tier 2: 1D Axis-Separable Hoisting + SIMD128 (f32x4) Brick Evaluator
// ============================================================================

pub const F32x4 = @Vector(4, f32);

pub const AxisDep = enum(u3) {
    constant = 0b000,
    x_only = 0b001,
    y_only = 0b010,
    z_only = 0b100,
    mixed = 0b111,
};

pub const HoistedPlan = struct {
    alloc: std.mem.Allocator,
    clause_dep: []u4, // bits 0..2: x,y,z deps; bit 3: non-hoistable (FieldSample / Probe / Spill / Var>=3)
    can_use_simd: bool,

    pub fn build(alloc: std.mem.Allocator, clauses: []const RegClause) !HoistedPlan {
        const deps = try alloc.alloc(u4, clauses.len);
        var reg_dep: [256]u4 = @splat(0);
        var simd_ok = true;

        for (clauses, 0..) |cl, idx| {
            const d: u4 = switch (cl.op) {
                .Const => 0,
                .Var => if (cl.imm_or_aux < 3) (@as(u4, 1) << @intCast(cl.imm_or_aux)) else 0b1000,
                .Copy, .Neg, .Sqr, .Sin, .Cos, .Exp, .Log, .Sqrt, .Abs, .Tan => reg_dep[cl.src0],
                .RSmoothUnion, .RSmoothIntersect => reg_dep[cl.src0] | reg_dep[cl.src1] | reg_dep[cl.getSrc2()],
                .FieldSample, .Probe, .Load, .Store => blk: {
                    if (cl.op == .FieldSample or cl.op == .Load or cl.op == .Store) simd_ok = false;
                    break :blk 0b1000;
                },
                else => reg_dep[cl.src0] | reg_dep[cl.src1],
            };
            deps[idx] = d;
            if (cl.op != .Store) reg_dep[cl.dst] = d;
        }

        return .{
            .alloc = alloc,
            .clause_dep = deps,
            .can_use_simd = simd_ok,
        };
    }

    pub fn deinit(self: *HoistedPlan) void {
        self.alloc.free(self.clause_dep);
    }
};

inline fn evalSimdOp(cl: RegClause, regs: *[256]F32x4, probe_vals: []const f32) F32x4 {
    return switch (cl.op) {
        .Const => @splat(cl.getConstF32()),
        .Copy => regs[cl.src0],
        .Neg => -regs[cl.src0],
        .Add => regs[cl.src0] + regs[cl.src1],
        .Sub => regs[cl.src0] - regs[cl.src1],
        .Mul => regs[cl.src0] * regs[cl.src1],
        .Div => regs[cl.src0] / regs[cl.src1],
        .Sqr => regs[cl.src0] * regs[cl.src0],
        .Sqrt => @sqrt(@max(@as(F32x4, @splat(0.0)), regs[cl.src0])),
        .Abs => @abs(regs[cl.src0]),
        .AbsSmooth => blk: {
            const u = regs[cl.src0];
            const e = regs[cl.src1];
            break :blk @sqrt(u * u + e * e);
        },
        .Sin => @sin(regs[cl.src0]),
        .Cos => @cos(regs[cl.src0]),
        .Exp => @exp(regs[cl.src0]),
        .Log => @log(@max(@as(F32x4, @splat(1e-15)), regs[cl.src0])),
        .Min => @min(regs[cl.src0], regs[cl.src1]),
        .Max => @max(regs[cl.src0], regs[cl.src1]),
        .RUnion => blk: {
            const u = regs[cl.src0];
            const v = regs[cl.src1];
            break :blk u + v - @sqrt(u * u + v * v);
        },
        .RIntersect => blk: {
            const u = regs[cl.src0];
            const v = regs[cl.src1];
            break :blk u + v + @sqrt(u * u + v * v);
        },
        .Probe => blk: {
            const pi = cl.imm_or_aux;
            const pv: f32 = if (pi < probe_vals.len) probe_vals[pi] else 0.0;
            break :blk @splat(pv);
        },
        .Pow => blk: {
            const a = regs[cl.src0];
            const b = regs[cl.src1];
            var out: F32x4 = undefined;
            inline for (0..4) |lane| {
                out[lane] = std.math.pow(f32, a[lane], b[lane]);
            }
            break :blk out;
        },
        .RSmoothUnion => blk: {
            const u = regs[cl.src0];
            const v = regs[cl.src1];
            const k = regs[cl.getSrc2()];
            var out: F32x4 = undefined;
            inline for (0..4) |lane| {
                const kv = k[lane];
                if (kv <= 1e-7) {
                    out[lane] = @min(u[lane], v[lane]);
                } else {
                    const m = @min(u[lane], v[lane]);
                    out[lane] = m - kv * @log(@exp(-(u[lane] - m) / kv) + @exp(-(v[lane] - m) / kv));
                }
            }
            break :blk out;
        },
        .RSmoothIntersect => blk: {
            const u = -regs[cl.src0];
            const v = -regs[cl.src1];
            const k = regs[cl.getSrc2()];
            var out: F32x4 = undefined;
            inline for (0..4) |lane| {
                const kv = k[lane];
                if (kv <= 1e-7) {
                    out[lane] = -@min(u[lane], v[lane]);
                } else {
                    const m = @min(u[lane], v[lane]);
                    out[lane] = -(m - kv * @log(@exp(-(u[lane] - m) / kv) + @exp(-(v[lane] - m) / kv)));
                }
            }
            break :blk out;
        },
        .FoldTri => blk: {
            const a = regs[cl.src0];
            const p = regs[cl.src1];
            var out: F32x4 = undefined;
            inline for (0..4) |lane| {
                const pv = @max(@as(f32, 1e-7), p[lane]);
                const u = @mod(a[lane], pv);
                out[lane] = if (u <= 0.5 * pv) u else pv - u;
            }
            break :blk out;
        },
        .Tan => @tan(regs[cl.src0]),
        .Atan2 => blk: {
            const a = regs[cl.src0];
            const b = regs[cl.src1];
            var out: F32x4 = undefined;
            inline for (0..4) |lane| {
                out[lane] = std.math.atan2(a[lane], b[lane]);
            }
            break :blk out;
        },
        else => @splat(0.0),
    };
}

inline fn evalHoisted1DScalar(cl: RegClause, regs: *[256]f32, axis_coord: f32, probe_vals: []const f32) f32 {
    return switch (cl.op) {
        .Const => cl.getConstF32(),
        .Var => axis_coord,
        .Copy => regs[cl.src0],
        .Neg => -regs[cl.src0],
        .Add => regs[cl.src0] + regs[cl.src1],
        .Sub => regs[cl.src0] - regs[cl.src1],
        .Mul => regs[cl.src0] * regs[cl.src1],
        .Div => regs[cl.src0] / regs[cl.src1],
        .Sqr => regs[cl.src0] * regs[cl.src0],
        .Sqrt => @sqrt(@max(@as(f32, 0.0), regs[cl.src0])),
        .Abs => @abs(regs[cl.src0]),
        .AbsSmooth => blk: {
            const u = regs[cl.src0];
            const e = regs[cl.src1];
            break :blk @sqrt(u * u + e * e);
        },
        .Sin => @sin(regs[cl.src0]),
        .Cos => @cos(regs[cl.src0]),
        .Exp => @exp(regs[cl.src0]),
        .Log => @log(@max(@as(f32, 1e-15), regs[cl.src0])),
        .Min => @min(regs[cl.src0], regs[cl.src1]),
        .Max => @max(regs[cl.src0], regs[cl.src1]),
        .RUnion => regs[cl.src0] + regs[cl.src1] - @sqrt(regs[cl.src0] * regs[cl.src0] + regs[cl.src1] * regs[cl.src1]),
        .RIntersect => regs[cl.src0] + regs[cl.src1] + @sqrt(regs[cl.src0] * regs[cl.src0] + regs[cl.src1] * regs[cl.src1]),
        .Pow => std.math.pow(f32, regs[cl.src0], regs[cl.src1]),
        .FoldTri => blk: {
            const pv = @max(@as(f32, 1e-7), regs[cl.src1]);
            const u = @mod(regs[cl.src0], pv);
            break :blk if (u <= 0.5 * pv) u else pv - u;
        },
        .Tan => @tan(regs[cl.src0]),
        .Atan2 => std.math.atan2(regs[cl.src0], regs[cl.src1]),
        .Probe => if (cl.imm_or_aux < probe_vals.len) probe_vals[cl.imm_or_aux] else 0.0,
        else => 0.0,
    };
}

/// Evaluates an axis-aligned 3D grid `xs[nx] x ys[ny] x zs[nz]` (with `nx` multiple of 4 or generic, e.g. `2x2x2` cell or `18^3` brick)
/// using 1D axis-separable subexpression hoisting + f32x4 SIMD128 slices + exact f64 Tier-3 fallback near `|f| <= safeguard_eps` (K4).
pub fn evalBrickGridTier2(
    alloc: std.mem.Allocator,
    tape: *const RegTape,
    plan: *const HoistedPlan,
    xs: []const f64,
    ys: []const f64,
    zs: []const f64,
    out_vals: []f64,
    safeguard_eps: f64,
) !void {
    const nx = xs.len;
    const ny = ys.len;
    const nz = zs.len;
    const total = nx * ny * nz;
    if (out_vals.len < total) return error.BufferTooSmall;

    if (!plan.can_use_simd or tape.clauses.len == 0) {
        for (zs, 0..) |zv, iz| {
            for (ys, 0..) |yv, iy| {
                for (xs, 0..) |xv, ix| {
                    const idx = (iz * ny + iy) * nx + ix;
                    out_vals[idx] = tape.evalScalar(&.{ xv, yv, zv });
                }
            }
        }
        return;
    }

    var probe_vals_stack: [64]f32 = undefined;
    const pn_len = @min(tape.probe_names.len, probe_vals_stack.len);
    for (0..pn_len) |pi| {
        probe_vals_stack[pi] = @floatCast(autodiff.getProbeValue(tape.probe_names[pi]) orelse 0.0);
    }
    const probe_vals = probe_vals_stack[0..pn_len];

    // 1D Axis Hoisting tables: [reg] -> [coord_idx]
    // To avoid large allocations, only allocate 1D strips for distinct X-only / Y-only / Z-only clause outputs (<= 256)
    const strip_x = try alloc.alloc(f32, 256 * nx);
    defer alloc.free(strip_x);
    const strip_y = try alloc.alloc(f32, 256 * ny);
    defer alloc.free(strip_y);
    const strip_z = try alloc.alloc(f32, 256 * nz);
    defer alloc.free(strip_z);

    // Precompute 1D pure-X, pure-Y, pure-Z register strips
    for (xs, 0..) |xv, ix| {
        var r1: [256]f32 = undefined;
        const xf: f32 = @floatCast(xv);
        for (tape.clauses, 0..) |cl, ci| {
            const dep = plan.clause_dep[ci];
            if (dep == 0b000 or dep == 0b001) {
                const v = evalHoisted1DScalar(cl, &r1, xf, probe_vals);
                r1[cl.dst] = v;
                strip_x[@as(usize, cl.dst) * nx + ix] = v;
            }
        }
    }
    for (ys, 0..) |yv, iy| {
        var r1: [256]f32 = undefined;
        const yf: f32 = @floatCast(yv);
        for (tape.clauses, 0..) |cl, ci| {
            const dep = plan.clause_dep[ci];
            if (dep == 0b000 or dep == 0b010) {
                const v = evalHoisted1DScalar(cl, &r1, yf, probe_vals);
                r1[cl.dst] = v;
                strip_y[@as(usize, cl.dst) * ny + iy] = v;
            }
        }
    }
    for (zs, 0..) |zv, iz| {
        var r1: [256]f32 = undefined;
        const zf: f32 = @floatCast(zv);
        for (tape.clauses, 0..) |cl, ci| {
            const dep = plan.clause_dep[ci];
            if (dep == 0b000 or dep == 0b100) {
                const v = evalHoisted1DScalar(cl, &r1, zf, probe_vals);
                r1[cl.dst] = v;
                strip_z[@as(usize, cl.dst) * nz + iz] = v;
            }
        }
    }

    // 2. Evaluate 3D slice in SIMD f32x4 batches along X
    var simd_regs: [256]F32x4 = undefined;
    for (zs, 0..) |zv, iz| {
        for (ys, 0..) |yv, iy| {
            var ix: usize = 0;
            while (ix < nx) : (ix += 4) {
                const rem = @min(@as(usize, 4), nx - ix);
                var xv4: F32x4 = @splat(@floatCast(xs[ix]));
                if (rem > 1) xv4[1] = @floatCast(xs[ix + 1]);
                if (rem > 2) xv4[2] = @floatCast(xs[ix + 2]);
                if (rem > 3) xv4[3] = @floatCast(xs[ix + 3]);

                for (tape.clauses, 0..) |cl, ci| {
                    const dep = plan.clause_dep[ci];
                    if (dep == 0b001) {
                        var v: F32x4 = @splat(strip_x[@as(usize, cl.dst) * nx + ix]);
                        if (rem > 1) v[1] = strip_x[@as(usize, cl.dst) * nx + ix + 1];
                        if (rem > 2) v[2] = strip_x[@as(usize, cl.dst) * nx + ix + 2];
                        if (rem > 3) v[3] = strip_x[@as(usize, cl.dst) * nx + ix + 3];
                        simd_regs[cl.dst] = v;
                    } else if (dep == 0b010) {
                        simd_regs[cl.dst] = @splat(strip_y[@as(usize, cl.dst) * ny + iy]);
                    } else if (dep == 0b100) {
                        simd_regs[cl.dst] = @splat(strip_z[@as(usize, cl.dst) * nz + iz]);
                    } else if (cl.op == .Var) {
                        simd_regs[cl.dst] = switch (cl.imm_or_aux) {
                            0 => xv4,
                            1 => @splat(@floatCast(yv)),
                            2 => @splat(@floatCast(zv)),
                            else => @splat(0.0),
                        };
                    } else {
                        simd_regs[cl.dst] = evalSimdOp(cl, &simd_regs, probe_vals);
                    }
                }

                const res_arr: [4]f32 = simd_regs[tape.output_reg];
                const base_idx = (iz * ny + iy) * nx + ix;
                for (0..rem) |lane| {
                    const vf = res_arr[lane];
                    const vd: f64 = @floatCast(vf);
                    if (!std.math.isFinite(vd) or @abs(vd) <= safeguard_eps) {
                        // Exact f64 Tier-3 polish on borderline/near-zero corners
                        out_vals[base_idx + lane] = tape.evalScalar(&.{ xs[ix + lane], yv, zv });
                    } else {
                        out_vals[base_idx + lane] = vd;
                    }
                }
            }
        }
    }
}

/// Fast zero-allocation 8-corner SIMD evaluator for a single octree cell `[x0, x1] x [y0, y1] x [z0, z1]` (K4).
pub fn evalCell8CornersTier2(
    tape: *const RegTape,
    plan: *const HoistedPlan,
    cmin: [3]f64,
    cmax: [3]f64,
    out_vals: *[8]f64,
    safeguard_eps: f64,
) void {
    if (!plan.can_use_simd or tape.clauses.len == 0) {
        for (0..8) |k| {
            const x = if ((k & 1) != 0) cmax[0] else cmin[0];
            const y = if ((k & 2) != 0) cmax[1] else cmin[1];
            const z = if ((k & 4) != 0) cmax[2] else cmin[2];
            out_vals[k] = tape.evalScalar(&.{ x, y, z });
        }
        return;
    }

    var probe_vals_stack: [64]f32 = undefined;
    const pn_len = @min(tape.probe_names.len, probe_vals_stack.len);
    for (0..pn_len) |pi| {
        probe_vals_stack[pi] = @floatCast(autodiff.getProbeValue(tape.probe_names[pi]) orelse 0.0);
    }
    const probe_vals = probe_vals_stack[0..pn_len];

    const x0f: f32 = @floatCast(cmin[0]);
    const x1f: f32 = @floatCast(cmax[0]);
    const y0f: f32 = @floatCast(cmin[1]);
    const y1f: f32 = @floatCast(cmax[1]);
    const z0f: f32 = @floatCast(cmin[2]);
    const z1f: f32 = @floatCast(cmax[2]);

    // Corners 0..3 have z = z0f, corners 4..7 have z = z1f:
    // (0,0), (1,0), (0,1), (1,1)
    const x4: F32x4 = .{ x0f, x1f, x0f, x1f };
    const y4: F32x4 = .{ y0f, y0f, y1f, y1f };

    // 1D hoisting across 2 values per axis
    var hx0: [256]f32 = undefined;
    var hx1: [256]f32 = undefined;
    var hy0: [256]f32 = undefined;
    var hy1: [256]f32 = undefined;
    var hz0: [256]f32 = undefined;
    var hz1: [256]f32 = undefined;

    for (tape.clauses, 0..) |cl, ci| {
        switch (plan.clause_dep[ci]) {
            0b000, 0b001 => {
                hx0[cl.dst] = evalHoisted1DScalar(cl, &hx0, x0f, probe_vals);
                hx1[cl.dst] = evalHoisted1DScalar(cl, &hx1, x1f, probe_vals);
                if (plan.clause_dep[ci] == 0b000) {
                    hy0[cl.dst] = hx0[cl.dst];
                    hy1[cl.dst] = hx0[cl.dst];
                    hz0[cl.dst] = hx0[cl.dst];
                    hz1[cl.dst] = hx0[cl.dst];
                }
            },
            0b010 => {
                hy0[cl.dst] = evalHoisted1DScalar(cl, &hy0, y0f, probe_vals);
                hy1[cl.dst] = evalHoisted1DScalar(cl, &hy1, y1f, probe_vals);
            },
            0b100 => {
                hz0[cl.dst] = evalHoisted1DScalar(cl, &hz0, z0f, probe_vals);
                hz1[cl.dst] = evalHoisted1DScalar(cl, &hz1, z1f, probe_vals);
            },
            else => {},
        }
    }

    var simd_regs: [256]F32x4 = undefined;
    for (0..2) |zi| {
        const zf = if (zi == 0) z0f else z1f;
        const z4: F32x4 = @splat(zf);
        for (tape.clauses, 0..) |cl, ci| {
            const dep = plan.clause_dep[ci];
            if (dep == 0b001) {
                simd_regs[cl.dst] = .{ hx0[cl.dst], hx1[cl.dst], hx0[cl.dst], hx1[cl.dst] };
            } else if (dep == 0b010) {
                simd_regs[cl.dst] = .{ hy0[cl.dst], hy0[cl.dst], hy1[cl.dst], hy1[cl.dst] };
            } else if (dep == 0b100) {
                simd_regs[cl.dst] = @splat(if (zi == 0) hz0[cl.dst] else hz1[cl.dst]);
            } else if (cl.op == .Var) {
                simd_regs[cl.dst] = switch (cl.imm_or_aux) {
                    0 => x4,
                    1 => y4,
                    2 => z4,
                    else => @splat(0.0),
                };
            } else {
                simd_regs[cl.dst] = evalSimdOp(cl, &simd_regs, probe_vals);
            }
        }
        const res = simd_regs[tape.output_reg];
        inline for (0..4) |lane| {
            const k = zi * 4 + lane;
            const vd: f64 = @floatCast(res[lane]);
            if (!std.math.isFinite(vd) or @abs(vd) <= safeguard_eps) {
                const x = if ((k & 1) != 0) cmax[0] else cmin[0];
                const y = if ((k & 2) != 0) cmax[1] else cmin[1];
                const z = if ((k & 4) != 0) cmax[2] else cmin[2];
                out_vals[k] = tape.evalScalar(&.{ x, y, z });
            } else {
                out_vals[k] = vd;
            }
        }
    }
}

// ============================================================================
// K5: Crease-Exempt Plantinga-Vegter Interval-Gradient Isotopy Subdivision
// ============================================================================

const GradIv = struct {
    iv: Interval,
    gx: Interval,
    gy: Interval,
    gz: Interval,
    cone_ok: bool,
    is_crease: bool,
};

inline fn minSelfProd(iv: Interval) f64 {
    if (iv.min >= 0.0) return iv.min * iv.min;
    if (iv.max <= 0.0) return iv.max * iv.max;
    return iv.min * iv.max; // strictly <= 0 when interval straddles 0
}

pub inline fn isAcuteGradCone(gx: Interval, gy: Interval, gz: Interval) bool {
    // Plantinga-Vegter isotopy check: inf_{u,v in Box(grad)} (u . v) > 0
    return (minSelfProd(gx) + minSelfProd(gy) + minSelfProd(gz)) > 1e-12;
}

/// Evaluates Plantinga-Vegter `<Box grad F, Box grad F> > 0` with sharp CSG crease exemption (K5).
/// When an active `.Min`/`.Max`/`.RUnion`/`.RIntersect`/`.Abs` node straddles a sharp edge whose
/// active operand branches individually satisfy the acute-cone check (e.g. 90° mechanical box-TPMS crease),
/// `is_crease` exempts the cell from infinite subdivision down to max_depth.
pub fn checkPlantingaVegterCone(tape: *const RegTape, box: []const Interval) struct { acute_cone: bool, is_crease: bool } {
    if (tape.clauses.len == 0) return .{ .acute_cone = true, .is_crease = false };
    var regs: [256]GradIv = undefined;
    var spills: [512]GradIv = undefined;

    for (tape.clauses) |cl| {
        if (cl.op == .Store) {
            spills[@min(cl.imm_or_aux, spills.len - 1)] = regs[cl.src0];
            continue;
        }
        regs[cl.dst] = switch (cl.op) {
            .Const => blk: {
                const ci = cl.getConstF64Idx();
                const v: f64 = if (ci < tape.const_f64_pool.len) tape.const_f64_pool[ci] else @floatCast(cl.getConstF32());
                break :blk .{ .iv = Interval.point(v), .gx = Interval.point(0), .gy = Interval.point(0), .gz = Interval.point(0), .cone_ok = true, .is_crease = false };
            },
            .Var => blk: {
                const vi = cl.imm_or_aux;
                const iv = if (vi < box.len) box[vi] else Interval.point(0.0);
                break :blk .{
                    .iv = iv,
                    .gx = Interval.point(if (vi == 0) 1.0 else 0.0),
                    .gy = Interval.point(if (vi == 1) 1.0 else 0.0),
                    .gz = Interval.point(if (vi == 2) 1.0 else 0.0),
                    .cone_ok = true,
                    .is_crease = false,
                };
            },
            .Copy => regs[cl.src0],
            .Neg => blk: {
                const a = regs[cl.src0];
                break :blk .{ .iv = a.iv.neg(), .gx = a.gx.neg(), .gy = a.gy.neg(), .gz = a.gz.neg(), .cone_ok = a.cone_ok, .is_crease = a.is_crease };
            },
            .Load => spills[@min(cl.imm_or_aux, spills.len - 1)],
            .Store => unreachable,
            .Add => blk: {
                const a = regs[cl.src0];
                const b = regs[cl.src1];
                const gx = a.gx.add(b.gx);
                const gy = a.gy.add(b.gy);
                const gz = a.gz.add(b.gz);
                break :blk .{ .iv = a.iv.add(b.iv), .gx = gx, .gy = gy, .gz = gz, .cone_ok = isAcuteGradCone(gx, gy, gz), .is_crease = a.is_crease or b.is_crease };
            },
            .Sub => blk: {
                const a = regs[cl.src0];
                const b = regs[cl.src1];
                const gx = a.gx.sub(b.gx);
                const gy = a.gy.sub(b.gy);
                const gz = a.gz.sub(b.gz);
                break :blk .{ .iv = a.iv.sub(b.iv), .gx = gx, .gy = gy, .gz = gz, .cone_ok = isAcuteGradCone(gx, gy, gz), .is_crease = a.is_crease or b.is_crease };
            },
            .Mul => blk: {
                const a = regs[cl.src0];
                const b = regs[cl.src1];
                const gx = a.iv.mul(b.gx).add(b.iv.mul(a.gx));
                const gy = a.iv.mul(b.gy).add(b.iv.mul(a.gy));
                const gz = a.iv.mul(b.gz).add(b.iv.mul(a.gz));
                break :blk .{ .iv = a.iv.mul(b.iv), .gx = gx, .gy = gy, .gz = gz, .cone_ok = isAcuteGradCone(gx, gy, gz), .is_crease = a.is_crease or b.is_crease };
            },
            .Sqr => blk: {
                const a = regs[cl.src0];
                const two_a = a.iv.mul(Interval.point(2.0));
                const gx = two_a.mul(a.gx);
                const gy = two_a.mul(a.gy);
                const gz = two_a.mul(a.gz);
                break :blk .{ .iv = a.iv.sqr(), .gx = gx, .gy = gy, .gz = gz, .cone_ok = isAcuteGradCone(gx, gy, gz), .is_crease = a.is_crease };
            },
            .Sin => blk: {
                const a = regs[cl.src0];
                const c = a.iv.cos();
                const gx = c.mul(a.gx);
                const gy = c.mul(a.gy);
                const gz = c.mul(a.gz);
                break :blk .{ .iv = a.iv.sin(), .gx = gx, .gy = gy, .gz = gz, .cone_ok = isAcuteGradCone(gx, gy, gz), .is_crease = a.is_crease };
            },
            .Cos => blk: {
                const a = regs[cl.src0];
                const s = a.iv.sin().neg();
                const gx = s.mul(a.gx);
                const gy = s.mul(a.gy);
                const gz = s.mul(a.gz);
                break :blk .{ .iv = a.iv.cos(), .gx = gx, .gy = gy, .gz = gz, .cone_ok = isAcuteGradCone(gx, gy, gz), .is_crease = a.is_crease };
            },
            .Abs => blk: {
                const a = regs[cl.src0];
                if (a.iv.min >= 0.0) break :blk a;
                if (a.iv.max <= 0.0) break :blk .{ .iv = a.iv.neg(), .gx = a.gx.neg(), .gy = a.gy.neg(), .gz = a.gz.neg(), .cone_ok = a.cone_ok, .is_crease = a.is_crease };
                // Abs straddles 0: sharp fold! If underlying smooth operand has acute cone, mark crease!
                const unit_iv = Interval.init(-1.0, 1.0);
                break :blk .{
                    .iv = a.iv.abs(),
                    .gx = unit_iv.mul(a.gx),
                    .gy = unit_iv.mul(a.gy),
                    .gz = unit_iv.mul(a.gz),
                    .cone_ok = false,
                    .is_crease = a.cone_ok or a.is_crease,
                };
            },
            .AbsSmooth => blk: {
                const a = regs[cl.src0];
                const e = regs[cl.src1];
                const iv = a.iv.absSmooth(e.iv);
                if (a.iv.min >= 0.0) {
                    const s = a.iv.div(iv);
                    const gx = s.mul(a.gx);
                    const gy = s.mul(a.gy);
                    const gz = s.mul(a.gz);
                    break :blk .{ .iv = iv, .gx = gx, .gy = gy, .gz = gz, .cone_ok = isAcuteGradCone(gx, gy, gz), .is_crease = a.is_crease };
                } else if (a.iv.max <= 0.0) {
                    const s = a.iv.div(iv);
                    const gx = s.mul(a.gx);
                    const gy = s.mul(a.gy);
                    const gz = s.mul(a.gz);
                    break :blk .{ .iv = iv, .gx = gx, .gy = gy, .gz = gz, .cone_ok = isAcuteGradCone(gx, gy, gz), .is_crease = a.is_crease };
                } else {
                    const unit_iv = Interval.init(-1.0, 1.0);
                    break :blk .{
                        .iv = iv,
                        .gx = unit_iv.mul(a.gx),
                        .gy = unit_iv.mul(a.gy),
                        .gz = unit_iv.mul(a.gz),
                        .cone_ok = false,
                        .is_crease = a.cone_ok or a.is_crease,
                    };
                }
            },
            .Min, .Max, .RUnion, .RIntersect => blk: {
                const a = regs[cl.src0];
                const b = regs[cl.src1];
                const iv = switch (cl.op) {
                    .Min => a.iv.minOp(b.iv),
                    .Max => a.iv.maxOp(b.iv),
                    .RUnion => a.iv.rUnion(b.iv),
                    .RIntersect => a.iv.rIntersect(b.iv),
                    else => unreachable,
                };
                if ((cl.op == .Min and a.iv.max <= b.iv.min) or (cl.op == .Max and a.iv.min >= b.iv.max)) {
                    break :blk a;
                }
                if ((cl.op == .Min and b.iv.max <= a.iv.min) or (cl.op == .Max and b.iv.min >= a.iv.max)) {
                    break :blk b;
                }
                const gx = Interval.init(@min(a.gx.min, b.gx.min), @max(a.gx.max, b.gx.max));
                const gy = Interval.init(@min(a.gy.min, b.gy.min), @max(a.gy.max, b.gy.max));
                const gz = Interval.init(@min(a.gz.min, b.gz.min), @max(a.gz.max, b.gz.max));
                const cone = isAcuteGradCone(gx, gy, gz);
                // Crease exemption: both branches individually have valid cones while their junction spans >90 deg
                const crease_here = !cone and ((a.cone_ok or a.is_crease) and (b.cone_ok or b.is_crease));
                break :blk .{
                    .iv = iv,
                    .gx = gx,
                    .gy = gy,
                    .gz = gz,
                    .cone_ok = cone,
                    .is_crease = crease_here or a.is_crease or b.is_crease,
                };
            },
            else => blk: {
                const a = regs[cl.src0];
                const b = regs[cl.src1];
                const big = Interval.init(-10.0, 10.0);
                break :blk .{ .iv = a.iv.sub(b.iv), .gx = big, .gy = big, .gz = big, .cone_ok = false, .is_crease = a.is_crease or b.is_crease };
            },
        };
    }

    const out = regs[tape.output_reg];
    return .{ .acute_cone = out.cone_ok, .is_crease = out.is_crease };
}

test "K4 AF1 and SIMD128 1D-hoisted evaluator match f64 scalar with tighter coarse bounds" {
    const alloc = std.testing.allocator;
    const dag_mod = @import("dag.zig");
    const rewrite = @import("rewrite.zig");

    var vm = std.StringHashMap(u32).init(alloc);
    defer vm.deinit();
    try vm.put("x", 0);
    try vm.put("y", 1);
    try vm.put("z", 2);

    // Rotated box SDF: 45-degree coordinate rotation where AF1 eliminates sqrt(2) IA wrapping!
    var expr = try autodiff.compileExpressionWithContext(alloc, "r_intersect(abs(0.70710678*x - 0.70710678*y) - 5.0, abs(0.70710678*x + 0.70710678*y) - 5.0)", .field, &vm);
    defer expr.deinit();

    var dag = try dag_mod.SsaDag.fromExpression(alloc, &expr);
    defer dag.deinit();
    try rewrite.optimizeDag(alloc, &dag, null);

    var tape = try reg_tape.compileFromDag(alloc, &dag, 32);
    defer tape.deinit();

    var plan = try HoistedPlan.build(alloc, tape.clauses);
    defer plan.deinit();

    const dom = [3]Interval{ Interval.init(10.0, 14.0), Interval.init(0.0, 4.0), Interval.init(-1.0, 1.0) };
    const ia_iv = expr.evalInterval(&dom);
    const af1_iv = evalRegTapeAffine(&tape, &dom);
    // AF1 produces strictly tighter or equal enclosure on rotated coordinates
    try std.testing.expect((af1_iv.max - af1_iv.min) <= (ia_iv.max - ia_iv.min) + 1e-9);

    // 4x2x2 brick SIMD evaluation matches exact f64 scalar
    const xs = [_]f64{ 0.0, 2.0, 5.0, 8.0 };
    const ys = [_]f64{ 0.0, 3.0 };
    const zs = [_]f64{ -0.5, 0.5 };
    var out_v: [16]f64 = undefined;
    try evalBrickGridTier2(alloc, &tape, &plan, &xs, &ys, &zs, &out_v, 1e-3);
    for (zs, 0..) |zv, iz| {
        for (ys, 0..) |yv, iy| {
            for (xs, 0..) |xv, ix| {
                const idx = (iz * 2 + iy) * 4 + ix;
                try std.testing.expectApproxEqAbs(expr.evalScalar(&.{ xv, yv, zv }), out_v[idx], 1e-4);
            }
        }
    }
}

test "K5 Plantinga-Vegter detects acute cone vs sharp 90-degree crease exemption" {
    const alloc = std.testing.allocator;
    const dag_mod = @import("dag.zig");

    var vm = std.StringHashMap(u32).init(alloc);
    defer vm.deinit();
    try vm.put("x", 0);
    try vm.put("y", 1);
    try vm.put("z", 2);

    // Sharp 90-degree corner min/max CSG intersection of x-5 and y-5 near (5, 5, 0)
    var expr = try autodiff.compileExpressionWithContext(alloc, "max(x - 5.0, y - 5.0)", .field, &vm);
    defer expr.deinit();
    var dag = try dag_mod.SsaDag.fromExpression(alloc, &expr);
    defer dag.deinit();
    var tape = try reg_tape.compileFromDag(alloc, &dag, 32);
    defer tape.deinit();

    const corner_box = [3]Interval{ Interval.init(4.5, 5.5), Interval.init(4.5, 5.5), Interval.init(-0.5, 0.5) };
    const pv_corner = checkPlantingaVegterCone(&tape, &corner_box);
    try std.testing.expect(!pv_corner.acute_cone);
    try std.testing.expect(pv_corner.is_crease);

    const smooth_box = [3]Interval{ Interval.init(4.5, 5.5), Interval.init(0.0, 1.0), Interval.init(-0.5, 0.5) };
    const pv_smooth = checkPlantingaVegterCone(&tape, &smooth_box);
    try std.testing.expect(pv_smooth.acute_cone);
    try std.testing.expect(!pv_smooth.is_crease);
}
