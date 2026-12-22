const std = @import("std");
const memory = @import("memory.zig");
const memory_map = @import("memory_map.zig");
const topo_id_mod = @import("topo/topo_id.zig");
pub const TopoId = topo_id_mod.TopoId;
pub const h64 = topo_id_mod.h64;
pub const dag = @import("autodiff/dag.zig");
pub const rewrite = @import("autodiff/rewrite.zig");
pub const reg_tape = @import("autodiff/reg_tape.zig");
pub const field_mipmap = @import("autodiff/field_mipmap.zig");
pub const slice_eval = @import("autodiff/slice_eval.zig");

// ============================================================================
// Dual Numbers for Exact Analytical Forward-Mode Automatic Differentiation
// ============================================================================

pub const Dual = struct {
    val: f64,
    der: f64,
    depends_on_seed: bool = false,

    pub fn constant(v: f64) Dual {
        return .{ .val = v, .der = 0.0, .depends_on_seed = false };
    }

    pub fn variable(v: f64, is_seed: bool) Dual {
        return .{ .val = v, .der = if (is_seed) 1.0 else 0.0, .depends_on_seed = is_seed };
    }

    pub fn add(a: Dual, b: Dual) Dual {
        return .{
            .val = a.val + b.val,
            .der = a.der + b.der,
            .depends_on_seed = a.depends_on_seed or b.depends_on_seed,
        };
    }

    pub fn sub(a: Dual, b: Dual) Dual {
        return .{
            .val = a.val - b.val,
            .der = a.der - b.der,
            .depends_on_seed = a.depends_on_seed or b.depends_on_seed,
        };
    }

    pub fn mul(a: Dual, b: Dual) Dual {
        return .{
            .val = a.val * b.val,
            .der = a.val * b.der + a.der * b.val,
            .depends_on_seed = a.depends_on_seed or b.depends_on_seed,
        };
    }

    pub fn div(a: Dual, b: Dual) Dual {
        if (@abs(b.val) <= 1e-30) {
            return .{
                .val = std.math.nan(f64),
                .der = std.math.nan(f64),
                .depends_on_seed = a.depends_on_seed or b.depends_on_seed,
            };
        }
        const inv_b = 1.0 / b.val;
        return .{
            .val = a.val * inv_b,
            .der = (a.der * b.val - a.val * b.der) * (inv_b * inv_b),
            .depends_on_seed = a.depends_on_seed or b.depends_on_seed,
        };
    }

    pub fn neg(a: Dual) Dual {
        return .{ .val = -a.val, .der = -a.der, .depends_on_seed = a.depends_on_seed };
    }

    pub fn sqr(a: Dual) Dual {
        return .{
            .val = a.val * a.val,
            .der = 2.0 * a.val * a.der,
            .depends_on_seed = a.depends_on_seed,
        };
    }

    pub fn sqrt(a: Dual) Dual {
        if (a.val < 0.0) {
            return .{ .val = std.math.nan(f64), .der = std.math.nan(f64), .depends_on_seed = a.depends_on_seed };
        }
        const s = @sqrt(a.val);
        if (s <= 1e-15) {
            // CDML §3.3.1: SQRT rule divides by zero at u = 0 when differentiating wrt active seed
            const d = if (a.depends_on_seed or @abs(a.der) > 0.0) std.math.nan(f64) else 0.0;
            return .{ .val = 0.0, .der = d, .depends_on_seed = a.depends_on_seed };
        }
        return .{
            .val = s,
            .der = a.der / (2.0 * s),
            .depends_on_seed = a.depends_on_seed,
        };
    }

    pub fn sin(a: Dual) Dual {
        return .{
            .val = @sin(a.val),
            .der = a.der * @cos(a.val),
            .depends_on_seed = a.depends_on_seed,
        };
    }

    pub fn cos(a: Dual) Dual {
        return .{
            .val = @cos(a.val),
            .der = -a.der * @sin(a.val),
            .depends_on_seed = a.depends_on_seed,
        };
    }

    pub fn exp(a: Dual) Dual {
        const v = @exp(a.val);
        return .{ .val = v, .der = v * a.der, .depends_on_seed = a.depends_on_seed };
    }

    pub fn log(a: Dual) Dual {
        if (a.val <= 0.0) {
            return .{ .val = std.math.nan(f64), .der = std.math.nan(f64), .depends_on_seed = a.depends_on_seed };
        }
        const v = @log(a.val);
        return .{ .val = v, .der = a.der / a.val, .depends_on_seed = a.depends_on_seed };
    }

    pub fn abs(a: Dual) Dual {
        const v = @abs(a.val);
        const d = if (a.val > 0.0) a.der else if (a.val < 0.0) -a.der else 0.0;
        return .{ .val = v, .der = d, .depends_on_seed = a.depends_on_seed };
    }

    pub fn absSmooth(u: Dual, eps: Dual) Dual {
        const s = @sqrt(u.val * u.val + eps.val * eps.val);
        const d = if (s > 1e-15) (u.val * u.der + eps.val * eps.der) / s else 0.0;
        return .{
            .val = s,
            .der = d,
            .depends_on_seed = u.depends_on_seed or eps.depends_on_seed,
        };
    }

    pub fn rUnion(u: Dual, v: Dual) Dual {
        const s = @sqrt(u.val * u.val + v.val * v.val);
        const val = u.val + v.val - s;
        const der = if (s > 1e-15)
            u.der * (1.0 - u.val / s) + v.der * (1.0 - v.val / s)
        else
            u.der + v.der;
        return .{
            .val = val,
            .der = der,
            .depends_on_seed = u.depends_on_seed or v.depends_on_seed,
        };
    }

    pub fn rIntersect(u: Dual, v: Dual) Dual {
        const s = @sqrt(u.val * u.val + v.val * v.val);
        const val = u.val + v.val + s;
        const der = if (s > 1e-15)
            u.der * (1.0 + u.val / s) + v.der * (1.0 + v.val / s)
        else
            u.der + v.der;
        return .{
            .val = val,
            .der = der,
            .depends_on_seed = u.depends_on_seed or v.depends_on_seed,
        };
    }

    /// Shifted Log-Sum-Exp smooth union: C-infinity, strictly associative, strictly monotonic.
    pub fn rSmoothUnion(u: Dual, v: Dual, k: Dual) Dual {
        if (k.val <= 1e-15) {
            return if (u.val <= v.val) u else v;
        }
        const m = @min(u.val, v.val);
        const du = u.val - m;
        const dv = v.val - m;
        const ea = @exp(-du / k.val);
        const eb = @exp(-dv / k.val);
        const sum = ea + eb;
        const lse = @log(sum);
        const val = m - k.val * lse;
        const wa = ea / sum;
        const wb = eb / sum;
        const dk = -lse - (du * wa + dv * wb) / k.val;
        return .{
            .val = val,
            .der = wa * u.der + wb * v.der + dk * k.der,
            .depends_on_seed = u.depends_on_seed or v.depends_on_seed or k.depends_on_seed,
        };
    }

    pub fn rSmoothIntersect(u: Dual, v: Dual, k: Dual) Dual {
        return u.neg().rSmoothUnion(v.neg(), k).neg();
    }

    /// Continuous C0 triangle-wave spatial folding with period p > 0 and unit slope |df/dx| = 1.
    pub fn foldTri(u: Dual, p: Dual) Dual {
        const pv = @abs(p.val);
        if (pv <= 1e-15) return Dual.constant(0.0);
        const q = (u.val + 0.5 * pv) / pv;
        const r = (q - @floor(q)) * pv - 0.5 * pv;
        const val = @abs(r);
        const sgn: f64 = if (r > 0.0) 1.0 else if (r < 0.0) -1.0 else 0.0;
        return .{
            .val = val,
            .der = sgn * u.der,
            .depends_on_seed = u.depends_on_seed or p.depends_on_seed,
        };
    }

    pub fn minOp(u: Dual, v: Dual) Dual {
        return if (u.val <= v.val) u else v;
    }

    pub fn maxOp(u: Dual, v: Dual) Dual {
        return if (u.val >= v.val) u else v;
    }

    pub fn tanOp(u: Dual) Dual {
        const c = @cos(u.val);
        const denom = c * c;
        return .{
            .val = @tan(u.val),
            .der = if (@abs(denom) > 1e-15) u.der / denom else 0.0,
            .depends_on_seed = u.depends_on_seed,
        };
    }

    pub fn atan2Op(y: Dual, x: Dual) Dual {
        const r2 = x.val * x.val + y.val * y.val;
        return .{
            .val = std.math.atan2(y.val, x.val),
            .der = if (r2 > 1e-15) (x.val * y.der - y.val * x.der) / r2 else 0.0,
            .depends_on_seed = y.depends_on_seed or x.depends_on_seed,
        };
    }

    pub fn pow(a: Dual, b: Dual) Dual {
        const p = b.val;
        if (@abs(b.der) <= 1e-16 and !b.depends_on_seed) {
            if (p == 2.0) return a.sqr();
            if (p == 0.5) return a.sqrt();
            if (p == 0.0) return constant(1.0);
            if (p == 1.0) return a;
            const val = std.math.pow(f64, a.val, p);
            const der = if (std.math.approxEqAbs(f64, a.val, 0.0, 1e-15))
                0.0
            else
                p * std.math.pow(f64, a.val, p - 1.0) * a.der;
            return .{ .val = val, .der = der, .depends_on_seed = a.depends_on_seed };
        }
        if (a.val <= 0.0) {
            return .{ .val = std.math.nan(f64), .der = std.math.nan(f64), .depends_on_seed = true };
        }
        const val = std.math.pow(f64, a.val, p);
        const der = std.math.pow(f64, a.val, p - 1.0) * (p * a.der + a.val * @log(a.val) * b.der);
        return .{
            .val = val,
            .der = der,
            .depends_on_seed = a.depends_on_seed or b.depends_on_seed,
        };
    }
};

pub const Dual3 = struct {
    val: f64,
    dx: f64,
    dy: f64,
    dz: f64,
    depends_on_seed: bool = false,

    pub inline fn constant(v: f64) Dual3 {
        return .{ .val = v, .dx = 0.0, .dy = 0.0, .dz = 0.0, .depends_on_seed = false };
    }

    pub inline fn variable(v: f64, axis: usize) Dual3 {
        return .{
            .val = v,
            .dx = if (axis == 0) 1.0 else 0.0,
            .dy = if (axis == 1) 1.0 else 0.0,
            .dz = if (axis == 2) 1.0 else 0.0,
            .depends_on_seed = axis < 3,
        };
    }

    pub inline fn add(a: Dual3, b: Dual3) Dual3 {
        return .{
            .val = a.val + b.val,
            .dx = a.dx + b.dx,
            .dy = a.dy + b.dy,
            .dz = a.dz + b.dz,
            .depends_on_seed = a.depends_on_seed or b.depends_on_seed,
        };
    }

    pub inline fn sub(a: Dual3, b: Dual3) Dual3 {
        return .{
            .val = a.val - b.val,
            .dx = a.dx - b.dx,
            .dy = a.dy - b.dy,
            .dz = a.dz - b.dz,
            .depends_on_seed = a.depends_on_seed or b.depends_on_seed,
        };
    }

    pub inline fn mul(a: Dual3, b: Dual3) Dual3 {
        return .{
            .val = a.val * b.val,
            .dx = a.val * b.dx + a.dx * b.val,
            .dy = a.val * b.dy + a.dy * b.val,
            .dz = a.val * b.dz + a.dz * b.val,
            .depends_on_seed = a.depends_on_seed or b.depends_on_seed,
        };
    }

    pub inline fn div(a: Dual3, b: Dual3) Dual3 {
        if (@abs(b.val) <= 1e-30) {
            return .{
                .val = std.math.nan(f64),
                .dx = std.math.nan(f64),
                .dy = std.math.nan(f64),
                .dz = std.math.nan(f64),
                .depends_on_seed = a.depends_on_seed or b.depends_on_seed,
            };
        }
        const inv_b = 1.0 / b.val;
        const inv_b2 = inv_b * inv_b;
        return .{
            .val = a.val * inv_b,
            .dx = (a.dx * b.val - a.val * b.dx) * inv_b2,
            .dy = (a.dy * b.val - a.val * b.dy) * inv_b2,
            .dz = (a.dz * b.val - a.val * b.dz) * inv_b2,
            .depends_on_seed = a.depends_on_seed or b.depends_on_seed,
        };
    }

    pub inline fn neg(a: Dual3) Dual3 {
        return .{ .val = -a.val, .dx = -a.dx, .dy = -a.dy, .dz = -a.dz, .depends_on_seed = a.depends_on_seed };
    }

    pub inline fn sqr(a: Dual3) Dual3 {
        const two_val = 2.0 * a.val;
        return .{
            .val = a.val * a.val,
            .dx = two_val * a.dx,
            .dy = two_val * a.dy,
            .dz = two_val * a.dz,
            .depends_on_seed = a.depends_on_seed,
        };
    }

    pub inline fn sqrt(a: Dual3) Dual3 {
        if (a.val < 0.0) {
            return .{
                .val = std.math.nan(f64),
                .dx = std.math.nan(f64),
                .dy = std.math.nan(f64),
                .dz = std.math.nan(f64),
                .depends_on_seed = a.depends_on_seed,
            };
        }
        const s = @sqrt(a.val);
        if (s <= 1e-15) {
            const nan_v = std.math.nan(f64);
            return .{
                .val = 0.0,
                .dx = if (a.depends_on_seed or @abs(a.dx) > 0.0) nan_v else 0.0,
                .dy = if (a.depends_on_seed or @abs(a.dy) > 0.0) nan_v else 0.0,
                .dz = if (a.depends_on_seed or @abs(a.dz) > 0.0) nan_v else 0.0,
                .depends_on_seed = a.depends_on_seed,
            };
        }
        const inv = 0.5 / s;
        return .{
            .val = s,
            .dx = a.dx * inv,
            .dy = a.dy * inv,
            .dz = a.dz * inv,
            .depends_on_seed = a.depends_on_seed,
        };
    }

    pub inline fn sin(a: Dual3) Dual3 {
        const s = @sin(a.val);
        const c = @cos(a.val);
        return .{
            .val = s,
            .dx = a.dx * c,
            .dy = a.dy * c,
            .dz = a.dz * c,
            .depends_on_seed = a.depends_on_seed,
        };
    }

    pub inline fn cos(a: Dual3) Dual3 {
        const c = @cos(a.val);
        const ns = -@sin(a.val);
        return .{
            .val = c,
            .dx = a.dx * ns,
            .dy = a.dy * ns,
            .dz = a.dz * ns,
            .depends_on_seed = a.depends_on_seed,
        };
    }

    pub inline fn exp(a: Dual3) Dual3 {
        const v = @exp(a.val);
        return .{
            .val = v,
            .dx = v * a.dx,
            .dy = v * a.dy,
            .dz = v * a.dz,
            .depends_on_seed = a.depends_on_seed,
        };
    }

    pub inline fn log(a: Dual3) Dual3 {
        if (a.val <= 0.0) {
            return .{
                .val = std.math.nan(f64),
                .dx = std.math.nan(f64),
                .dy = std.math.nan(f64),
                .dz = std.math.nan(f64),
                .depends_on_seed = a.depends_on_seed,
            };
        }
        const inv = 1.0 / a.val;
        return .{
            .val = @log(a.val),
            .dx = a.dx * inv,
            .dy = a.dy * inv,
            .dz = a.dz * inv,
            .depends_on_seed = a.depends_on_seed,
        };
    }

    pub inline fn abs(a: Dual3) Dual3 {
        const v = @abs(a.val);
        if (a.val > 0.0) return .{ .val = v, .dx = a.dx, .dy = a.dy, .dz = a.dz, .depends_on_seed = a.depends_on_seed };
        if (a.val < 0.0) return .{ .val = v, .dx = -a.dx, .dy = -a.dy, .dz = -a.dz, .depends_on_seed = a.depends_on_seed };
        return .{ .val = v, .dx = 0.0, .dy = 0.0, .dz = 0.0, .depends_on_seed = a.depends_on_seed };
    }

    pub inline fn absSmooth(u: Dual3, eps: Dual3) Dual3 {
        const s = @sqrt(u.val * u.val + eps.val * eps.val);
        if (s > 1e-15) {
            const inv_s = 1.0 / s;
            return .{
                .val = s,
                .dx = (u.val * u.dx + eps.val * eps.dx) * inv_s,
                .dy = (u.val * u.dy + eps.val * eps.dy) * inv_s,
                .dz = (u.val * u.dz + eps.val * eps.dz) * inv_s,
                .depends_on_seed = u.depends_on_seed or eps.depends_on_seed,
            };
        }
        return .{ .val = s, .dx = 0.0, .dy = 0.0, .dz = 0.0, .depends_on_seed = u.depends_on_seed or eps.depends_on_seed };
    }

    pub inline fn rUnion(u: Dual3, v: Dual3) Dual3 {
        const s = @sqrt(u.val * u.val + v.val * v.val);
        const val = u.val + v.val - s;
        if (s > 1e-15) {
            const wu = 1.0 - u.val / s;
            const wv = 1.0 - v.val / s;
            return .{
                .val = val,
                .dx = u.dx * wu + v.dx * wv,
                .dy = u.dy * wu + v.dy * wv,
                .dz = u.dz * wu + v.dz * wv,
                .depends_on_seed = u.depends_on_seed or v.depends_on_seed,
            };
        }
        return .{
            .val = val,
            .dx = u.dx + v.dx,
            .dy = u.dy + v.dy,
            .dz = u.dz + v.dz,
            .depends_on_seed = u.depends_on_seed or v.depends_on_seed,
        };
    }

    pub inline fn rIntersect(u: Dual3, v: Dual3) Dual3 {
        const s = @sqrt(u.val * u.val + v.val * v.val);
        const val = u.val + v.val + s;
        if (s > 1e-15) {
            const wu = 1.0 + u.val / s;
            const wv = 1.0 + v.val / s;
            return .{
                .val = val,
                .dx = u.dx * wu + v.dx * wv,
                .dy = u.dy * wu + v.dy * wv,
                .dz = u.dz * wu + v.dz * wv,
                .depends_on_seed = u.depends_on_seed or v.depends_on_seed,
            };
        }
        return .{
            .val = val,
            .dx = u.dx + v.dx,
            .dy = u.dy + v.dy,
            .dz = u.dz + v.dz,
            .depends_on_seed = u.depends_on_seed or v.depends_on_seed,
        };
    }

    /// Shifted Log-Sum-Exp smooth union: C-infinity, strictly associative, strictly monotonic.
    pub inline fn rSmoothUnion(u: Dual3, v: Dual3, k: Dual3) Dual3 {
        if (k.val <= 1e-15) {
            return if (u.val <= v.val) u else v;
        }
        const m = @min(u.val, v.val);
        const du = u.val - m;
        const dv = v.val - m;
        const ea = @exp(-du / k.val);
        const eb = @exp(-dv / k.val);
        const sum = ea + eb;
        const lse = @log(sum);
        const val = m - k.val * lse;
        const wa = ea / sum;
        const wb = eb / sum;
        const dk = -lse - (du * wa + dv * wb) / k.val;
        return .{
            .val = val,
            .dx = wa * u.dx + wb * v.dx + dk * k.dx,
            .dy = wa * u.dy + wb * v.dy + dk * k.dy,
            .dz = wa * u.dz + wb * v.dz + dk * k.dz,
            .depends_on_seed = u.depends_on_seed or v.depends_on_seed or k.depends_on_seed,
        };
    }

    pub inline fn rSmoothIntersect(u: Dual3, v: Dual3, k: Dual3) Dual3 {
        return u.neg().rSmoothUnion(v.neg(), k).neg();
    }

    /// Continuous C0 triangle-wave spatial folding with period p > 0 and unit slope |df/dx| = 1.
    pub inline fn foldTri(u: Dual3, p: Dual3) Dual3 {
        const pv = @abs(p.val);
        if (pv <= 1e-15) return Dual3.constant(0.0);
        const q = (u.val + 0.5 * pv) / pv;
        const r = (q - @floor(q)) * pv - 0.5 * pv;
        const val = @abs(r);
        const sgn: f64 = if (r > 0.0) 1.0 else if (r < 0.0) -1.0 else 0.0;
        return .{
            .val = val,
            .dx = sgn * u.dx,
            .dy = sgn * u.dy,
            .dz = sgn * u.dz,
            .depends_on_seed = u.depends_on_seed or p.depends_on_seed,
        };
    }

    pub inline fn minOp(u: Dual3, v: Dual3) Dual3 {
        return if (u.val <= v.val) u else v;
    }

    pub inline fn maxOp(u: Dual3, v: Dual3) Dual3 {
        return if (u.val >= v.val) u else v;
    }

    pub inline fn tanOp(u: Dual3) Dual3 {
        const c = @cos(u.val);
        const denom = c * c;
        const inv = if (@abs(denom) > 1e-15) 1.0 / denom else 0.0;
        return .{
            .val = @tan(u.val),
            .dx = u.dx * inv,
            .dy = u.dy * inv,
            .dz = u.dz * inv,
            .depends_on_seed = u.depends_on_seed,
        };
    }

    pub inline fn atan2Op(y: Dual3, x: Dual3) Dual3 {
        const r2 = x.val * x.val + y.val * y.val;
        const inv = if (r2 > 1e-15) 1.0 / r2 else 0.0;
        return .{
            .val = std.math.atan2(y.val, x.val),
            .dx = (x.val * y.dx - y.val * x.dx) * inv,
            .dy = (x.val * y.dy - y.val * x.dy) * inv,
            .dz = (x.val * y.dz - y.val * x.dz) * inv,
            .depends_on_seed = y.depends_on_seed or x.depends_on_seed,
        };
    }

    pub inline fn pow(a: Dual3, b: Dual3) Dual3 {
        const p = b.val;
        if (@abs(b.dx) <= 1e-16 and @abs(b.dy) <= 1e-16 and @abs(b.dz) <= 1e-16 and !b.depends_on_seed) {
            if (p == 2.0) return a.sqr();
            if (p == 0.5) return a.sqrt();
            if (p == 0.0) return constant(1.0);
            if (p == 1.0) return a;
            const val = std.math.pow(f64, a.val, p);
            const scale = if (std.math.approxEqAbs(f64, a.val, 0.0, 1e-15))
                0.0
            else
                p * std.math.pow(f64, a.val, p - 1.0);
            return .{
                .val = val,
                .dx = scale * a.dx,
                .dy = scale * a.dy,
                .dz = scale * a.dz,
                .depends_on_seed = a.depends_on_seed,
            };
        }
        if (a.val <= 0.0) {
            return .{
                .val = std.math.nan(f64),
                .dx = std.math.nan(f64),
                .dy = std.math.nan(f64),
                .dz = std.math.nan(f64),
                .depends_on_seed = true,
            };
        }
        const val = std.math.pow(f64, a.val, p);
        const pre = std.math.pow(f64, a.val, p - 1.0);
        const lna = @log(a.val);
        return .{
            .val = val,
            .dx = pre * (p * a.dx + a.val * lna * b.dx),
            .dy = pre * (p * a.dy + a.val * lna * b.dy),
            .dz = pre * (p * a.dz + a.val * lna * b.dz),
            .depends_on_seed = a.depends_on_seed or b.depends_on_seed,
        };
    }
};

