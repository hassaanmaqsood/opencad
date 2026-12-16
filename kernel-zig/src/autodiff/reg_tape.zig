const std = @import("std");
const autodiff = @import("../autodiff.zig");
const dag_mod = @import("dag.zig");
const rewrite = @import("rewrite.zig");

const SsaDag = dag_mod.SsaDag;
const SsaOp = dag_mod.SsaOp;
const INVALID_NODE = dag_mod.INVALID_NODE;
const Interval = autodiff.Interval;

pub const RegOp = enum(u8) {
    Const = 0x01,
    Var = 0x02,
    Copy = 0x03,
    Neg = 0x04,
    Load = 0x05,
    Store = 0x06,
    Add = 0x10,
    Sub = 0x11,
    Mul = 0x12,
    Div = 0x13,
    Pow = 0x14,
    Sqr = 0x15,
    Sin = 0x20,
    Cos = 0x21,
    Exp = 0x22,
    Log = 0x23,
    Sqrt = 0x24,
    AbsSmooth = 0x25,
    Abs = 0x26,
    RUnion = 0x30,
    RIntersect = 0x31,
    RSmoothUnion = 0x38,
    RSmoothIntersect = 0x39,
    FoldTri = 0x3A,
    Min = 0x3B,
    Max = 0x3C,
    Tan = 0x3D,
    Atan2 = 0x3E,
    FieldSample = 0x40,
    Probe = 0x41,
};

pub const ChoiceDecision = enum(u2) {
    lhs = 0,
    rhs = 1,
    both = 2,
    unused = 3,
};

/// Compact 8-byte register-allocated SSA bytecode instruction (K1 / K6 GPU compatible).
pub const RegClause = extern struct {
    op: RegOp,
    dst: u8,
    src0: u8,
    src1: u8,
    /// For `.Const`: IEEE-754 f32 bit pattern (and `src0|src1<<8` holds `const_f64` pool index).
    /// For `.Var`: var index (0=x, 1=y, 2=z, ...).
    /// For `.Load`/`.Store`: spill slot index.
    /// For `.Min`/`.Max`/`.RUnion`/`.RIntersect`/`.RSmooth*`: lower 16 bits = choice_idx, upper 8 bits = src2 register.
    /// For `.FieldSample`: lower 8 bits = slot_id (or reg), bits 8..15 = x_reg, 16..23 = y_reg, 24..31 = z_reg.
    imm_or_aux: u32,

    comptime {
        std.debug.assert(@sizeOf(RegClause) == 8);
        std.debug.assert(@offsetOf(RegClause, "op") == 0);
        std.debug.assert(@offsetOf(RegClause, "dst") == 1);
        std.debug.assert(@offsetOf(RegClause, "src0") == 2);
        std.debug.assert(@offsetOf(RegClause, "src1") == 3);
        std.debug.assert(@offsetOf(RegClause, "imm_or_aux") == 4);
    }

    pub inline fn getConstF32(self: RegClause) f32 {
        return @bitCast(self.imm_or_aux);
    }

    pub inline fn getConstF64Idx(self: RegClause) u16 {
        return @as(u16, self.src0) | (@as(u16, self.src1) << 8);
    }

    pub inline fn getChoiceIdx(self: RegClause) u16 {
        return @intCast(self.imm_or_aux & 0xFFFF);
    }

    pub inline fn getSrc2(self: RegClause) u8 {
        return @intCast((self.imm_or_aux >> 16) & 0xFF);
    }
};

