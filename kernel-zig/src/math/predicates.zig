const std = @import("std");

// Pure-Zig IEEE-754 f64 adaptive exact geometric predicates (Shewchuk),
// Simulation of Simplicity (Edelsbrunner-Mucke), and Exact Indirect Predicates
// (Explicit, LPI, TPI) with fast interval filters and exact expansion fallback.

const SPLITTER: f64 = 134217729.0; // 2^27 + 1 (Veltkamp constant for f64)
const EPS: f64 = 1.1102230246251565e-16; // 2^-53
const RESULTERRBOUND: f64 = (3.0 + 8.0 * EPS) * EPS;
const CCWERRBOUNDA: f64 = (3.0 + 16.0 * EPS) * EPS;
const CCWERRBOUNDB: f64 = (2.0 + 12.0 * EPS) * EPS;
const CCWERRBOUNDC: f64 = (9.0 + 64.0 * EPS) * EPS * EPS;
const O3DERRBOUNDA: f64 = (7.0 + 56.0 * EPS) * EPS;
const O3DERRBOUNDB: f64 = (3.0 + 28.0 * EPS) * EPS;
const O3DERRBOUNDC: f64 = (26.0 + 288.0 * EPS) * EPS * EPS;

pub const MAX_EXP_LEN: usize = 256;

pub const Expansion = struct {
    data: [MAX_EXP_LEN]f64 = undefined,
    len: usize = 0,

    pub inline fn setScalar(self: *Expansion, v: f64) void {
        if (v != 0.0) {
            self.data[0] = v;
            self.len = 1;
        } else {
            self.len = 0;
        }
    }

    pub inline fn setTwoDiff(self: *Expansion, a: f64, b: f64) void {
        const d = twoDiff(a, b);
        self.len = 0;
        if (d.lo != 0.0) {
            self.data[self.len] = d.lo;
            self.len += 1;
        }
        if (d.hi != 0.0 or self.len == 0) {
            self.data[self.len] = d.hi;
            self.len += 1;
        }
        if (self.len == 1 and self.data[0] == 0.0) self.len = 0;
    }

    pub inline fn copyFrom(self: *Expansion, other: *const Expansion) void {
        if (other.len > 0) {
            @memcpy(self.data[0..other.len], other.data[0..other.len]);
        }
        self.len = other.len;
    }

    pub inline fn negateInPlace(self: *Expansion) void {
        for (self.data[0..self.len]) |*v| v.* = -v.*;
    }

    pub inline fn fromScalar(v: f64) Expansion {
        var e: Expansion = undefined;
        e.setScalar(v);
        return e;
    }

    pub inline fn fromTwoDiff(a: f64, b: f64) Expansion {
        var e: Expansion = undefined;
        e.setTwoDiff(a, b);
        return e;
    }

    pub inline fn slice(self: *const Expansion) []const f64 {
        return self.data[0..self.len];
    }

    pub fn sign(self: *const Expansion) i8 {
        if (self.len == 0) return 0;
        var i = self.len;
        while (i > 0) {
            i -= 1;
            const v = self.data[i];
            if (v > 0.0) return 1;
            if (v < 0.0) return -1;
        }
        return 0;
    }

    pub fn estimate(self: *const Expansion) f64 {
        var q: f64 = 0.0;
        for (self.data[0..self.len]) |v| q += v;
        return q;
    }
};

pub const SplitPair = struct { hi: f64, lo: f64 };

pub inline fn fastTwoSum(a: f64, b: f64) SplitPair {
    const x = a + b;
    const b_virt = x - a;
    const y = b - b_virt;
    return .{ .hi = x, .lo = y };
}

pub inline fn twoSum(a: f64, b: f64) SplitPair {
    const x = a + b;
    const b_virt = x - a;
    const a_virt = x - b_virt;
    const b_round = b - b_virt;
    const a_round = a - a_virt;
    return .{ .hi = x, .lo = a_round + b_round };
}

pub inline fn twoDiff(a: f64, b: f64) struct { hi: f64, lo: f64 } {
    const x = a - b;
    const b_virt = a - x;
    const a_virt = x + b_virt;
    const b_round = b_virt - b;
    const a_round = a - a_virt;
    return .{ .hi = x, .lo = a_round + b_round };
}

pub inline fn splitF64(a: f64) struct { hi: f64, lo: f64 } {
    const c = SPLITTER * a;
    const a_big = c - a;
    const a_hi = c - a_big;
    const a_lo = a - a_hi;
    return .{ .hi = a_hi, .lo = a_lo };
}

pub inline fn twoProd(a: f64, b: f64) struct { hi: f64, lo: f64 } {
    const x = a * b;
    const sa = splitF64(a);
    const sb = splitF64(b);
    const err1 = x - (sa.hi * sb.hi);
    const err2 = err1 - (sa.lo * sb.hi);
    const err3 = err2 - (sa.hi * sb.lo);
    const y = (sa.lo * sb.lo) - err3;
    return .{ .hi = x, .lo = y };
}

pub inline fn twoOneSum(a1: f64, a0: f64, b: f64) struct { x2: f64, x1: f64, x0: f64 } {
    const s0 = twoSum(a0, b);
    const s1 = twoSum(a1, s0.hi);
    return .{ .x2 = s1.hi, .x1 = s1.lo, .x0 = s0.lo };
}

pub inline fn twoOneDiff(a1: f64, a0: f64, b: f64) struct { x2: f64, x1: f64, x0: f64 } {
    const s0 = twoDiff(a0, b);
    const s1 = twoSum(a1, s0.hi);
    return .{ .x2 = s1.hi, .x1 = s1.lo, .x0 = s0.lo };
}

pub inline fn twoTwoSum(a1: f64, a0: f64, b1: f64, b0: f64) struct { x3: f64, x2: f64, x1: f64, x0: f64 } {
    const s0 = twoOneSum(a1, a0, b0);
    const s1 = twoOneSum(s0.x2, s0.x1, b1);
    return .{ .x3 = s1.x2, .x2 = s1.x1, .x1 = s1.x0, .x0 = s0.x0 };
}

pub inline fn twoTwoDiff(a1: f64, a0: f64, b1: f64, b0: f64) struct { x3: f64, x2: f64, x1: f64, x0: f64 } {
    const s0 = twoOneDiff(a1, a0, b0);
    const s1 = twoOneDiff(s0.x2, s0.x1, b1);
    return .{ .x3 = s1.x2, .x2 = s1.x1, .x1 = s1.x0, .x0 = s0.x0 };
}

pub fn fastExpansionSumZeroElim(e: []const f64, f: []const f64, h: []f64) usize {
    if (e.len == 0) {
        @memcpy(h[0..f.len], f);
        return f.len;
    }
    if (f.len == 0) {
        @memcpy(h[0..e.len], e);
        return e.len;
    }

    var eindex: usize = 0;
    var findex: usize = 0;
    var enow = e[0];
    var fnow = f[0];
    var q: f64 = undefined;

    if ((fnow > enow) == (fnow > -enow)) {
        q = enow;
        eindex += 1;
        if (eindex < e.len) enow = e[eindex];
    } else {
        q = fnow;
        findex += 1;
        if (findex < f.len) fnow = f[findex];
    }

    var hindex: usize = 0;
    if (eindex < e.len and findex < f.len) {
        var s = if ((fnow > enow) == (fnow > -enow)) blk: {
            const r = fastTwoSum(enow, q);
            eindex += 1;
            if (eindex < e.len) enow = e[eindex];
            break :blk r;
        } else blk: {
            const r = fastTwoSum(fnow, q);
            findex += 1;
            if (findex < f.len) fnow = f[findex];
            break :blk r;
        };
        q = s.hi;
        if (s.lo != 0.0 and hindex < h.len) {
            h[hindex] = s.lo;
            hindex += 1;
        }
        while (eindex < e.len and findex < f.len) {
            s = if ((fnow > enow) == (fnow > -enow)) blk: {
                const r = twoSum(q, enow);
                eindex += 1;
                if (eindex < e.len) enow = e[eindex];
                break :blk r;
            } else blk: {
                const r = twoSum(q, fnow);
                findex += 1;
                if (findex < f.len) fnow = f[findex];
                break :blk r;
            };
            q = s.hi;
            if (s.lo != 0.0 and hindex < h.len) {
                h[hindex] = s.lo;
                hindex += 1;
            }
        }
    }
    while (eindex < e.len) {
        const s = twoSum(q, enow);
        q = s.hi;
        eindex += 1;
        if (eindex < e.len) enow = e[eindex];
        if (s.lo != 0.0 and hindex < h.len) {
            h[hindex] = s.lo;
            hindex += 1;
        }
    }
    while (findex < f.len) {
        const s = twoSum(q, fnow);
        q = s.hi;
        findex += 1;
        if (findex < f.len) fnow = f[findex];
        if (s.lo != 0.0 and hindex < h.len) {
            h[hindex] = s.lo;
            hindex += 1;
        }
    }
    if ((q != 0.0 or hindex == 0) and hindex < h.len) {
        h[hindex] = q;
        hindex += 1;
    }
    return hindex;
}