// ============================================================================
// Interval Arithmetic for Range Bounding (§3.2)
// ============================================================================

pub const Interval = struct {
    min: f64,
    max: f64,

    pub fn init(min: f64, max: f64) Interval {
        return .{ .min = @min(min, max), .max = @max(min, max) };
    }

    pub fn point(v: f64) Interval {
        return .{ .min = v, .max = v };
    }

    pub fn add(a: Interval, b: Interval) Interval {
        return .{ .min = a.min + b.min, .max = a.max + b.max };
    }

    pub fn sub(a: Interval, b: Interval) Interval {
        return .{ .min = a.min - b.max, .max = a.max - b.min };
    }

    pub fn mul(a: Interval, b: Interval) Interval {
        const p1 = a.min * b.min;
        const p2 = a.min * b.max;
        const p3 = a.max * b.min;
        const p4 = a.max * b.max;
        return .{
            .min = @min(@min(p1, p2), @min(p3, p4)),
            .max = @max(@max(p1, p2), @max(p3, p4)),
        };
    }

    pub fn div(a: Interval, b: Interval) Interval {
        if (b.min <= 0.0 and b.max >= 0.0) {
            return .{ .min = -1e30, .max = 1e30 };
        }
        const inv_b = Interval{ .min = 1.0 / b.max, .max = 1.0 / b.min };
        return a.mul(inv_b);
    }

    pub fn sqr(a: Interval) Interval {
        if (a.min <= 0.0 and a.max >= 0.0) {
            return .{ .min = 0.0, .max = @max(a.min * a.min, a.max * a.max) };
        } else {
            const sq1 = a.min * a.min;
            const sq2 = a.max * a.max;
            return .{ .min = @min(sq1, sq2), .max = @max(sq1, sq2) };
        }
    }

    pub fn sqrt(a: Interval) Interval {
        const lo = if (a.min > 0.0) @sqrt(a.min) else 0.0;
        const hi = if (a.max > 0.0) @sqrt(a.max) else 0.0;
        return .{ .min = lo, .max = hi };
    }

    pub fn abs(a: Interval) Interval {
        if (a.min <= 0.0 and a.max >= 0.0) {
            return .{ .min = 0.0, .max = @max(@abs(a.min), @abs(a.max)) };
        }
        const a1 = @abs(a.min);
        const a2 = @abs(a.max);
        return .{ .min = @min(a1, a2), .max = @max(a1, a2) };
    }

    pub fn absSmooth(u: Interval, eps: Interval) Interval {
        return u.sqr().add(eps.sqr()).sqrt();
    }

    pub fn rUnion(u: Interval, v: Interval) Interval {
        // r_union(u, v) = u + v - sqrt(u^2 + v^2) is monotonically non-decreasing in u and v
        const lo = u.min + v.min - @sqrt(u.min * u.min + v.min * v.min);
        const hi = u.max + v.max - @sqrt(u.max * u.max + v.max * v.max);
        return init(lo, hi);
    }

    pub fn rIntersect(u: Interval, v: Interval) Interval {
        // r_intersect(u, v) = u + v + sqrt(u^2 + v^2) is monotonically non-decreasing in u and v
        const lo = u.min + v.min + @sqrt(u.min * u.min + v.min * v.min);
        const hi = u.max + v.max + @sqrt(u.max * u.max + v.max * v.max);
        return init(lo, hi);
    }

    fn sminScalar(a: f64, b: f64, k: f64) f64 {
        if (k <= 1e-15) return @min(a, b);
        const m = @min(a, b);
        return m - k * @log(@exp(-(a - m) / k) + @exp(-(b - m) / k));
    }

    pub fn rSmoothUnion(u: Interval, v: Interval, k: Interval) Interval {
        // Strictly increasing in (u, v), non-increasing in k >= 0
        const k_lo = @max(0.0, k.min);
        const k_hi = @max(0.0, k.max);
        return init(sminScalar(u.min, v.min, k_hi), sminScalar(u.max, v.max, k_lo));
    }

    pub fn neg(a: Interval) Interval {
        return .{ .min = -a.max, .max = -a.min };
    }

    pub fn rSmoothIntersect(u: Interval, v: Interval, k: Interval) Interval {
        return u.neg().rSmoothUnion(v.neg(), k).neg();
    }

    fn foldTriScalar(x: f64, p: f64) f64 {
        const q = (x + 0.5 * p) / p;
        const r = (q - @floor(q)) * p - 0.5 * p;
        return @abs(r);
    }

    pub fn foldTri(u: Interval, p: Interval) Interval {
        const p_hi = @max(@abs(p.min), @abs(p.max));
        if (p_hi <= 1e-15) return init(0.0, 0.0);
        if (p.min <= 1e-15 or p.max - p.min > 1e-12 or u.max - u.min >= p.min) {
            return init(0.0, 0.5 * p_hi);
        }
        const pv = p.min;
        const f0 = foldTriScalar(u.min, pv);
        const f1 = foldTriScalar(u.max, pv);
        var lo = @min(f0, f1);
        var hi = @max(f0, f1);
        // Check if an integer multiple k*pv (minimum 0) lies in [u.min, u.max]
        const k_zero = @ceil(u.min / pv);
        if (k_zero * pv <= u.max) lo = 0.0;
        // Check if a half-integer (k + 0.5)*pv (maximum pv/2) lies in [u.min, u.max]
        const k_peak = @ceil((u.min - 0.5 * pv) / pv);
        if ((k_peak + 0.5) * pv <= u.max) hi = 0.5 * pv;
        return init(lo, hi);
    }

    pub fn minOp(u: Interval, v: Interval) Interval {
        return init(@min(u.min, v.min), @min(u.max, v.max));
    }

    pub fn maxOp(u: Interval, v: Interval) Interval {
        return init(@max(u.min, v.min), @max(u.max, v.max));
    }

    pub fn tanOp(u: Interval) Interval {
        const k0 = @floor((u.min + 0.5 * std.math.pi) / std.math.pi);
        const k1 = @floor((u.max + 0.5 * std.math.pi) / std.math.pi);
        if (k0 != k1) return init(-1e9, 1e9);
        return init(@tan(u.min), @tan(u.max));
    }

    pub fn atan2Op(y: Interval, x: Interval) Interval {
        if (x.min > 0.0) {
            return init(std.math.atan2(y.min, x.max), std.math.atan2(y.max, x.min));
        }
        return init(-std.math.pi, std.math.pi);
    }

    pub fn sin(a: Interval) Interval {
        const two_pi = 2.0 * std.math.pi;
        if (a.max - a.min >= two_pi) return .{ .min = -1.0, .max = 1.0 };
        const s_min = @sin(a.min);
        const s_max = @sin(a.max);
        var lo = @min(s_min, s_max);
        var hi = @max(s_min, s_max);

        // Check if pi/2 + 2*k*pi lies in [a.min, a.max] -> max = 1.0
        const k_max = @ceil((a.min - 0.5 * std.math.pi) / two_pi);
        if (0.5 * std.math.pi + k_max * two_pi <= a.max) hi = 1.0;

        // Check if -pi/2 + 2*k*pi lies in [a.min, a.max] -> min = -1.0
        const k_min = @ceil((a.min + 0.5 * std.math.pi) / two_pi);
        if (-0.5 * std.math.pi + k_min * two_pi <= a.max) lo = -1.0;

        return .{ .min = lo, .max = hi };
    }

    pub fn cos(a: Interval) Interval {
        const two_pi = 2.0 * std.math.pi;
        if (a.max - a.min >= two_pi) return .{ .min = -1.0, .max = 1.0 };
        const c_min = @cos(a.min);
        const c_max = @cos(a.max);
        var lo = @min(c_min, c_max);
        var hi = @max(c_min, c_max);

        // Check if 2*k*pi lies in [a.min, a.max] -> max = 1.0
        const k_max = @ceil(a.min / two_pi);
        if (k_max * two_pi <= a.max) hi = 1.0;

        // Check if pi + 2*k*pi lies in [a.min, a.max] -> min = -1.0
        const k_min = @ceil((a.min - std.math.pi) / two_pi);
        if (std.math.pi + k_min * two_pi <= a.max) lo = -1.0;

        return .{ .min = lo, .max = hi };
    }

    pub fn pow(a: Interval, p_int: Interval) Interval {
        const p = p_int.min;
        if (@abs(p - 2.0) < 1e-12) return a.sqr();
        if (@abs(p - 1.0) < 1e-12) return a;
        if (@abs(p) < 1e-12) return point(1.0);
        if (@abs(p - 0.5) < 1e-12) return a.sqrt();
        const v1 = std.math.pow(f64, @max(0.0, a.min), p);
        const v2 = std.math.pow(f64, @max(0.0, a.max), p);
        return init(v1, v2);
    }
};

// ============================================================================
// Shared Memory Field Buffer (0x1F0000) Trilinear Sampler (§8.4 & §13.2 Case 7)
// ============================================================================

pub const FieldSlotConfig = struct {
    active: bool = false,
    grid_x: u32 = 64,
    grid_y: u32 = 64,
    grid_z: u32 = 24,
    min_x: f64 = -45.0,
    min_y: f64 = -45.0,
    min_z: f64 = 0.0,
    max_x: f64 = 45.0,
    max_y: f64 = 45.0,
    max_z: f64 = 16.0,
    byte_offset: usize = 0,
};

pub var field_slots_config: [8]FieldSlotConfig = .{
    .{}, .{}, .{}, .{}, .{}, .{}, .{}, .{},
};

pub fn configureFieldSlot(
    slot: u32,
    grid_x: u32,
    grid_y: u32,
    grid_z: u32,
    min_x: f64,
    min_y: f64,
    min_z: f64,
    max_x: f64,
    max_y: f64,
    max_z: f64,
) void {
    if (slot >= field_slots_config.len) return;
    field_slots_config[slot] = .{
        .active = true,
        .grid_x = if (grid_x >= 2) grid_x else 64,
        .grid_y = if (grid_y >= 2) grid_y else 64,
        .grid_z = if (grid_z >= 2) grid_z else 24,
        .min_x = min_x,
        .min_y = min_y,
        .min_z = min_z,
        .max_x = max_x,
        .max_y = max_y,
        .max_z = max_z,
        .byte_offset = 0,
    };
}

fn resolveFieldDomainAndCheckAllocated(slot: u32) ?struct {
    gx: u32,
    gy: u32,
    gz: u32,
    min_x: f64,
    min_y: f64,
    min_z: f64,
    max_x: f64,
    max_y: f64,
    max_z: f64,
    is_f64: bool,
    generation: u64,
    slice: []const u8,
} {
    const idx = if (slot < field_slots_config.len) slot else 0;
    const cfg = field_slots_config[idx];
    const base_off = memory_map.FIELD_BUFFER_OFFSET + cfg.byte_offset;

    // Inspect first 64 bytes for Bidirectional Solver Field ABI v1 ("OCFD") header.
    const hdr_bytes = memory_map.getMemorySlice(base_off, 64);
    const maybe_magic = std.mem.readInt(u32, hdr_bytes[0x00..0x04], .little);
    const maybe_ver = std.mem.readInt(u16, hdr_bytes[0x04..0x06], .little);

    var gx = if (cfg.grid_x >= 2) cfg.grid_x else 64;
    var gy = if (cfg.grid_y >= 2) cfg.grid_y else 64;
    var gz = if (cfg.grid_z >= 2) cfg.grid_z else 24;
    var min_x = cfg.min_x;
    var min_y = cfg.min_y;
    var min_z = cfg.min_z;
    var max_x = cfg.max_x;
    var max_y = cfg.max_y;
    var max_z = cfg.max_z;
    var is_f64 = false;
    var used_header_bbox = false;
    var field_bytes: []const u8 = &[_]u8{};
    var generation: u64 = 0;

    if (maybe_magic == memory_map.MAGIC_OCFD and maybe_ver == memory_map.FIELD_ABI_VERSION_1) {
        const dtype = std.mem.readInt(u16, hdr_bytes[0x06..0x08], .little);
        const h_gx = std.mem.readInt(u32, hdr_bytes[0x08..0x0C], .little);
        const h_gy = std.mem.readInt(u32, hdr_bytes[0x0C..0x10], .little);
        const h_gz = std.mem.readInt(u32, hdr_bytes[0x10..0x14], .little);
        const payload_off = std.mem.readInt(u32, hdr_bytes[0x14..0x18], .little);
        const flags = std.mem.readInt(u32, hdr_bytes[0x18..0x1C], .little);
        const hdr_gen = std.mem.readInt(u32, hdr_bytes[0x1C..0x20], .little);

        if (h_gx < 2 or h_gy < 2 or h_gz < 2) return null;
        if (payload_off < 64) return null;
        if (dtype != memory_map.FIELD_DTYPE_F32 and dtype != memory_map.FIELD_DTYPE_F64) return null;

        gx = h_gx;
        gy = h_gy;
        gz = h_gz;
        is_f64 = (dtype == memory_map.FIELD_DTYPE_F64);

        const elem_size: usize = if (is_f64) 8 else 4;
        const voxel_count: usize = @as(usize, gx) * @as(usize, gy) * @as(usize, gz);
        const payload_bytes: usize = voxel_count * elem_size;
        if (@as(usize, cfg.byte_offset) + @as(usize, payload_off) + payload_bytes > memory_map.FIELD_BUFFER_MAX_BYTES) {
            return null;
        }

        field_bytes = memory_map.getMemorySlice(base_off + @as(usize, payload_off), payload_bytes);
        const ready_flag = (flags & memory_map.FIELD_FLAG_READY) != 0;
        const v0 = readRawScalar(field_bytes, 0, is_f64);
        const v_mid = readRawScalar(field_bytes, voxel_count / 2, is_f64);
        const is_populated = (ready_flag or @abs(v0) > 1e-9 or @abs(v_mid) > 1e-9) and std.math.isFinite(v0);
        if (!is_populated) return null;
        // Include payload sample hash alongside header generation so in-place test writes without bumping hdr_gen also invalidate cleanly
        var h_gen: u64 = (@as(u64, hdr_gen) << 32) ^ @as(u64, payload_bytes);
        const stride = @max(@as(usize, 1), voxel_count / 16);
        var si: usize = 0;
        while (si < voxel_count) : (si += stride) {
            const sv: u64 = @bitCast(readRawScalar(field_bytes, si, is_f64));
            h_gen = (h_gen *% 0x9e3779b97f4a7c15) ^ sv;
        }
        generation = h_gen;

        if ((flags & memory_map.FIELD_FLAG_HAS_BBOX) != 0) {
            const hb0: f64 = @floatCast(@as(f32, @bitCast(std.mem.readInt(u32, hdr_bytes[0x20..0x24], .little))));
            const hb1: f64 = @floatCast(@as(f32, @bitCast(std.mem.readInt(u32, hdr_bytes[0x24..0x28], .little))));
            const hb2: f64 = @floatCast(@as(f32, @bitCast(std.mem.readInt(u32, hdr_bytes[0x28..0x2C], .little))));
            const hb3: f64 = @floatCast(@as(f32, @bitCast(std.mem.readInt(u32, hdr_bytes[0x2C..0x30], .little))));
            const hb4: f64 = @floatCast(@as(f32, @bitCast(std.mem.readInt(u32, hdr_bytes[0x30..0x34], .little))));
            const hb5: f64 = @floatCast(@as(f32, @bitCast(std.mem.readInt(u32, hdr_bytes[0x34..0x38], .little))));
            if (hb3 > hb0 and hb4 > hb1 and hb5 > hb2 and std.math.isFinite(hb0)) {
                min_x = hb0;
                min_y = hb1;
                min_z = hb2;
                max_x = hb3;
                max_y = hb4;
                max_z = hb5;
                used_header_bbox = true;
            }
        }
    } else {
        // Legacy raw Float32Array slot (backward compatibility with feascript-loop & canary tests)
        const voxel_count: usize = @as(usize, gx) * @as(usize, gy) * @as(usize, gz);
        const byte_len = voxel_count * 4;
        if (@as(usize, cfg.byte_offset) + byte_len > memory_map.FIELD_BUFFER_MAX_BYTES) return null;
        field_bytes = memory_map.getMemorySlice(base_off, byte_len);

        const v0 = readRawScalar(field_bytes, 0, false);
        const v_mid = readRawScalar(field_bytes, voxel_count / 2, false);
        const is_populated = (@abs(v0) > 1e-9 or @abs(v_mid) > 1e-9) and !std.math.isNan(v0);
        if (!is_populated) {
            return null; // Unallocated / unpopulated slot -> return default with 0 derivative
        }
        var h_gen: u64 = 0x517cc1b727220a95 ^ @as(u64, byte_len);
        const stride = @max(@as(usize, 1), voxel_count / 16);
        var si: usize = 0;
        while (si < voxel_count) : (si += stride) {
            const sv: u64 = @bitCast(readRawScalar(field_bytes, si, false));
            h_gen = (h_gen *% 0x9e3779b97f4a7c15) ^ sv;
        }
        generation = h_gen;
    }

    if (!cfg.active and !used_header_bbox) {
        // Check if tessellation buffer at 0x0F0020 has a valid bounding box
        const tess_hdr = memory_map.getMemorySlice(memory_map.TESS_BUFFER_OFFSET, 0x50);
        const b0: f64 = @bitCast(std.mem.readInt(u64, tess_hdr[0x20..0x28], .little));
        const b1: f64 = @bitCast(std.mem.readInt(u64, tess_hdr[0x28..0x30], .little));
        const b2: f64 = @bitCast(std.mem.readInt(u64, tess_hdr[0x30..0x38], .little));
        const b3: f64 = @bitCast(std.mem.readInt(u64, tess_hdr[0x38..0x40], .little));
        const b4: f64 = @bitCast(std.mem.readInt(u64, tess_hdr[0x40..0x48], .little));
        const b5: f64 = @bitCast(std.mem.readInt(u64, tess_hdr[0x48..0x50], .little));
        if (b3 > b0 and b4 > b1 and b5 > b2 and !std.math.isNan(b0)) {
            min_x = b0;
            min_y = b1;
            min_z = b2;
            max_x = b3;
            max_y = b4;
            max_z = b5;
        }
    }

    return .{
        .gx = gx,
        .gy = gy,
        .gz = gz,
        .min_x = min_x,
        .min_y = min_y,
        .min_z = min_z,
        .max_x = max_x,
        .max_y = max_y,
        .max_z = max_z,
        .is_f64 = is_f64,
        .generation = generation,
        .slice = field_bytes,
    };
}

inline fn readRawScalar(slice: []const u8, idx_elem: usize, is_f64: bool) f64 {
    if (is_f64) {
        const off = idx_elem * 8;
        return @bitCast(std.mem.readInt(u64, slice[off..][0..8], .little));
    } else {
        const off = idx_elem * 4;
        const val_f32: f32 = @bitCast(std.mem.readInt(u32, slice[off..][0..4], .little));
        return @floatCast(val_f32);
    }
}

inline fn readVoxel(slice: []const u8, gx: u32, gy: u32, ix: u32, iy: u32, iz: u32, is_f64: bool) f64 {
    const idx = @as(usize, iz) * @as(usize, gy) * @as(usize, gx) + @as(usize, iy) * @as(usize, gx) + @as(usize, ix);
    return readRawScalar(slice, idx, is_f64);
}

pub fn sampleFieldTrilinearDual(slot: u32, x: Dual, y: Dual, z: Dual, default_val: Dual) Dual {
    const info = resolveFieldDomainAndCheckAllocated(slot) orelse {
        // CDML §13.2 Case 7: Unallocated field slot returns default with 0.0 gradient
        return Dual.constant(default_val.val);
    };

    const span_x = @max(1e-12, info.max_x - info.min_x);
    const span_y = @max(1e-12, info.max_y - info.min_y);
    const span_z = @max(1e-12, info.max_z - info.min_z);

    const max_ix_f = @as(f64, @floatFromInt(info.gx - 1));
    const max_iy_f = @as(f64, @floatFromInt(info.gy - 1));
    const max_iz_f = @as(f64, @floatFromInt(info.gz - 1));

    const raw_ux = ((x.val - info.min_x) / span_x) * max_ix_f;
    const raw_uy = ((y.val - info.min_y) / span_y) * max_iy_f;
    const raw_uz = ((z.val - info.min_z) / span_z) * max_iz_f;

    // CLAMP_TO_EDGE
    const ux = std.math.clamp(raw_ux, 0.0, max_ix_f);
    const uy = std.math.clamp(raw_uy, 0.0, max_iy_f);
    const uz = std.math.clamp(raw_uz, 0.0, max_iz_f);

    const dux_dx = if (raw_ux >= 0.0 and raw_ux <= max_ix_f) max_ix_f / span_x else 0.0;
    const duy_dy = if (raw_uy >= 0.0 and raw_uy <= max_iy_f) max_iy_f / span_y else 0.0;
    const duz_dz = if (raw_uz >= 0.0 and raw_uz <= max_iz_f) max_iz_f / span_z else 0.0;

    const ix0: u32 = @min(@as(u32, @intFromFloat(@floor(ux))), info.gx - 2);
    const iy0: u32 = @min(@as(u32, @intFromFloat(@floor(uy))), info.gy - 2);
    const iz0: u32 = @min(@as(u32, @intFromFloat(@floor(uz))), info.gz - 2);
    const ix1 = ix0 + 1;
    const iy1 = iy0 + 1;
    const iz1 = iz0 + 1;

    const tx = ux - @as(f64, @floatFromInt(ix0));
    const ty = uy - @as(f64, @floatFromInt(iy0));
    const tz = uz - @as(f64, @floatFromInt(iz0));

    const c000 = readVoxel(info.slice, info.gx, info.gy, ix0, iy0, iz0, info.is_f64);
    const c100 = readVoxel(info.slice, info.gx, info.gy, ix1, iy0, iz0, info.is_f64);
    const c010 = readVoxel(info.slice, info.gx, info.gy, ix0, iy1, iz0, info.is_f64);
    const c110 = readVoxel(info.slice, info.gx, info.gy, ix1, iy1, iz0, info.is_f64);
    const c001 = readVoxel(info.slice, info.gx, info.gy, ix0, iy0, iz1, info.is_f64);
    const c101 = readVoxel(info.slice, info.gx, info.gy, ix1, iy0, iz1, info.is_f64);
    const c011 = readVoxel(info.slice, info.gx, info.gy, ix0, iy1, iz1, info.is_f64);
    const c111 = readVoxel(info.slice, info.gx, info.gy, ix1, iy1, iz1, info.is_f64);

    const c00 = c000 * (1.0 - tx) + c100 * tx;
    const c10 = c010 * (1.0 - tx) + c110 * tx;
    const c01 = c001 * (1.0 - tx) + c101 * tx;
    const c11 = c011 * (1.0 - tx) + c111 * tx;

    const c0 = c00 * (1.0 - ty) + c10 * ty;
    const c1 = c01 * (1.0 - ty) + c11 * ty;

    const val = c0 * (1.0 - tz) + c1 * tz;

    // Exact trilinear partial derivatives
    const d_dtx = ((c100 - c000) * (1.0 - ty) + (c110 - c010) * ty) * (1.0 - tz) +
        ((c101 - c001) * (1.0 - ty) + (c111 - c011) * ty) * tz;
    const d_dty = (c10 - c00) * (1.0 - tz) + (c11 - c01) * tz;
    const d_dtz = c1 - c0;

    const der = (d_dtx * dux_dx) * x.der + (d_dty * duy_dy) * y.der + (d_dtz * duz_dz) * z.der;

    return .{
        .val = val,
        .der = der,
        .depends_on_seed = x.depends_on_seed or y.depends_on_seed or z.depends_on_seed,
    };
}