pub const RegTape = struct {
    alloc: std.mem.Allocator,
    clauses: []RegClause,
    const_f64_pool: []f64,
    probe_names: [][]const u8,
    reg_count: u16,
    spill_count: u16,
    choice_count: u16,
    output_reg: u8,
    l_alg: f64 = 1.0,

    pub fn deinit(self: *RegTape) void {
        self.alloc.free(self.clauses);
        self.alloc.free(self.const_f64_pool);
        for (self.probe_names) |pn| self.alloc.free(pn);
        self.alloc.free(self.probe_names);
    }

    pub fn evalScalar(self: *const RegTape, vars: []const f64) f64 {
        var regs: [256]f64 = undefined;
        var spills: [512]f64 = undefined;
        for (self.clauses) |cl| {
            switch (cl.op) {
                .Const => {
                    const ci = cl.getConstF64Idx();
                    regs[cl.dst] = if (ci < self.const_f64_pool.len) self.const_f64_pool[ci] else @floatCast(cl.getConstF32());
                },
                .Var => {
                    const vi = cl.imm_or_aux;
                    regs[cl.dst] = if (vi < vars.len) vars[vi] else 0.0;
                },
                .Copy => regs[cl.dst] = regs[cl.src0],
                .Neg => regs[cl.dst] = -regs[cl.src0],
                .Load => regs[cl.dst] = spills[@min(cl.imm_or_aux, spills.len - 1)],
                .Store => spills[@min(cl.imm_or_aux, spills.len - 1)] = regs[cl.src0],
                .Add => regs[cl.dst] = regs[cl.src0] + regs[cl.src1],
                .Sub => regs[cl.dst] = regs[cl.src0] - regs[cl.src1],
                .Mul => regs[cl.dst] = regs[cl.src0] * regs[cl.src1],
                .Div => regs[cl.dst] = regs[cl.src0] / regs[cl.src1],
                .Pow => regs[cl.dst] = std.math.pow(f64, regs[cl.src0], regs[cl.src1]),
                .Sqr => regs[cl.dst] = regs[cl.src0] * regs[cl.src0],
                .Sin => regs[cl.dst] = @sin(regs[cl.src0]),
                .Cos => regs[cl.dst] = @cos(regs[cl.src0]),
                .Exp => regs[cl.dst] = @exp(regs[cl.src0]),
                .Log => regs[cl.dst] = if (regs[cl.src0] > 0.0) @log(regs[cl.src0]) else std.math.nan(f64),
                .Sqrt => regs[cl.dst] = if (regs[cl.src0] >= 0.0) @sqrt(regs[cl.src0]) else std.math.nan(f64),
                .AbsSmooth => {
                    const u = regs[cl.src0];
                    const e = regs[cl.src1];
                    regs[cl.dst] = @sqrt(u * u + e * e);
                },
                .Abs => regs[cl.dst] = @abs(regs[cl.src0]),
                .RUnion => {
                    const u = regs[cl.src0];
                    const v = regs[cl.src1];
                    regs[cl.dst] = u + v - @sqrt(u * u + v * v);
                },
                .RIntersect => {
                    const u = regs[cl.src0];
                    const v = regs[cl.src1];
                    regs[cl.dst] = u + v + @sqrt(u * u + v * v);
                },
                .RSmoothUnion => {
                    const u = regs[cl.src0];
                    const v = regs[cl.src1];
                    const k = regs[cl.getSrc2()];
                    if (k <= 1e-15) {
                        regs[cl.dst] = @min(u, v);
                    } else {
                        const m = @min(u, v);
                        regs[cl.dst] = m - k * @log(@exp(-(u - m) / k) + @exp(-(v - m) / k));
                    }
                },
                .RSmoothIntersect => {
                    const u = -regs[cl.src0];
                    const v = -regs[cl.src1];
                    const k = regs[cl.getSrc2()];
                    if (k <= 1e-15) {
                        regs[cl.dst] = -@min(u, v);
                    } else {
                        const m = @min(u, v);
                        regs[cl.dst] = -(m - k * @log(@exp(-(u - m) / k) + @exp(-(v - m) / k)));
                    }
                },
                .FoldTri => {
                    const xv = regs[cl.src0];
                    const pv = @max(1e-12, regs[cl.src1]);
                    const u = @mod(xv, pv);
                    regs[cl.dst] = if (u <= 0.5 * pv) u else pv - u;
                },
                .Min => regs[cl.dst] = @min(regs[cl.src0], regs[cl.src1]),
                .Max => regs[cl.dst] = @max(regs[cl.src0], regs[cl.src1]),
                .Tan => regs[cl.dst] = @tan(regs[cl.src0]),
                .Atan2 => regs[cl.dst] = std.math.atan2(regs[cl.src0], regs[cl.src1]),
                .FieldSample => {
                    const rx: u8 = @intCast((cl.imm_or_aux >> 8) & 0xFF);
                    const ry: u8 = @intCast((cl.imm_or_aux >> 16) & 0xFF);
                    const rz: u8 = @intCast((cl.imm_or_aux >> 24) & 0xFF);
                    const slot_id: u32 = @intFromFloat(@max(0.0, regs[cl.src0]));
                    regs[cl.dst] = autodiff.sampleFieldTrilinearScalar(slot_id, regs[rx], regs[ry], regs[rz], regs[cl.src1]);
                },
                .Probe => {
                    const pi = cl.imm_or_aux;
                    regs[cl.dst] = if (pi < self.probe_names.len) (autodiff.getProbeValue(self.probe_names[pi]) orelse 0.0) else 0.0;
                },
            }
        }
        return regs[self.output_reg];
    }

    pub fn evalIntervalWithTrace(self: *const RegTape, vars: []const Interval, out_choices: []ChoiceDecision) Interval {
        var regs: [256]Interval = undefined;
        var spills: [512]Interval = undefined;
        @memset(out_choices, .unused);
        for (self.clauses) |cl| {
            switch (cl.op) {
                .Const => {
                    const ci = cl.getConstF64Idx();
                    const v: f64 = if (ci < self.const_f64_pool.len) self.const_f64_pool[ci] else @floatCast(cl.getConstF32());
                    regs[cl.dst] = Interval.point(v);
                },
                .Var => {
                    const vi = cl.imm_or_aux;
                    regs[cl.dst] = if (vi < vars.len) vars[vi] else Interval.point(0.0);
                },
                .Copy => regs[cl.dst] = regs[cl.src0],
                .Neg => regs[cl.dst] = regs[cl.src0].neg(),
                .Load => regs[cl.dst] = spills[@min(cl.imm_or_aux, spills.len - 1)],
                .Store => spills[@min(cl.imm_or_aux, spills.len - 1)] = regs[cl.src0],
                .Add => regs[cl.dst] = regs[cl.src0].add(regs[cl.src1]),
                .Sub => regs[cl.dst] = regs[cl.src0].sub(regs[cl.src1]),
                .Mul => regs[cl.dst] = regs[cl.src0].mul(regs[cl.src1]),
                .Div => regs[cl.dst] = regs[cl.src0].div(regs[cl.src1]),
                .Pow => regs[cl.dst] = regs[cl.src0].pow(regs[cl.src1]),
                .Sqr => regs[cl.dst] = regs[cl.src0].sqr(),
                .Sin => regs[cl.dst] = regs[cl.src0].sin(),
                .Cos => regs[cl.dst] = regs[cl.src0].cos(),
                .Exp => {
                    const a = regs[cl.src0];
                    regs[cl.dst] = Interval.init(@exp(std.math.clamp(a.min, -500.0, 500.0)), @exp(std.math.clamp(a.max, -500.0, 500.0)));
                },
                .Log => {
                    const a = regs[cl.src0];
                    regs[cl.dst] = Interval.init(@log(@max(1e-15, a.min)), @log(@max(1e-15, a.max)));
                },
                .Sqrt => regs[cl.dst] = regs[cl.src0].sqrt(),
                .AbsSmooth => regs[cl.dst] = regs[cl.src0].absSmooth(regs[cl.src1]),
                .Abs => regs[cl.dst] = regs[cl.src0].abs(),
                .Min => {
                    const a = regs[cl.src0];
                    const b = regs[cl.src1];
                    const cid = cl.getChoiceIdx();
                    if (a.max <= b.min) {
                        if (cid < out_choices.len) out_choices[cid] = .lhs;
                        regs[cl.dst] = a;
                    } else if (b.max <= a.min) {
                        if (cid < out_choices.len) out_choices[cid] = .rhs;
                        regs[cl.dst] = b;
                    } else {
                        if (cid < out_choices.len) out_choices[cid] = .both;
                        regs[cl.dst] = a.minOp(b);
                    }
                },
                .Max => {
                    const a = regs[cl.src0];
                    const b = regs[cl.src1];
                    const cid = cl.getChoiceIdx();
                    if (a.min >= b.max) {
                        if (cid < out_choices.len) out_choices[cid] = .lhs;
                        regs[cl.dst] = a;
                    } else if (b.min >= a.max) {
                        if (cid < out_choices.len) out_choices[cid] = .rhs;
                        regs[cl.dst] = b;
                    } else {
                        if (cid < out_choices.len) out_choices[cid] = .both;
                        regs[cl.dst] = a.maxOp(b);
                    }
                },
                .RUnion => {
                    const a = regs[cl.src0];
                    const b = regs[cl.src1];
                    const cid = cl.getChoiceIdx();
                    const scale = 1e8 * @max(1.0, @max(@abs(a.min), @abs(a.max)));
                    const scale_b = 1e8 * @max(1.0, @max(@abs(b.min), @abs(b.max)));
                    if (b.min > 0.0 and a.max < 0.0 and b.min > scale) {
                        if (cid < out_choices.len) out_choices[cid] = .lhs;
                        regs[cl.dst] = a;
                    } else if (a.min > 0.0 and b.max < 0.0 and a.min > scale_b) {
                        if (cid < out_choices.len) out_choices[cid] = .rhs;
                        regs[cl.dst] = b;
                    } else {
                        if (cid < out_choices.len) out_choices[cid] = .both;
                        regs[cl.dst] = a.rUnion(b);
                    }
                },
                .RIntersect => {
                    const a = regs[cl.src0];
                    const b = regs[cl.src1];
                    const cid = cl.getChoiceIdx();
                    const scale = 1e8 * @max(1.0, @max(@abs(a.min), @abs(a.max)));
                    const scale_b = 1e8 * @max(1.0, @max(@abs(b.min), @abs(b.max)));
                    if (b.max < 0.0 and a.min > 0.0 and -b.max > scale) {
                        if (cid < out_choices.len) out_choices[cid] = .lhs;
                        regs[cl.dst] = a;
                    } else if (a.max < 0.0 and b.min > 0.0 and -a.max > scale_b) {
                        if (cid < out_choices.len) out_choices[cid] = .rhs;
                        regs[cl.dst] = b;
                    } else {
                        if (cid < out_choices.len) out_choices[cid] = .both;
                        regs[cl.dst] = a.rIntersect(b);
                    }
                },
                .RSmoothUnion => {
                    const a = regs[cl.src0];
                    const b = regs[cl.src1];
                    const k = regs[cl.getSrc2()];
                    const cid = cl.getChoiceIdx();
                    const thresh = 36.0 * @max(0.0, k.max);
                    if (k.min >= 0.0 and a.max + thresh < b.min) {
                        if (cid < out_choices.len) out_choices[cid] = .lhs;
                        regs[cl.dst] = a;
                    } else if (k.min >= 0.0 and b.max + thresh < a.min) {
                        if (cid < out_choices.len) out_choices[cid] = .rhs;
                        regs[cl.dst] = b;
                    } else {
                        if (cid < out_choices.len) out_choices[cid] = .both;
                        regs[cl.dst] = a.rSmoothUnion(b, k);
                    }
                },
                .RSmoothIntersect => {
                    const a = regs[cl.src0];
                    const b = regs[cl.src1];
                    const k = regs[cl.getSrc2()];
                    const cid = cl.getChoiceIdx();
                    const thresh = 36.0 * @max(0.0, k.max);
                    if (k.min >= 0.0 and a.min - thresh > b.max) {
                        if (cid < out_choices.len) out_choices[cid] = .lhs;
                        regs[cl.dst] = a;
                    } else if (k.min >= 0.0 and b.min - thresh > a.max) {
                        if (cid < out_choices.len) out_choices[cid] = .rhs;
                        regs[cl.dst] = b;
                    } else {
                        if (cid < out_choices.len) out_choices[cid] = .both;
                        regs[cl.dst] = a.rSmoothIntersect(b, k);
                    }
                },
                .FoldTri => regs[cl.dst] = regs[cl.src0].foldTri(regs[cl.src1]),
                .Tan => regs[cl.dst] = regs[cl.src0].tanOp(),
                .Atan2 => regs[cl.dst] = regs[cl.src0].atan2Op(regs[cl.src1]),
                .FieldSample => {
                    const rx: u8 = @intCast((cl.imm_or_aux >> 8) & 0xFF);
                    const ry: u8 = @intCast((cl.imm_or_aux >> 16) & 0xFF);
                    const rz: u8 = @intCast((cl.imm_or_aux >> 24) & 0xFF);
                    const slot_id: u32 = @intFromFloat(@max(0.0, regs[cl.src0].min));
                    regs[cl.dst] = autodiff.sampleFieldTrilinearInterval(slot_id, regs[rx], regs[ry], regs[rz], regs[cl.src1]);
                },
                .Probe => {
                    const pi = cl.imm_or_aux;
                    const pv = if (pi < self.probe_names.len) (autodiff.getProbeValue(self.probe_names[pi]) orelse 0.0) else 0.0;
                    regs[cl.dst] = Interval.point(pv);
                },
            }
        }
        return regs[self.output_reg];
    }

    /// Single-pass backward shortening over `RegTape` conditioned on 2-bit `choices` (K1).
    /// Eliminates inactive subtrees & rewrites dominated choice clauses to `.Copy`.
    pub fn shortenWithTrace(
        self: *const RegTape,
        choices: []const ChoiceDecision,
        out_buf: []RegClause,
    ) usize {
        if (self.clauses.len == 0 or out_buf.len < self.clauses.len) return 0;

        var reg_live: [256]bool = @splat(false);
        var spill_live: [512]bool = @splat(false);
        reg_live[self.output_reg] = true;

        var rev_count: usize = 0;
        var idx = self.clauses.len;
        while (idx > 0) {
            idx -= 1;
            const cl = self.clauses[idx];
            if (cl.op == .Store) {
                const slot = @min(cl.imm_or_aux, spill_live.len - 1);
                if (!spill_live[slot]) continue;
                spill_live[slot] = false;
                reg_live[cl.src0] = true;
                out_buf[rev_count] = cl;
                rev_count += 1;
                continue;
            }
            if (!reg_live[cl.dst]) continue;
            reg_live[cl.dst] = false;

            switch (cl.op) {
                .Const, .Var, .Probe => {
                    out_buf[rev_count] = cl;
                    rev_count += 1;
                },
                .Load => {
                    const slot = @min(cl.imm_or_aux, spill_live.len - 1);
                    spill_live[slot] = true;
                    out_buf[rev_count] = cl;
                    rev_count += 1;
                },
                .Copy, .Neg, .Sqr, .Sin, .Cos, .Exp, .Log, .Sqrt, .Abs, .Tan => {
                    reg_live[cl.src0] = true;
                    out_buf[rev_count] = cl;
                    rev_count += 1;
                },
                .Min, .Max, .RUnion, .RIntersect => {
                    const cid = cl.getChoiceIdx();
                    const ch = if (cid < choices.len) choices[cid] else .both;
                    switch (ch) {
                        .lhs => {
                            reg_live[cl.src0] = true;
                            out_buf[rev_count] = .{ .op = .Copy, .dst = cl.dst, .src0 = cl.src0, .src1 = 0, .imm_or_aux = 0 };
                            rev_count += 1;
                        },
                        .rhs => {
                            reg_live[cl.src1] = true;
                            out_buf[rev_count] = .{ .op = .Copy, .dst = cl.dst, .src0 = cl.src1, .src1 = 0, .imm_or_aux = 0 };
                            rev_count += 1;
                        },
                        .both, .unused => {
                            reg_live[cl.src0] = true;
                            reg_live[cl.src1] = true;
                            out_buf[rev_count] = cl;
                            rev_count += 1;
                        },
                    }
                },
                .RSmoothUnion, .RSmoothIntersect => {
                    const cid = cl.getChoiceIdx();
                    const ch = if (cid < choices.len) choices[cid] else .both;
                    switch (ch) {
                        .lhs => {
                            reg_live[cl.src0] = true;
                            out_buf[rev_count] = .{ .op = .Copy, .dst = cl.dst, .src0 = cl.src0, .src1 = 0, .imm_or_aux = 0 };
                            rev_count += 1;
                        },
                        .rhs => {
                            reg_live[cl.src1] = true;
                            out_buf[rev_count] = .{ .op = .Copy, .dst = cl.dst, .src0 = cl.src1, .src1 = 0, .imm_or_aux = 0 };
                            rev_count += 1;
                        },
                        .both, .unused => {
                            reg_live[cl.src0] = true;
                            reg_live[cl.src1] = true;
                            reg_live[cl.getSrc2()] = true;
                            out_buf[rev_count] = cl;
                            rev_count += 1;
                        },
                    }
                },
                .FieldSample => {
                    const rx: u8 = @intCast((cl.imm_or_aux >> 8) & 0xFF);
                    const ry: u8 = @intCast((cl.imm_or_aux >> 16) & 0xFF);
                    const rz: u8 = @intCast((cl.imm_or_aux >> 24) & 0xFF);
                    reg_live[cl.src0] = true;
                    reg_live[rx] = true;
                    reg_live[ry] = true;
                    reg_live[rz] = true;
                    reg_live[cl.src1] = true;
                    out_buf[rev_count] = cl;
                    rev_count += 1;
                },
                else => {
                    reg_live[cl.src0] = true;
                    reg_live[cl.src1] = true;
                    out_buf[rev_count] = cl;
                    rev_count += 1;
                },
            }
        }

        // Reverse in place to forward execution order
        var l: usize = 0;
        var r: usize = rev_count;
        while (l + 1 < r) {
            r -= 1;
            std.mem.swap(RegClause, &out_buf[l], &out_buf[r]);
            l += 1;
        }
        return rev_count;
    }
};