pub fn scaleExpansionZeroElim(e: []const f64, b: f64, h: []f64) usize {
    if (e.len == 0 or b == 0.0) return 0;
    const sb = splitF64(b);
    var hindex: usize = 0;

    var prod = twoProdSplit(e[0], b, sb.hi, sb.lo);
    var q = prod.hi;
    if (prod.lo != 0.0 and hindex < h.len) {
        h[hindex] = prod.lo;
        hindex += 1;
    }
    for (e[1..]) |enow| {
        prod = twoProdSplit(enow, b, sb.hi, sb.lo);
        const s1 = twoSum(q, prod.lo);
        if (s1.lo != 0.0 and hindex < h.len) {
            h[hindex] = s1.lo;
            hindex += 1;
        }
        const s2 = fastTwoSum(prod.hi, s1.hi);
        q = s2.hi;
        if (s2.lo != 0.0 and hindex < h.len) {
            h[hindex] = s2.lo;
            hindex += 1;
        }
    }
    if ((q != 0.0 or hindex == 0) and hindex < h.len) {
        h[hindex] = q;
        hindex += 1;
    }
    return hindex;
}

inline fn twoProdSplit(a: f64, b: f64, bhi: f64, blo: f64) struct { hi: f64, lo: f64 } {
    const x = a * b;
    const sa = splitF64(a);
    const err1 = x - (sa.hi * bhi);
    const err2 = err1 - (sa.lo * bhi);
    const err3 = err2 - (sa.hi * blo);
    const y = (sa.lo * blo) - err3;
    return .{ .hi = x, .lo = y };
}

pub fn compressExpansion(e: []f64) usize {
    if (e.len <= 1) return e.len;
    var q = e[e.len - 1];
    var bottom: usize = e.len - 1;
    var i: usize = e.len - 1;
    while (i > 0) {
        i -= 1;
        const s = fastTwoSum(q, e[i]);
        if (s.lo != 0.0) {
            e[bottom] = s.hi;
            bottom -= 1;
            q = s.lo;
        } else {
            q = s.hi;
        }
    }
    e[bottom] = q;

    var top: usize = 0;
    i = bottom + 1;
    q = e[bottom];
    while (i < e.len) : (i += 1) {
        const s = fastTwoSum(e[i], q);
        if (s.lo != 0.0) {
            e[top] = s.lo;
            top += 1;
        }
        q = s.hi;
    }
    if (q != 0.0 or top == 0) {
        e[top] = q;
        top += 1;
    }
    if (top == 1 and e[0] == 0.0) return 0;
    return top;
}

fn estimateSum(e: []const f64) f64 {
    var q: f64 = 0.0;
    for (e) |v| q += v;
    return q;
}

// High-level arbitrary-expansion algebra helpers (pointer-based to keep stack tiny & compile fast)

pub fn expAddInto(a: *const Expansion, b: *const Expansion, out: *Expansion) void {
    if (a.len == 0) {
        out.copyFrom(b);
        return;
    }
    if (b.len == 0) {
        out.copyFrom(a);
        return;
    }
    if (a.len + b.len + 2 <= MAX_EXP_LEN) {
        out.len = fastExpansionSumZeroElim(a.slice(), b.slice(), &out.data);
        out.len = compressExpansion(out.data[0..out.len]);
    } else {
        var ac: Expansion = undefined;
        ac.copyFrom(a);
        ac.len = compressExpansion(ac.data[0..ac.len]);
        var bc: Expansion = undefined;
        bc.copyFrom(b);
        bc.len = compressExpansion(bc.data[0..bc.len]);
        out.len = fastExpansionSumZeroElim(ac.slice(), bc.slice(), &out.data);
        out.len = compressExpansion(out.data[0..out.len]);
    }
}

pub fn expSubInto(a: *const Expansion, b: *const Expansion, out: *Expansion) void {
    var nb: Expansion = undefined;
    nb.copyFrom(b);
    nb.negateInPlace();
    expAddInto(a, &nb, out);
}

pub fn expScaleInto(a: *const Expansion, s: f64, out: *Expansion) void {
    if (a.len == 0 or s == 0.0) {
        out.len = 0;
        return;
    }
    out.len = scaleExpansionZeroElim(a.slice(), s, &out.data);
    out.len = compressExpansion(out.data[0..out.len]);
}

pub fn expMulInto(a: *const Expansion, b: *const Expansion, out: *Expansion) void {
    if (a.len == 0 or b.len == 0) {
        out.len = 0;
        return;
    }
    var ac: Expansion = undefined;
    ac.copyFrom(a);
    ac.len = compressExpansion(ac.data[0..ac.len]);
    var bc: Expansion = undefined;
    bc.copyFrom(b);
    bc.len = compressExpansion(bc.data[0..bc.len]);
    if (ac.len == 0 or bc.len == 0) {
        out.len = 0;
        return;
    }

    const p = if (ac.len <= bc.len) &bc else &ac;
    const q = if (ac.len <= bc.len) &ac else &bc;

    var acc: Expansion = undefined;
    acc.len = 0;
    var prod: Expansion = undefined;
    var next_acc: Expansion = undefined;
    for (q.slice()) |q_term| {
        expScaleInto(p, q_term, &prod);
        expAddInto(&acc, &prod, &next_acc);
        acc.copyFrom(&next_acc);
    }
    out.copyFrom(&acc);
}

fn expDet2Into(a00: *const Expansion, a01: *const Expansion, a10: *const Expansion, a11: *const Expansion, out: *Expansion) void {
    var p1: Expansion = undefined;
    var p2: Expansion = undefined;
    expMulInto(a00, a11, &p1);
    expMulInto(a01, a10, &p2);
    expSubInto(&p1, &p2, out);
}

fn expDet3Into(m: [3][3]*const Expansion, out: *Expansion) void {
    var c0: Expansion = undefined;
    var c1: Expansion = undefined;
    var c2: Expansion = undefined;
    expDet2Into(m[1][1], m[1][2], m[2][1], m[2][2], &c0);
    expDet2Into(m[1][0], m[1][2], m[2][0], m[2][2], &c1);
    expDet2Into(m[1][0], m[1][1], m[2][0], m[2][1], &c2);
    var t0: Expansion = undefined;
    var t1: Expansion = undefined;
    var t2: Expansion = undefined;
    expMulInto(m[0][0], &c0, &t0);
    expMulInto(m[0][1], &c1, &t1);
    expMulInto(m[0][2], &c2, &t2);
    var d01: Expansion = undefined;
    expSubInto(&t0, &t1, &d01);
    expAddInto(&d01, &t2, out);
}

fn expDet4Into(m: [4][4]*const Expansion, out: *Expansion) void {
    var m0: Expansion = undefined;
    var m1: Expansion = undefined;
    var m2: Expansion = undefined;
    var m3: Expansion = undefined;
    expDet3Into(.{
        .{ m[1][1], m[1][2], m[1][3] },
        .{ m[2][1], m[2][2], m[2][3] },
        .{ m[3][1], m[3][2], m[3][3] },
    }, &m0);
    expDet3Into(.{
        .{ m[1][0], m[1][2], m[1][3] },
        .{ m[2][0], m[2][2], m[2][3] },
        .{ m[3][0], m[3][2], m[3][3] },
    }, &m1);
    expDet3Into(.{
        .{ m[1][0], m[1][1], m[1][3] },
        .{ m[2][0], m[2][1], m[2][3] },
        .{ m[3][0], m[3][1], m[3][3] },
    }, &m2);
    expDet3Into(.{
        .{ m[1][0], m[1][1], m[1][2] },
        .{ m[2][0], m[2][1], m[2][2] },
        .{ m[3][0], m[3][1], m[3][2] },
    }, &m3);
    var t0: Expansion = undefined;
    var t1: Expansion = undefined;
    var t2: Expansion = undefined;
    var t3: Expansion = undefined;
    expMulInto(m[0][0], &m0, &t0);
    expMulInto(m[0][1], &m1, &t1);
    expMulInto(m[0][2], &m2, &t2);
    expMulInto(m[0][3], &m3, &t3);
    var d01: Expansion = undefined;
    var d23: Expansion = undefined;
    expSubInto(&t0, &t1, &d01);
    expSubInto(&t2, &t3, &d23);
    expAddInto(&d01, &d23, out);
}

// ============================================================================
// Standard Adaptive Exact Shewchuk orient2d / orient3d (Explicit f64 Inputs)
// ============================================================================

fn orient2dAdapt(pa: [2]f64, pb: [2]f64, pc: [2]f64, detsum: f64) f64 {
    const acx = pa[0] - pc[0];
    const bcx = pb[0] - pc[0];
    const acy = pa[1] - pc[1];
    const bcy = pb[1] - pc[1];

    const dl = twoProd(acx, bcy);
    const dr = twoProd(acy, bcx);
    const B = twoTwoDiff(dl.hi, dl.lo, dr.hi, dr.lo);
    var B_arr = [4]f64{ B.x0, B.x1, B.x2, B.x3 };
    var det = B.x0 + B.x1 + B.x2 + B.x3;
    var errbound = CCWERRBOUNDB * detsum;
    if (det >= errbound or -det >= errbound) return det;

    const acxtail = twoDiff(pa[0], pc[0]).lo;
    const bcxtail = twoDiff(pb[0], pc[0]).lo;
    const acytail = twoDiff(pa[1], pc[1]).lo;
    const bcytail = twoDiff(pb[1], pc[1]).lo;
    if (acxtail == 0.0 and acytail == 0.0 and bcxtail == 0.0 and bcytail == 0.0) return det;

    errbound = CCWERRBOUNDC * detsum + RESULTERRBOUND * @abs(det);
    det += (acx * bcytail + bcy * acxtail) - (acy * bcxtail + bcx * acytail);
    if (det >= errbound or -det >= errbound) return det;

    const s1 = twoProd(acxtail, bcy);
    const s0 = twoProd(acytail, bcx);
    const u = twoTwoDiff(s1.hi, s1.lo, s0.hi, s0.lo);
    const u_arr = [4]f64{ u.x0, u.x1, u.x2, u.x3 };
    var C1: [8]f64 = undefined;
    const C1len = fastExpansionSumZeroElim(&B_arr, &u_arr, &C1);

    const t1 = twoProd(acx, bcytail);
    const t0 = twoProd(acy, bcxtail);
    const v = twoTwoDiff(t1.hi, t1.lo, t0.hi, t0.lo);
    const v_arr = [4]f64{ v.x0, v.x1, v.x2, v.x3 };
    var C2: [12]f64 = undefined;
    const C2len = fastExpansionSumZeroElim(C1[0..C1len], &v_arr, &C2);

    const w1 = twoProd(acxtail, bcytail);
    const w0 = twoProd(acytail, bcxtail);
    const w = twoTwoDiff(w1.hi, w1.lo, w0.hi, w0.lo);
    const w_arr = [4]f64{ w.x0, w.x1, w.x2, w.x3 };
    var D: [16]f64 = undefined;
    const Dlen = fastExpansionSumZeroElim(C2[0..C2len], &w_arr, &D);
    return D[Dlen - 1];
}