pub fn sampleFieldTrilinearDual3(slot: u32, x: Dual3, y: Dual3, z: Dual3, default_val: Dual3) Dual3 {
    const info = resolveFieldDomainAndCheckAllocated(slot) orelse {
        return Dual3.constant(default_val.val);
    };

    const span_x = @max(1e-12, info.max_x - info.min_x);
    const span_y = @max(1e-12, info.max_y - info.min_y);
    const span_z = @max(1e-12, info.max_z - info.min_z);

    const max_ix_f = @as(f64, @floatFromInt(info.gx - 1));
    const max_iy_f = @as(f64, @floatFromInt(info.gy - 1));
    const max_iz_f = @as(f64, @floatFromInt(info.gz - 1));

    const raw_ux = ((x.val - info.min_x) / span_x) * max_ix_f;
    const raw_uy = ((y.val - info.min_y) / span_y) * max_iy_f;
    const raw_uz = ((z.val - info.min_z) / span_z) * max_iz_f;

    const ux = std.math.clamp(raw_ux, 0.0, max_ix_f);
    const uy = std.math.clamp(raw_uy, 0.0, max_iy_f);
    const uz = std.math.clamp(raw_uz, 0.0, max_iz_f);

    const dux_dx = if (raw_ux >= 0.0 and raw_ux <= max_ix_f) max_ix_f / span_x else 0.0;
    const duy_dy = if (raw_uy >= 0.0 and raw_uy <= max_iy_f) max_iy_f / span_y else 0.0;
    const duz_dz = if (raw_uz >= 0.0 and raw_uz <= max_iz_f) max_iz_f / span_z else 0.0;

    const ix0: u32 = @min(@as(u32, @intFromFloat(@floor(ux))), info.gx - 2);
    const iy0: u32 = @min(@as(u32, @intFromFloat(@floor(uy))), info.gy - 2);
    const iz0: u32 = @min(@as(u32, @intFromFloat(@floor(uz))), info.gz - 2);
    const ix1 = ix0 + 1;
    const iy1 = iy0 + 1;
    const iz1 = iz0 + 1;

    const tx = ux - @as(f64, @floatFromInt(ix0));
    const ty = uy - @as(f64, @floatFromInt(iy0));
    const tz = uz - @as(f64, @floatFromInt(iz0));

    const c000 = readVoxel(info.slice, info.gx, info.gy, ix0, iy0, iz0, info.is_f64);
    const c100 = readVoxel(info.slice, info.gx, info.gy, ix1, iy0, iz0, info.is_f64);
    const c010 = readVoxel(info.slice, info.gx, info.gy, ix0, iy1, iz0, info.is_f64);
    const c110 = readVoxel(info.slice, info.gx, info.gy, ix1, iy1, iz0, info.is_f64);
    const c001 = readVoxel(info.slice, info.gx, info.gy, ix0, iy0, iz1, info.is_f64);
    const c101 = readVoxel(info.slice, info.gx, info.gy, ix1, iy0, iz1, info.is_f64);
    const c011 = readVoxel(info.slice, info.gx, info.gy, ix0, iy1, iz1, info.is_f64);
    const c111 = readVoxel(info.slice, info.gx, info.gy, ix1, iy1, iz1, info.is_f64);

    const c00 = c000 * (1.0 - tx) + c100 * tx;
    const c10 = c010 * (1.0 - tx) + c110 * tx;
    const c01 = c001 * (1.0 - tx) + c101 * tx;
    const c11 = c011 * (1.0 - tx) + c111 * tx;

    const c0 = c00 * (1.0 - ty) + c10 * ty;
    const c1 = c01 * (1.0 - ty) + c11 * ty;

    const val = c0 * (1.0 - tz) + c1 * tz;

    const d_dtx = ((c100 - c000) * (1.0 - ty) + (c110 - c010) * ty) * (1.0 - tz) +
        ((c101 - c001) * (1.0 - ty) + (c111 - c011) * ty) * tz;
    const d_dty = (c10 - c00) * (1.0 - tz) + (c11 - c01) * tz;
    const d_dtz = c1 - c0;

    const gx_f = d_dtx * dux_dx;
    const gy_f = d_dty * duy_dy;
    const gz_f = d_dtz * duz_dz;

    return .{
        .val = val,
        .dx = gx_f * x.dx + gy_f * y.dx + gz_f * z.dx,
        .dy = gx_f * x.dy + gy_f * y.dy + gz_f * z.dy,
        .dz = gx_f * x.dz + gy_f * y.dz + gz_f * z.dz,
        .depends_on_seed = x.depends_on_seed or y.depends_on_seed or z.depends_on_seed,
    };
}

pub fn sampleFieldTrilinearScalar(slot: u32, x: f64, y: f64, z: f64, default_val: f64) f64 {
    const res = sampleFieldTrilinearDual(
        slot,
        Dual.constant(x),
        Dual.constant(y),
        Dual.constant(z),
        Dual.constant(default_val),
    );
    return res.val;
}

pub fn sampleFieldTrilinearInterval(slot: u32, x: Interval, y: Interval, z: Interval, default_val: Interval) Interval {
    const info = resolveFieldDomainAndCheckAllocated(slot) orelse {
        return default_val;
    };

    const span_x = @max(1e-12, info.max_x - info.min_x);
    const span_y = @max(1e-12, info.max_y - info.min_y);
    const span_z = @max(1e-12, info.max_z - info.min_z);

    const max_ix_f = @as(f64, @floatFromInt(info.gx - 1));
    const max_iy_f = @as(f64, @floatFromInt(info.gy - 1));
    const max_iz_f = @as(f64, @floatFromInt(info.gz - 1));

    const ux_min = std.math.clamp(((x.min - info.min_x) / span_x) * max_ix_f, 0.0, max_ix_f);
    const ux_max = std.math.clamp(((x.max - info.min_x) / span_x) * max_ix_f, 0.0, max_ix_f);
    const uy_min = std.math.clamp(((y.min - info.min_y) / span_y) * max_iy_f, 0.0, max_iy_f);
    const uy_max = std.math.clamp(((y.max - info.min_y) / span_y) * max_iy_f, 0.0, max_iy_f);
    const uz_min = std.math.clamp(((z.min - info.min_z) / span_z) * max_iz_f, 0.0, max_iz_f);
    const uz_max = std.math.clamp(((z.max - info.min_z) / span_z) * max_iz_f, 0.0, max_iz_f);

    // Evaluate all 8 corners of the query box (exact extrema when box lies inside a single voxel cell)
    const xs = [2]f64{ x.min, x.max };
    const ys = [2]f64{ y.min, y.max };
    const zs = [2]f64{ z.min, z.max };
    var lo: f64 = std.math.inf(f64);
    var hi: f64 = -std.math.inf(f64);

    for (xs) |px| {
        for (ys) |py| {
            for (zs) |pz| {
                const v = sampleFieldTrilinearScalar(slot, px, py, pz, default_val.min);
                if (v < lo) lo = v;
                if (v > hi) hi = v;
            }
        }
    }

    // If the box spans across voxel cell boundaries, include all spanned voxel lattice nodes
    const cell_x0: u32 = @min(@as(u32, @intFromFloat(@floor(ux_min))), info.gx - 2);
    const cell_x1: u32 = @min(@as(u32, @intFromFloat(@floor(ux_max))), info.gx - 2);
    const cell_y0: u32 = @min(@as(u32, @intFromFloat(@floor(uy_min))), info.gy - 2);
    const cell_y1: u32 = @min(@as(u32, @intFromFloat(@floor(uy_max))), info.gy - 2);
    const cell_z0: u32 = @min(@as(u32, @intFromFloat(@floor(uz_min))), info.gz - 2);
    const cell_z1: u32 = @min(@as(u32, @intFromFloat(@floor(uz_max))), info.gz - 2);

    if (cell_x0 != cell_x1 or cell_y0 != cell_y1 or cell_z0 != cell_z1) {
        if (field_mipmap.getOrBuildPyramid(slot, info.generation, info.slice, info.gx, info.gy, info.gz, info.is_f64)) |pyr| {
            const q = pyr.queryNodeRangeO1(cell_x0, cell_x1 + 1, cell_y0, cell_y1 + 1, cell_z0, cell_z1 + 1);
            if (q.lo < lo) lo = q.lo;
            if (q.hi > hi) hi = q.hi;
        } else {
            var iz: u32 = cell_z0;
            while (iz <= cell_z1 + 1) : (iz += 1) {
                var iy: u32 = cell_y0;
                while (iy <= cell_y1 + 1) : (iy += 1) {
                    var ix: u32 = cell_x0;
                    while (ix <= cell_x1 + 1) : (ix += 1) {
                        const v = readVoxel(info.slice, info.gx, info.gy, ix, iy, iz, info.is_f64);
                        if (v < lo) lo = v;
                        if (v > hi) hi = v;
                    }
                }
            }
        }
    }

    return Interval.init(lo - 1e-9, hi + 1e-9);
}

// ============================================================================
// SSA Bytecode Instruction Set (CDML §3.3)
// ============================================================================

pub const OpCode = enum(u8) {
    Const = 0x01,
    Var = 0x02,
    Add = 0x10,
    Sub = 0x11,
    Mul = 0x12,
    Div = 0x13,
    Pow = 0x14,
    Sin = 0x20,
    Cos = 0x21,
    Exp = 0x22,
    Log = 0x23,
    Sqrt = 0x24,
    AbsSmooth = 0x25,
    Abs = 0x26,
    RUnion = 0x30,
    RIntersect = 0x31,
    Lt = 0x32,
    Gt = 0x33,
    And = 0x34,
    Or = 0x35,
    Le = 0x36,
    Ge = 0x37,
    RSmoothUnion = 0x38,
    RSmoothIntersect = 0x39,
    FoldTri = 0x3A,
    Min = 0x3B,
    Max = 0x3C,
    Tan = 0x3D,
    Atan2 = 0x3E,
    FieldSample = 0x40,
    Probe = 0x41,
    FromId = 0x42,
};

pub const Instruction = union(OpCode) {
    Const: f64,
    Var: u32,
    Add: void,
    Sub: void,
    Mul: void,
    Div: void,
    Pow: void,
    Sin: void,
    Cos: void,
    Exp: void,
    Log: void,
    Sqrt: void,
    AbsSmooth: void,
    Abs: void,
    RUnion: void,
    RIntersect: void,
    Lt: void,
    Gt: void,
    And: void,
    Or: void,
    Le: void,
    Ge: void,
    RSmoothUnion: void,
    RSmoothIntersect: void,
    FoldTri: void,
    Min: void,
    Max: void,
    Tan: void,
    Atan2: void,
    FieldSample: u32,
    Probe: []const u8,
    FromId: u64,

    pub fn inputArity(self: Instruction) usize {
        return switch (self) {
            .Const, .Var, .Probe, .FromId => 0,
            .Sin, .Cos, .Exp, .Log, .Sqrt, .Abs, .Tan => 1,
            .Add, .Sub, .Mul, .Div, .Pow, .AbsSmooth, .RUnion, .RIntersect, .Lt, .Gt, .And, .Or, .Le, .Ge, .FoldTri, .Min, .Max, .Atan2 => 2,
            .RSmoothUnion, .RSmoothIntersect => 3,
            .FieldSample => 5,
        };
    }
};

pub const ThinShellDecomp = struct {
    g_expr: Expression,
    h_expr: Expression,
    eps_expr: ?Expression,
    clip_expr: ?Expression,
    allocator: std.mem.Allocator,

    pub fn deinit(self: *ThinShellDecomp) void {
        self.g_expr.deinit();
        self.h_expr.deinit();
        if (self.eps_expr) |*e| e.deinit();
        if (self.clip_expr) |*c| c.deinit();
    }
};

fn freeInstSlice(alloc: std.mem.Allocator, insts: []Instruction) void {
    for (insts) |inst| {
        switch (inst) {
            .Probe => |s| alloc.free(s),
            else => {},
        }
    }
    alloc.free(insts);
}

fn subtreeStart(insts: []const Instruction, end_idx: usize) ?usize {
    if (end_idx >= insts.len) return null;
    var needed: usize = 1;
    var idx = end_idx;
    while (true) {
        const arity = insts[idx].inputArity();
        needed -= 1;
        needed += arity;
        if (needed == 0) return idx;
        if (idx == 0) return null;
        idx -= 1;
    }
}

fn cloneInstRange(alloc: std.mem.Allocator, insts: []const Instruction, start: usize, end_inclusive: usize) ![]Instruction {
    const slice = insts[start .. end_inclusive + 1];
    const out = try alloc.alloc(Instruction, slice.len);
    var initialized: usize = 0;
    errdefer {
        for (out[0..initialized]) |inst| {
            switch (inst) {
                .Probe => |s| alloc.free(s),
                else => {},
            }
        }
        alloc.free(out);
    }
    for (slice, 0..) |inst, i| {
        out[i] = switch (inst) {
            .Probe => |s| .{ .Probe = try alloc.dupe(u8, s) },
            else => inst,
        };
        initialized += 1;
    }
    return out;
}

pub const ExprContext = enum {
    field,
    residual,
    predicate,
};

// Active evaluation state
pub var current_topo_id: TopoId = TopoId.INVALID;
pub var global_probe_cache: std.StringHashMap(f64) = std.StringHashMap(f64).init(memory.persistent_allocator);

pub fn setCurrentTopoId(tid: TopoId) void {
    current_topo_id = tid;
}

pub fn setProbeValue(id: []const u8, val: f64) !void {
    try global_probe_cache.put(id, val);
}

pub fn getProbeValue(id: []const u8) ?f64 {
    return global_probe_cache.get(id);
}