/// Keyed 2-bit choice-trace cache avoiding redundant shortening across congruent octants (K1).
pub const ChoiceTraceCache = struct {
    alloc: std.mem.Allocator,
    entries: std.AutoHashMap(u64, []RegClause),

    pub fn init(alloc: std.mem.Allocator) ChoiceTraceCache {
        return .{
            .alloc = alloc,
            .entries = std.AutoHashMap(u64, []RegClause).init(alloc),
        };
    }

    pub fn deinit(self: *ChoiceTraceCache) void {
        var it = self.entries.valueIterator();
        while (it.next()) |sl| self.alloc.free(sl.*);
        self.entries.deinit();
    }

    pub fn hashTrace(choices: []const ChoiceDecision) u64 {
        var h: u64 = 0x9e3779b97f4a7c15;
        for (choices) |c| {
            h = (h *% 0xbf58476d1ce4e5b9) ^ @intFromEnum(c);
        }
        return h;
    }

    pub fn getOrShorten(self: *ChoiceTraceCache, tape: *const RegTape, choices: []const ChoiceDecision, scratch: []RegClause) ![]const RegClause {
        const key = hashTrace(choices);
        if (self.entries.get(key)) |cached| return cached;
        const len = tape.shortenWithTrace(choices, scratch);
        const dup = try self.alloc.dupe(RegClause, scratch[0..len]);
        try self.entries.put(key, dup);
        return dup;
    }
};