/// Exact sign of (ax - cx)(by - cy) - (ay - cy)(bx - cx).
/// Positive iff (a, b, c) is counter-clockwise.
pub fn orient2d(pa: [2]f64, pb: [2]f64, pc: [2]f64) f64 {
    const detleft = (pa[0] - pc[0]) * (pb[1] - pc[1]);
    const detright = (pa[1] - pc[1]) * (pb[0] - pc[0]);
    const det = detleft - detright;

    const detsum = if (detleft > 0.0) blk: {
        if (detright <= 0.0) return det;
        break :blk detleft + detright;
    } else if (detleft < 0.0) blk: {
        if (detright >= 0.0) return det;
        break :blk -detleft - detright;
    } else return det;

    const errbound = CCWERRBOUNDA * detsum;
    if (det >= errbound or -det >= errbound) return det;
    return orient2dAdapt(pa, pb, pc, detsum);
}

fn orient3dExact(pa: [3]f64, pb: [3]f64, pc: [3]f64, pd: [3]f64) f64 {
    const axby = twoProd(pa[0], pb[1]);
    const bxay = twoProd(pb[0], pa[1]);
    const ab_t = twoTwoDiff(axby.hi, axby.lo, bxay.hi, bxay.lo);
    const ab = [4]f64{ ab_t.x0, ab_t.x1, ab_t.x2, ab_t.x3 };

    const bxcy = twoProd(pb[0], pc[1]);
    const cxby = twoProd(pc[0], pb[1]);
    const bc_t = twoTwoDiff(bxcy.hi, bxcy.lo, cxby.hi, cxby.lo);
    const bc = [4]f64{ bc_t.x0, bc_t.x1, bc_t.x2, bc_t.x3 };

    const cxdy = twoProd(pc[0], pd[1]);
    const dxcy = twoProd(pd[0], pc[1]);
    const cd_t = twoTwoDiff(cxdy.hi, cxdy.lo, dxcy.hi, dxcy.lo);
    const cd = [4]f64{ cd_t.x0, cd_t.x1, cd_t.x2, cd_t.x3 };

    const dxay = twoProd(pd[0], pa[1]);
    const axdy = twoProd(pa[0], pd[1]);
    const da_t = twoTwoDiff(dxay.hi, dxay.lo, axdy.hi, axdy.lo);
    const da = [4]f64{ da_t.x0, da_t.x1, da_t.x2, da_t.x3 };

    const axcy = twoProd(pa[0], pc[1]);
    const cxay = twoProd(pc[0], pa[1]);
    const ac_t = twoTwoDiff(axcy.hi, axcy.lo, cxay.hi, cxay.lo);
    const ac = [4]f64{ ac_t.x0, ac_t.x1, ac_t.x2, ac_t.x3 };

    const bxdy = twoProd(pb[0], pd[1]);
    const dxby = twoProd(pd[0], pb[1]);
    const bd_t = twoTwoDiff(bxdy.hi, bxdy.lo, dxby.hi, dxby.lo);
    const bd = [4]f64{ bd_t.x0, bd_t.x1, bd_t.x2, bd_t.x3 };

    var temp8a: [8]f64 = undefined;
    var temp8b: [8]f64 = undefined;
    var temp16: [16]f64 = undefined;

    const neg_da = [4]f64{ -da[0], -da[1], -da[2], -da[3] };
    const neg_ac = [4]f64{ -ac[0], -ac[1], -ac[2], -ac[3] };
    const neg_bd = [4]f64{ -bd[0], -bd[1], -bd[2], -bd[3] };
    const neg_bc = [4]f64{ -bc[0], -bc[1], -bc[2], -bc[3] };
    const neg_ab = [4]f64{ -ab[0], -ab[1], -ab[2], -ab[3] };
    const neg_cd = [4]f64{ -cd[0], -cd[1], -cd[2], -cd[3] };

    // cda = cd + da + neg_ac (= cd - ac + da = bc_like minor for a? Wait: det(b,c,d)_xy = bc + cd + bd)
    // Det formula:
    // + a_z * (bc + cd - bd)
    // - b_z * (ac + cd + da)  -> b_z * (-cd - da - ac) wait: det3x3(b,c,d) = bx*cy - by*cx + cx*dy - cy*dx + dx*by - dy*bx = bc + cd - bd
    // Check: det(p0,p1,p2,p3) along z:
    // Shewchuk orient3d(pa, pb, pc, pd) =
    //   pa[2]*(bc + cd - bd)  [Wait: +pa[2]*det(pb,pc,pd)]
    //   Actually expand 4x4: -pa[2]*det_xy(pb,pc,pd) + pb[2]*det_xy(pa,pc,pd) - pc[2]*det_xy(pa,pb,pd) + pd[2]*det_xy(pa,pb,pc)
    // Let's verify orient3d sign convention:
    // For a=(0,0,0), b=(1,0,0), c=(0,1,0), d=(0,0,1):
    // a-d = (-1,-1,-1)?? Wait: (a-d)x(b-d) = (0,0,-1) x (1,0,-1)... wait:
    // ax-dx=0, bx-dx=1, cx-dx=0; ay-dy=0, by-dy=0, cy-dy=1; az-dz=-1, bz-dz=-1, cz-dz=-1
    // det = det[[0,0,-1],[1,0,-1],[0,1,-1]] = -1 * (1*1 - 0*0) = -1.
    // While det_xy(a,b,c) = 1. So +pd[2] has coefficient -1!
    // Check: -pd[2] * (ab + bc - ac) gives -1 * (0 + 0 - (-1? No ab=0, bc=1, ac=0)) -> -1!
    // Check with a=(0,0,1), b=(1,0,0), c=(0,1,0), d=(0,0,0):
    // ax-dx=0, ay-dy=0, az-dz=1 -> +1*(det_xy(b,c)) = +1 * 1 = +1!
    // det_xy(b,c,d) = bc + cd - bd = 1 + 0 - 0 = +1! So +pa[2] * det_xy(b,c,d)!
    // Check:
    //   + pa[2] * (bc + cd - bd)
    //   - pb[2] * (ac + cd + da)  [Note: det_xy(a,c,d) = ac + cd + da]
    //   + pc[2] * (ab + bd + da)  [Note: det_xy(a,b,d) = ab + bd + da]
    //   - pd[2] * (ab + bc - ac)  [Note: det_xy(a,b,c) = ab + bc - ac]
    // Wait check det_xy(p,q,r) = (px*qy - py*qx) + (qx*ry - qy*rx) + (rx*py - ry*px):
    // pq = px*qy - py*qx; qr = qx*ry - qy*rx; rp = rx*py - ry*px = -pr.
    // Here ab = a x b, bc = b x c, cd = c x d, da = d x a, ac = a x c, bd = b x d.
    // So:
    //   det(b,c,d) = bc + cd + db = bc + cd - bd.
    //   det(a,c,d) = ac + cd + da.
    //   det(a,b,d) = ab + bd + da.
    //   det(a,b,c) = ab + bc + ca = ab + bc - ac.
    // Multiply by (+pa[2], -pb[2], +pc[2], -pd[2]): exact match!

    var len_t = fastExpansionSumZeroElim(&bc, &cd, &temp8a);
    var bcd_buf: [16]f64 = undefined;
    const bcd_len = fastExpansionSumZeroElim(temp8a[0..len_t], &neg_bd, &bcd_buf);
    var adet: [32]f64 = undefined;
    const alen = scaleExpansionZeroElim(bcd_buf[0..bcd_len], pa[2], &adet);

    len_t = fastExpansionSumZeroElim(&cd, &da, &temp8a);
    var acd_buf: [16]f64 = undefined;
    const acd_len = fastExpansionSumZeroElim(temp8a[0..len_t], &ac, &acd_buf);
    var bdet: [32]f64 = undefined;
    const blen = scaleExpansionZeroElim(acd_buf[0..acd_len], -pb[2], &bdet);

    len_t = fastExpansionSumZeroElim(&ab, &bd, &temp8b);
    var abd_buf: [16]f64 = undefined;
    const abd_len = fastExpansionSumZeroElim(temp8b[0..len_t], &da, &abd_buf);
    var cdet: [32]f64 = undefined;
    const clen = scaleExpansionZeroElim(abd_buf[0..abd_len], pc[2], &cdet);

    len_t = fastExpansionSumZeroElim(&ab, &bc, &temp16);
    var abc_buf: [16]f64 = undefined;
    const abc_len = fastExpansionSumZeroElim(temp16[0..len_t], &neg_ac, &abc_buf);
    var ddet: [32]f64 = undefined;
    const dlen = scaleExpansionZeroElim(abc_buf[0..abc_len], -pd[2], &ddet);

    _ = neg_bc;
    _ = neg_ab;
    _ = neg_cd;
    _ = neg_da;

    var abdet: [64]f64 = undefined;
    const ablen = fastExpansionSumZeroElim(adet[0..alen], bdet[0..blen], &abdet);
    var cddet: [64]f64 = undefined;
    const cdlen = fastExpansionSumZeroElim(cdet[0..clen], ddet[0..dlen], &cddet);
    var deter: [128]f64 = undefined;
    var d_len = fastExpansionSumZeroElim(abdet[0..ablen], cddet[0..cdlen], &deter);
    d_len = compressExpansion(deter[0..d_len]);
    if (d_len == 0) return 0.0;
    return deter[d_len - 1];
}