pub const Expression = struct {
    instructions: []Instruction,
    allocator: std.mem.Allocator,

    pub fn deinit(self: *Expression) void {
        for (self.instructions) |inst| {
            switch (inst) {
                .Probe => |s| self.allocator.free(s),
                else => {},
            }
        }
        self.allocator.free(self.instructions);
    }

    pub fn evalScalar(self: *const Expression, vars: []const f64) f64 {
        var stack: [256]f64 = undefined;
        var sp: usize = 0;

        for (self.instructions) |inst| {
            switch (inst) {
                .Const => |c| {
                    stack[sp] = c;
                    sp += 1;
                },
                .Var => |idx| {
                    stack[sp] = if (idx < vars.len) vars[idx] else 0.0;
                    sp += 1;
                },
                .Add => {
                    sp -= 1;
                    stack[sp - 1] += stack[sp];
                },
                .Sub => {
                    sp -= 1;
                    stack[sp - 1] -= stack[sp];
                },
                .Mul => {
                    sp -= 1;
                    stack[sp - 1] *= stack[sp];
                },
                .Div => {
                    sp -= 1;
                    stack[sp - 1] /= stack[sp];
                },
                .Pow => {
                    sp -= 1;
                    const p = stack[sp];
                    const a = stack[sp - 1];
                    if (p == 2.0) {
                        stack[sp - 1] = a * a;
                    } else if (p == 0.5) {
                        stack[sp - 1] = if (a >= 0.0) @sqrt(a) else std.math.nan(f64);
                    } else if (p == 1.0) {
                        stack[sp - 1] = a;
                    } else if (p == 0.0) {
                        stack[sp - 1] = 1.0;
                    } else {
                        stack[sp - 1] = std.math.pow(f64, a, p);
                    }
                },
                .Sin => {
                    stack[sp - 1] = @sin(stack[sp - 1]);
                },
                .Cos => {
                    stack[sp - 1] = @cos(stack[sp - 1]);
                },
                .Exp => {
                    stack[sp - 1] = @exp(stack[sp - 1]);
                },
                .Log => {
                    stack[sp - 1] = if (stack[sp - 1] > 0.0) @log(stack[sp - 1]) else std.math.nan(f64);
                },
                .Sqrt => {
                    stack[sp - 1] = if (stack[sp - 1] >= 0.0) @sqrt(stack[sp - 1]) else std.math.nan(f64);
                },
                .AbsSmooth => {
                    sp -= 1;
                    const eps = stack[sp];
                    const u = stack[sp - 1];
                    stack[sp - 1] = @sqrt(u * u + eps * eps);
                },
                .Abs => {
                    stack[sp - 1] = @abs(stack[sp - 1]);
                },
                .RUnion => {
                    sp -= 1;
                    const v = stack[sp];
                    const u = stack[sp - 1];
                    stack[sp - 1] = u + v - @sqrt(u * u + v * v);
                },
                .RIntersect => {
                    sp -= 1;
                    const v = stack[sp];
                    const u = stack[sp - 1];
                    stack[sp - 1] = u + v + @sqrt(u * u + v * v);
                },
                .Lt => {
                    sp -= 1;
                    stack[sp - 1] = if (stack[sp - 1] < stack[sp]) 1.0 else 0.0;
                },
                .Gt => {
                    sp -= 1;
                    stack[sp - 1] = if (stack[sp - 1] > stack[sp]) 1.0 else 0.0;
                },
                .Le => {
                    sp -= 1;
                    stack[sp - 1] = if (stack[sp - 1] <= stack[sp]) 1.0 else 0.0;
                },
                .Ge => {
                    sp -= 1;
                    stack[sp - 1] = if (stack[sp - 1] >= stack[sp]) 1.0 else 0.0;
                },
                .RSmoothUnion => {
                    const k = stack[sp - 1];
                    const v = stack[sp - 2];
                    const u = stack[sp - 3];
                    sp -= 2;
                    stack[sp - 1] = Interval.sminScalar(u, v, k);
                },
                .RSmoothIntersect => {
                    const k = stack[sp - 1];
                    const v = stack[sp - 2];
                    const u = stack[sp - 3];
                    sp -= 2;
                    stack[sp - 1] = -Interval.sminScalar(-u, -v, k);
                },
                .FoldTri => {
                    sp -= 1;
                    const p = @abs(stack[sp]);
                    const u = stack[sp - 1];
                    stack[sp - 1] = if (p > 1e-15) Interval.foldTriScalar(u, p) else 0.0;
                },
                .Min => {
                    sp -= 1;
                    stack[sp - 1] = @min(stack[sp - 1], stack[sp]);
                },
                .Max => {
                    sp -= 1;
                    stack[sp - 1] = @max(stack[sp - 1], stack[sp]);
                },
                .Tan => {
                    stack[sp - 1] = @tan(stack[sp - 1]);
                },
                .Atan2 => {
                    sp -= 1;
                    stack[sp - 1] = std.math.atan2(stack[sp - 1], stack[sp]);
                },
                .And => {
                    sp -= 1;
                    stack[sp - 1] = if (stack[sp - 1] != 0.0 and stack[sp] != 0.0) 1.0 else 0.0;
                },
                .Or => {
                    sp -= 1;
                    stack[sp - 1] = if (stack[sp - 1] != 0.0 or stack[sp] != 0.0) 1.0 else 0.0;
                },
                .FieldSample => {
                    // Pops 5 arguments: (slot, x, y, z, default)
                    const def_val = stack[sp - 1];
                    const z = stack[sp - 2];
                    const y = stack[sp - 3];
                    const x = stack[sp - 4];
                    const slot_f = stack[sp - 5];
                    sp -= 4;
                    const slot_id: u32 = @intFromFloat(@max(0.0, slot_f));
                    stack[sp - 1] = sampleFieldTrilinearScalar(slot_id, x, y, z, def_val);
                },
                .Probe => |id| {
                    stack[sp] = getProbeValue(id) orelse 0.0;
                    sp += 1;
                },
                .FromId => |target_h64| {
                    const match = current_topo_id.matchesId(target_h64);
                    stack[sp] = if (match) 1.0 else 0.0;
                    sp += 1;
                },
            }
        }

        return if (sp > 0) stack[sp - 1] else 0.0;
    }

    /// Evaluates the expression at 4 3D points simultaneously using `@Vector(4, f64)` SIMD lanes,
    /// amortizing bytecode dispatch 4x and lowering directly to WASM SIMD128 / native SIMD.
    pub fn evalScalarBatch4(
        self: *const Expression,
        xs: @Vector(4, f64),
        ys: @Vector(4, f64),
        zs: @Vector(4, f64),
    ) @Vector(4, f64) {
        const V4 = @Vector(4, f64);
        const zero: V4 = @splat(0.0);
        const one: V4 = @splat(1.0);
        var stack: [256]V4 = undefined;
        var sp: usize = 0;

        for (self.instructions) |inst| {
            switch (inst) {
                .Const => |c| {
                    stack[sp] = @splat(c);
                    sp += 1;
                },
                .Var => |idx| {
                    stack[sp] = switch (idx) {
                        0 => xs,
                        1 => ys,
                        2 => zs,
                        else => zero,
                    };
                    sp += 1;
                },
                .Add => {
                    sp -= 1;
                    stack[sp - 1] += stack[sp];
                },
                .Sub => {
                    sp -= 1;
                    stack[sp - 1] -= stack[sp];
                },
                .Mul => {
                    sp -= 1;
                    stack[sp - 1] *= stack[sp];
                },
                .Div => {
                    sp -= 1;
                    stack[sp - 1] /= stack[sp];
                },
                .Pow => {
                    sp -= 1;
                    const p = stack[sp];
                    const a = stack[sp - 1];
                    // Fast path when all 4 lanes share p == 2.0 (very common in SDFs)
                    if (p[0] == 2.0 and p[1] == 2.0 and p[2] == 2.0 and p[3] == 2.0) {
                        stack[sp - 1] = a * a;
                    } else if (p[0] == 0.5 and p[1] == 0.5 and p[2] == 0.5 and p[3] == 0.5) {
                        stack[sp - 1] = @sqrt(@max(a, zero));
                    } else {
                        var res: V4 = undefined;
                        inline for (0..4) |lane| {
                            const pl = p[lane];
                            const al = a[lane];
                            res[lane] = if (pl == 2.0) al * al else if (pl == 0.5) (if (al >= 0.0) @sqrt(al) else std.math.nan(f64)) else if (pl == 1.0) al else if (pl == 0.0) 1.0 else std.math.pow(f64, al, pl);
                        }
                        stack[sp - 1] = res;
                    }
                },
                .Sin => {
                    const a = stack[sp - 1];
                    stack[sp - 1] = .{ @sin(a[0]), @sin(a[1]), @sin(a[2]), @sin(a[3]) };
                },
                .Cos => {
                    const a = stack[sp - 1];
                    stack[sp - 1] = .{ @cos(a[0]), @cos(a[1]), @cos(a[2]), @cos(a[3]) };
                },
                .Exp => {
                    const a = stack[sp - 1];
                    stack[sp - 1] = .{ @exp(a[0]), @exp(a[1]), @exp(a[2]), @exp(a[3]) };
                },
                .Log => {
                    const a = stack[sp - 1];
                    var res: V4 = undefined;
                    inline for (0..4) |lane| {
                        res[lane] = if (a[lane] > 0.0) @log(a[lane]) else std.math.nan(f64);
                    }
                    stack[sp - 1] = res;
                },
                .Sqrt => {
                    const a = stack[sp - 1];
                    var res: V4 = undefined;
                    inline for (0..4) |lane| {
                        res[lane] = if (a[lane] >= 0.0) @sqrt(a[lane]) else std.math.nan(f64);
                    }
                    stack[sp - 1] = res;
                },
                .AbsSmooth => {
                    sp -= 1;
                    const eps = stack[sp];
                    const u = stack[sp - 1];
                    stack[sp - 1] = @sqrt(u * u + eps * eps);
                },
                .Abs => {
                    stack[sp - 1] = @abs(stack[sp - 1]);
                },
                .RUnion => {
                    sp -= 1;
                    const v = stack[sp];
                    const u = stack[sp - 1];
                    stack[sp - 1] = u + v - @sqrt(u * u + v * v);
                },
                .RIntersect => {
                    sp -= 1;
                    const v = stack[sp];
                    const u = stack[sp - 1];
                    stack[sp - 1] = u + v + @sqrt(u * u + v * v);
                },
                .RSmoothUnion => {
                    const k = stack[sp - 1];
                    const v = stack[sp - 2];
                    const u = stack[sp - 3];
                    sp -= 2;
                    stack[sp - 1] = .{
                        Interval.sminScalar(u[0], v[0], k[0]),
                        Interval.sminScalar(u[1], v[1], k[1]),
                        Interval.sminScalar(u[2], v[2], k[2]),
                        Interval.sminScalar(u[3], v[3], k[3]),
                    };
                },
                .RSmoothIntersect => {
                    const k = stack[sp - 1];
                    const v = stack[sp - 2];
                    const u = stack[sp - 3];
                    sp -= 2;
                    stack[sp - 1] = .{
                        -Interval.sminScalar(-u[0], -v[0], k[0]),
                        -Interval.sminScalar(-u[1], -v[1], k[1]),
                        -Interval.sminScalar(-u[2], -v[2], k[2]),
                        -Interval.sminScalar(-u[3], -v[3], k[3]),
                    };
                },
                .FoldTri => {
                    sp -= 1;
                    const p = @abs(stack[sp]);
                    const u = stack[sp - 1];
                    var res: V4 = undefined;
                    inline for (0..4) |lane| {
                        res[lane] = if (p[lane] > 1e-15) Interval.foldTriScalar(u[lane], p[lane]) else 0.0;
                    }
                    stack[sp - 1] = res;
                },
                .Min => {
                    sp -= 1;
                    stack[sp - 1] = @min(stack[sp - 1], stack[sp]);
                },
                .Max => {
                    sp -= 1;
                    stack[sp - 1] = @max(stack[sp - 1], stack[sp]);
                },
                .Tan => {
                    const a = stack[sp - 1];
                    stack[sp - 1] = .{ @tan(a[0]), @tan(a[1]), @tan(a[2]), @tan(a[3]) };
                },
                .Atan2 => {
                    sp -= 1;
                    const b = stack[sp];
                    const a = stack[sp - 1];
                    stack[sp - 1] = .{
                        std.math.atan2(a[0], b[0]),
                        std.math.atan2(a[1], b[1]),
                        std.math.atan2(a[2], b[2]),
                        std.math.atan2(a[3], b[3]),
                    };
                },
                .Lt => {
                    sp -= 1;
                    stack[sp - 1] = @select(f64, stack[sp - 1] < stack[sp], one, zero);
                },
                .Gt => {
                    sp -= 1;
                    stack[sp - 1] = @select(f64, stack[sp - 1] > stack[sp], one, zero);
                },
                .Le => {
                    sp -= 1;
                    stack[sp - 1] = @select(f64, stack[sp - 1] <= stack[sp], one, zero);
                },
                .Ge => {
                    sp -= 1;
                    stack[sp - 1] = @select(f64, stack[sp - 1] >= stack[sp], one, zero);
                },
                .And => {
                    sp -= 1;
                    const a = stack[sp - 1];
                    const b = stack[sp];
                    var res: V4 = undefined;
                    inline for (0..4) |lane| res[lane] = if (a[lane] != 0.0 and b[lane] != 0.0) 1.0 else 0.0;
                    stack[sp - 1] = res;
                },
                .Or => {
                    sp -= 1;
                    const a = stack[sp - 1];
                    const b = stack[sp];
                    var res: V4 = undefined;
                    inline for (0..4) |lane| res[lane] = if (a[lane] != 0.0 or b[lane] != 0.0) 1.0 else 0.0;
                    stack[sp - 1] = res;
                },
                .FieldSample => {
                    const def_val = stack[sp - 1];
                    const z = stack[sp - 2];
                    const y = stack[sp - 3];
                    const x = stack[sp - 4];
                    const slot_f = stack[sp - 5];
                    sp -= 4;
                    var res: V4 = undefined;
                    inline for (0..4) |lane| {
                        const slot_id: u32 = @intFromFloat(@max(0.0, slot_f[lane]));
                        res[lane] = sampleFieldTrilinearScalar(slot_id, x[lane], y[lane], z[lane], def_val[lane]);
                    }
                    stack[sp - 1] = res;
                },
                .Probe => |id| {
                    stack[sp] = @splat(getProbeValue(id) orelse 0.0);
                    sp += 1;
                },
                .FromId => |target_h64| {
                    const match = current_topo_id.matchesId(target_h64);
                    stack[sp] = @splat(if (match) 1.0 else 0.0);
                    sp += 1;
                },
            }
        }

        return if (sp > 0) stack[sp - 1] else zero;
    }

    pub fn evalDual(self: *const Expression, vars: []const Dual) Dual {
        var stack: [256]Dual = undefined;
        var sp: usize = 0;

        for (self.instructions) |inst| {
            switch (inst) {
                .Const => |c| {
                    stack[sp] = Dual.constant(c);
                    sp += 1;
                },
                .Var => |idx| {
                    stack[sp] = if (idx < vars.len) vars[idx] else Dual.constant(0.0);
                    sp += 1;
                },
                .Add => {
                    sp -= 1;
                    stack[sp - 1] = stack[sp - 1].add(stack[sp]);
                },
                .Sub => {
                    sp -= 1;
                    stack[sp - 1] = stack[sp - 1].sub(stack[sp]);
                },
                .Mul => {
                    sp -= 1;
                    stack[sp - 1] = stack[sp - 1].mul(stack[sp]);
                },
                .Div => {
                    sp -= 1;
                    stack[sp - 1] = stack[sp - 1].div(stack[sp]);
                },
                .Pow => {
                    sp -= 1;
                    stack[sp - 1] = stack[sp - 1].pow(stack[sp]);
                },
                .Sin => {
                    stack[sp - 1] = stack[sp - 1].sin();
                },
                .Cos => {
                    stack[sp - 1] = stack[sp - 1].cos();
                },
                .Exp => {
                    stack[sp - 1] = stack[sp - 1].exp();
                },
                .Log => {
                    stack[sp - 1] = stack[sp - 1].log();
                },
                .Sqrt => {
                    stack[sp - 1] = stack[sp - 1].sqrt();
                },
                .AbsSmooth => {
                    sp -= 1;
                    stack[sp - 1] = stack[sp - 1].absSmooth(stack[sp]);
                },
                .Abs => {
                    stack[sp - 1] = stack[sp - 1].abs();
                },
                .RUnion => {
                    sp -= 1;
                    stack[sp - 1] = stack[sp - 1].rUnion(stack[sp]);
                },
                .RIntersect => {
                    sp -= 1;
                    stack[sp - 1] = stack[sp - 1].rIntersect(stack[sp]);
                },
                .Lt => {
                    sp -= 1;
                    const v: f64 = if (stack[sp - 1].val < stack[sp].val) 1.0 else 0.0;
                    stack[sp - 1] = Dual.constant(v);
                },
                .Gt => {
                    sp -= 1;
                    const v: f64 = if (stack[sp - 1].val > stack[sp].val) 1.0 else 0.0;
                    stack[sp - 1] = Dual.constant(v);
                },
                .Le => {
                    sp -= 1;
                    const v: f64 = if (stack[sp - 1].val <= stack[sp].val) 1.0 else 0.0;
                    stack[sp - 1] = Dual.constant(v);
                },
                .Ge => {
                    sp -= 1;
                    const v: f64 = if (stack[sp - 1].val >= stack[sp].val) 1.0 else 0.0;
                    stack[sp - 1] = Dual.constant(v);
                },
                .RSmoothUnion => {
                    const k = stack[sp - 1];
                    const v = stack[sp - 2];
                    const u = stack[sp - 3];
                    sp -= 2;
                    stack[sp - 1] = u.rSmoothUnion(v, k);
                },
                .RSmoothIntersect => {
                    const k = stack[sp - 1];
                    const v = stack[sp - 2];
                    const u = stack[sp - 3];
                    sp -= 2;
                    stack[sp - 1] = u.rSmoothIntersect(v, k);
                },
                .FoldTri => {
                    sp -= 1;
                    stack[sp - 1] = stack[sp - 1].foldTri(stack[sp]);
                },
                .Min => {
                    sp -= 1;
                    stack[sp - 1] = stack[sp - 1].minOp(stack[sp]);
                },
                .Max => {
                    sp -= 1;
                    stack[sp - 1] = stack[sp - 1].maxOp(stack[sp]);
                },
                .Tan => {
                    stack[sp - 1] = stack[sp - 1].tanOp();
                },
                .Atan2 => {
                    sp -= 1;
                    stack[sp - 1] = stack[sp - 1].atan2Op(stack[sp]);
                },
                .And => {
                    sp -= 1;
                    const v: f64 = if (stack[sp - 1].val != 0.0 and stack[sp].val != 0.0) 1.0 else 0.0;
                    stack[sp - 1] = Dual.constant(v);
                },
                .Or => {
                    sp -= 1;
                    const v: f64 = if (stack[sp - 1].val != 0.0 or stack[sp].val != 0.0) 1.0 else 0.0;
                    stack[sp - 1] = Dual.constant(v);
                },
                .FieldSample => {
                    const def_d = stack[sp - 1];
                    const z_d = stack[sp - 2];
                    const y_d = stack[sp - 3];
                    const x_d = stack[sp - 4];
                    const slot_d = stack[sp - 5];
                    sp -= 4;
                    const slot_id: u32 = @intFromFloat(@max(0.0, slot_d.val));
                    stack[sp - 1] = sampleFieldTrilinearDual(slot_id, x_d, y_d, z_d, def_d);
                },
                .Probe => |id| {
                    const v = getProbeValue(id) orelse 0.0;
                    stack[sp] = Dual.constant(v);
                    sp += 1;
                },
                .FromId => |target_h64| {
                    const match = current_topo_id.matchesId(target_h64);
                    stack[sp] = Dual.constant(if (match) 1.0 else 0.0);
                    sp += 1;
                },
            }
        }

        return if (sp > 0) stack[sp - 1] else Dual.constant(0.0);
    }

    pub fn evalGrad3(self: *const Expression, x: f64, y: f64, z: f64, out_grad: *[3]f64) f64 {
        var stack: [256]Dual3 = undefined;
        var sp: usize = 0;

        for (self.instructions) |inst| {
            switch (inst) {
                .Const => |c| {
                    stack[sp] = Dual3.constant(c);
                    sp += 1;
                },
                .Var => |idx| {
                    stack[sp] = switch (idx) {
                        0 => Dual3.variable(x, 0),
                        1 => Dual3.variable(y, 1),
                        2 => Dual3.variable(z, 2),
                        else => Dual3.constant(0.0),
                    };
                    sp += 1;
                },
                .Add => {
                    sp -= 1;
                    stack[sp - 1] = stack[sp - 1].add(stack[sp]);
                },
                .Sub => {
                    sp -= 1;
                    stack[sp - 1] = stack[sp - 1].sub(stack[sp]);
                },
                .Mul => {
                    sp -= 1;
                    stack[sp - 1] = stack[sp - 1].mul(stack[sp]);
                },
                .Div => {
                    sp -= 1;
                    stack[sp - 1] = stack[sp - 1].div(stack[sp]);
                },
                .Pow => {
                    sp -= 1;
                    stack[sp - 1] = stack[sp - 1].pow(stack[sp]);
                },
                .Sin => {
                    stack[sp - 1] = stack[sp - 1].sin();
                },
                .Cos => {
                    stack[sp - 1] = stack[sp - 1].cos();
                },
                .Exp => {
                    stack[sp - 1] = stack[sp - 1].exp();
                },
                .Log => {
                    stack[sp - 1] = stack[sp - 1].log();
                },
                .Sqrt => {
                    stack[sp - 1] = stack[sp - 1].sqrt();
                },
                .AbsSmooth => {
                    sp -= 1;
                    stack[sp - 1] = stack[sp - 1].absSmooth(stack[sp]);
                },
                .Abs => {
                    stack[sp - 1] = stack[sp - 1].abs();
                },
                .RUnion => {
                    sp -= 1;
                    stack[sp - 1] = stack[sp - 1].rUnion(stack[sp]);
                },
                .RIntersect => {
                    sp -= 1;
                    stack[sp - 1] = stack[sp - 1].rIntersect(stack[sp]);
                },
                .Lt => {
                    sp -= 1;
                    const v: f64 = if (stack[sp - 1].val < stack[sp].val) 1.0 else 0.0;
                    stack[sp - 1] = Dual3.constant(v);
                },
                .Gt => {
                    sp -= 1;
                    const v: f64 = if (stack[sp - 1].val > stack[sp].val) 1.0 else 0.0;
                    stack[sp - 1] = Dual3.constant(v);
                },
                .Le => {
                    sp -= 1;
                    const v: f64 = if (stack[sp - 1].val <= stack[sp].val) 1.0 else 0.0;
                    stack[sp - 1] = Dual3.constant(v);
                },
                .Ge => {
                    sp -= 1;
                    const v: f64 = if (stack[sp - 1].val >= stack[sp].val) 1.0 else 0.0;
                    stack[sp - 1] = Dual3.constant(v);
                },
                .RSmoothUnion => {
                    const k = stack[sp - 1];
                    const v = stack[sp - 2];
                    const u = stack[sp - 3];
                    sp -= 2;
                    stack[sp - 1] = u.rSmoothUnion(v, k);
                },
                .RSmoothIntersect => {
                    const k = stack[sp - 1];
                    const v = stack[sp - 2];
                    const u = stack[sp - 3];
                    sp -= 2;
                    stack[sp - 1] = u.rSmoothIntersect(v, k);
                },
                .FoldTri => {
                    sp -= 1;
                    stack[sp - 1] = stack[sp - 1].foldTri(stack[sp]);
                },
                .Min => {
                    sp -= 1;
                    stack[sp - 1] = stack[sp - 1].minOp(stack[sp]);
                },
                .Max => {
                    sp -= 1;
                    stack[sp - 1] = stack[sp - 1].maxOp(stack[sp]);
                },
                .Tan => {
                    stack[sp - 1] = stack[sp - 1].tanOp();
                },
                .Atan2 => {
                    sp -= 1;
                    stack[sp - 1] = stack[sp - 1].atan2Op(stack[sp]);
                },
                .And => {
                    sp -= 1;
                    const v: f64 = if (stack[sp - 1].val != 0.0 and stack[sp].val != 0.0) 1.0 else 0.0;
                    stack[sp - 1] = Dual3.constant(v);
                },
                .Or => {
                    sp -= 1;
                    const v: f64 = if (stack[sp - 1].val != 0.0 or stack[sp].val != 0.0) 1.0 else 0.0;
                    stack[sp - 1] = Dual3.constant(v);
                },
                .FieldSample => {
                    const def_d = stack[sp - 1];
                    const z_d = stack[sp - 2];
                    const y_d = stack[sp - 3];
                    const x_d = stack[sp - 4];
                    const slot_d = stack[sp - 5];
                    sp -= 4;
                    const slot_id: u32 = @intFromFloat(@max(0.0, slot_d.val));
                    stack[sp - 1] = sampleFieldTrilinearDual3(slot_id, x_d, y_d, z_d, def_d);
                },
                .Probe => |id| {
                    const v = getProbeValue(id) orelse 0.0;
                    stack[sp] = Dual3.constant(v);
                    sp += 1;
                },
                .FromId => |target_h64| {
                    const match = current_topo_id.matchesId(target_h64);
                    stack[sp] = Dual3.constant(if (match) 1.0 else 0.0);
                    sp += 1;
                },
            }
        }

        if (sp == 0) {
            out_grad.* = .{ 0.0, 0.0, 0.0 };
            return 0.0;
        }
        const top = stack[sp - 1];
        out_grad.* = .{ top.dx, top.dy, top.dz };
        return top.val;
    }

    pub fn hasDivOp(self: *const Expression) bool {
        for (self.instructions) |inst| {
            if (inst == .Div) return true;
        }
        return false;
    }

    pub fn usesCurvatureVars(self: *const Expression) bool {
        for (self.instructions) |inst| {
            switch (inst) {
                .Var => |idx| if (idx >= 9 and idx <= 12) return true,
                else => {},
            }
        }
        return false;
    }

    pub fn usesSpatialVars(self: *const Expression) bool {
        for (self.instructions) |inst| {
            switch (inst) {
                .Var => |idx| if (idx <= 2) return true,
                .FieldSample => return true,
                else => {},
            }
        }
        return false;
    }

    pub fn evalGrad(self: *const Expression, vars: []const f64, out_grad: ?[]f64) f64 {
        if (out_grad) |grad| {
            if (vars.len == 3 and grad.len == 3) {
                return self.evalGrad3(vars[0], vars[1], vars[2], grad[0..3]);
            }
            const val = self.evalScalar(vars);
            var dual_vars: [64]Dual = undefined;
            const n = @min(vars.len, 64);

            for (0..grad.len) |target_var| {
                for (0..n) |i| {
                    dual_vars[i] = Dual.variable(vars[i], i == target_var);
                }
                const res = self.evalDual(dual_vars[0..n]);
                grad[target_var] = res.der;
            }
            return val;
        }
        return self.evalScalar(vars);
    }

    /// Evaluates scalar value and gradient, returning error.ErrExprNanInf if any value or derivative is NaN/Inf (CDML §3.3.1, §13.1)
    pub fn evalGradChecked(self: *const Expression, vars: []const f64, out_grad: ?[]f64) !f64 {
        const val = self.evalGrad(vars, out_grad);
        if (std.math.isNan(val) or std.math.isInf(val)) {
            return error.ErrExprNanInf;
        }
        if (out_grad) |grad| {
            for (grad) |g| {
                if (std.math.isNan(g) or std.math.isInf(g)) {
                    return error.ErrExprNanInf;
                }
            }
        }
        return val;
    }

    pub fn evalInterval(self: *const Expression, vars: []const Interval) Interval {
        var stack: [256]Interval = undefined;
        var sp: usize = 0;

        for (self.instructions) |inst| {
            switch (inst) {
                .Const => |c| {
                    stack[sp] = Interval.point(c);
                    sp += 1;
                },
                .Var => |idx| {
                    stack[sp] = if (idx < vars.len) vars[idx] else Interval.point(0.0);
                    sp += 1;
                },
                .Add => {
                    sp -= 1;
                    stack[sp - 1] = stack[sp - 1].add(stack[sp]);
                },
                .Sub => {
                    sp -= 1;
                    stack[sp - 1] = stack[sp - 1].sub(stack[sp]);
                },
                .Mul => {
                    sp -= 1;
                    stack[sp - 1] = stack[sp - 1].mul(stack[sp]);
                },
                .Div => {
                    sp -= 1;
                    stack[sp - 1] = stack[sp - 1].div(stack[sp]);
                },
                .Pow => {
                    sp -= 1;
                    stack[sp - 1] = stack[sp - 1].pow(stack[sp]);
                },
                .Sin => {
                    stack[sp - 1] = stack[sp - 1].sin();
                },
                .Cos => {
                    stack[sp - 1] = stack[sp - 1].cos();
                },
                .Exp => {
                    stack[sp - 1] = Interval.init(@exp(stack[sp - 1].min), @exp(stack[sp - 1].max));
                },
                .Log => {
                    stack[sp - 1] = Interval.init(@log(@max(1e-15, stack[sp - 1].min)), @log(@max(1e-15, stack[sp - 1].max)));
                },
                .Sqrt => {
                    stack[sp - 1] = stack[sp - 1].sqrt();
                },
                .AbsSmooth => {
                    sp -= 1;
                    stack[sp - 1] = stack[sp - 1].absSmooth(stack[sp]);
                },
                .Abs => {
                    stack[sp - 1] = stack[sp - 1].abs();
                },
                .RUnion => {
                    sp -= 1;
                    stack[sp - 1] = stack[sp - 1].rUnion(stack[sp]);
                },
                .RIntersect => {
                    sp -= 1;
                    stack[sp - 1] = stack[sp - 1].rIntersect(stack[sp]);
                },
                .RSmoothUnion => {
                    const k = stack[sp - 1];
                    const v = stack[sp - 2];
                    const u = stack[sp - 3];
                    sp -= 2;
                    stack[sp - 1] = u.rSmoothUnion(v, k);
                },
                .RSmoothIntersect => {
                    const k = stack[sp - 1];
                    const v = stack[sp - 2];
                    const u = stack[sp - 3];
                    sp -= 2;
                    stack[sp - 1] = u.rSmoothIntersect(v, k);
                },
                .FoldTri => {
                    sp -= 1;
                    stack[sp - 1] = stack[sp - 1].foldTri(stack[sp]);
                },
                .Min => {
                    sp -= 1;
                    stack[sp - 1] = stack[sp - 1].minOp(stack[sp]);
                },
                .Max => {
                    sp -= 1;
                    stack[sp - 1] = stack[sp - 1].maxOp(stack[sp]);
                },
                .Tan => {
                    stack[sp - 1] = stack[sp - 1].tanOp();
                },
                .Atan2 => {
                    sp -= 1;
                    stack[sp - 1] = stack[sp - 1].atan2Op(stack[sp]);
                },
                .Lt, .Gt, .Le, .Ge, .And, .Or => {
                    sp -= 1;
                    stack[sp - 1] = Interval.init(0.0, 1.0);
                },
                .FieldSample => {
                    const def_i = stack[sp - 1];
                    const z_i = stack[sp - 2];
                    const y_i = stack[sp - 3];
                    const x_i = stack[sp - 4];
                    const slot_i = stack[sp - 5];
                    sp -= 4;
                    const slot_id: u32 = @intFromFloat(@max(0.0, slot_i.min));
                    stack[sp - 1] = sampleFieldTrilinearInterval(slot_id, x_i, y_i, z_i, def_i);
                },
                .Probe => |id| {
                    const v = getProbeValue(id) orelse 0.0;
                    stack[sp] = Interval.point(v);
                    sp += 1;
                },
                .FromId => {
                    stack[sp] = Interval.init(0.0, 1.0);
                    sp += 1;
                },
            }
        }

        return if (sp > 0) stack[sp - 1] else Interval.point(0.0);
    }

    pub const ShortenedResult = struct {
        interval: Interval,
        len: usize,
    };

    /// Evaluates guaranteed interval bounds on `vars` AND simultaneously writes an algebraically
    /// identical, shortened RPN sub-tape into `out_buf` (zero heap allocation).
    /// Performs:
    ///  - Exact constant-subexpression folding (any op with iv.min == iv.max -> single .Const)
    ///  - Exact branch pruning on .Min / .Max when intervals do not overlap
    ///  - Exact branch pruning on .Abs when interval is strictly non-negative or non-positive
    ///  - Machine-precision branch pruning on .RSmoothUnion / .RSmoothIntersect when exp(-|u-v|/k) < 1e-16
    ///  - Exact .Probe -> .Const folding within an evaluation pass
    pub fn evalIntervalAndShorten(
        self: *const Expression,
        vars: []const Interval,
        out_buf: []Instruction,
    ) ShortenedResult {
        const Slot = struct {
            iv: Interval,
            start: usize,
            end: usize,
        };
        if (out_buf.len < self.instructions.len) {
            return .{ .interval = self.evalInterval(vars), .len = 0 };
        }

        var stack: [256]Slot = undefined;
        var sp: usize = 0;
        var out_len: usize = 0;

        for (self.instructions) |inst| {
            switch (inst) {
                .Const => |c| {
                    const s = out_len;
                    out_buf[out_len] = inst;
                    out_len += 1;
                    stack[sp] = .{ .iv = Interval.point(c), .start = s, .end = out_len };
                    sp += 1;
                },
                .Var => |idx| {
                    const iv = if (idx < vars.len) vars[idx] else Interval.point(0.0);
                    const s = out_len;
                    if (iv.min == iv.max and std.math.isFinite(iv.min)) {
                        out_buf[out_len] = .{ .Const = iv.min };
                    } else {
                        out_buf[out_len] = inst;
                    }
                    out_len += 1;
                    stack[sp] = .{ .iv = iv, .start = s, .end = out_len };
                    sp += 1;
                },
                .Probe => |id| {
                    const v = getProbeValue(id) orelse 0.0;
                    const s = out_len;
                    out_buf[out_len] = .{ .Const = v };
                    out_len += 1;
                    stack[sp] = .{ .iv = Interval.point(v), .start = s, .end = out_len };
                    sp += 1;
                },
                .FromId => {
                    const s = out_len;
                    out_buf[out_len] = inst;
                    out_len += 1;
                    stack[sp] = .{ .iv = Interval.init(0.0, 1.0), .start = s, .end = out_len };
                    sp += 1;
                },
                .Min => {
                    sp -= 1;
                    const a = stack[sp - 1];
                    const b = stack[sp];
                    const iv = a.iv.minOp(b.iv);
                    if (a.iv.max <= b.iv.min) {
                        // a strictly dominates b: truncate b away in O(1)
                        out_len = a.end;
                        stack[sp - 1] = .{ .iv = a.iv, .start = a.start, .end = out_len };
                    } else if (b.iv.max <= a.iv.min) {
                        // b strictly dominates a: shift b down over a
                        const blen = b.end - b.start;
                        std.mem.copyForwards(Instruction, out_buf[a.start .. a.start + blen], out_buf[b.start..b.end]);
                        out_len = a.start + blen;
                        stack[sp - 1] = .{ .iv = b.iv, .start = a.start, .end = out_len };
                    } else if (iv.min == iv.max and std.math.isFinite(iv.min)) {
                        out_buf[a.start] = .{ .Const = iv.min };
                        out_len = a.start + 1;
                        stack[sp - 1] = .{ .iv = iv, .start = a.start, .end = out_len };
                    } else {
                        out_buf[out_len] = inst;
                        out_len += 1;
                        stack[sp - 1] = .{ .iv = iv, .start = a.start, .end = out_len };
                    }
                },
                .Max => {
                    sp -= 1;
                    const a = stack[sp - 1];
                    const b = stack[sp];
                    const iv = a.iv.maxOp(b.iv);
                    if (a.iv.min >= b.iv.max) {
                        out_len = a.end;
                        stack[sp - 1] = .{ .iv = a.iv, .start = a.start, .end = out_len };
                    } else if (b.iv.min >= a.iv.max) {
                        const blen = b.end - b.start;
                        std.mem.copyForwards(Instruction, out_buf[a.start .. a.start + blen], out_buf[b.start..b.end]);
                        out_len = a.start + blen;
                        stack[sp - 1] = .{ .iv = b.iv, .start = a.start, .end = out_len };
                    } else if (iv.min == iv.max and std.math.isFinite(iv.min)) {
                        out_buf[a.start] = .{ .Const = iv.min };
                        out_len = a.start + 1;
                        stack[sp - 1] = .{ .iv = iv, .start = a.start, .end = out_len };
                    } else {
                        out_buf[out_len] = inst;
                        out_len += 1;
                        stack[sp - 1] = .{ .iv = iv, .start = a.start, .end = out_len };
                    }
                },
                .Abs => {
                    const a = stack[sp - 1];
                    const iv = a.iv.abs();
                    if (iv.min == iv.max and std.math.isFinite(iv.min)) {
                        out_buf[a.start] = .{ .Const = iv.min };
                        out_len = a.start + 1;
                        stack[sp - 1] = .{ .iv = iv, .start = a.start, .end = out_len };
                    } else if (a.iv.min >= 0.0) {
                        // |u| == u exactly
                        stack[sp - 1] = .{ .iv = a.iv, .start = a.start, .end = out_len };
                    } else {
                        out_buf[out_len] = inst;
                        out_len += 1;
                        stack[sp - 1] = .{ .iv = iv, .start = a.start, .end = out_len };
                    }
                },
                .RSmoothUnion => {
                    const k = stack[sp - 1];
                    const b = stack[sp - 2];
                    const a = stack[sp - 3];
                    sp -= 2;
                    const iv = a.iv.rSmoothUnion(b.iv, k.iv);
                    const thresh = 36.0 * @max(0.0, k.iv.max);
                    if (k.iv.min >= 0.0 and a.iv.max + thresh < b.iv.min) {
                        out_len = a.end;
                        stack[sp - 1] = .{ .iv = a.iv, .start = a.start, .end = out_len };
                    } else if (k.iv.min >= 0.0 and b.iv.max + thresh < a.iv.min) {
                        const blen = b.end - b.start;
                        std.mem.copyForwards(Instruction, out_buf[a.start .. a.start + blen], out_buf[b.start..b.end]);
                        out_len = a.start + blen;
                        stack[sp - 1] = .{ .iv = b.iv, .start = a.start, .end = out_len };
                    } else if (iv.min == iv.max and std.math.isFinite(iv.min)) {
                        out_buf[a.start] = .{ .Const = iv.min };
                        out_len = a.start + 1;
                        stack[sp - 1] = .{ .iv = iv, .start = a.start, .end = out_len };
                    } else {
                        out_buf[out_len] = inst;
                        out_len += 1;
                        stack[sp - 1] = .{ .iv = iv, .start = a.start, .end = out_len };
                    }
                },
                .RSmoothIntersect => {
                    const k = stack[sp - 1];
                    const b = stack[sp - 2];
                    const a = stack[sp - 3];
                    sp -= 2;
                    const iv = a.iv.rSmoothIntersect(b.iv, k.iv);
                    const thresh = 36.0 * @max(0.0, k.iv.max);
                    if (k.iv.min >= 0.0 and a.iv.min - thresh > b.iv.max) {
                        out_len = a.end;
                        stack[sp - 1] = .{ .iv = a.iv, .start = a.start, .end = out_len };
                    } else if (k.iv.min >= 0.0 and b.iv.min - thresh > a.iv.max) {
                        const blen = b.end - b.start;
                        std.mem.copyForwards(Instruction, out_buf[a.start .. a.start + blen], out_buf[b.start..b.end]);
                        out_len = a.start + blen;
                        stack[sp - 1] = .{ .iv = b.iv, .start = a.start, .end = out_len };
                    } else if (iv.min == iv.max and std.math.isFinite(iv.min)) {
                        out_buf[a.start] = .{ .Const = iv.min };
                        out_len = a.start + 1;
                        stack[sp - 1] = .{ .iv = iv, .start = a.start, .end = out_len };
                    } else {
                        out_buf[out_len] = inst;
                        out_len += 1;
                        stack[sp - 1] = .{ .iv = iv, .start = a.start, .end = out_len };
                    }
                },
                .Add, .Sub, .Mul, .Div, .Pow, .AbsSmooth, .RUnion, .RIntersect, .FoldTri, .Atan2, .Lt, .Gt, .Le, .Ge, .And, .Or => {
                    sp -= 1;
                    const a = stack[sp - 1];
                    const b = stack[sp];
                    const iv = switch (inst) {
                        .Add => a.iv.add(b.iv),
                        .Sub => a.iv.sub(b.iv),
                        .Mul => a.iv.mul(b.iv),
                        .Div => a.iv.div(b.iv),
                        .Pow => a.iv.pow(b.iv),
                        .AbsSmooth => a.iv.absSmooth(b.iv),
                        .RUnion => a.iv.rUnion(b.iv),
                        .RIntersect => a.iv.rIntersect(b.iv),
                        .FoldTri => a.iv.foldTri(b.iv),
                        .Atan2 => a.iv.atan2Op(b.iv),
                        else => Interval.init(0.0, 1.0),
                    };
                    if (iv.min == iv.max and std.math.isFinite(iv.min)) {
                        out_buf[a.start] = .{ .Const = iv.min };
                        out_len = a.start + 1;
                        stack[sp - 1] = .{ .iv = iv, .start = a.start, .end = out_len };
                    } else {
                        out_buf[out_len] = inst;
                        out_len += 1;
                        stack[sp - 1] = .{ .iv = iv, .start = a.start, .end = out_len };
                    }
                },
                .Sin, .Cos, .Exp, .Log, .Sqrt, .Tan => {
                    const a = stack[sp - 1];
                    const iv = switch (inst) {
                        .Sin => a.iv.sin(),
                        .Cos => a.iv.cos(),
                        .Exp => Interval.init(@exp(a.iv.min), @exp(a.iv.max)),
                        .Log => Interval.init(@log(@max(1e-15, a.iv.min)), @log(@max(1e-15, a.iv.max))),
                        .Sqrt => a.iv.sqrt(),
                        .Tan => a.iv.tanOp(),
                        else => a.iv,
                    };
                    if (iv.min == iv.max and std.math.isFinite(iv.min)) {
                        out_buf[a.start] = .{ .Const = iv.min };
                        out_len = a.start + 1;
                        stack[sp - 1] = .{ .iv = iv, .start = a.start, .end = out_len };
                    } else {
                        out_buf[out_len] = inst;
                        out_len += 1;
                        stack[sp - 1] = .{ .iv = iv, .start = a.start, .end = out_len };
                    }
                },
                .FieldSample => {
                    const def_i = stack[sp - 1];
                    const z_i = stack[sp - 2];
                    const y_i = stack[sp - 3];
                    const x_i = stack[sp - 4];
                    const slot_i = stack[sp - 5];
                    sp -= 4;
                    const slot_id: u32 = @intFromFloat(@max(0.0, slot_i.iv.min));
                    const iv = sampleFieldTrilinearInterval(slot_id, x_i.iv, y_i.iv, z_i.iv, def_i.iv);
                    out_buf[out_len] = inst;
                    out_len += 1;
                    stack[sp - 1] = .{ .iv = iv, .start = slot_i.start, .end = out_len };
                },
            }
        }

        return .{
            .interval = if (sp > 0) stack[sp - 1].iv else Interval.point(0.0),
            .len = out_len,
        };
    }

    /// Extracts all candidate thin-shell decompositions of the form `abs_smooth(g, eps) - h`
    /// or `abs(g) - h`, optionally intersected with sibling terms via outer `.RIntersect`/`.Max`.
    /// Returning all candidates lets the mesher pick whichever term actually has sub-voxel thickness
    /// while ignoring thick bounding-box slab terms in `clip`.
    pub fn extractThinShellCandidates(self: *const Expression, alloc: std.mem.Allocator) ![]ThinShellDecomp {
        if (self.instructions.len == 0) return try alloc.alloc(ThinShellDecomp, 0);

        const Range = struct { start: usize, end: usize };
        var terms: std.ArrayList(Range) = .empty;
        defer terms.deinit(alloc);

        // Iteratively flatten any outer tree of .RIntersect / .Max intersections into flat leaf terms
        var work: std.ArrayList(Range) = .empty;
        defer work.deinit(alloc);
        try work.append(alloc, .{ .start = 0, .end = self.instructions.len - 1 });

        while (work.items.len > 0) {
            const cur = work.pop().?;
            const root_inst = self.instructions[cur.end];
            if ((root_inst == .RIntersect or root_inst == .Max) and cur.end > cur.start) {
                const rhs_start = subtreeStart(self.instructions, cur.end - 1) orelse {
                    try terms.append(alloc, cur);
                    continue;
                };
                if (rhs_start <= cur.start) {
                    try terms.append(alloc, cur);
                    continue;
                }
                const lhs_end = rhs_start - 1;
                const lhs_start = subtreeStart(self.instructions, lhs_end) orelse {
                    try terms.append(alloc, cur);
                    continue;
                };
                if (lhs_start < cur.start) {
                    try terms.append(alloc, cur);
                    continue;
                }
                // Push right first so LIFO pops left first, preserving left-to-right term order
                try work.append(alloc, .{ .start = rhs_start, .end = cur.end - 1 });
                try work.append(alloc, .{ .start = lhs_start, .end = lhs_end });
            } else {
                try terms.append(alloc, cur);
            }
        }

        var cands: std.ArrayList(ThinShellDecomp) = .empty;
        errdefer {
            for (cands.items) |*c| c.deinit();
            cands.deinit(alloc);
        }

        for (terms.items, 0..) |trm, ti| {
            if (trm.end <= trm.start) continue;
            if (self.instructions[trm.end] != .Sub) continue;

            const h_start = subtreeStart(self.instructions, trm.end - 1) orelse continue;
            if (h_start <= trm.start) continue;
            const h_range = Range{ .start = h_start, .end = trm.end - 1 };

            const abs_end = h_start - 1;
            const abs_start = subtreeStart(self.instructions, abs_end) orelse continue;
            if (abs_start < trm.start) continue;

            const abs_inst = self.instructions[abs_end];
            var g_range: Range = undefined;
            var eps_range_opt: ?Range = null;

            if (abs_inst == .AbsSmooth) {
                if (abs_end <= abs_start) continue;
                const eps_s = subtreeStart(self.instructions, abs_end - 1) orelse continue;
                if (eps_s <= abs_start) continue;
                const g_end = eps_s - 1;
                const g_s = subtreeStart(self.instructions, g_end) orelse continue;
                if (g_s < abs_start) continue;
                g_range = .{ .start = g_s, .end = g_end };
                eps_range_opt = .{ .start = eps_s, .end = abs_end - 1 };
            } else if (abs_inst == .Abs) {
                if (abs_end <= abs_start) continue;
                const g_s = subtreeStart(self.instructions, abs_end - 1) orelse continue;
                if (g_s < abs_start) continue;
                g_range = .{ .start = g_s, .end = abs_end - 1 };
            } else {
                continue;
            }

            const g_insts = try cloneInstRange(alloc, self.instructions, g_range.start, g_range.end);
            errdefer freeInstSlice(alloc, g_insts);
            const h_insts = try cloneInstRange(alloc, self.instructions, h_range.start, h_range.end);
            errdefer freeInstSlice(alloc, h_insts);
            const eps_insts_opt: ?[]Instruction = if (eps_range_opt) |er|
                try cloneInstRange(alloc, self.instructions, er.start, er.end)
            else
                null;
            errdefer if (eps_insts_opt) |ei| freeInstSlice(alloc, ei);

            var clip_expr_opt: ?Expression = null;
            if (terms.items.len > 1) {
                var clip_list: std.ArrayList(Instruction) = .empty;
                errdefer freeInstList(&clip_list, alloc);
                var count_other: usize = 0;
                for (terms.items, 0..) |other, oi| {
                    if (oi == ti) continue;
                    const cloned_other = try cloneInstRange(alloc, self.instructions, other.start, other.end);
                    defer freeInstSlice(alloc, cloned_other);
                    for (cloned_other) |ci| {
                        const copied = switch (ci) {
                            .Probe => |s| Instruction{ .Probe = try alloc.dupe(u8, s) },
                            else => ci,
                        };
                        try clip_list.append(alloc, copied);
                    }
                    if (count_other > 0) {
                        try clip_list.append(alloc, .{ .Max = {} });
                    }
                    count_other += 1;
                }
                clip_expr_opt = .{
                    .instructions = try clip_list.toOwnedSlice(alloc),
                    .allocator = alloc,
                };
            }

            try cands.append(alloc, .{
                .g_expr = .{ .instructions = g_insts, .allocator = alloc },
                .h_expr = .{ .instructions = h_insts, .allocator = alloc },
                .eps_expr = if (eps_insts_opt) |ei| .{ .instructions = ei, .allocator = alloc } else null,
                .clip_expr = clip_expr_opt,
                .allocator = alloc,
            });
        }

        return try cands.toOwnedSlice(alloc);
    }
};