/// O(1) stack-allocated doubly-linked LRU register pool for Keeter's single-pass backward SSRA.
fn StackLru(comptime N: usize) type {
    return struct {
        prev: [N]u8,
        next: [N]u8,
        head: u8,
        tail: u8,

        fn init(limit: u8) @This() {
            var self: @This() = undefined;
            const n: usize = limit;
            for (0..n) |i| {
                self.prev[i] = if (i == 0) 255 else @intCast(i - 1);
                self.next[i] = if (i + 1 >= n) 255 else @intCast(i + 1);
            }
            self.head = 0;
            self.tail = if (n > 0) @intCast(n - 1) else 255;
            return self;
        }

        fn touch(self: *@This(), r: u8) void {
            if (r == self.head) return;
            const p = self.prev[r];
            const nx = self.next[r];
            if (p != 255) self.next[p] = nx;
            if (nx != 255) self.prev[nx] = p else self.tail = p;
            self.prev[r] = 255;
            self.next[r] = self.head;
            if (self.head != 255) self.prev[self.head] = r;
            self.head = r;
            if (self.tail == 255) self.tail = r;
        }

        fn popLru(self: *@This()) u8 {
            const victim = self.tail;
            self.touch(victim);
            return victim;
        }
    };
}

/// Compiles an `SsaDag` into an 8-byte `RegTape` via Keeter's single-pass backward SSRA (K1).
pub fn compileFromDag(alloc: std.mem.Allocator, dag: *const SsaDag, max_regs: u8) !RegTape {
    const reg_limit: u8 = if (max_regs == 0) 32 else max_regs;
    if (dag.root == INVALID_NODE or dag.nodes.items.len == 0) {
        return .{
            .alloc = alloc,
            .clauses = try alloc.alloc(RegClause, 0),
            .const_f64_pool = try alloc.alloc(f64, 0),
            .probe_names = try alloc.alloc([]const u8, 0),
            .reg_count = 0,
            .spill_count = 0,
            .choice_count = 0,
            .output_reg = 0,
        };
    }

    const n_nodes = dag.nodes.items.len;
    const needed = try alloc.alloc(bool, n_nodes);
    defer alloc.free(needed);
    @memset(needed, false);
    needed[dag.root] = true;

    // Reverse liveness mark pass so unreachable nodes are skipped cleanly
    var i = n_nodes;
    while (i > 0) {
        i -= 1;
        if (!needed[i]) continue;
        const n = dag.nodes.items[i];
        if (n.a < n_nodes) needed[n.a] = true;
        if (n.b < n_nodes) needed[n.b] = true;
        if (n.c < n_nodes) needed[n.c] = true;
        if (n.d < n_nodes) needed[n.d] = true;
        if (n.e < n_nodes) needed[n.e] = true;
    }

    const node_reg = try alloc.alloc(u8, n_nodes);
    defer alloc.free(node_reg);
    @memset(node_reg, 255);
    const node_spill = try alloc.alloc(u16, n_nodes);
    defer alloc.free(node_spill);
    @memset(node_spill, std.math.maxInt(u16));

    var reg_owner: [256]u32 = @splat(INVALID_NODE);
    var free_stack: [256]u8 = undefined;
    var free_top: usize = reg_limit;
    var r_init: usize = 0;
    while (r_init < reg_limit) : (r_init += 1) {
        free_stack[r_init] = @intCast(reg_limit - 1 - r_init);
    }
    var lru = StackLru(256).init(reg_limit);

    var rev_clauses: std.ArrayList(RegClause) = .empty;
    defer rev_clauses.deinit(alloc);
    var const_pool: std.ArrayList(f64) = .empty;
    errdefer const_pool.deinit(alloc);
    var probe_names: std.ArrayList([]const u8) = .empty;
    errdefer {
        for (probe_names.items) |pn| alloc.free(pn);
        probe_names.deinit(alloc);
    }

    var max_reg_used: u16 = 0;
    var next_spill: u16 = 0;
    var next_choice: u16 = 0;

    // Helper: assign a physical register to `nid` during backward walk (allocates or evicts LRU)
    const ensureReg = struct {
        fn f(
            nid: u32,
            n_reg: []u8,
            n_spill: []u16,
            r_owner: *[256]u32,
            f_stack: *[256]u8,
            f_top: *usize,
            lru_p: *StackLru(256),
            n_sp: *u16,
            m_used: *u16,
            rc: *std.ArrayList(RegClause),
            a: std.mem.Allocator,
        ) !u8 {
            if (n_reg[nid] != 255) {
                lru_p.touch(n_reg[nid]);
                return n_reg[nid];
            }
            const r: u8 = if (f_top.* > 0) blk: {
                f_top.* -= 1;
                break :blk f_stack[f_top.*];
            } else blk: {
                // Evict LRU register -> in forward order, we emit Load after victim's defining op,
                // meaning in backward order we emit Load BEFORE victim's usage!
                const victim = lru_p.popLru();
                const old_nid = r_owner[victim];
                if (old_nid != INVALID_NODE) {
                    if (n_spill[old_nid] == std.math.maxInt(u16)) {
                        n_spill[old_nid] = n_sp.*;
                        n_sp.* += 1;
                    }
                    try rc.append(a, .{ .op = .Store, .dst = 0, .src0 = victim, .src1 = 0, .imm_or_aux = n_spill[old_nid] });
                    n_reg[old_nid] = 255;
                }
                break :blk victim;
            };
            n_reg[nid] = r;
            r_owner[r] = nid;
            lru_p.touch(r);
            m_used.* = @max(m_used.*, @as(u16, r) + 1);
            if (n_spill[nid] != std.math.maxInt(u16)) {
                try rc.append(a, .{ .op = .Load, .dst = r, .src0 = 0, .src1 = 0, .imm_or_aux = n_spill[nid] });
            }
            return r;
        }
    }.f;

    const out_reg = try ensureReg(dag.root, node_reg, node_spill, &reg_owner, &free_stack, &free_top, &lru, &next_spill, &max_reg_used, &rev_clauses, alloc);

    i = n_nodes;
    while (i > 0) {
        i -= 1;
        if (!needed[i]) continue;
        if (node_reg[i] == 255 and node_spill[i] == std.math.maxInt(u16)) continue;

        const dst_r = try ensureReg(@intCast(i), node_reg, node_spill, &reg_owner, &free_stack, &free_top, &lru, &next_spill, &max_reg_used, &rev_clauses, alloc);

        // Free destination register upon reaching defining instruction (backward SSRA!)
        node_reg[i] = 255;
        reg_owner[dst_r] = INVALID_NODE;
        free_stack[free_top] = dst_r;
        free_top += 1;

        const n = dag.nodes.items[i];
        switch (n.op) {
            .Const => {
                const cidx: u16 = @intCast(const_pool.items.len);
                try const_pool.append(alloc, n.const_val);
                const f32_bits: u32 = @bitCast(@as(f32, @floatCast(n.const_val)));
                try rev_clauses.append(alloc, .{
                    .op = .Const,
                    .dst = dst_r,
                    .src0 = @intCast(cidx & 0xFF),
                    .src1 = @intCast((cidx >> 8) & 0xFF),
                    .imm_or_aux = f32_bits,
                });
            },
            .Var => {
                try rev_clauses.append(alloc, .{
                    .op = .Var,
                    .dst = dst_r,
                    .src0 = 0,
                    .src1 = 0,
                    .imm_or_aux = n.aux_u32,
                });
            },
            .Probe => {
                const pidx: u32 = @intCast(probe_names.items.len);
                try probe_names.append(alloc, try alloc.dupe(u8, n.probe_name orelse ""));
                try rev_clauses.append(alloc, .{
                    .op = .Probe,
                    .dst = dst_r,
                    .src0 = 0,
                    .src1 = 0,
                    .imm_or_aux = pidx,
                });
            },
            .FromId => {
                const cidx: u16 = @intCast(const_pool.items.len);
                try const_pool.append(alloc, 0.0);
                try rev_clauses.append(alloc, .{
                    .op = .Const,
                    .dst = dst_r,
                    .src0 = @intCast(cidx & 0xFF),
                    .src1 = @intCast((cidx >> 8) & 0xFF),
                    .imm_or_aux = 0,
                });
            },
            .Copy, .Neg, .Sqr, .Sin, .Cos, .Exp, .Log, .Sqrt, .Abs, .Tan => {
                const r0 = try ensureReg(n.a, node_reg, node_spill, &reg_owner, &free_stack, &free_top, &lru, &next_spill, &max_reg_used, &rev_clauses, alloc);
                const rop: RegOp = switch (n.op) {
                    .Copy => .Copy,
                    .Neg => .Neg,
                    .Sqr => .Sqr,
                    .Sin => .Sin,
                    .Cos => .Cos,
                    .Exp => .Exp,
                    .Log => .Log,
                    .Sqrt => .Sqrt,
                    .Abs => .Abs,
                    .Tan => .Tan,
                    else => unreachable,
                };
                try rev_clauses.append(alloc, .{ .op = rop, .dst = dst_r, .src0 = r0, .src1 = 0, .imm_or_aux = 0 });
            },
            .RSmoothUnion, .RSmoothIntersect => {
                const r0 = try ensureReg(n.a, node_reg, node_spill, &reg_owner, &free_stack, &free_top, &lru, &next_spill, &max_reg_used, &rev_clauses, alloc);
                const r1 = try ensureReg(n.b, node_reg, node_spill, &reg_owner, &free_stack, &free_top, &lru, &next_spill, &max_reg_used, &rev_clauses, alloc);
                const r2 = try ensureReg(n.c, node_reg, node_spill, &reg_owner, &free_stack, &free_top, &lru, &next_spill, &max_reg_used, &rev_clauses, alloc);
                const cid = next_choice;
                next_choice += 1;
                const rop: RegOp = if (n.op == .RSmoothUnion) .RSmoothUnion else .RSmoothIntersect;
                try rev_clauses.append(alloc, .{
                    .op = rop,
                    .dst = dst_r,
                    .src0 = r0,
                    .src1 = r1,
                    .imm_or_aux = (@as(u32, r2) << 16) | @as(u32, cid),
                });
            },
            .FieldSample => {
                const r_slot = try ensureReg(n.a, node_reg, node_spill, &reg_owner, &free_stack, &free_top, &lru, &next_spill, &max_reg_used, &rev_clauses, alloc);
                const rx = try ensureReg(n.b, node_reg, node_spill, &reg_owner, &free_stack, &free_top, &lru, &next_spill, &max_reg_used, &rev_clauses, alloc);
                const ry = try ensureReg(n.c, node_reg, node_spill, &reg_owner, &free_stack, &free_top, &lru, &next_spill, &max_reg_used, &rev_clauses, alloc);
                const rz = try ensureReg(n.d, node_reg, node_spill, &reg_owner, &free_stack, &free_top, &lru, &next_spill, &max_reg_used, &rev_clauses, alloc);
                const r_def = try ensureReg(n.e, node_reg, node_spill, &reg_owner, &free_stack, &free_top, &lru, &next_spill, &max_reg_used, &rev_clauses, alloc);
                try rev_clauses.append(alloc, .{
                    .op = .FieldSample,
                    .dst = dst_r,
                    .src0 = r_slot,
                    .src1 = r_def,
                    .imm_or_aux = (@as(u32, rx) << 8) | (@as(u32, ry) << 16) | (@as(u32, rz) << 24),
                });
            },
            else => {
                const r0 = try ensureReg(n.a, node_reg, node_spill, &reg_owner, &free_stack, &free_top, &lru, &next_spill, &max_reg_used, &rev_clauses, alloc);
                const r1 = try ensureReg(n.b, node_reg, node_spill, &reg_owner, &free_stack, &free_top, &lru, &next_spill, &max_reg_used, &rev_clauses, alloc);
                const is_choice = (n.op == .Min or n.op == .Max or n.op == .RUnion or n.op == .RIntersect);
                const cid: u32 = if (is_choice) blk: {
                    const c_val = next_choice;
                    next_choice += 1;
                    break :blk c_val;
                } else 0;
                const rop: RegOp = switch (n.op) {
                    .Add => .Add,
                    .Sub => .Sub,
                    .Mul => .Mul,
                    .Div => .Div,
                    .Pow => .Pow,
                    .AbsSmooth => .AbsSmooth,
                    .RUnion => .RUnion,
                    .RIntersect => .RIntersect,
                    .FoldTri => .FoldTri,
                    .Min => .Min,
                    .Max => .Max,
                    .Atan2 => .Atan2,
                    else => .Sub,
                };
                try rev_clauses.append(alloc, .{ .op = rop, .dst = dst_r, .src0 = r0, .src1 = r1, .imm_or_aux = cid });
            },
        }
    }

    // Reverse `rev_clauses` into forward execution order
    const out_clauses = try alloc.alloc(RegClause, rev_clauses.items.len);
    for (rev_clauses.items, 0..) |cl, k| {
        out_clauses[rev_clauses.items.len - 1 - k] = cl;
    }

    return .{
        .alloc = alloc,
        .clauses = out_clauses,
        .const_f64_pool = try const_pool.toOwnedSlice(alloc),
        .probe_names = try probe_names.toOwnedSlice(alloc),
        .reg_count = max_reg_used,
        .spill_count = next_spill,
        .choice_count = next_choice,
        .output_reg = out_reg,
    };
}