fn orient3dAdapt(pa: [3]f64, pb: [3]f64, pc: [3]f64, pd: [3]f64, permanent: f64) f64 {
    const adx = pa[0] - pd[0];
    const bdx = pb[0] - pd[0];
    const cdx = pc[0] - pd[0];
    const ady = pa[1] - pd[1];
    const bdy = pb[1] - pd[1];
    const cdy = pc[1] - pd[1];
    const adz = pa[2] - pd[2];
    const bdz = pb[2] - pd[2];
    const cdz = pc[2] - pd[2];

    const bxcy = twoProd(bdx, cdy);
    const cxby = twoProd(cdx, bdy);
    const bc_t = twoTwoDiff(bxcy.hi, bxcy.lo, cxby.hi, cxby.lo);
    const bc = [4]f64{ bc_t.x0, bc_t.x1, bc_t.x2, bc_t.x3 };
    var adet: [8]f64 = undefined;
    const alen = scaleExpansionZeroElim(&bc, adz, &adet);

    const cxay = twoProd(cdx, ady);
    const axcy = twoProd(adx, cdy);
    const ca_t = twoTwoDiff(cxay.hi, cxay.lo, axcy.hi, axcy.lo);
    const ca = [4]f64{ ca_t.x0, ca_t.x1, ca_t.x2, ca_t.x3 };
    var bdet: [8]f64 = undefined;
    const blen = scaleExpansionZeroElim(&ca, bdz, &bdet);

    const axby = twoProd(adx, bdy);
    const bxay = twoProd(bdx, ady);
    const ab_t = twoTwoDiff(axby.hi, axby.lo, bxay.hi, bxay.lo);
    const ab = [4]f64{ ab_t.x0, ab_t.x1, ab_t.x2, ab_t.x3 };
    var cdet: [8]f64 = undefined;
    const clen = scaleExpansionZeroElim(&ab, cdz, &cdet);

    var abdet: [16]f64 = undefined;
    const ablen = fastExpansionSumZeroElim(adet[0..alen], bdet[0..blen], &abdet);
    var fin1: [24]f64 = undefined;
    const finlen = fastExpansionSumZeroElim(abdet[0..ablen], cdet[0..clen], &fin1);

    const det = estimateSum(fin1[0..finlen]);
    const errbound = O3DERRBOUNDB * permanent;
    if (det >= errbound or -det >= errbound) return det;

    const adxtail = twoDiff(pa[0], pd[0]).lo;
    const bdxtail = twoDiff(pb[0], pd[0]).lo;
    const cdxtail = twoDiff(pc[0], pd[0]).lo;
    const adytail = twoDiff(pa[1], pd[1]).lo;
    const bdytail = twoDiff(pb[1], pd[1]).lo;
    const cdytail = twoDiff(pc[1], pd[1]).lo;
    const adztail = twoDiff(pa[2], pd[2]).lo;
    const bdztail = twoDiff(pb[2], pd[2]).lo;
    const cdztail = twoDiff(pc[2], pd[2]).lo;

    if (adxtail == 0.0 and bdxtail == 0.0 and cdxtail == 0.0 and
        adytail == 0.0 and bdytail == 0.0 and cdytail == 0.0 and
        adztail == 0.0 and bdztail == 0.0 and cdztail == 0.0)
    {
        return det;
    }

    const errbound_c = O3DERRBOUNDC * permanent + RESULTERRBOUND * @abs(det);
    const det_c = det +
        (adz * ((bdx * cdytail + cdy * bdxtail) - (bdy * cdxtail + cdx * bdytail)) + adztail * (bdx * cdy - bdy * cdx)) +
        (bdz * ((cdx * adytail + ady * cdxtail) - (cdy * adxtail + adx * cdytail)) + bdztail * (cdx * ady - cdy * adx)) +
        (cdz * ((adx * bdytail + bdy * adxtail) - (ady * bdxtail + bdx * adytail)) + cdztail * (adx * bdy - ady * bdx));
    if (det_c >= errbound_c or -det_c >= errbound_c) return det_c;

    return orient3dExact(pa, pb, pc, pd);
}

/// Exact Shewchuk orient3d(a, b, c, d):
/// Positive iff `d` is strictly below the oriented plane `(a, b, c)`
/// (i.e. `(a, b, c)` appears CCW when viewed from `d`, so `(a-d) . ((b-d) x (c-d)) > 0`).
pub fn orient3d(pa: [3]f64, pb: [3]f64, pc: [3]f64, pd: [3]f64) f64 {
    const adx = pa[0] - pd[0];
    const bdx = pb[0] - pd[0];
    const cdx = pc[0] - pd[0];
    const ady = pa[1] - pd[1];
    const bdy = pb[1] - pd[1];
    const cdy = pc[1] - pd[1];
    const adz = pa[2] - pd[2];
    const bdz = pb[2] - pd[2];
    const cdz = pc[2] - pd[2];

    const bdxcdy = bdx * cdy;
    const cdxbdy = cdx * bdy;
    const cdxady = cdx * ady;
    const adxcdy = adx * cdy;
    const adxbdy = adx * bdy;
    const bdxady = bdx * ady;

    const det = adz * (bdxcdy - cdxbdy) + bdz * (cdxady - adxcdy) + cdz * (adxbdy - bdxady);
    const permanent =
        (@abs(bdxcdy) + @abs(cdxbdy)) * @abs(adz) +
        (@abs(cdxady) + @abs(adxcdy)) * @abs(bdz) +
        (@abs(adxbdy) + @abs(bdxady)) * @abs(cdz);
    const errbound = O3DERRBOUNDA * permanent;
    if (det > errbound or -det > errbound) return det;

    return orient3dAdapt(pa, pb, pc, pd, permanent);
}

// ============================================================================
// Simulation of Simplicity (Edelsbrunner-Mucke) Deterministic Tie-Breakers
// ============================================================================

inline fn signOfDiff(a: f64, b: f64) i8 {
    if (a > b) return 1;
    if (a < b) return -1;
    return 0;
}

inline fn signOfF64(v: f64) i8 {
    if (v > 0.0) return 1;
    if (v < 0.0) return -1;
    return 0;
}

/// Deterministic tie-broken 2D orientation. Returns +1 or -1 (never 0).
pub fn orient2d_sos(pa: [2]f64, id_a: u32, pb: [2]f64, id_b: u32, pc: [2]f64, id_c: u32) i8 {
    const det = orient2d(pa, pb, pc);
    if (det > 0.0) return 1;
    if (det < 0.0) return -1;

    var pts = [3][2]f64{ pa, pb, pc };
    var ids = [3]u32{ id_a, id_b, id_c };
    var swaps: usize = 0;

    if (ids[0] > ids[1]) {
        std.mem.swap([2]f64, &pts[0], &pts[1]);
        std.mem.swap(u32, &ids[0], &ids[1]);
        swaps += 1;
    }
    if (ids[1] > ids[2]) {
        std.mem.swap([2]f64, &pts[1], &pts[2]);
        std.mem.swap(u32, &ids[1], &ids[2]);
        swaps += 1;
    }
    if (ids[0] > ids[1]) {
        std.mem.swap([2]f64, &pts[0], &pts[1]);
        std.mem.swap(u32, &ids[0], &ids[1]);
        swaps += 1;
    }
    const parity: i8 = if ((swaps & 1) == 0) 1 else -1;

    // Increasing powers of epsilon: e0x, e0y, e1x, e1y, e0x*e1y
    var s: i8 = signOfDiff(pts[1][1], pts[2][1]);
    if (s != 0) return parity * s;
    s = signOfDiff(pts[2][0], pts[1][0]);
    if (s != 0) return parity * s;
    s = signOfDiff(pts[2][1], pts[0][1]);
    if (s != 0) return parity * s;
    s = signOfDiff(pts[0][0], pts[2][0]);
    if (s != 0) return parity * s;
    return parity;
}