// ============================================================================
// Recursive-Descent Expression Compiler with Vector Scalarisation (CDML §3.3.1)
// ============================================================================

const CompValue = union(enum) {
    scalar: std.ArrayList(Instruction),
    vec2: [2]std.ArrayList(Instruction),
    vec3: [3]std.ArrayList(Instruction),

    fn deinit(self: *CompValue, alloc: std.mem.Allocator) void {
        switch (self.*) {
            .scalar => |*s| freeInstList(s, alloc),
            .vec2 => |*v| {
                freeInstList(&v[0], alloc);
                freeInstList(&v[1], alloc);
            },
            .vec3 => |*v| {
                freeInstList(&v[0], alloc);
                freeInstList(&v[1], alloc);
                freeInstList(&v[2], alloc);
            },
        }
    }
};

fn freeInstList(list: *std.ArrayList(Instruction), alloc: std.mem.Allocator) void {
    for (list.items) |inst| {
        switch (inst) {
            .Probe => |s| alloc.free(s),
            else => {},
        }
    }
    list.deinit(alloc);
}

fn cloneInstList(src: *const std.ArrayList(Instruction), alloc: std.mem.Allocator) !std.ArrayList(Instruction) {
    var dst: std.ArrayList(Instruction) = .empty;
    errdefer freeInstList(&dst, alloc);
    try dst.ensureTotalCapacity(alloc, src.items.len);
    for (src.items) |inst| {
        switch (inst) {
            .Probe => |s| {
                const copy = try alloc.dupe(u8, s);
                try dst.append(alloc, .{ .Probe = copy });
            },
            else => try dst.append(alloc, inst),
        }
    }
    return dst;
}

fn appendInstList(dst: *std.ArrayList(Instruction), src: *const std.ArrayList(Instruction), alloc: std.mem.Allocator) !void {
    for (src.items) |inst| {
        switch (inst) {
            .Probe => |s| {
                const copy = try alloc.dupe(u8, s);
                try dst.append(alloc, .{ .Probe = copy });
            },
            else => try dst.append(alloc, inst),
        }
    }
}

fn combineBinaryScalar(
    mut_a: *std.ArrayList(Instruction),
    mut_b: *std.ArrayList(Instruction),
    op: Instruction,
    alloc: std.mem.Allocator,
) !std.ArrayList(Instruction) {
    var out: std.ArrayList(Instruction) = .empty;
    errdefer freeInstList(&out, alloc);
    try appendInstList(&out, mut_a, alloc);
    try appendInstList(&out, mut_b, alloc);
    try out.append(alloc, op);
    return out;
}

const CompilerError = error{
    OutOfMemory,
    InvalidCharacter,
    Overflow,
    ErrExprContext,
    ErrUndefinedRef,
    SyntaxError,
};