test "K1 SSRA allocates gyroid + CSG with zero spills and shortens via 2-bit choice trace" {
    const alloc = std.testing.allocator;
    var vm = std.StringHashMap(u32).init(alloc);
    defer vm.deinit();
    try vm.put("x", 0);
    try vm.put("y", 1);
    try vm.put("z", 2);

    const gyroid_text = "r_intersect(abs_smooth(sin(0.5*x)*cos(0.5*y) + sin(0.5*y)*cos(0.5*z) + sin(0.5*z)*cos(0.5*x), 1e-4) - 0.35, min(abs_smooth(x, 1e-3) - 10.0, abs_smooth(y, 1e-3) - 10.0))";
    var expr = try autodiff.compileExpressionWithContext(alloc, gyroid_text, .field, &vm);
    defer expr.deinit();

    var dag = try SsaDag.fromExpression(alloc, &expr);
    defer dag.deinit();

    var tape = try compileFromDag(alloc, &dag, 16);
    defer tape.deinit();

    try std.testing.expectEqual(@as(u16, 0), tape.spill_count);
    try std.testing.expect(tape.reg_count <= 16);

    const p = [_]f64{ 1.7, -2.3, 0.9 };
    try std.testing.expectApproxEqAbs(expr.evalScalar(&p), tape.evalScalar(&p), 1e-12);

    // Choice-trace shortening on x in [0, 1], y in [20, 21] where min(abs(x)-10, abs(y)-10) chooses LHS!
    const choices = try alloc.alloc(ChoiceDecision, tape.choice_count);
    defer alloc.free(choices);
    const box = [3]Interval{ Interval.init(0.0, 1.0), Interval.init(20.0, 21.0), Interval.init(0.0, 1.0) };
    const iv = tape.evalIntervalWithTrace(&box, choices);
    try std.testing.expect(iv.min <= iv.max);

    const short_buf = try alloc.alloc(RegClause, tape.clauses.len);
    defer alloc.free(short_buf);
    var cache = ChoiceTraceCache.init(alloc);
    defer cache.deinit();

    const shortened = try cache.getOrShorten(&tape, choices, short_buf);
    try std.testing.expect(shortened.len < tape.clauses.len);

    var short_tape = tape;
    short_tape.clauses = @constCast(shortened);
    const p2 = [_]f64{ 0.5, 20.5, 0.5 };
    try std.testing.expectApproxEqAbs(expr.evalScalar(&p2), short_tape.evalScalar(&p2), 1e-12);
}