/// Deterministic tie-broken 3D orientation. Returns +1 or -1 (never 0).
pub fn orient3d_sos(
    pa: [3]f64,
    id_a: u32,
    pb: [3]f64,
    id_b: u32,
    pc: [3]f64,
    id_c: u32,
    pd: [3]f64,
    id_d: u32,
) i8 {
    const det = orient3d(pa, pb, pc, pd);
    if (det > 0.0) return 1;
    if (det < 0.0) return -1;

    var pts = [4][3]f64{ pa, pb, pc, pd };
    var ids = [4]u32{ id_a, id_b, id_c, id_d };
    var swaps: usize = 0;

    for (0..3) |i| {
        for (i + 1..4) |j| {
            if (ids[i] > ids[j]) {
                std.mem.swap([3]f64, &pts[i], &pts[j]);
                std.mem.swap(u32, &ids[i], &ids[j]);
                swaps += 1;
            }
        }
    }
    const parity: i8 = if ((swaps & 1) == 0) 1 else -1;

    // Expand -det([x y z 1]) along perturbation powers matching orient3d(p0, p1, p2, p3).
    // Multiplying det([x y z 1])'s SoS terms by -1 preserves consistency with orient3d sign.
    const p0 = pts[0];
    const p1 = pts[1];
    const p2 = pts[2];
    const p3 = pts[3];

    var s = signOfF64(orient2d(.{ p1[1], p1[2] }, .{ p2[1], p2[2] }, .{ p3[1], p3[2] }));
    if (s != 0) return -parity * s;
    s = signOfF64(-orient2d(.{ p1[0], p1[2] }, .{ p2[0], p2[2] }, .{ p3[0], p3[2] }));
    if (s != 0) return -parity * s;
    s = signOfF64(orient2d(.{ p1[0], p1[1] }, .{ p2[0], p2[1] }, .{ p3[0], p3[1] }));
    if (s != 0) return -parity * s;
    s = signOfF64(-orient2d(.{ p0[1], p0[2] }, .{ p2[1], p2[2] }, .{ p3[1], p3[2] }));
    if (s != 0) return -parity * s;
    s = signOfDiff(p3[2], p2[2]); // eps^10
    if (s != 0) return -parity * s;
    s = signOfDiff(p2[1], p3[1]); // eps^12
    if (s != 0) return -parity * s;
    s = signOfF64(orient2d(.{ p0[0], p0[2] }, .{ p2[0], p2[2] }, .{ p3[0], p3[2] })); // eps^16
    if (s != 0) return -parity * s;
    s = signOfDiff(p3[0], p2[0]); // eps^20
    if (s != 0) return -parity * s;
    s = signOfF64(-orient2d(.{ p0[0], p0[1] }, .{ p2[0], p2[1] }, .{ p3[0], p3[1] })); // eps^32
    if (s != 0) return -parity * s;
    s = signOfF64(orient2d(.{ p0[1], p0[2] }, .{ p1[1], p1[2] }, .{ p3[1], p3[2] })); // eps^64
    if (s != 0) return -parity * s;
    s = signOfDiff(p1[2], p3[2]); // eps^66
    if (s != 0) return -parity * s;
    s = signOfDiff(p3[1], p1[1]); // eps^68
    if (s != 0) return -parity * s;
    s = signOfDiff(p1[0], p3[0]); // eps^80
    if (s != 0) return -parity * s;
    // eps^84 constant term is -1 in det([x y z 1]), negated -> +1
    return parity;
}

// ============================================================================
// Indirect Predicates (Cherchi / Attene: Explicit, LPI, TPI)
// ============================================================================

pub const LpiDef = struct {
    p: [3]f64,
    q: [3]f64,
    r: [3]f64,
    s: [3]f64,
    t: [3]f64,
};

pub const TpiDef = struct {
    p1: [3]f64,
    p2: [3]f64,
    p3: [3]f64,
    q1: [3]f64,
    q2: [3]f64,
    q3: [3]f64,
    r1: [3]f64,
    r2: [3]f64,
    r3: [3]f64,
};

pub const IndirectPoint = union(enum) {
    explicit: [3]f64,
    lpi: LpiDef,
    tpi: TpiDef,
};

const HomogInterval = struct {
    nx_lo: f64,
    nx_hi: f64,
    ny_lo: f64,
    ny_hi: f64,
    nz_lo: f64,
    nz_hi: f64,
    d_lo: f64,
    d_hi: f64,
};

const Iv = struct {
    lo: f64,
    hi: f64,

    inline fn pt(v: f64) Iv {
        return .{ .lo = v, .hi = v };
    }

    inline fn add(a: Iv, b: Iv) Iv {
        const s0 = a.lo + b.lo;
        const s1 = a.hi + b.hi;
        const m = @max(@abs(s0), @abs(s1));
        const eps = 2.0 * EPS * m + 1e-300;
        return .{ .lo = s0 - eps, .hi = s1 + eps };
    }

    inline fn sub(a: Iv, b: Iv) Iv {
        const s0 = a.lo - b.hi;
        const s1 = a.hi - b.lo;
        const m = @max(@abs(s0), @abs(s1));
        const eps = 2.0 * EPS * m + 1e-300;
        return .{ .lo = s0 - eps, .hi = s1 + eps };
    }

    inline fn mul(a: Iv, b: Iv) Iv {
        const p0 = a.lo * b.lo;
        const p1 = a.lo * b.hi;
        const p2 = a.hi * b.lo;
        const p3 = a.hi * b.hi;
        const mn = @min(@min(p0, p1), @min(p2, p3));
        const mx = @max(@max(p0, p1), @max(p2, p3));
        const m = @max(@abs(mn), @abs(mx));
        const eps = 2.0 * EPS * m + 1e-300;
        return .{ .lo = mn - eps, .hi = mx + eps };
    }

    inline fn neg(a: Iv) Iv {
        return .{ .lo = -a.hi, .hi = -a.lo };
    }
};

fn ivCross(a: [3]Iv, b: [3]Iv) [3]Iv {
    return .{
        a[1].mul(b[2]).sub(a[2].mul(b[1])),
        a[2].mul(b[0]).sub(a[0].mul(b[2])),
        a[0].mul(b[1]).sub(a[1].mul(b[0])),
    };
}

fn ivDot(a: [3]Iv, b: [3]Iv) Iv {
    return a[0].mul(b[0]).add(a[1].mul(b[1])).add(a[2].mul(b[2]));
}

fn ivSub3(a: [3]f64, b: [3]f64) [3]Iv {
    return .{
        Iv.pt(a[0]).sub(Iv.pt(b[0])),
        Iv.pt(a[1]).sub(Iv.pt(b[1])),
        Iv.pt(a[2]).sub(Iv.pt(b[2])),
    };
}

/// Computes interval homogeneous representation `(N_x, N_y, N_z, D)` with `D > 0` guaranteed when `d_lo > 0`.
/// Returns `null` if denominator interval includes 0 (falls back to exact expansion).
fn computeHomogInterval(pt: *const IndirectPoint) ?HomogInterval {
    switch (pt.*) {
        .explicit => |v| return .{
            .nx_lo = v[0],
            .nx_hi = v[0],
            .ny_lo = v[1],
            .ny_hi = v[1],
            .nz_lo = v[2],
            .nz_hi = v[2],
            .d_lo = 1.0,
            .d_hi = 1.0,
        },
        .lpi => |lpi| {
            const u = ivSub3(lpi.q, lpi.p);
            const a = ivSub3(lpi.r, lpi.p);
            const b = ivSub3(lpi.s, lpi.r);
            const c = ivSub3(lpi.t, lpi.r);
            const n = ivCross(b, c);
            var d = ivDot(u, n);
            var num = ivDot(a, n);
            if (d.lo <= 0.0 and d.hi >= 0.0) return null;
            if (d.hi < 0.0) {
                d = d.neg();
                num = num.neg();
            }
            const nx = Iv.pt(lpi.p[0]).mul(d).add(num.mul(u[0]));
            const ny = Iv.pt(lpi.p[1]).mul(d).add(num.mul(u[1]));
            const nz = Iv.pt(lpi.p[2]).mul(d).add(num.mul(u[2]));
            return .{
                .nx_lo = nx.lo,
                .nx_hi = nx.hi,
                .ny_lo = ny.lo,
                .ny_hi = ny.hi,
                .nz_lo = nz.lo,
                .nz_hi = nz.hi,
                .d_lo = d.lo,
                .d_hi = d.hi,
            };
        },
        .tpi => |tpi| {
            const n1 = ivCross(ivSub3(tpi.p2, tpi.p1), ivSub3(tpi.p3, tpi.p1));
            const n2 = ivCross(ivSub3(tpi.q2, tpi.q1), ivSub3(tpi.q3, tpi.q1));
            const n3 = ivCross(ivSub3(tpi.r2, tpi.r1), ivSub3(tpi.r3, tpi.r1));
            const p1_iv = [3]Iv{ Iv.pt(tpi.p1[0]), Iv.pt(tpi.p1[1]), Iv.pt(tpi.p1[2]) };
            const q1_iv = [3]Iv{ Iv.pt(tpi.q1[0]), Iv.pt(tpi.q1[1]), Iv.pt(tpi.q1[2]) };
            const r1_iv = [3]Iv{ Iv.pt(tpi.r1[0]), Iv.pt(tpi.r1[1]), Iv.pt(tpi.r1[2]) };
            const d1 = ivDot(n1, p1_iv);
            const d2 = ivDot(n2, q1_iv);
            const d3 = ivDot(n3, r1_iv);
            const n2xn3 = ivCross(n2, n3);
            const n3xn1 = ivCross(n3, n1);
            const n1xn2 = ivCross(n1, n2);
            var det = ivDot(n1, n2xn3);
            if (det.lo <= 0.0 and det.hi >= 0.0) return null;
            var nx = d1.mul(n2xn3[0]).add(d2.mul(n3xn1[0])).add(d3.mul(n1xn2[0]));
            var ny = d1.mul(n2xn3[1]).add(d2.mul(n3xn1[1])).add(d3.mul(n1xn2[1]));
            var nz = d1.mul(n2xn3[2]).add(d2.mul(n3xn1[2])).add(d3.mul(n1xn2[2]));
            if (det.hi < 0.0) {
                det = det.neg();
                nx = nx.neg();
                ny = ny.neg();
                nz = nz.neg();
            }
            return .{
                .nx_lo = nx.lo,
                .nx_hi = nx.hi,
                .ny_lo = ny.lo,
                .ny_hi = ny.hi,
                .nz_lo = nz.lo,
                .nz_hi = nz.hi,
                .d_lo = det.lo,
                .d_hi = det.hi,
            };
        },
    }
}