const Parser = struct {
    allocator: std.mem.Allocator,
    text: []const u8,
    pos: usize = 0,
    context: ExprContext,
    var_map: ?*const std.StringHashMap(u32),
    const_map: ?*const std.StringHashMap(f64) = null,
    def_map: ?*const std.StringHashMap([]const u8) = null,

    fn skipWhitespace(self: *Parser) void {
        while (self.pos < self.text.len and std.ascii.isWhitespace(self.text[self.pos])) {
            self.pos += 1;
        }
    }

    fn peekChar(self: *Parser) ?u8 {
        self.skipWhitespace();
        if (self.pos < self.text.len) return self.text[self.pos];
        return null;
    }

    fn matchChar(self: *Parser, ch: u8) bool {
        self.skipWhitespace();
        if (self.pos < self.text.len and self.text[self.pos] == ch) {
            self.pos += 1;
            return true;
        }
        return false;
    }

    fn matchKeyword(self: *Parser, kw: []const u8) bool {
        self.skipWhitespace();
        if (self.pos + kw.len > self.text.len) return false;
        if (!std.mem.eql(u8, self.text[self.pos .. self.pos + kw.len], kw)) return false;
        const after = self.pos + kw.len;
        if (after < self.text.len and (std.ascii.isAlphanumeric(self.text[after]) or self.text[after] == '_' or self.text[after] == '.')) {
            return false;
        }
        self.pos = after;
        return true;
    }

    fn parseExpr(self: *Parser) CompilerError!CompValue {
        return self.parseOr();
    }

    fn parseOr(self: *Parser) CompilerError!CompValue {
        var left = try self.parseAnd();
        errdefer left.deinit(self.allocator);

        while (self.matchKeyword("or")) {
            if (self.context != .predicate) return error.ErrExprContext;
            var right = try self.parseAnd();
            defer right.deinit(self.allocator);
            if (left != .scalar or right != .scalar) return error.SyntaxError;
            const combined = try combineBinaryScalar(&left.scalar, &right.scalar, .Or, self.allocator);
            left.deinit(self.allocator);
            left = .{ .scalar = combined };
        }
        return left;
    }

    fn parseAnd(self: *Parser) CompilerError!CompValue {
        var left = try self.parseCmp();
        errdefer left.deinit(self.allocator);

        while (self.matchKeyword("and")) {
            if (self.context != .predicate) return error.ErrExprContext;
            var right = try self.parseCmp();
            defer right.deinit(self.allocator);
            if (left != .scalar or right != .scalar) return error.SyntaxError;
            const combined = try combineBinaryScalar(&left.scalar, &right.scalar, .And, self.allocator);
            left.deinit(self.allocator);
            left = .{ .scalar = combined };
        }
        return left;
    }

    fn parseCmp(self: *Parser) CompilerError!CompValue {
        var left = try self.parseAdd();
        errdefer left.deinit(self.allocator);

        while (true) {
            self.skipWhitespace();
            var op_opt: ?Instruction = null;
            if (self.pos + 1 < self.text.len and self.text[self.pos] == '<' and self.text[self.pos + 1] == '=') {
                self.pos += 2;
                op_opt = .Le;
            } else if (self.pos + 1 < self.text.len and self.text[self.pos] == '>' and self.text[self.pos + 1] == '=') {
                self.pos += 2;
                op_opt = .Ge;
            } else if (self.pos < self.text.len and self.text[self.pos] == '<') {
                self.pos += 1;
                op_opt = .Lt;
            } else if (self.pos < self.text.len and self.text[self.pos] == '>') {
                self.pos += 1;
                op_opt = .Gt;
            } else if (self.matchKeyword("le")) {
                op_opt = .Le;
            } else if (self.matchKeyword("ge")) {
                op_opt = .Ge;
            } else if (self.matchKeyword("lt")) {
                op_opt = .Lt;
            } else if (self.matchKeyword("gt")) {
                op_opt = .Gt;
            }

            if (op_opt) |op| {
                if (self.context != .predicate) return error.ErrExprContext;
                var right = try self.parseAdd();
                defer right.deinit(self.allocator);
                if (left != .scalar or right != .scalar) return error.SyntaxError;
                const combined = try combineBinaryScalar(&left.scalar, &right.scalar, op, self.allocator);
                left.deinit(self.allocator);
                left = .{ .scalar = combined };
            } else {
                break;
            }
        }
        return left;
    }

    fn parseAdd(self: *Parser) CompilerError!CompValue {
        var left = try self.parseMul();
        errdefer left.deinit(self.allocator);

        while (true) {
            const c = self.peekChar() orelse break;
            if (c == '+' or c == '-') {
                self.pos += 1;
                var right = try self.parseMul();
                defer right.deinit(self.allocator);
                const op: Instruction = if (c == '+') .Add else .Sub;

                if (left == .scalar and right == .scalar) {
                    const combined = try combineBinaryScalar(&left.scalar, &right.scalar, op, self.allocator);
                    left.deinit(self.allocator);
                    left = .{ .scalar = combined };
                } else if (left == .vec2 and right == .vec2) {
                    const c0 = try combineBinaryScalar(&left.vec2[0], &right.vec2[0], op, self.allocator);
                    errdefer {
                        var tmp = c0;
                        freeInstList(&tmp, self.allocator);
                    }
                    const c1 = try combineBinaryScalar(&left.vec2[1], &right.vec2[1], op, self.allocator);
                    left.deinit(self.allocator);
                    left = .{ .vec2 = .{ c0, c1 } };
                } else if (left == .vec3 and right == .vec3) {
                    const c0 = try combineBinaryScalar(&left.vec3[0], &right.vec3[0], op, self.allocator);
                    errdefer {
                        var tmp = c0;
                        freeInstList(&tmp, self.allocator);
                    }
                    const c1 = try combineBinaryScalar(&left.vec3[1], &right.vec3[1], op, self.allocator);
                    errdefer {
                        var tmp = c1;
                        freeInstList(&tmp, self.allocator);
                    }
                    const c2 = try combineBinaryScalar(&left.vec3[2], &right.vec3[2], op, self.allocator);
                    left.deinit(self.allocator);
                    left = .{ .vec3 = .{ c0, c1, c2 } };
                } else {
                    return error.SyntaxError;
                }
            } else {
                break;
            }
        }
        return left;
    }

    fn parseMul(self: *Parser) CompilerError!CompValue {
        var left = try self.parseUnary();
        errdefer left.deinit(self.allocator);

        while (true) {
            const c = self.peekChar() orelse break;
            if (c == '*' or c == '/') {
                self.pos += 1;
                var right = try self.parseUnary();
                defer right.deinit(self.allocator);
                const op: Instruction = if (c == '*') .Mul else .Div;

                if (left == .scalar and right == .scalar) {
                    const combined = try combineBinaryScalar(&left.scalar, &right.scalar, op, self.allocator);
                    left.deinit(self.allocator);
                    left = .{ .scalar = combined };
                } else if (left == .scalar and right == .vec2 and c == '*') {
                    const c0 = try combineBinaryScalar(&left.scalar, &right.vec2[0], .Mul, self.allocator);
                    errdefer {
                        var tmp = c0;
                        freeInstList(&tmp, self.allocator);
                    }
                    const c1 = try combineBinaryScalar(&left.scalar, &right.vec2[1], .Mul, self.allocator);
                    left.deinit(self.allocator);
                    left = .{ .vec2 = .{ c0, c1 } };
                } else if (left == .vec2 and right == .scalar) {
                    const c0 = try combineBinaryScalar(&left.vec2[0], &right.scalar, op, self.allocator);
                    errdefer {
                        var tmp = c0;
                        freeInstList(&tmp, self.allocator);
                    }
                    const c1 = try combineBinaryScalar(&left.vec2[1], &right.scalar, op, self.allocator);
                    left.deinit(self.allocator);
                    left = .{ .vec2 = .{ c0, c1 } };
                } else if (left == .scalar and right == .vec3 and c == '*') {
                    const c0 = try combineBinaryScalar(&left.scalar, &right.vec3[0], .Mul, self.allocator);
                    errdefer {
                        var tmp = c0;
                        freeInstList(&tmp, self.allocator);
                    }
                    const c1 = try combineBinaryScalar(&left.scalar, &right.vec3[1], .Mul, self.allocator);
                    errdefer {
                        var tmp = c1;
                        freeInstList(&tmp, self.allocator);
                    }
                    const c2 = try combineBinaryScalar(&left.scalar, &right.vec3[2], .Mul, self.allocator);
                    left.deinit(self.allocator);
                    left = .{ .vec3 = .{ c0, c1, c2 } };
                } else if (left == .vec3 and right == .scalar) {
                    const c0 = try combineBinaryScalar(&left.vec3[0], &right.scalar, op, self.allocator);
                    errdefer {
                        var tmp = c0;
                        freeInstList(&tmp, self.allocator);
                    }
                    const c1 = try combineBinaryScalar(&left.vec3[1], &right.scalar, op, self.allocator);
                    errdefer {
                        var tmp = c1;
                        freeInstList(&tmp, self.allocator);
                    }
                    const c2 = try combineBinaryScalar(&left.vec3[2], &right.scalar, op, self.allocator);
                    left.deinit(self.allocator);
                    left = .{ .vec3 = .{ c0, c1, c2 } };
                } else {
                    return error.SyntaxError;
                }
            } else {
                break;
            }
        }
        return left;
    }

    fn parseUnary(self: *Parser) CompilerError!CompValue {
        if (self.matchChar('+')) {
            return self.parseUnary();
        }
        if (self.matchChar('-')) {
            var sub = try self.parseUnary();
            errdefer sub.deinit(self.allocator);
            switch (sub) {
                .scalar => |*s| {
                    try s.append(self.allocator, .{ .Const = -1.0 });
                    try s.append(self.allocator, .Mul);
                },
                .vec2 => |*v| {
                    for (0..2) |k| {
                        try v[k].append(self.allocator, .{ .Const = -1.0 });
                        try v[k].append(self.allocator, .Mul);
                    }
                },
                .vec3 => |*v| {
                    for (0..3) |k| {
                        try v[k].append(self.allocator, .{ .Const = -1.0 });
                        try v[k].append(self.allocator, .Mul);
                    }
                },
            }
            return sub;
        }
        return self.parsePow();
    }

    fn parsePow(self: *Parser) CompilerError!CompValue {
        var base = try self.parsePostfix();
        errdefer base.deinit(self.allocator);

        if (self.matchChar('^')) {
            var exp = try self.parseUnary();
            defer exp.deinit(self.allocator);
            if (base != .scalar or exp != .scalar) return error.SyntaxError;
            const combined = try combineBinaryScalar(&base.scalar, &exp.scalar, .Pow, self.allocator);
            base.deinit(self.allocator);
            base = .{ .scalar = combined };
        }
        return base;
    }

    fn parsePostfix(self: *Parser) CompilerError!CompValue {
        var val = try self.parsePrimary();
        errdefer val.deinit(self.allocator);

        // Support postfix component extraction (.u, .v, .x, .y, .z) on any vector value
        while (self.pos < self.text.len and self.text[self.pos] == '.') {
            self.pos += 1;
            const m_start = self.pos;
            while (self.pos < self.text.len and (std.ascii.isAlphanumeric(self.text[self.pos]) or self.text[self.pos] == '_')) {
                self.pos += 1;
            }
            const member = self.text[m_start..self.pos];
            if (val == .vec2) {
                if (std.mem.eql(u8, member, "u") or std.mem.eql(u8, member, "x")) {
                    const keep = try cloneInstList(&val.vec2[0], self.allocator);
                    val.deinit(self.allocator);
                    val = .{ .scalar = keep };
                } else if (std.mem.eql(u8, member, "v") or std.mem.eql(u8, member, "y")) {
                    const keep = try cloneInstList(&val.vec2[1], self.allocator);
                    val.deinit(self.allocator);
                    val = .{ .scalar = keep };
                } else {
                    return error.ErrUndefinedRef;
                }
            } else if (val == .vec3) {
                if (std.mem.eql(u8, member, "x") or std.mem.eql(u8, member, "u")) {
                    const keep = try cloneInstList(&val.vec3[0], self.allocator);
                    val.deinit(self.allocator);
                    val = .{ .scalar = keep };
                } else if (std.mem.eql(u8, member, "y") or std.mem.eql(u8, member, "v")) {
                    const keep = try cloneInstList(&val.vec3[1], self.allocator);
                    val.deinit(self.allocator);
                    val = .{ .scalar = keep };
                } else if (std.mem.eql(u8, member, "z") or std.mem.eql(u8, member, "w")) {
                    const keep = try cloneInstList(&val.vec3[2], self.allocator);
                    val.deinit(self.allocator);
                    val = .{ .scalar = keep };
                } else {
                    return error.ErrUndefinedRef;
                }
            } else {
                return error.ErrUndefinedRef;
            }
        }

        return val;
    }

    fn makeScalarInst(self: *Parser, inst: Instruction) !CompValue {
        var list: std.ArrayList(Instruction) = .empty;
        try list.append(self.allocator, inst);
        return .{ .scalar = list };
    }

    fn resolveVariableOrVector(self: *Parser, name: []const u8) CompilerError!CompValue {
        // 1. Check predicate-only variables in field or residual contexts (§3.3.2)
        if (self.context != .predicate) {
            if (std.mem.eql(u8, name, "nx") or std.mem.eql(u8, name, "ny") or std.mem.eql(u8, name, "nz") or
                std.mem.eql(u8, name, "tx") or std.mem.eql(u8, name, "ty") or std.mem.eql(u8, name, "tz") or
                std.mem.eql(u8, name, "k_min") or std.mem.eql(u8, name, "k_max") or
                std.mem.eql(u8, name, "k_gauss") or std.mem.eql(u8, name, "k_mean") or
                std.mem.eql(u8, name, "area") or std.mem.eql(u8, name, "length") or
                std.mem.eql(u8, name, "from_id"))
            {
                return error.ErrExprContext;
            }
        }

        // 2. Constants (PI/pi, TAU/tau, E/e)
        if (std.mem.eql(u8, name, "PI") or std.mem.eql(u8, name, "pi")) {
            return self.makeScalarInst(.{ .Const = std.math.pi });
        }
        if (std.mem.eql(u8, name, "TAU") or std.mem.eql(u8, name, "tau")) {
            return self.makeScalarInst(.{ .Const = 2.0 * std.math.pi });
        }
        if (std.mem.eql(u8, name, "E") or std.mem.eql(u8, name, "e")) {
            // Only treat `e` as Euler's constant if not shadowed by a local var/const/def
            const shadowed_const = if (self.const_map) |cm| cm.contains(name) else false;
            const shadowed_var = if (self.var_map) |vm| vm.contains(name) else false;
            const shadowed_def = if (self.def_map) |dm| dm.contains(name) else false;
            if (!shadowed_const and !shadowed_var and !shadowed_def) {
                return self.makeScalarInst(.{ .Const = std.math.e });
            }
        }

        // 3. Check local <def> macro expansion first
        if (self.def_map) |dm| {
            if (dm.get(name)) |def_expr| {
                var sub_parser = Parser{
                    .allocator = self.allocator,
                    .text = def_expr,
                    .pos = 0,
                    .context = self.context,
                    .var_map = self.var_map,
                    .const_map = self.const_map,
                    .def_map = self.def_map,
                };
                return sub_parser.parseExpr();
            }
        }

        // 4. Check if var_map or const_map has direct scalar or vector component entries
        {
            var buf_x: [128]u8 = undefined;
            var buf_y: [128]u8 = undefined;
            var buf_z: [128]u8 = undefined;
            if (name.len + 2 < buf_x.len) {
                const kx = std.fmt.bufPrint(&buf_x, "{s}.x", .{name}) catch "";
                const ky = std.fmt.bufPrint(&buf_y, "{s}.y", .{name}) catch "";
                const kz = std.fmt.bufPrint(&buf_z, "{s}.z", .{name}) catch "";

                const vx = if (self.var_map) |vm| vm.get(kx) else null;
                const vy = if (self.var_map) |vm| vm.get(ky) else null;
                const vz = if (self.var_map) |vm| vm.get(kz) else null;
                const cx = if (self.const_map) |cm| cm.get(kx) else null;
                const cy = if (self.const_map) |cm| cm.get(ky) else null;
                const cz = if (self.const_map) |cm| cm.get(kz) else null;

                if ((vx != null or cx != null) and (vy != null or cy != null) and (vz != null or cz != null)) {
                    var c0: std.ArrayList(Instruction) = .empty;
                    errdefer c0.deinit(self.allocator);
                    var c1: std.ArrayList(Instruction) = .empty;
                    errdefer c1.deinit(self.allocator);
                    var c2: std.ArrayList(Instruction) = .empty;
                    errdefer c2.deinit(self.allocator);
                    try c0.append(self.allocator, if (vx) |ix| .{ .Var = ix } else .{ .Const = cx.? });
                    try c1.append(self.allocator, if (vy) |iy| .{ .Var = iy } else .{ .Const = cy.? });
                    try c2.append(self.allocator, if (vz) |iz| .{ .Var = iz } else .{ .Const = cz.? });
                    return .{ .vec3 = .{ c0, c1, c2 } };
                }

                // Check if name is a Vec2 in var_map/const_map (name.u, name.v)
                const ku = std.fmt.bufPrint(&buf_x, "{s}.u", .{name}) catch "";
                const kv = std.fmt.bufPrint(&buf_y, "{s}.v", .{name}) catch "";
                const vu = if (self.var_map) |vm| vm.get(ku) else null;
                const vv = if (self.var_map) |vm| vm.get(kv) else null;
                const cu = if (self.const_map) |cm| cm.get(ku) else null;
                const cv = if (self.const_map) |cm| cm.get(kv) else null;
                if ((vu != null or cu != null) and (vv != null or cv != null)) {
                    var c0: std.ArrayList(Instruction) = .empty;
                    errdefer c0.deinit(self.allocator);
                    var c1: std.ArrayList(Instruction) = .empty;
                    errdefer c1.deinit(self.allocator);
                    try c0.append(self.allocator, if (vu) |iu| .{ .Var = iu } else .{ .Const = cu.? });
                    try c1.append(self.allocator, if (vv) |iv| .{ .Var = iv } else .{ .Const = cv.? });
                    return .{ .vec2 = .{ c0, c1 } };
                }
            }

            if (self.var_map) |vm| {
                if (vm.get(name)) |v_idx| {
                    return self.makeScalarInst(.{ .Var = v_idx });
                }
            }
            if (self.const_map) |cm| {
                if (cm.get(name)) |c_val| {
                    return self.makeScalarInst(.{ .Const = c_val });
                }
            }
        }

        // 4. Built-in coordinate variables by context
        if (self.context == .predicate) {
            if (std.mem.eql(u8, name, "x")) return self.makeScalarInst(.{ .Var = 0 });
            if (std.mem.eql(u8, name, "y")) return self.makeScalarInst(.{ .Var = 1 });
            if (std.mem.eql(u8, name, "z")) return self.makeScalarInst(.{ .Var = 2 });
            if (std.mem.eql(u8, name, "nx")) return self.makeScalarInst(.{ .Var = 3 });
            if (std.mem.eql(u8, name, "ny")) return self.makeScalarInst(.{ .Var = 4 });
            if (std.mem.eql(u8, name, "nz")) return self.makeScalarInst(.{ .Var = 5 });
            if (std.mem.eql(u8, name, "tx")) return self.makeScalarInst(.{ .Var = 6 });
            if (std.mem.eql(u8, name, "ty")) return self.makeScalarInst(.{ .Var = 7 });
            if (std.mem.eql(u8, name, "tz")) return self.makeScalarInst(.{ .Var = 8 });
            if (std.mem.eql(u8, name, "k_min")) return self.makeScalarInst(.{ .Var = 9 });
            if (std.mem.eql(u8, name, "k_max")) return self.makeScalarInst(.{ .Var = 10 });
            if (std.mem.eql(u8, name, "k_gauss")) return self.makeScalarInst(.{ .Var = 11 });
            if (std.mem.eql(u8, name, "k_mean")) return self.makeScalarInst(.{ .Var = 12 });
            if (std.mem.eql(u8, name, "area")) return self.makeScalarInst(.{ .Var = 13 });
            if (std.mem.eql(u8, name, "length")) return self.makeScalarInst(.{ .Var = 14 });
        } else {
            if (std.mem.eql(u8, name, "x") or std.mem.eql(u8, name, "u") or std.mem.eql(u8, name, "t")) return self.makeScalarInst(.{ .Var = 0 });
            if (std.mem.eql(u8, name, "y") or std.mem.eql(u8, name, "v")) return self.makeScalarInst(.{ .Var = 1 });
            if (std.mem.eql(u8, name, "z") or std.mem.eql(u8, name, "w")) return self.makeScalarInst(.{ .Var = 2 });
        }

        // 5. Indexed scalar and vector variables:
        //    - x0, x1, q0, q1 -> Scalar Var(idx)
        //    - v0, v1, v2, v3 -> Vec2(Var(2*idx), Var(2*idx + 1))
        //    - e0, e1, e2, p0, p1, p2 -> Vec3(Var(3*idx), Var(3*idx + 1), Var(3*idx + 2))
        if (name.len > 1 and std.ascii.isDigit(name[1])) {
            if (name[0] == 'x' or name[0] == 'q') {
                if (std.fmt.parseInt(u32, name[1..], 10)) |idx| {
                    return self.makeScalarInst(.{ .Var = idx });
                } else |_| {}
            } else if (name[0] == 'v') {
                if (std.fmt.parseInt(u32, name[1..], 10)) |idx| {
                    var c0: std.ArrayList(Instruction) = .empty;
                    errdefer c0.deinit(self.allocator);
                    var c1: std.ArrayList(Instruction) = .empty;
                    errdefer c1.deinit(self.allocator);
                    try c0.append(self.allocator, .{ .Var = idx * 2 });
                    try c1.append(self.allocator, .{ .Var = idx * 2 + 1 });
                    return .{ .vec2 = .{ c0, c1 } };
                } else |_| {}
            } else if (name[0] == 'e' or name[0] == 'p') {
                if (std.fmt.parseInt(u32, name[1..], 10)) |idx| {
                    var c0: std.ArrayList(Instruction) = .empty;
                    errdefer c0.deinit(self.allocator);
                    var c1: std.ArrayList(Instruction) = .empty;
                    errdefer c1.deinit(self.allocator);
                    var c2: std.ArrayList(Instruction) = .empty;
                    errdefer c2.deinit(self.allocator);
                    try c0.append(self.allocator, .{ .Var = idx * 3 });
                    try c1.append(self.allocator, .{ .Var = idx * 3 + 1 });
                    try c2.append(self.allocator, .{ .Var = idx * 3 + 2 });
                    return .{ .vec3 = .{ c0, c1, c2 } };
                } else |_| {}
            }
        }

        return error.ErrUndefinedRef;
    }

    fn parseStringArg(self: *Parser) CompilerError![]const u8 {
        if (!self.matchChar('(')) return error.SyntaxError;
        self.skipWhitespace();
        var quote: u8 = 0;
        if (self.pos < self.text.len and (self.text[self.pos] == '\'' or self.text[self.pos] == '"')) {
            quote = self.text[self.pos];
            self.pos += 1;
        }
        const start = self.pos;
        while (self.pos < self.text.len) {
            const c = self.text[self.pos];
            if (quote != 0 and c == quote) break;
            if (quote == 0 and (c == ')' or std.ascii.isWhitespace(c))) break;
            self.pos += 1;
        }
        const slice = self.text[start..self.pos];
        if (quote != 0 and self.pos < self.text.len and self.text[self.pos] == quote) {
            self.pos += 1;
        }
        if (!self.matchChar(')')) return error.SyntaxError;
        return slice;
    }

    fn parsePrimary(self: *Parser) CompilerError!CompValue {
        self.skipWhitespace();
        if (self.pos >= self.text.len) return error.SyntaxError;

        const ch = self.text[self.pos];

        // Parenthesized expression
        if (ch == '(') {
            self.pos += 1;
            const inner = try self.parseExpr();
            if (!self.matchChar(')')) {
                var tmp = inner;
                tmp.deinit(self.allocator);
                return error.SyntaxError;
            }
            return inner;
        }

        // Number literal
        if (std.ascii.isDigit(ch) or (ch == '.' and self.pos + 1 < self.text.len and std.ascii.isDigit(self.text[self.pos + 1]))) {
            const start = self.pos;
            while (self.pos < self.text.len) {
                const c = self.text[self.pos];
                if (std.ascii.isDigit(c) or c == '.' or c == 'e' or c == 'E' or
                    ((c == '-' or c == '+') and (self.text[self.pos - 1] == 'e' or self.text[self.pos - 1] == 'E')))
                {
                    self.pos += 1;
                } else {
                    break;
                }
            }
            const num = std.fmt.parseFloat(f64, self.text[start..self.pos]) catch return error.SyntaxError;
            return self.makeScalarInst(.{ .Const = num });
        }

        // Identifier or function call
        if (std.ascii.isAlphabetic(ch) or ch == '_') {
            const start = self.pos;
            while (self.pos < self.text.len and (std.ascii.isAlphanumeric(self.text[self.pos]) or self.text[self.pos] == '_')) {
                self.pos += 1;
            }
            var name = self.text[start..self.pos];

            // Check if this is a prefixed identifier in var_map like `fs.bolt_d`
            if (self.pos < self.text.len and self.text[self.pos] == '.') {
                const dot_pos = self.pos;
                var scan = dot_pos + 1;
                while (scan < self.text.len and (std.ascii.isAlphanumeric(self.text[scan]) or self.text[scan] == '_')) {
                    scan += 1;
                }
                const full_candidate = self.text[start..scan];
                const in_vm = if (self.var_map) |vm| vm.contains(full_candidate) else false;
                const in_cm = if (self.const_map) |cm| cm.contains(full_candidate) else false;
                if (in_vm or in_cm) {
                    self.pos = scan;
                    name = full_candidate;
                }
            }

            // Check if followed by '(' -> Function call
            self.skipWhitespace();
            if (self.pos < self.text.len and self.text[self.pos] == '(') {
                if (std.mem.eql(u8, name, "ref")) {
                    const ref_id = try self.parseStringArg();
                    return self.resolveVariableOrVector(ref_id);
                }

                if (std.mem.eql(u8, name, "probe")) {
                    const probe_id = try self.parseStringArg();
                    const id_copy = try self.allocator.dupe(u8, probe_id);
                    return self.makeScalarInst(.{ .Probe = id_copy });
                }

                if (std.mem.eql(u8, name, "from_id")) {
                    if (self.context != .predicate) return error.ErrExprContext;
                    const target_id = try self.parseStringArg();
                    const target_hash: u64 = if ((std.mem.startsWith(u8, target_id, "0x") or std.mem.startsWith(u8, target_id, "0X")) and target_id.len > 2)
                        (std.fmt.parseInt(u64, target_id[2..], 16) catch h64(target_id))
                    else
                        h64(target_id);
                    return self.makeScalarInst(.{ .FromId = target_hash });
                }

                // Parse argument list
                self.pos += 1; // consume '('
                var args: std.ArrayList(CompValue) = .empty;
                defer {
                    for (args.items) |*a| a.deinit(self.allocator);
                    args.deinit(self.allocator);
                }

                if (!self.matchChar(')')) {
                    while (true) {
                        const arg = try self.parseExpr();
                        try args.append(self.allocator, arg);
                        if (self.matchChar(',')) continue;
                        if (self.matchChar(')')) break;
                        return error.SyntaxError;
                    }
                }

                // Vector constructors & operations (CDML §3.3.1)
                if (std.mem.eql(u8, name, "vec2")) {
                    if (args.items.len != 2 or args.items[0] != .scalar or args.items[1] != .scalar) return error.SyntaxError;
                    const c0 = try cloneInstList(&args.items[0].scalar, self.allocator);
                    errdefer {
                        var tmp = c0;
                        freeInstList(&tmp, self.allocator);
                    }
                    const c1 = try cloneInstList(&args.items[1].scalar, self.allocator);
                    return .{ .vec2 = .{ c0, c1 } };
                }

                if (std.mem.eql(u8, name, "vec3")) {
                    if (args.items.len != 3 or args.items[0] != .scalar or args.items[1] != .scalar or args.items[2] != .scalar) return error.SyntaxError;
                    const c0 = try cloneInstList(&args.items[0].scalar, self.allocator);
                    errdefer {
                        var tmp = c0;
                        freeInstList(&tmp, self.allocator);
                    }
                    const c1 = try cloneInstList(&args.items[1].scalar, self.allocator);
                    errdefer {
                        var tmp = c1;
                        freeInstList(&tmp, self.allocator);
                    }
                    const c2 = try cloneInstList(&args.items[2].scalar, self.allocator);
                    return .{ .vec3 = .{ c0, c1, c2 } };
                }

                if (std.mem.eql(u8, name, "dot")) {
                    if (args.items.len != 2) return error.SyntaxError;
                    const a = &args.items[0];
                    const b = &args.items[1];
                    if (a.* == .vec2 and b.* == .vec2) {
                        // a.u * b.u + a.v * b.v
                        var m0 = try combineBinaryScalar(&a.vec2[0], &b.vec2[0], .Mul, self.allocator);
                        defer freeInstList(&m0, self.allocator);
                        var m1 = try combineBinaryScalar(&a.vec2[1], &b.vec2[1], .Mul, self.allocator);
                        defer freeInstList(&m1, self.allocator);
                        const sum = try combineBinaryScalar(&m0, &m1, .Add, self.allocator);
                        return .{ .scalar = sum };
                    } else if (a.* == .vec3 and b.* == .vec3) {
                        // a.x * b.x + a.y * b.y + a.z * b.z
                        var m0 = try combineBinaryScalar(&a.vec3[0], &b.vec3[0], .Mul, self.allocator);
                        defer freeInstList(&m0, self.allocator);
                        var m1 = try combineBinaryScalar(&a.vec3[1], &b.vec3[1], .Mul, self.allocator);
                        defer freeInstList(&m1, self.allocator);
                        var m2 = try combineBinaryScalar(&a.vec3[2], &b.vec3[2], .Mul, self.allocator);
                        defer freeInstList(&m2, self.allocator);
                        var s01 = try combineBinaryScalar(&m0, &m1, .Add, self.allocator);
                        defer freeInstList(&s01, self.allocator);
                        const sum = try combineBinaryScalar(&s01, &m2, .Add, self.allocator);
                        return .{ .scalar = sum };
                    }
                    return error.SyntaxError;
                }

                if (std.mem.eql(u8, name, "cross")) {
                    if (args.items.len != 2) return error.SyntaxError;
                    const a = &args.items[0];
                    const b = &args.items[1];
                    if (a.* == .vec3 and b.* == .vec3) {
                        // cx = a.y*b.z - a.z*b.y
                        var ay_bz = try combineBinaryScalar(&a.vec3[1], &b.vec3[2], .Mul, self.allocator);
                        defer freeInstList(&ay_bz, self.allocator);
                        var az_by = try combineBinaryScalar(&a.vec3[2], &b.vec3[1], .Mul, self.allocator);
                        defer freeInstList(&az_by, self.allocator);
                        const cx = try combineBinaryScalar(&ay_bz, &az_by, .Sub, self.allocator);
                        errdefer {
                            var tmp = cx;
                            freeInstList(&tmp, self.allocator);
                        }

                        // cy = a.z*b.x - a.x*b.z
                        var az_bx = try combineBinaryScalar(&a.vec3[2], &b.vec3[0], .Mul, self.allocator);
                        defer freeInstList(&az_bx, self.allocator);
                        var ax_bz = try combineBinaryScalar(&a.vec3[0], &b.vec3[2], .Mul, self.allocator);
                        defer freeInstList(&ax_bz, self.allocator);
                        const cy = try combineBinaryScalar(&az_bx, &ax_bz, .Sub, self.allocator);
                        errdefer {
                            var tmp = cy;
                            freeInstList(&tmp, self.allocator);
                        }

                        // cz = a.x*b.y - a.y*b.x
                        var ax_by = try combineBinaryScalar(&a.vec3[0], &b.vec3[1], .Mul, self.allocator);
                        defer freeInstList(&ax_by, self.allocator);
                        var ay_bx = try combineBinaryScalar(&a.vec3[1], &b.vec3[0], .Mul, self.allocator);
                        defer freeInstList(&ay_bx, self.allocator);
                        const cz = try combineBinaryScalar(&ax_by, &ay_bx, .Sub, self.allocator);

                        return .{ .vec3 = .{ cx, cy, cz } };
                    } else if (a.* == .vec2 and b.* == .vec2) {
                        // 2D cross product (signed area): a.u*b.v - a.v*b.u
                        var au_bv = try combineBinaryScalar(&a.vec2[0], &b.vec2[1], .Mul, self.allocator);
                        defer freeInstList(&au_bv, self.allocator);
                        var av_bu = try combineBinaryScalar(&a.vec2[1], &b.vec2[0], .Mul, self.allocator);
                        defer freeInstList(&av_bu, self.allocator);
                        const cz = try combineBinaryScalar(&au_bv, &av_bu, .Sub, self.allocator);
                        return .{ .scalar = cz };
                    }
                    return error.SyntaxError;
                }

                if (std.mem.eql(u8, name, "norm")) {
                    // CDML §3.3.1: norm(a) expands to SQRT(dot(a, a))
                    if (args.items.len != 1) return error.SyntaxError;
                    const a = &args.items[0];
                    if (a.* == .vec2) {
                        var m0 = try combineBinaryScalar(&a.vec2[0], &a.vec2[0], .Mul, self.allocator);
                        defer freeInstList(&m0, self.allocator);
                        var m1 = try combineBinaryScalar(&a.vec2[1], &a.vec2[1], .Mul, self.allocator);
                        defer freeInstList(&m1, self.allocator);
                        var sum = try combineBinaryScalar(&m0, &m1, .Add, self.allocator);
                        errdefer freeInstList(&sum, self.allocator);
                        try sum.append(self.allocator, .Sqrt);
                        return .{ .scalar = sum };
                    } else if (a.* == .vec3) {
                        var m0 = try combineBinaryScalar(&a.vec3[0], &a.vec3[0], .Mul, self.allocator);
                        defer freeInstList(&m0, self.allocator);
                        var m1 = try combineBinaryScalar(&a.vec3[1], &a.vec3[1], .Mul, self.allocator);
                        defer freeInstList(&m1, self.allocator);
                        var m2 = try combineBinaryScalar(&a.vec3[2], &a.vec3[2], .Mul, self.allocator);
                        defer freeInstList(&m2, self.allocator);
                        var s01 = try combineBinaryScalar(&m0, &m1, .Add, self.allocator);
                        defer freeInstList(&s01, self.allocator);
                        var sum = try combineBinaryScalar(&s01, &m2, .Add, self.allocator);
                        errdefer freeInstList(&sum, self.allocator);
                        try sum.append(self.allocator, .Sqrt);
                        return .{ .scalar = sum };
                    } else if (a.* == .scalar) {
                        var out = try cloneInstList(&a.scalar, self.allocator);
                        errdefer freeInstList(&out, self.allocator);
                        try out.append(self.allocator, .Abs);
                        return .{ .scalar = out };
                    }
                    return error.SyntaxError;
                }

                if (std.mem.eql(u8, name, "field_scalar")) {
                    // field_scalar(slot, x, y, z, default) -> pushes 5 args + .FieldSample
                    if (args.items.len != 5) return error.SyntaxError;
                    var out: std.ArrayList(Instruction) = .empty;
                    errdefer freeInstList(&out, self.allocator);
                    for (args.items) |*arg| {
                        if (arg.* != .scalar) return error.SyntaxError;
                        try appendInstList(&out, &arg.scalar, self.allocator);
                    }
                    try out.append(self.allocator, .{ .FieldSample = 0 });
                    return .{ .scalar = out };
                }

                // 1-argument scalar functions
                if (std.mem.eql(u8, name, "sin") or std.mem.eql(u8, name, "cos") or
                    std.mem.eql(u8, name, "tan") or
                    std.mem.eql(u8, name, "exp") or std.mem.eql(u8, name, "log") or
                    std.mem.eql(u8, name, "ln") or std.mem.eql(u8, name, "sqrt") or
                    std.mem.eql(u8, name, "abs"))
                {
                    if (args.items.len != 1 or args.items[0] != .scalar) return error.SyntaxError;
                    var out = try cloneInstList(&args.items[0].scalar, self.allocator);
                    errdefer freeInstList(&out, self.allocator);
                    if (std.mem.eql(u8, name, "sin")) try out.append(self.allocator, .Sin)
                    else if (std.mem.eql(u8, name, "cos")) try out.append(self.allocator, .Cos)
                    else if (std.mem.eql(u8, name, "tan")) try out.append(self.allocator, .Tan)
                    else if (std.mem.eql(u8, name, "exp")) try out.append(self.allocator, .Exp)
                    else if (std.mem.eql(u8, name, "log") or std.mem.eql(u8, name, "ln")) try out.append(self.allocator, .Log)
                    else if (std.mem.eql(u8, name, "sqrt")) try out.append(self.allocator, .Sqrt)
                    else if (std.mem.eql(u8, name, "abs")) try out.append(self.allocator, .Abs);
                    return .{ .scalar = out };
                }

                // Variadic min / max and 2-arg atan2(y, x)
                if (std.mem.eql(u8, name, "min") or std.mem.eql(u8, name, "max")) {
                    if (args.items.len < 2) return error.SyntaxError;
                    for (args.items) |arg| {
                        if (arg != .scalar) return error.SyntaxError;
                    }
                    const op: Instruction = if (std.mem.eql(u8, name, "min")) .Min else .Max;
                    var out = try cloneInstList(&args.items[0].scalar, self.allocator);
                    errdefer freeInstList(&out, self.allocator);
                    for (args.items[1..]) |arg| {
                        var rhs = try cloneInstList(&arg.scalar, self.allocator);
                        errdefer freeInstList(&rhs, self.allocator);
                        try out.appendSlice(self.allocator, rhs.items);
                        rhs.deinit(self.allocator);
                        try out.append(self.allocator, op);
                    }
                    return .{ .scalar = out };
                }

                if (std.mem.eql(u8, name, "atan2")) {
                    if (args.items.len != 2 or args.items[0] != .scalar or args.items[1] != .scalar) return error.SyntaxError;
                    const out = try combineBinaryScalar(&args.items[0].scalar, &args.items[1].scalar, .Atan2, self.allocator);
                    return .{ .scalar = out };
                }

                // clamp(x, lo, hi) -> max(lo, min(hi, x))
                if (std.mem.eql(u8, name, "clamp")) {
                    if (args.items.len != 3 or args.items[0] != .scalar or args.items[1] != .scalar or args.items[2] != .scalar) {
                        return error.SyntaxError;
                    }
                    var out = try cloneInstList(&args.items[0].scalar, self.allocator);
                    errdefer freeInstList(&out, self.allocator);
                    var lo = try cloneInstList(&args.items[1].scalar, self.allocator);
                    errdefer freeInstList(&lo, self.allocator);
                    var hi = try cloneInstList(&args.items[2].scalar, self.allocator);
                    errdefer freeInstList(&hi, self.allocator);
                    try out.appendSlice(self.allocator, hi.items);
                    hi.deinit(self.allocator);
                    try out.append(self.allocator, .Min);
                    try out.appendSlice(self.allocator, lo.items);
                    lo.deinit(self.allocator);
                    try out.append(self.allocator, .Max);
                    return .{ .scalar = out };
                }

                // mix(a, b, t) / lerp(a, b, t) -> a + (b - a) * t
                if (std.mem.eql(u8, name, "mix") or std.mem.eql(u8, name, "lerp")) {
                    if (args.items.len != 3 or args.items[0] != .scalar or args.items[1] != .scalar or args.items[2] != .scalar) {
                        return error.SyntaxError;
                    }
                    var out = try cloneInstList(&args.items[0].scalar, self.allocator);
                    errdefer freeInstList(&out, self.allocator);
                    var b_list = try cloneInstList(&args.items[1].scalar, self.allocator);
                    errdefer freeInstList(&b_list, self.allocator);
                    var a2 = try cloneInstList(&args.items[0].scalar, self.allocator);
                    errdefer freeInstList(&a2, self.allocator);
                    var t_list = try cloneInstList(&args.items[2].scalar, self.allocator);
                    errdefer freeInstList(&t_list, self.allocator);
                    try out.appendSlice(self.allocator, b_list.items);
                    b_list.deinit(self.allocator);
                    try out.appendSlice(self.allocator, a2.items);
                    a2.deinit(self.allocator);
                    try out.append(self.allocator, .Sub);
                    try out.appendSlice(self.allocator, t_list.items);
                    t_list.deinit(self.allocator);
                    try out.append(self.allocator, .Mul);
                    try out.append(self.allocator, .Add);
                    return .{ .scalar = out };
                }

                // smoothstep(e0, e1, x) -> t = clamp((x - e0)/(e1 - e0), 0, 1); t*t*(3 - 2*t)
                if (std.mem.eql(u8, name, "smoothstep")) {
                    if (args.items.len != 3 or args.items[0] != .scalar or args.items[1] != .scalar or args.items[2] != .scalar) {
                        return error.SyntaxError;
                    }
                    // Build t = clamp((x - e0) / (e1 - e0), 0, 1)
                    var t_code: std.ArrayList(Instruction) = .empty;
                    errdefer freeInstList(&t_code, self.allocator);
                    var x_c = try cloneInstList(&args.items[2].scalar, self.allocator);
                    defer x_c.deinit(self.allocator);
                    var e0_c = try cloneInstList(&args.items[0].scalar, self.allocator);
                    defer e0_c.deinit(self.allocator);
                    var e1_c = try cloneInstList(&args.items[1].scalar, self.allocator);
                    defer e1_c.deinit(self.allocator);
                    var e0_c2 = try cloneInstList(&args.items[0].scalar, self.allocator);
                    defer e0_c2.deinit(self.allocator);

                    try t_code.appendSlice(self.allocator, x_c.items);
                    try t_code.appendSlice(self.allocator, e0_c.items);
                    try t_code.append(self.allocator, .Sub);
                    try t_code.appendSlice(self.allocator, e1_c.items);
                    try t_code.appendSlice(self.allocator, e0_c2.items);
                    try t_code.append(self.allocator, .Sub);
                    try t_code.append(self.allocator, .Div);
                    try t_code.append(self.allocator, .{ .Const = 1.0 });
                    try t_code.append(self.allocator, .Min);
                    try t_code.append(self.allocator, .{ .Const = 0.0 });
                    try t_code.append(self.allocator, .Max);

                    // out = t * t * (3 - 2 * t)
                    var out = try cloneInstList(&t_code, self.allocator);
                    errdefer freeInstList(&out, self.allocator);
                    try out.appendSlice(self.allocator, t_code.items);
                    try out.append(self.allocator, .Mul);
                    try out.append(self.allocator, .{ .Const = 3.0 });
                    try out.append(self.allocator, .{ .Const = 2.0 });
                    try out.appendSlice(self.allocator, t_code.items);
                    try out.append(self.allocator, .Mul);
                    try out.append(self.allocator, .Sub);
                    try out.append(self.allocator, .Mul);
                    t_code.deinit(self.allocator);
                    return .{ .scalar = out };
                }

                // abs_smooth(x) [default eps=1e-4] or abs_smooth(x, eps) — preserves sqrt(x^2 + eps^2)
                if (std.mem.eql(u8, name, "abs_smooth")) {
                    if (args.items.len == 1 and args.items[0] == .scalar) {
                        var out = try cloneInstList(&args.items[0].scalar, self.allocator);
                        errdefer freeInstList(&out, self.allocator);
                        try out.append(self.allocator, .{ .Const = 1e-4 });
                        try out.append(self.allocator, .AbsSmooth);
                        return .{ .scalar = out };
                    }
                    if (args.items.len == 2 and args.items[0] == .scalar and args.items[1] == .scalar) {
                        const out = try combineBinaryScalar(&args.items[0].scalar, &args.items[1].scalar, .AbsSmooth, self.allocator);
                        return .{ .scalar = out };
                    }
                    return error.SyntaxError;
                }

                // Variadic atomic R-functions (never expanded into primitive SSA ops -> preserves monotonic Interval culling)
                if (std.mem.eql(u8, name, "r_union") or std.mem.eql(u8, name, "r_intersect")) {
                    if (args.items.len < 2) return error.SyntaxError;
                    for (args.items) |arg| {
                        if (arg != .scalar) return error.SyntaxError;
                    }
                    const op: Instruction = if (std.mem.eql(u8, name, "r_union")) .RUnion else .RIntersect;
                    var out = try cloneInstList(&args.items[0].scalar, self.allocator);
                    errdefer freeInstList(&out, self.allocator);
                    for (args.items[1..]) |arg| {
                        var rhs = try cloneInstList(&arg.scalar, self.allocator);
                        errdefer freeInstList(&rhs, self.allocator);
                        try out.appendSlice(self.allocator, rhs.items);
                        rhs.deinit(self.allocator);
                        try out.append(self.allocator, op);
                    }
                    return .{ .scalar = out };
                }

                // r_subtract(a, b) == r_intersect(a, -b) using atomic .RIntersect
                if (std.mem.eql(u8, name, "r_subtract")) {
                    if (args.items.len != 2 or args.items[0] != .scalar or args.items[1] != .scalar) return error.SyntaxError;
                    var out = try cloneInstList(&args.items[0].scalar, self.allocator);
                    errdefer freeInstList(&out, self.allocator);
                    var rhs = try cloneInstList(&args.items[1].scalar, self.allocator);
                    errdefer freeInstList(&rhs, self.allocator);
                    try out.appendSlice(self.allocator, rhs.items);
                    rhs.deinit(self.allocator);
                    try out.append(self.allocator, .{ .Const = -1.0 });
                    try out.append(self.allocator, .Mul);
                    try out.append(self.allocator, .RIntersect);
                    return .{ .scalar = out };
                }

                // Associative C-infinity Log-Sum-Exp smooth union / intersect: r_smooth_union(a, b, k)
                if (std.mem.eql(u8, name, "r_smooth_union") or std.mem.eql(u8, name, "r_smooth_intersect")) {
                    if (args.items.len != 3 or args.items[0] != .scalar or args.items[1] != .scalar or args.items[2] != .scalar) {
                        return error.SyntaxError;
                    }
                    const op: Instruction = if (std.mem.eql(u8, name, "r_smooth_union")) .RSmoothUnion else .RSmoothIntersect;
                    var out = try cloneInstList(&args.items[0].scalar, self.allocator);
                    errdefer freeInstList(&out, self.allocator);
                    var rhs = try cloneInstList(&args.items[1].scalar, self.allocator);
                    errdefer freeInstList(&rhs, self.allocator);
                    var kv = try cloneInstList(&args.items[2].scalar, self.allocator);
                    errdefer freeInstList(&kv, self.allocator);
                    try out.appendSlice(self.allocator, rhs.items);
                    rhs.deinit(self.allocator);
                    try out.appendSlice(self.allocator, kv.items);
                    kv.deinit(self.allocator);
                    try out.append(self.allocator, op);
                    return .{ .scalar = out };
                }

                // Continuous triangle-wave periodic folding: fold_tri(x, period) -> [0, period/2]
                if (std.mem.eql(u8, name, "fold_tri")) {
                    if (args.items.len != 2 or args.items[0] != .scalar or args.items[1] != .scalar) return error.SyntaxError;
                    const out = try combineBinaryScalar(&args.items[0].scalar, &args.items[1].scalar, .FoldTri, self.allocator);
                    return .{ .scalar = out };
                }

                return error.ErrUndefinedRef;
            }

            return self.resolveVariableOrVector(name);
        }

        return error.SyntaxError;
    }
};

pub fn compileExpression(allocator: std.mem.Allocator, text: []const u8) !Expression {
    return compileExpressionWithContext(allocator, text, .residual, null);
}

pub fn compileExpressionWithContext(
    allocator: std.mem.Allocator,
    text: []const u8,
    context: ExprContext,
    var_map: ?*const std.StringHashMap(u32),
) !Expression {
    return compileExpressionFull(allocator, text, context, var_map, null, null);
}

pub fn compileExpressionFull(
    allocator: std.mem.Allocator,
    text: []const u8,
    context: ExprContext,
    var_map: ?*const std.StringHashMap(u32),
    const_map: ?*const std.StringHashMap(f64),
    def_map: ?*const std.StringHashMap([]const u8),
) !Expression {
    var parser = Parser{
        .allocator = allocator,
        .text = text,
        .pos = 0,
        .context = context,
        .var_map = var_map,
        .const_map = const_map,
        .def_map = def_map,
    };

    var res = try parser.parseExpr();
    errdefer res.deinit(allocator);

    parser.skipWhitespace();
    if (parser.pos < parser.text.len) {
        return error.SyntaxError;
    }

    if (res != .scalar) {
        return error.SyntaxError;
    }

    return Expression{
        .instructions = try res.scalar.toOwnedSlice(allocator),
        .allocator = allocator,
    };
}