const ExpHomog = struct {
    nx: Expansion,
    ny: Expansion,
    nz: Expansion,
    d: Expansion,
};

fn expSub3Into(a: [3]f64, b: [3]f64, out: *[3]Expansion) void {
    out[0].setTwoDiff(a[0], b[0]);
    out[1].setTwoDiff(a[1], b[1]);
    out[2].setTwoDiff(a[2], b[2]);
}

fn expCross3Into(a: *const [3]Expansion, b: *const [3]Expansion, out: *[3]Expansion) void {
    expDet2Into(&a[1], &a[2], &b[1], &b[2], &out[0]);
    expDet2Into(&a[2], &a[0], &b[2], &b[0], &out[1]);
    expDet2Into(&a[0], &a[1], &b[0], &b[1], &out[2]);
}

fn expDot3Into(a: *const [3]Expansion, b: *const [3]Expansion, out: *Expansion) void {
    var p0: Expansion = undefined;
    var p1: Expansion = undefined;
    var p2: Expansion = undefined;
    var s01: Expansion = undefined;
    expMulInto(&a[0], &b[0], &p0);
    expMulInto(&a[1], &b[1], &p1);
    expMulInto(&a[2], &b[2], &p2);
    expAddInto(&p0, &p1, &s01);
    expAddInto(&s01, &p2, out);
}

/// Computes exact Shewchuk expansion homogeneous coordinates with `D > 0` (when `D != 0`).
fn computeHomogExactInto(pt: *const IndirectPoint, out: *ExpHomog) void {
    switch (pt.*) {
        .explicit => |v| {
            out.nx.setScalar(v[0]);
            out.ny.setScalar(v[1]);
            out.nz.setScalar(v[2]);
            out.d.setScalar(1.0);
        },
        .lpi => |lpi| {
            var u: [3]Expansion = undefined;
            var a: [3]Expansion = undefined;
            var b: [3]Expansion = undefined;
            var c: [3]Expansion = undefined;
            expSub3Into(lpi.q, lpi.p, &u);
            expSub3Into(lpi.r, lpi.p, &a);
            expSub3Into(lpi.s, lpi.r, &b);
            expSub3Into(lpi.t, lpi.r, &c);
            var n: [3]Expansion = undefined;
            expCross3Into(&b, &c, &n);
            var num: Expansion = undefined;
            expDot3Into(&u, &n, &out.d);
            expDot3Into(&a, &n, &num);
            if (out.d.sign() < 0) {
                out.d.negateInPlace();
                num.negateInPlace();
            }
            var px: Expansion = undefined;
            var py: Expansion = undefined;
            var pz: Expansion = undefined;
            px.setScalar(lpi.p[0]);
            py.setScalar(lpi.p[1]);
            pz.setScalar(lpi.p[2]);
            var pd_v: Expansion = undefined;
            var nu_v: Expansion = undefined;
            expMulInto(&px, &out.d, &pd_v);
            expMulInto(&num, &u[0], &nu_v);
            expAddInto(&pd_v, &nu_v, &out.nx);
            expMulInto(&py, &out.d, &pd_v);
            expMulInto(&num, &u[1], &nu_v);
            expAddInto(&pd_v, &nu_v, &out.ny);
            expMulInto(&pz, &out.d, &pd_v);
            expMulInto(&num, &u[2], &nu_v);
            expAddInto(&pd_v, &nu_v, &out.nz);
        },
        .tpi => |tpi| {
            var e1: [3]Expansion = undefined;
            var e2: [3]Expansion = undefined;
            var n1: [3]Expansion = undefined;
            var n2: [3]Expansion = undefined;
            var n3: [3]Expansion = undefined;
            expSub3Into(tpi.p2, tpi.p1, &e1);
            expSub3Into(tpi.p3, tpi.p1, &e2);
            expCross3Into(&e1, &e2, &n1);
            expSub3Into(tpi.q2, tpi.q1, &e1);
            expSub3Into(tpi.q3, tpi.q1, &e2);
            expCross3Into(&e1, &e2, &n2);
            expSub3Into(tpi.r2, tpi.r1, &e1);
            expSub3Into(tpi.r3, tpi.r1, &e2);
            expCross3Into(&e1, &e2, &n3);

            var pt_e: [3]Expansion = undefined;
            var d1: Expansion = undefined;
            var d2: Expansion = undefined;
            var d3: Expansion = undefined;
            pt_e[0].setScalar(tpi.p1[0]);
            pt_e[1].setScalar(tpi.p1[1]);
            pt_e[2].setScalar(tpi.p1[2]);
            expDot3Into(&n1, &pt_e, &d1);
            pt_e[0].setScalar(tpi.q1[0]);
            pt_e[1].setScalar(tpi.q1[1]);
            pt_e[2].setScalar(tpi.q1[2]);
            expDot3Into(&n2, &pt_e, &d2);
            pt_e[0].setScalar(tpi.r1[0]);
            pt_e[1].setScalar(tpi.r1[1]);
            pt_e[2].setScalar(tpi.r1[2]);
            expDot3Into(&n3, &pt_e, &d3);

            var n2xn3: [3]Expansion = undefined;
            var n3xn1: [3]Expansion = undefined;
            var n1xn2: [3]Expansion = undefined;
            expCross3Into(&n2, &n3, &n2xn3);
            expCross3Into(&n3, &n1, &n3xn1);
            expCross3Into(&n1, &n2, &n1xn2);
            expDot3Into(&n1, &n2xn3, &out.d);

            var t1: Expansion = undefined;
            var t2: Expansion = undefined;
            var t3: Expansion = undefined;
            var s12: Expansion = undefined;
            const out_comps = [3]*Expansion{ &out.nx, &out.ny, &out.nz };
            inline for (0..3) |ci| {
                expMulInto(&d1, &n2xn3[ci], &t1);
                expMulInto(&d2, &n3xn1[ci], &t2);
                expMulInto(&d3, &n1xn2[ci], &t3);
                expAddInto(&t1, &t2, &s12);
                expAddInto(&s12, &t3, out_comps[ci]);
            }
            if (out.d.sign() < 0) {
                out.d.negateInPlace();
                out.nx.negateInPlace();
                out.ny.negateInPlace();
                out.nz.negateInPlace();
            }
        },
    }
}

/// Evaluates `orient2d(A, B, C)` projected by dropping `drop_axis` (`0=X -> (y,z)`, `1=Y -> (z,x)`, `2=Z -> (x,y)`).
/// When `drop_axis == 2`, evaluates orientation in `(x, y)` (standard CCW positive).
/// When `drop_axis == 0`, evaluates orientation in `(y, z)`.
/// When `drop_axis == 1`, evaluates orientation in `(z, x)` (right-handed cyclic permutation of axes!).
pub fn orient2d_indirect(pa: *const IndirectPoint, pb: *const IndirectPoint, pc: *const IndirectPoint, drop_axis: u2) i8 {
    if (pa.* == .explicit and pb.* == .explicit and pc.* == .explicit) {
        const va = pa.explicit;
        const vb = pb.explicit;
        const vc = pc.explicit;
        const d = switch (drop_axis) {
            0 => orient2d(.{ va[1], va[2] }, .{ vb[1], vb[2] }, .{ vc[1], vc[2] }),
            1 => orient2d(.{ va[2], va[0] }, .{ vb[2], vb[0] }, .{ vc[2], vc[0] }),
            else => orient2d(.{ va[0], va[1] }, .{ vb[0], vb[1] }, .{ vc[0], vc[1] }),
        };
        return signOfF64(d);
    }

    // Fast interval filter
    if (computeHomogInterval(pa)) |ha| {
        if (computeHomogInterval(pb)) |hb| {
            if (computeHomogInterval(pc)) |hc| {
                const pickUV = struct {
                    fn get(h: HomogInterval, da: u2) [3]Iv {
                        return switch (da) {
                            0 => .{ .{ .lo = h.ny_lo, .hi = h.ny_hi }, .{ .lo = h.nz_lo, .hi = h.nz_hi }, .{ .lo = h.d_lo, .hi = h.d_hi } },
                            1 => .{ .{ .lo = h.nz_lo, .hi = h.nz_hi }, .{ .lo = h.nx_lo, .hi = h.nx_hi }, .{ .lo = h.d_lo, .hi = h.d_hi } },
                            else => .{ .{ .lo = h.nx_lo, .hi = h.nx_hi }, .{ .lo = h.ny_lo, .hi = h.ny_hi }, .{ .lo = h.d_lo, .hi = h.d_hi } },
                        };
                    }
                }.get;
                const a = pickUV(ha, drop_axis);
                const b = pickUV(hb, drop_axis);
                const c = pickUV(hc, drop_axis);
                // det = |au av ad; bu bv bd; cu cv cd|
                const m0 = b[1].mul(c[2]).sub(b[2].mul(c[1]));
                const m1 = b[0].mul(c[2]).sub(b[2].mul(c[0]));
                const m2 = b[0].mul(c[1]).sub(b[1].mul(c[0]));
                const det_iv = a[0].mul(m0).sub(a[1].mul(m1)).add(a[2].mul(m2));
                if (det_iv.lo > 0.0) return 1;
                if (det_iv.hi < 0.0) return -1;
            }
        }
    }

    // Exact expansion fallback
    var ha: ExpHomog = undefined;
    var hb: ExpHomog = undefined;
    var hc: ExpHomog = undefined;
    computeHomogExactInto(pa, &ha);
    computeHomogExactInto(pb, &hb);
    computeHomogExactInto(pc, &hc);
    const pickE = struct {
        fn get(h: *const ExpHomog, da: u2) [3]*const Expansion {
            return switch (da) {
                0 => .{ &h.ny, &h.nz, &h.d },
                1 => .{ &h.nz, &h.nx, &h.d },
                else => .{ &h.nx, &h.ny, &h.d },
            };
        }
    }.get;
    const mat = [3][3]*const Expansion{
        pickE(&ha, drop_axis),
        pickE(&hb, drop_axis),
        pickE(&hc, drop_axis),
    };
    var det: Expansion = undefined;
    expDet3Into(mat, &det);
    return det.sign();
}