pub fn registerCompiledExpression(expr: Expression) u64 {
    const handle: u64 = (@as(u64, 0b11) << 62) | next_expr_id;
    next_expr_id += 1;
    expr_store.put(handle, expr) catch return 0;
    return handle;
}

// ============================================================================
// Expression Global Registry & Exported ABI Functions
// ============================================================================

var next_expr_id: u64 = 1;
pub var expr_store: std.AutoHashMap(u64, Expression) = std.AutoHashMap(u64, Expression).init(memory.persistent_allocator);

pub fn expr_compile(ptr: [*]const u8, len: usize) u64 {
    const text = ptr[0..len];
    const real_expr = compileExpression(memory.persistent_allocator, text) catch |err| blk: {
        if (err == error.ErrExprContext) {
            break :blk compileExpressionWithContext(memory.persistent_allocator, text, .predicate, null) catch return 0;
        }
        return 0;
    };

    // Rule 4: bits [63:62] == 0b11 for Mathematical Expressions
    const handle: u64 = (@as(u64, 0b11) << 62) | next_expr_id;
    next_expr_id += 1;

    expr_store.put(handle, real_expr) catch return 0;
    return handle;
}

pub fn expr_compile_context(ptr: [*]const u8, len: usize, context: ExprContext) u64 {
    const text = ptr[0..len];
    const real_expr = compileExpressionWithContext(memory.persistent_allocator, text, context, null) catch return 0;

    const handle: u64 = (@as(u64, 0b11) << 62) | next_expr_id;
    next_expr_id += 1;

    expr_store.put(handle, real_expr) catch return 0;
    return handle;
}

pub fn getExpressionPtr(expr_h: u64) ?*const Expression {
    return expr_store.getPtr(expr_h);
}

pub fn expr_eval(expr_h: u64, vars_ptr: [*]const f64, var_count: u32, out_grad_ptr: ?[*]f64) f64 {
    const expr = expr_store.get(expr_h) orelse return 0.0;
    const vars = vars_ptr[0..var_count];
    const out_grad = if (out_grad_ptr) |gp| gp[0..var_count] else null;
    return expr.evalGrad(vars, out_grad);
}

pub fn expr_eval_interval(expr_h: u64, intervals: []const Interval) Interval {
    const expr = expr_store.get(expr_h) orelse return Interval.point(0.0);
    return expr.evalInterval(intervals);
}

pub fn expr_free(expr_h: u64) void {
    if (expr_store.fetchRemove(expr_h)) |kv| {
        var expr = kv.value;
        expr.deinit();
    }
}

test "Autodiff R-functions, vector scalarisation, norm(0) NaN check, and trilinear FieldSample" {
    const alloc = std.testing.allocator;

    // 1. R-Union and R-Intersect
    var expr_ru = try compileExpression(alloc, "r_union(x0, x1)");
    defer expr_ru.deinit();
    const val_ru = expr_ru.evalScalar(&[_]f64{ 3.0, 4.0 });
    try std.testing.expectApproxEqAbs(@as(f64, 2.0), val_ru, 1e-10);

    var expr_ri = try compileExpression(alloc, "r_intersect(x0, x1)");
    defer expr_ri.deinit();
    const val_ri = expr_ri.evalScalar(&[_]f64{ 3.0, 4.0 });
    try std.testing.expectApproxEqAbs(@as(f64, 12.0), val_ri, 1e-10);

    // 2. Context enforcement: predicate variables forbidden in field/residual context
    try std.testing.expectError(error.ErrExprContext, compileExpressionWithContext(alloc, "x + nx", .field, null));
    try std.testing.expectError(error.ErrExprContext, compileExpressionWithContext(alloc, "x + area", .residual, null));

    // 3. Compile-time vector scalarisation: vec2, vec3, dot, cross, norm, member access
    // v0 = (x0, x1), v1 = (x2, x3)
    var expr_norm = try compileExpression(alloc, "norm(v1 - v0) - 5.0");
    defer expr_norm.deinit();
    var grad_norm: [4]f64 = undefined;
    const val_norm = try expr_norm.evalGradChecked(&[_]f64{ 1.0, 2.0, 4.0, 6.0 }, &grad_norm);
    // |(4-1, 6-2)| - 5 = |(3, 4)| - 5 = 0.0
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), val_norm, 1e-12);
    // d/dv0.u = -3/5 = -0.6, d/dv0.v = -4/5 = -0.8, d/dv1.u = 0.6, d/dv1.v = 0.8
    try std.testing.expectApproxEqAbs(@as(f64, -0.6), grad_norm[0], 1e-12);
    try std.testing.expectApproxEqAbs(@as(f64, -0.8), grad_norm[1], 1e-12);
    try std.testing.expectApproxEqAbs(@as(f64, 0.6), grad_norm[2], 1e-12);
    try std.testing.expectApproxEqAbs(@as(f64, 0.8), grad_norm[3], 1e-12);

    // 4. norm(0) zero-length gradient singularity check -> ErrExprNanInf (§3.3.1)
    try std.testing.expectError(error.ErrExprNanInf, expr_norm.evalGradChecked(&[_]f64{ 2.0, 3.0, 2.0, 3.0 }, &grad_norm));

    // 5. 3D cross product and dot product scalarisation: dot(cross(e0, e1), vec3(0, 0, 1))
    var expr_cross = try compileExpression(alloc, "dot(cross(e0, e1), vec3(0, 0, 1))");
    defer expr_cross.deinit();
    // e0 = (1, 0, 0), e1 = (0, 1, 0) -> cross = (0, 0, 1) -> dot with (0,0,1) = 1.0
    const val_cross = expr_cross.evalScalar(&[_]f64{ 1.0, 0.0, 0.0, 0.0, 1.0, 0.0 });
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), val_cross, 1e-12);

    // 6. FieldSample: unallocated returns default with 0.0 derivative; allocated performs trilinear interpolation
    memory_map.initControlBlock();
    const field_bytes = memory_map.getMemorySlice(memory_map.FIELD_BUFFER_OFFSET, 64 * 64 * 24 * 4);
    @memset(field_bytes, 0);

    var expr_fs = try compileExpressionWithContext(alloc, "field_scalar(0, x, y, z, 42.5)", .field, null);
    defer expr_fs.deinit();
    var grad_fs: [3]f64 = undefined;
    const val_unalloc = expr_fs.evalGrad(&[_]f64{ 0.0, 0.0, 8.0 }, &grad_fs);
    try std.testing.expectApproxEqAbs(@as(f64, 42.5), val_unalloc, 1e-12);
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), grad_fs[0], 1e-12);

    // Populate linear field f(x,y,z) = 100 + 2*x in slot 0 over [-45..45, -45..45, 0..16]
    configureFieldSlot(0, 64, 64, 24, -45.0, -45.0, 0.0, 45.0, 45.0, 16.0);
    for (0..24) |iz| {
        for (0..64) |iy| {
            for (0..64) |ix| {
                const wx = -45.0 + (@as(f64, @floatFromInt(ix)) / 63.0) * 90.0;
                const fv: f32 = @floatCast(100.0 + 2.0 * wx);
                const off = (iz * 64 * 64 + iy * 64 + ix) * 4;
                std.mem.writeInt(u32, field_bytes[off..][0..4], @bitCast(fv), .little);
            }
        }
    }
    const val_alloc = expr_fs.evalGrad(&[_]f64{ 10.0, 0.0, 8.0 }, &grad_fs);
    try std.testing.expectApproxEqAbs(@as(f64, 120.0), val_alloc, 1e-3);
    try std.testing.expectApproxEqAbs(@as(f64, 2.0), grad_fs[0], 1e-3);
    @memset(field_bytes, 0);
}

test "Dual3 single-pass evalGrad3 matches reference evalDual across implicit ops" {
    const alloc = std.testing.allocator;
    const exprs = [_][]const u8{
        "sin(0.5*x)*cos(0.5*y) + sin(0.5*y)*cos(0.5*z) + sin(0.5*z)*cos(0.5*x)",
        "r_intersect(r_union(sqrt((x-1.2)^2 + (y+0.5)^2 + 1e-4) - 2.5, abs_smooth(z - 1.0, 1e-3) - 0.8), exp(-0.1*(x^2 + y^2)) - 0.5 + (x + 1.0) / (y^2 + 2.0))",
    };
    const pts = [_][3]f64{
        .{ 1.7, -0.8, 2.3 },
        .{ -0.4, 2.1, 0.9 },
    };

    for (exprs) |src| {
        var expr = try compileExpressionWithContext(alloc, src, .field, null);
        defer expr.deinit();

        for (pts) |pt| {
            var g3: [3]f64 = undefined;
            const v3 = expr.evalGrad3(pt[0], pt[1], pt[2], &g3);
            const v_ref = expr.evalScalar(&pt);
            try std.testing.expectApproxEqAbs(v_ref, v3, 1e-12);

            for (0..3) |axis| {
                const dv = [3]Dual{
                    Dual.variable(pt[0], axis == 0),
                    Dual.variable(pt[1], axis == 1),
                    Dual.variable(pt[2], axis == 2),
                };
                const d_ref = expr.evalDual(&dv);
                try std.testing.expectApproxEqAbs(d_ref.val, v3, 1e-12);
                try std.testing.expectApproxEqAbs(d_ref.der, g3[axis], 1e-12);
            }
        }
    }

    // Also verify field_scalar in evalGrad3
    memory_map.initControlBlock();
    const field_bytes = memory_map.getMemorySlice(memory_map.FIELD_BUFFER_OFFSET, 64 * 64 * 24 * 4);
    configureFieldSlot(0, 64, 64, 24, -45.0, -45.0, 0.0, 45.0, 45.0, 16.0);
    for (0..24) |iz| {
        for (0..64) |iy| {
            for (0..64) |ix| {
                const wx = -45.0 + (@as(f64, @floatFromInt(ix)) / 63.0) * 90.0;
                const wy = -45.0 + (@as(f64, @floatFromInt(iy)) / 63.0) * 90.0;
                const fv: f32 = @floatCast(10.0 + 2.0 * wx - 3.0 * wy);
                const off = (iz * 64 * 64 + iy * 64 + ix) * 4;
                std.mem.writeInt(u32, field_bytes[off..][0..4], @bitCast(fv), .little);
            }
        }
    }
    defer @memset(field_bytes, 0);

    var expr_fs = try compileExpressionWithContext(alloc, "field_scalar(0, x, y, z, 0.0)", .field, null);
    defer expr_fs.deinit();
    var g_fs: [3]f64 = undefined;
    const v_fs = expr_fs.evalGrad3(5.0, -4.0, 8.0, &g_fs);
    try std.testing.expectApproxEqAbs(@as(f64, 10.0 + 10.0 + 12.0), v_fs, 1e-3);
    try std.testing.expectApproxEqAbs(@as(f64, 2.0), g_fs[0], 1e-3);
    try std.testing.expectApproxEqAbs(@as(f64, -3.0), g_fs[1], 1e-3);
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), g_fs[2], 1e-3);
}

test "CDML Hazards 1-5: XML-safe predicates, atomic variadic R-ops, associative LSE smooth union, fold_tri, abs_smooth accuracy" {
    const alloc = std.testing.allocator;

    // Hazard 1: XML-safe alphabetic comparison operators (lt, le, gt, ge)
    var p_lt = try compileExpressionWithContext(alloc, "x lt 5 and y ge 2 and z le 10 and x gt 0", .predicate, null);
    defer p_lt.deinit();
    try std.testing.expectEqual(@as(f64, 1.0), p_lt.evalScalar(&[_]f64{ 3.0, 2.0, 10.0 }));
    try std.testing.expectEqual(@as(f64, 0.0), p_lt.evalScalar(&[_]f64{ 5.0, 2.0, 10.0 }));
    try std.testing.expectEqual(@as(f64, 0.0), p_lt.evalScalar(&[_]f64{ 3.0, 1.9, 10.0 }));

    // Hazard 2: Variadic r_union / r_intersect / r_subtract preserve monotonic exterior culling & non-NaN crease gradients
    var ru3 = try compileExpressionWithContext(alloc, "r_union(x, y, z)", .field, null);
    defer ru3.deinit();
    const ext_iv = ru3.evalInterval(&[_]Interval{ Interval.init(1.0, 2.0), Interval.init(1.0, 2.0), Interval.init(1.0, 2.0) });
    try std.testing.expect(ext_iv.min > 0.0); // Exterior cell strictly > 0 -> pruned cleanly

    var g_crease: [3]f64 = undefined;
    const v_crease = ru3.evalGrad3(0.0, 0.0, 0.0, &g_crease);
    try std.testing.expect(!std.math.isNan(v_crease));
    try std.testing.expect(!std.math.isNan(g_crease[0]) and !std.math.isNan(g_crease[1]) and !std.math.isNan(g_crease[2]));

    var rsub = try compileExpressionWithContext(alloc, "r_subtract(x - 10, x - 4)", .field, null);
    defer rsub.deinit();
    try std.testing.expect(rsub.evalScalar(&[_]f64{6.0}) < 0.0); // Inside A (x<10) and outside B (x>4)
    try std.testing.expect(rsub.evalScalar(&[_]f64{2.0}) > 0.0); // Inside B -> subtracted out

    // Hazard 3: Log-Sum-Exp r_smooth_union is strictly 3-way associative, C-infinity, and monotonic in Interval
    var lse_l = try compileExpressionWithContext(alloc, "r_smooth_union(r_smooth_union(x, y, 0.5), z, 0.5)", .field, null);
    defer lse_l.deinit();
    var lse_r = try compileExpressionWithContext(alloc, "r_smooth_union(x, r_smooth_union(y, z, 0.5), 0.5)", .field, null);
    defer lse_r.deinit();
    var gl: [3]f64 = undefined;
    var gr: [3]f64 = undefined;
    const vl = lse_l.evalGrad3(0.7, -0.3, 0.2, &gl);
    const vr = lse_r.evalGrad3(0.7, -0.3, 0.2, &gr);
    try std.testing.expectApproxEqAbs(vl, vr, 1e-12);
    for (0..3) |axis| {
        try std.testing.expectApproxEqAbs(gl[axis], gr[axis], 1e-12);
    }
    const lse_iv = lse_l.evalInterval(&[_]Interval{ Interval.init(2.0, 3.0), Interval.init(2.0, 3.0), Interval.init(2.0, 3.0) });
    try std.testing.expect(lse_iv.min > 0.0);

    // Hazard 4: Continuous fold_tri(x, period) has zero jump discontinuities, unit slope, and tight intervals
    var ft = try compileExpressionWithContext(alloc, "fold_tri(x, 6.0) - 1.0", .field, null);
    defer ft.deinit();
    try std.testing.expectApproxEqAbs(@as(f64, -1.0), ft.evalScalar(&[_]f64{0.0}), 1e-12);
    try std.testing.expectApproxEqAbs(@as(f64, 2.0), ft.evalScalar(&[_]f64{3.0}), 1e-12);
    try std.testing.expectApproxEqAbs(@as(f64, -1.0), ft.evalScalar(&[_]f64{6.0}), 1e-12);
    // Check continuity across seam x = 3.0 +/- 1e-9
    try std.testing.expectApproxEqAbs(ft.evalScalar(&[_]f64{2.999999999}), ft.evalScalar(&[_]f64{3.000000001}), 1e-7);
    var g_ft: [3]f64 = undefined;
    _ = ft.evalGrad3(1.25, 0.0, 0.0, &g_ft);
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), @abs(g_ft[0]), 1e-12);
    const ft_iv = ft.evalInterval(&[_]Interval{ Interval.init(1.5, 2.5), Interval.init(0.0, 0.0), Interval.init(0.0, 0.0) });
    try std.testing.expectApproxEqAbs(@as(f64, 0.5), ft_iv.min, 1e-12);
    try std.testing.expectApproxEqAbs(@as(f64, 1.5), ft_iv.max, 1e-12);

    // Hazard 5: abs_smooth(x) preserves sqrt(x^2 + eps^2) sub-nanometer accuracy on 20 mm feature
    var as1 = try compileExpressionWithContext(alloc, "abs_smooth(x) - 10.0", .field, null);
    defer as1.deinit();
    const root_x = @sqrt(10.0 * 10.0 - 1e-4 * 1e-4);
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), as1.evalScalar(&[_]f64{root_x}), 1e-12);
    const width_err = 2.0 * root_x - 20.0;
    try std.testing.expect(@abs(width_err) < 2e-9);
}

test "Expression extractThinShellCandidates decomposes TPMS + box intersection cleanly" {
    const alloc = std.testing.allocator;
    const expr_str =
        "r_intersect(abs_smooth(sin(x)*cos(y) + sin(y)*cos(z), 1e-4) - 0.17, " ++
        "r_intersect(abs_smooth(x, 1e-3) - 15.7, r_intersect(abs_smooth(y, 1e-3) - 15.7, -z)))";
    var expr = try compileExpressionWithContext(alloc, expr_str, .field, null);
    defer expr.deinit();

    const cands = try expr.extractThinShellCandidates(alloc);
    defer {
        for (cands) |*c| c.deinit();
        alloc.free(cands);
    }

    // Should find 3 thin-shell candidates: d_lat, box_x, box_y (not -z)
    try std.testing.expectEqual(@as(usize, 3), cands.len);
    const pt = [_]f64{ 1.0, 0.5, 0.25 };
    const expected_g0 = @sin(1.0) * @cos(0.5) + @sin(0.5) * @cos(0.25);
    try std.testing.expectApproxEqAbs(expected_g0, cands[0].g_expr.evalScalar(&pt), 1e-12);
    try std.testing.expectApproxEqAbs(@as(f64, 0.17), cands[0].h_expr.evalScalar(&pt), 1e-12);
    try std.testing.expectApproxEqAbs(@as(f64, 1e-4), cands[0].eps_expr.?.evalScalar(&pt), 1e-12);
    try std.testing.expect(cands[0].clip_expr != null);
    // Point (1, 0.5, 0.25) is inside x in [-15.7, 15.7], y in [-15.7, 15.7], z >= 0 -> clip <= 0
    try std.testing.expect(cands[0].clip_expr.?.evalScalar(&pt) < 0.0);
    // Point (-20, 0.5, 0.25) is outside box -> clip > 0
    try std.testing.expect(cands[0].clip_expr.?.evalScalar(&[_]f64{ -20.0, 0.5, 0.25 }) > 0.0);
}

test "Bidirectional Solver Field ABI v1 (OCFD header + f64 payload) trilinear sampling and gradients" {
    memory_map.initControlBlock();
    const gx: u32 = 3;
    const gy: u32 = 3;
    const gz: u32 = 3;
    const payload_off: u32 = 64;
    const total_bytes = payload_off + (@as(usize, gx) * gy * gz * 8);
    const slot_mem = memory_map.getMemorySlice(memory_map.FIELD_BUFFER_OFFSET, total_bytes);
    defer @memset(slot_mem, 0);

    // Linear analytic scalar field f(x, y, z) = 2*x + 5*y + 10*z on [0, 10] x [0, 20] x [0, 4]
    std.mem.writeInt(u32, slot_mem[0x00..0x04], memory_map.MAGIC_OCFD, .little);
    std.mem.writeInt(u16, slot_mem[0x04..0x06], memory_map.FIELD_ABI_VERSION_1, .little);
    std.mem.writeInt(u16, slot_mem[0x06..0x08], memory_map.FIELD_DTYPE_F64, .little);
    std.mem.writeInt(u32, slot_mem[0x08..0x0C], gx, .little);
    std.mem.writeInt(u32, slot_mem[0x0C..0x10], gy, .little);
    std.mem.writeInt(u32, slot_mem[0x10..0x14], gz, .little);
    std.mem.writeInt(u32, slot_mem[0x14..0x18], payload_off, .little);
    std.mem.writeInt(u32, slot_mem[0x18..0x1C], memory_map.FIELD_FLAG_HAS_BBOX | memory_map.FIELD_FLAG_READY, .little);
    std.mem.writeInt(u32, slot_mem[0x1C..0x20], 1, .little);
    std.mem.writeInt(u32, slot_mem[0x20..0x24], @bitCast(@as(f32, 0.0)), .little);
    std.mem.writeInt(u32, slot_mem[0x24..0x28], @bitCast(@as(f32, 0.0)), .little);
    std.mem.writeInt(u32, slot_mem[0x28..0x2C], @bitCast(@as(f32, 0.0)), .little);
    std.mem.writeInt(u32, slot_mem[0x2C..0x30], @bitCast(@as(f32, 10.0)), .little);
    std.mem.writeInt(u32, slot_mem[0x30..0x34], @bitCast(@as(f32, 20.0)), .little);
    std.mem.writeInt(u32, slot_mem[0x34..0x38], @bitCast(@as(f32, 4.0)), .little);
    std.mem.writeInt(u32, slot_mem[0x38..0x3C], 2, .little);

    for (0..gz) |iz| {
        const z = (@as(f64, @floatFromInt(iz)) / 2.0) * 4.0;
        for (0..gy) |iy| {
            const y = (@as(f64, @floatFromInt(iy)) / 2.0) * 20.0;
            for (0..gx) |ix| {
                const x = (@as(f64, @floatFromInt(ix)) / 2.0) * 10.0;
                const val: f64 = 2.0 * x + 5.0 * y + 10.0 * z;
                const elem = iz * gy * gx + iy * gx + ix;
                std.mem.writeInt(u64, slot_mem[payload_off + elem * 8 ..][0..8], @bitCast(val), .little);
            }
        }
    }

    const res3 = sampleFieldTrilinearDual3(
        0,
        .{ .val = 3.5, .dx = 1.0, .dy = 0.0, .dz = 0.0 },
        .{ .val = 12.0, .dx = 0.0, .dy = 1.0, .dz = 0.0 },
        .{ .val = 2.5, .dx = 0.0, .dy = 0.0, .dz = 1.0 },
        Dual3.constant(0.0),
    );
    try std.testing.expectApproxEqAbs(@as(f64, 2.0 * 3.5 + 5.0 * 12.0 + 10.0 * 2.5), res3.val, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 2.0), res3.dx, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 5.0), res3.dy, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 10.0), res3.dz, 1e-9);
}

test "K1-K5 autodiff submodules" {
    _ = dag;
    _ = rewrite;
    _ = reg_tape;
    _ = field_mipmap;
    _ = slice_eval;
}