/// Evaluates exact 3D orientation `orient3d(A, B, C, D)` for indirect points.
pub fn orient3d_indirect(pa: *const IndirectPoint, pb: *const IndirectPoint, pc: *const IndirectPoint, pd: *const IndirectPoint) i8 {
    if (pa.* == .explicit and pb.* == .explicit and pc.* == .explicit and pd.* == .explicit) {
        return signOfF64(orient3d(pa.explicit, pb.explicit, pc.explicit, pd.explicit));
    }

    // Fast interval filter
    if (computeHomogInterval(pa)) |ha| {
        if (computeHomogInterval(pb)) |hb| {
            if (computeHomogInterval(pc)) |hc| {
                if (computeHomogInterval(pd)) |hd| {
                    const row = struct {
                        fn r(h: HomogInterval) [4]Iv {
                            return .{
                                .{ .lo = h.nx_lo, .hi = h.nx_hi },
                                .{ .lo = h.ny_lo, .hi = h.ny_hi },
                                .{ .lo = h.nz_lo, .hi = h.nz_hi },
                                .{ .lo = h.d_lo, .hi = h.d_hi },
                            };
                        }
                    }.r;
                    const det3_iv = struct {
                        fn d3(m0: [3]Iv, m1: [3]Iv, m2: [3]Iv) Iv {
                            const c0 = m1[1].mul(m2[2]).sub(m1[2].mul(m2[1]));
                            const c1 = m1[0].mul(m2[2]).sub(m1[2].mul(m2[0]));
                            const c2 = m1[0].mul(m2[1]).sub(m1[1].mul(m2[0]));
                            return m0[0].mul(c0).sub(m0[1].mul(c1)).add(m0[2].mul(c2));
                        }
                    }.d3;
                    const A = row(ha);
                    const B = row(hb);
                    const C = row(hc);
                    const D = row(hd);
                    const c0 = det3_iv(.{ B[1], B[2], B[3] }, .{ C[1], C[2], C[3] }, .{ D[1], D[2], D[3] });
                    const c1 = det3_iv(.{ B[0], B[2], B[3] }, .{ C[0], C[2], C[3] }, .{ D[0], D[2], D[3] });
                    const c2 = det3_iv(.{ B[0], B[1], B[3] }, .{ C[0], C[1], C[3] }, .{ D[0], D[1], D[3] });
                    const c3 = det3_iv(.{ B[0], B[1], B[2] }, .{ C[0], C[1], C[2] }, .{ D[0], D[1], D[2] });
                    // Negate 4x4 homogeneous det to match Shewchuk orient3d sign convention
                    const det_iv = A[0].mul(c0).sub(A[1].mul(c1)).add(A[2].mul(c2)).sub(A[3].mul(c3)).neg();
                    if (det_iv.lo > 0.0) return 1;
                    if (det_iv.hi < 0.0) return -1;
                }
            }
        }
    }

    // Exact expansion fallback
    var ha: ExpHomog = undefined;
    var hb: ExpHomog = undefined;
    var hc: ExpHomog = undefined;
    var hd: ExpHomog = undefined;
    computeHomogExactInto(pa, &ha);
    computeHomogExactInto(pb, &hb);
    computeHomogExactInto(pc, &hc);
    computeHomogExactInto(pd, &hd);
    const mat = [4][4]*const Expansion{
        .{ &ha.nx, &ha.ny, &ha.nz, &ha.d },
        .{ &hb.nx, &hb.ny, &hb.nz, &hb.d },
        .{ &hc.nx, &hc.ny, &hc.nz, &hc.d },
        .{ &hd.nx, &hd.ny, &hd.nz, &hd.d },
    };
    var det: Expansion = undefined;
    expDet4Into(mat, &det);
    return -det.sign();
}

/// Exact coordinate comparison along `axis` (`0=X, 1=Y, 2=Z`) between two `IndirectPoint`s.
/// Returns -1 if `pa[axis] < pb[axis]`, 0 if equal, +1 if `pa[axis] > pb[axis]`.
pub fn comparePointCoord(pa: *const IndirectPoint, pb: *const IndirectPoint, axis: u2) i8 {
    if (pa.* == .explicit and pb.* == .explicit) {
        return signOfDiff(pa.explicit[axis], pb.explicit[axis]);
    }
    if (computeHomogInterval(pa)) |ha| {
        if (computeHomogInterval(pb)) |hb| {
            const na = switch (axis) {
                0 => Iv{ .lo = ha.nx_lo, .hi = ha.nx_hi },
                1 => Iv{ .lo = ha.ny_lo, .hi = ha.ny_hi },
                else => Iv{ .lo = ha.nz_lo, .hi = ha.nz_hi },
            };
            const nb = switch (axis) {
                0 => Iv{ .lo = hb.nx_lo, .hi = hb.nx_hi },
                1 => Iv{ .lo = hb.ny_lo, .hi = hb.ny_hi },
                else => Iv{ .lo = hb.nz_lo, .hi = hb.nz_hi },
            };
            const da = Iv{ .lo = ha.d_lo, .hi = ha.d_hi };
            const db = Iv{ .lo = hb.d_lo, .hi = hb.d_hi };
            const diff_iv = na.mul(db).sub(nb.mul(da));
            if (diff_iv.lo > 0.0) return 1;
            if (diff_iv.hi < 0.0) return -1;
        }
    }
    var ha: ExpHomog = undefined;
    var hb: ExpHomog = undefined;
    computeHomogExactInto(pa, &ha);
    computeHomogExactInto(pb, &hb);
    const na = switch (axis) {
        0 => &ha.nx,
        1 => &ha.ny,
        else => &ha.nz,
    };
    const nb = switch (axis) {
        0 => &hb.nx,
        1 => &hb.ny,
        else => &hb.nz,
    };
    var lhs: Expansion = undefined;
    var rhs: Expansion = undefined;
    var diff: Expansion = undefined;
    expMulInto(na, &hb.d, &lhs);
    expMulInto(nb, &ha.d, &rhs);
    expSubInto(&lhs, &rhs, &diff);
    return diff.sign();
}

/// Rounds an `IndirectPoint` to nearest IEEE-754 `f64` 3D coordinates (used ONLY when finalizing output mesh!).
pub fn materializePoint(pt: *const IndirectPoint) [3]f64 {
    switch (pt.*) {
        .explicit => |v| return v,
        .lpi => |lpi| {
            const u = [3]f64{ lpi.q[0] - lpi.p[0], lpi.q[1] - lpi.p[1], lpi.q[2] - lpi.p[2] };
            const a = [3]f64{ lpi.r[0] - lpi.p[0], lpi.r[1] - lpi.p[1], lpi.r[2] - lpi.p[2] };
            const b = [3]f64{ lpi.s[0] - lpi.r[0], lpi.s[1] - lpi.r[1], lpi.s[2] - lpi.r[2] };
            const c = [3]f64{ lpi.t[0] - lpi.r[0], lpi.t[1] - lpi.r[1], lpi.t[2] - lpi.r[2] };
            const n = [3]f64{
                b[1] * c[2] - b[2] * c[1],
                b[2] * c[0] - b[0] * c[2],
                b[0] * c[1] - b[1] * c[0],
            };
            const d = u[0] * n[0] + u[1] * n[1] + u[2] * n[2];
            const num = a[0] * n[0] + a[1] * n[1] + a[2] * n[2];
            if (@abs(d) > 1e-18) {
                const t = num / d;
                const candidate = [3]f64{
                    lpi.p[0] + t * u[0],
                    lpi.p[1] + t * u[1],
                    lpi.p[2] + t * u[2],
                };
                if (std.math.isFinite(candidate[0]) and std.math.isFinite(candidate[1]) and std.math.isFinite(candidate[2])) {
                    return candidate;
                }
            }
            var h: ExpHomog = undefined;
            computeHomogExactInto(pt, &h);
            const dv = h.d.estimate();
            if (@abs(dv) > 0.0) {
                return .{ h.nx.estimate() / dv, h.ny.estimate() / dv, h.nz.estimate() / dv };
            }
            return .{ 0.5 * (lpi.p[0] + lpi.q[0]), 0.5 * (lpi.p[1] + lpi.q[1]), 0.5 * (lpi.p[2] + lpi.q[2]) };
        },
        .tpi => |tpi| {
            const sub3 = struct {
                fn f(a: [3]f64, b: [3]f64) [3]f64 {
                    return .{ a[0] - b[0], a[1] - b[1], a[2] - b[2] };
                }
            }.f;
            const cross3 = struct {
                fn f(a: [3]f64, b: [3]f64) [3]f64 {
                    return .{ a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0] };
                }
            }.f;
            const dot3 = struct {
                fn f(a: [3]f64, b: [3]f64) f64 {
                    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
                }
            }.f;
            const n1 = cross3(sub3(tpi.p2, tpi.p1), sub3(tpi.p3, tpi.p1));
            const n2 = cross3(sub3(tpi.q2, tpi.q1), sub3(tpi.q3, tpi.q1));
            const n3 = cross3(sub3(tpi.r2, tpi.r1), sub3(tpi.r3, tpi.r1));
            const d1 = dot3(n1, tpi.p1);
            const d2 = dot3(n2, tpi.q1);
            const d3 = dot3(n3, tpi.r1);
            const n2xn3 = cross3(n2, n3);
            const n3xn1 = cross3(n3, n1);
            const n1xn2 = cross3(n1, n2);
            const det = dot3(n1, n2xn3);
            if (@abs(det) > 1e-18) {
                const candidate = [3]f64{
                    (d1 * n2xn3[0] + d2 * n3xn1[0] + d3 * n1xn2[0]) / det,
                    (d1 * n2xn3[1] + d2 * n3xn1[1] + d3 * n1xn2[1]) / det,
                    (d1 * n2xn3[2] + d2 * n3xn1[2] + d3 * n1xn2[2]) / det,
                };
                if (std.math.isFinite(candidate[0]) and std.math.isFinite(candidate[1]) and std.math.isFinite(candidate[2])) {
                    return candidate;
                }
            }
            var h: ExpHomog = undefined;
            computeHomogExactInto(pt, &h);
            const dv = h.d.estimate();
            if (@abs(dv) > 0.0) {
                return .{ h.nx.estimate() / dv, h.ny.estimate() / dv, h.nz.estimate() / dv };
            }
            return tpi.p1;
        },
    }
}

/// Returns true iff an IndirectPoint has a non-zero denominator (non-parallel LPI or non-singular 3-plane TPI).
pub fn isIndirectPointNonSingular(pt: *const IndirectPoint) bool {
    if (pt.* == .explicit) return true;
    if (computeHomogInterval(pt)) |_| return true;
    var h: ExpHomog = undefined;
    computeHomogExactInto(pt, &h);
    return h.d.sign() != 0;
}

// ============================================================================
// Unit Tests
// ============================================================================

test "Shewchuk exact orient2d resolves extreme cancellation near collinearity" {
    const a = [2]f64{ 0.0, 0.0 };
    const b = [2]f64{ 100.0, 100.0 };
    const c_exact = [2]f64{ 50.0, 50.0 };
    try std.testing.expectEqual(@as(f64, 0.0), orient2d(a, b, c_exact));

    // Cancellation well below standard 64-bit product roundoff threshold (~1e-12)
    const eps = 1e-15;
    const c_above = [2]f64{ 1.0, 1.0 + eps };
    const c_below = [2]f64{ 1.0, 1.0 - eps };
    const ref_a = [2]f64{ 0.0, 0.0 };
    const ref_b = [2]f64{ 100000000.0, 100000000.0 };
    try std.testing.expect(orient2d(ref_a, ref_b, c_above) > 0.0);
    try std.testing.expect(orient2d(ref_a, ref_b, c_below) < 0.0);
}

test "Shewchuk exact orient3d distinguishes signed half-spaces and exact coplanarity" {
    const a = [3]f64{ 0.0, 0.0, 0.0 };
    const b = [3]f64{ 1.0, 0.0, 0.0 };
    const c = [3]f64{ 0.0, 1.0, 0.0 };
    const d_below = [3]f64{ 0.25, 0.25, -1.0 };
    const d_above = [3]f64{ 0.25, 0.25, 1.0 };
    const d_plane = [3]f64{ 0.5, 0.5, 0.0 };

    try std.testing.expect(orient3d(a, b, c, d_below) > 0.0);
    try std.testing.expect(orient3d(a, b, c, d_above) < 0.0);
    try std.testing.expectEqual(@as(f64, 0.0), orient3d(a, b, c, d_plane));

    // Huge offset near-coplanar cancellation
    const big = 1e6;
    const p0 = [3]f64{ big, big, 0.0 };
    const p1 = [3]f64{ big + 10.0, big, 0.0 };
    const p2 = [3]f64{ big, big + 10.0, 0.0 };
    const p3_up = [3]f64{ big + 1.0, big + 1.0, 1e-13 };
    const p3_dn = [3]f64{ big + 1.0, big + 1.0, -1e-13 };
    try std.testing.expect(orient3d(p0, p1, p2, p3_up) < 0.0);
    try std.testing.expect(orient3d(p0, p1, p2, p3_dn) > 0.0);
}

test "SoS orient2d_sos and orient3d_sos are strictly non-zero and skew-symmetric on degenerate inputs" {
    const a2 = [2]f64{ 0.0, 0.0 };
    const b2 = [2]f64{ 1.0, 1.0 };
    const c2 = [2]f64{ 2.0, 2.0 };
    const s1 = orient2d_sos(a2, 10, b2, 20, c2, 30);
    const s2 = orient2d_sos(b2, 20, a2, 10, c2, 30);
    const s3 = orient2d_sos(b2, 20, c2, 30, a2, 10);
    try std.testing.expect(s1 != 0);
    try std.testing.expectEqual(-s1, s2);
    try std.testing.expectEqual(s1, s3);

    const a3 = [3]f64{ 0.0, 0.0, 0.0 };
    const b3 = [3]f64{ 1.0, 0.0, 0.0 };
    const c3 = [3]f64{ 0.0, 1.0, 0.0 };
    const d3 = [3]f64{ 1.0, 1.0, 0.0 };
    const o1 = orient3d_sos(a3, 1, b3, 2, c3, 3, d3, 4);
    const o2 = orient3d_sos(b3, 2, a3, 1, c3, 3, d3, 4);
    const o3 = orient3d_sos(a3, 1, a3, 2, a3, 3, a3, 4);
    const o4 = orient3d_sos(a3, 2, a3, 1, a3, 3, a3, 4);
    try std.testing.expect(o1 != 0);
    try std.testing.expectEqual(-o1, o2);
    try std.testing.expect(o3 != 0);
    try std.testing.expectEqual(-o3, o4);
}

test "Indirect Predicates (LPI and TPI) match exact arithmetic even on interval cancellation" {
    // LPI at (0.5, 0.5, 0.0) from diagonal line intersecting XY plane at z=0
    const lpi_pt = IndirectPoint{ .lpi = .{
        .p = .{ 0.5, 0.5, -1.0 },
        .q = .{ 0.5, 0.5, 1.0 },
        .r = .{ 0.0, 0.0, 0.0 },
        .s = .{ 2.0, 0.0, 0.0 },
        .t = .{ 0.0, 2.0, 0.0 },
    } };
    const e0 = IndirectPoint{ .explicit = .{ 0.0, 0.0, 0.0 } };
    const e1 = IndirectPoint{ .explicit = .{ 1.0, 1.0, 0.0 } };
    const e_above = IndirectPoint{ .explicit = .{ 0.0, 1.0, 0.0 } };
    const e_below = IndirectPoint{ .explicit = .{ 1.0, 0.0, 0.0 } };

    // Exactly on diagonal (0,0)-(1,1) -> orient2d_indirect == 0!
    try std.testing.expectEqual(@as(i8, 0), orient2d_indirect(&e0, &e1, &lpi_pt, 2));
    try std.testing.expectEqual(@as(i8, 1), orient2d_indirect(&e0, &e1, &e_above, 2));
    try std.testing.expectEqual(@as(i8, -1), orient2d_indirect(&e0, &e1, &e_below, 2));

    // Coplanar LPI in 3D against XY plane -> 0
    const e_z0 = IndirectPoint{ .explicit = .{ 1.0, 0.0, 0.0 } };
    const e_z1 = IndirectPoint{ .explicit = .{ 0.0, 1.0, 0.0 } };
    try std.testing.expectEqual(@as(i8, 0), orient3d_indirect(&e0, &e_z0, &e_z1, &lpi_pt));

    // TPI of planes x=0.3, y=0.7, z=0.2 -> (0.3, 0.7, 0.2)
    const tpi_pt = IndirectPoint{ .tpi = .{
        .p1 = .{ 0.3, 0.0, 0.0 },
        .p2 = .{ 0.3, 1.0, 0.0 },
        .p3 = .{ 0.3, 0.0, 1.0 },
        .q1 = .{ 0.0, 0.7, 0.0 },
        .q2 = .{ 1.0, 0.7, 0.0 },
        .q3 = .{ 0.0, 0.7, 1.0 },
        .r1 = .{ 0.0, 0.0, 0.2 },
        .r2 = .{ 1.0, 0.0, 0.2 },
        .r3 = .{ 0.0, 1.0, 0.2 },
    } };
    const mat_p = materializePoint(&tpi_pt);
    try std.testing.expectApproxEqAbs(@as(f64, 0.3), mat_p[0], 1e-14);
    try std.testing.expectApproxEqAbs(@as(f64, 0.7), mat_p[1], 1e-14);
    try std.testing.expectApproxEqAbs(@as(f64, 0.2), mat_p[2], 1e-14);

    // Test exact orient3d_indirect on plane z=0.2
    const pz0 = IndirectPoint{ .explicit = .{ 0.0, 0.0, 0.2 } };
    const pz1 = IndirectPoint{ .explicit = .{ 1.0, 0.0, 0.2 } };
    const pz2 = IndirectPoint{ .explicit = .{ 0.0, 1.0, 0.2 } };
    try std.testing.expectEqual(@as(i8, 0), orient3d_indirect(&pz0, &pz1, &pz2, &tpi_pt));
}
