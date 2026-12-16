const std = @import("std");
const autodiff = @import("../autodiff.zig");

pub const INVALID_NODE: u32 = std.math.maxInt(u32);

pub const SsaOp = enum(u8) {
    Const = 0x01,
    Var = 0x02,
    Copy = 0x03,
    Neg = 0x04,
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

    pub fn isCommutative(self: SsaOp) bool {
        return switch (self) {
            .Add, .Mul, .Min, .Max, .RUnion, .RIntersect, .And, .Or => true,
            else => false,
        };
    }

    pub fn arity(self: SsaOp) u8 {
        return switch (self) {
            .Const, .Var, .Probe, .FromId => 0,
            .Copy, .Neg, .Sqr, .Sin, .Cos, .Exp, .Log, .Sqrt, .Abs, .Tan => 1,
            .Add, .Sub, .Mul, .Div, .Pow, .AbsSmooth, .RUnion, .RIntersect, .Lt, .Gt, .And, .Or, .Le, .Ge, .FoldTri, .Min, .Max, .Atan2 => 2,
            .RSmoothUnion, .RSmoothIntersect => 3,
            .FieldSample => 5,
        };
    }
};

pub const SsaNode = struct {
    op: SsaOp,
    a: u32 = INVALID_NODE,
    b: u32 = INVALID_NODE,
    c: u32 = INVALID_NODE,
    d: u32 = INVALID_NODE,
    e: u32 = INVALID_NODE,
    const_val: f64 = 0.0,
    aux_u32: u32 = 0,
    aux_u64: u64 = 0,
    probe_name: ?[]const u8 = null,
};

const HashKey = struct {
    op: u8,
    a: u32,
    b: u32,
    c: u32,
    d: u32,
    e: u32,
    const_bits: u64,
    aux_u32: u32,
    aux_u64: u64,
    probe_hash: u64,
};

pub const SsaDag = struct {
    alloc: std.mem.Allocator,
    nodes: std.ArrayList(SsaNode),
    dedup: std.AutoHashMap(HashKey, u32),
    root: u32 = INVALID_NODE,

    pub fn init(alloc: std.mem.Allocator) SsaDag {
        return .{
            .alloc = alloc,
            .nodes = .empty,
            .dedup = std.AutoHashMap(HashKey, u32).init(alloc),
            .root = INVALID_NODE,
        };
    }

    pub fn deinit(self: *SsaDag) void {
        for (self.nodes.items) |n| {
            if (n.probe_name) |pn| self.alloc.free(pn);
        }
        self.nodes.deinit(self.alloc);
        self.dedup.deinit();
    }

    pub fn addConst(self: *SsaDag, val: f64) !u32 {
        // Canonicalize -0.0 to +0.0
        const v = if (val == 0.0) 0.0 else val;
        const key = HashKey{
            .op = @intFromEnum(SsaOp.Const),
            .a = INVALID_NODE,
            .b = INVALID_NODE,
            .c = INVALID_NODE,
            .d = INVALID_NODE,
            .e = INVALID_NODE,
            .const_bits = @bitCast(v),
            .aux_u32 = 0,
            .aux_u64 = 0,
            .probe_hash = 0,
        };
        if (self.dedup.get(key)) |id| return id;
        const id: u32 = @intCast(self.nodes.items.len);
        try self.nodes.append(self.alloc, .{ .op = .Const, .const_val = v });
        try self.dedup.put(key, id);
        return id;
    }

    pub fn addVar(self: *SsaDag, idx: u32) !u32 {
        const key = HashKey{
            .op = @intFromEnum(SsaOp.Var),
            .a = INVALID_NODE,
            .b = INVALID_NODE,
            .c = INVALID_NODE,
            .d = INVALID_NODE,
            .e = INVALID_NODE,
            .const_bits = 0,
            .aux_u32 = idx,
            .aux_u64 = 0,
            .probe_hash = 0,
        };
        if (self.dedup.get(key)) |id| return id;
        const id: u32 = @intCast(self.nodes.items.len);
        try self.nodes.append(self.alloc, .{ .op = .Var, .aux_u32 = idx });
        try self.dedup.put(key, id);
        return id;
    }

    pub fn addNode(self: *SsaDag, node: SsaNode) !u32 {
        var n = node;
        if (n.op == .Const) return self.addConst(n.const_val);
        if (n.op == .Var) return self.addVar(n.aux_u32);
        if (n.op == .Mul and n.a == n.b and n.a != INVALID_NODE) {
            n.op = .Sqr;
            n.b = INVALID_NODE;
        }
        if (n.op.isCommutative() and n.a > n.b) {
            std.mem.swap(u32, &n.a, &n.b);
        }
        if ((n.op == .RSmoothUnion or n.op == .RSmoothIntersect) and n.a > n.b) {
            std.mem.swap(u32, &n.a, &n.b);
        }

        const p_hash: u64 = if (n.probe_name) |pn| std.hash.Wyhash.hash(0, pn) else 0;
        const key = HashKey{
            .op = @intFromEnum(n.op),
            .a = n.a,
            .b = n.b,
            .c = n.c,
            .d = n.d,
            .e = n.e,
            .const_bits = @bitCast(if (n.const_val == 0.0) @as(f64, 0.0) else n.const_val),
            .aux_u32 = n.aux_u32,
            .aux_u64 = n.aux_u64,
            .probe_hash = p_hash,
        };
        if (self.dedup.get(key)) |id| {
            // Confirm probe string equality if probe
            if (n.probe_name == null or (self.nodes.items[id].probe_name != null and std.mem.eql(u8, n.probe_name.?, self.nodes.items[id].probe_name.?))) {
                return id;
            }
        }
        if (n.probe_name) |pn| {
            n.probe_name = try self.alloc.dupe(u8, pn);
        }
        const id: u32 = @intCast(self.nodes.items.len);
        try self.nodes.append(self.alloc, n);
        try self.dedup.put(key, id);
        return id;
    }

    pub fn fromExpression(alloc: std.mem.Allocator, expr: *const autodiff.Expression) !SsaDag {
        var dag = SsaDag.init(alloc);
        errdefer dag.deinit();

        var stack: std.ArrayList(u32) = .empty;
        defer stack.deinit(alloc);

        for (expr.instructions) |inst| {
            switch (inst) {
                .Const => |c| {
                    try stack.append(alloc, try dag.addConst(c));
                },
                .Var => |idx| {
                    try stack.append(alloc, try dag.addVar(idx));
                },
                .Probe => |name| {
                    const id = try dag.addNode(.{ .op = .Probe, .probe_name = name });
                    try stack.append(alloc, id);
                },
                .FromId => |tid| {
                    const id = try dag.addNode(.{ .op = .FromId, .aux_u64 = tid });
                    try stack.append(alloc, id);
                },
                .Sin, .Cos, .Exp, .Log, .Sqrt, .Abs, .Tan => {
                    if (stack.items.len < 1) return error.InvalidExpression;
                    const a = stack.pop().?;
                    const op: SsaOp = switch (inst) {
                        .Sin => .Sin,
                        .Cos => .Cos,
                        .Exp => .Exp,
                        .Log => .Log,
                        .Sqrt => .Sqrt,
                        .Abs => .Abs,
                        .Tan => .Tan,
                        else => unreachable,
                    };
                    try stack.append(alloc, try dag.addNode(.{ .op = op, .a = a }));
                },
                .Add, .Sub, .Mul, .Div, .Pow, .AbsSmooth, .RUnion, .RIntersect, .Lt, .Gt, .And, .Or, .Le, .Ge, .FoldTri, .Min, .Max, .Atan2 => {
                    if (stack.items.len < 2) return error.InvalidExpression;
                    const b = stack.pop().?;
                    const a = stack.pop().?;
                    if (inst == .Pow) {
                        const bn = dag.nodes.items[b];
                        if (bn.op == .Const) {
                            if (bn.const_val == 2.0) {
                                try stack.append(alloc, try dag.addNode(.{ .op = .Sqr, .a = a }));
                                continue;
                            } else if (bn.const_val == 0.5) {
                                try stack.append(alloc, try dag.addNode(.{ .op = .Sqrt, .a = a }));
                                continue;
                            } else if (bn.const_val == 1.0) {
                                try stack.append(alloc, a);
                                continue;
                            } else if (bn.const_val == 0.0) {
                                try stack.append(alloc, try dag.addConst(1.0));
                                continue;
                            }
                        }
                    }
                    const op: SsaOp = switch (inst) {
                        .Add => .Add,
                        .Sub => .Sub,
                        .Mul => .Mul,
                        .Div => .Div,
                        .Pow => .Pow,
                        .AbsSmooth => .AbsSmooth,
                        .RUnion => .RUnion,
                        .RIntersect => .RIntersect,
                        .Lt => .Lt,
                        .Gt => .Gt,
                        .And => .And,
                        .Or => .Or,
                        .Le => .Le,
                        .Ge => .Ge,
                        .FoldTri => .FoldTri,
                        .Min => .Min,
                        .Max => .Max,
                        .Atan2 => .Atan2,
                        else => unreachable,
                    };
                    try stack.append(alloc, try dag.addNode(.{ .op = op, .a = a, .b = b }));
                },
                .RSmoothUnion, .RSmoothIntersect => {
                    if (stack.items.len < 3) return error.InvalidExpression;
                    const c = stack.pop().?;
                    const b = stack.pop().?;
                    const a = stack.pop().?;
                    const op: SsaOp = if (inst == .RSmoothUnion) .RSmoothUnion else .RSmoothIntersect;
                    try stack.append(alloc, try dag.addNode(.{ .op = op, .a = a, .b = b, .c = c }));
                },
                .FieldSample => |slot_arg| {
                    if (stack.items.len < 5) return error.InvalidExpression;
                    const e = stack.pop().?;
                    const d = stack.pop().?;
                    const c = stack.pop().?;
                    const b = stack.pop().?;
                    const a = stack.pop().?;
                    try stack.append(alloc, try dag.addNode(.{ .op = .FieldSample, .a = a, .b = b, .c = c, .d = d, .e = e, .aux_u32 = slot_arg }));
                },
            }
        }
        if (stack.items.len != 1) return error.InvalidExpression;
        dag.root = stack.items[0];
        return dag;
    }

    pub fn evalScalar(self: *const SsaDag, vars: []const f64) !f64 {
        if (self.root == INVALID_NODE or self.nodes.items.len == 0) return 0.0;
        const vals = try self.alloc.alloc(f64, self.nodes.items.len);
        defer self.alloc.free(vals);

        for (self.nodes.items, 0..) |n, idx| {
            vals[idx] = switch (n.op) {
                .Const => n.const_val,
                .Var => if (n.aux_u32 < vars.len) vars[n.aux_u32] else 0.0,
                .Copy => vals[n.a],
                .Neg => -vals[n.a],
                .Sqr => vals[n.a] * vals[n.a],
                .Add => vals[n.a] + vals[n.b],
                .Sub => vals[n.a] - vals[n.b],
                .Mul => vals[n.a] * vals[n.b],
                .Div => vals[n.a] / vals[n.b],
                .Pow => std.math.pow(f64, vals[n.a], vals[n.b]),
                .Sin => @sin(vals[n.a]),
                .Cos => @cos(vals[n.a]),
                .Exp => @exp(vals[n.a]),
                .Log => if (vals[n.a] > 0.0) @log(vals[n.a]) else std.math.nan(f64),
                .Sqrt => if (vals[n.a] >= 0.0) @sqrt(vals[n.a]) else std.math.nan(f64),
                .AbsSmooth => @sqrt(vals[n.a] * vals[n.a] + vals[n.b] * vals[n.b]),
                .Abs => @abs(vals[n.a]),
                .RUnion => blk: {
                    const u = vals[n.a];
                    const v = vals[n.b];
                    break :blk u + v - @sqrt(u * u + v * v);
                },
                .RIntersect => blk: {
                    const u = vals[n.a];
                    const v = vals[n.b];
                    break :blk u + v + @sqrt(u * u + v * v);
                },
                .Min => @min(vals[n.a], vals[n.b]),
                .Max => @max(vals[n.a], vals[n.b]),
                .Tan => @tan(vals[n.a]),
                .Atan2 => std.math.atan2(vals[n.a], vals[n.b]),
                .Lt => if (vals[n.a] < vals[n.b]) 1.0 else 0.0,
                .Gt => if (vals[n.a] > vals[n.b]) 1.0 else 0.0,
                .Le => if (vals[n.a] <= vals[n.b]) 1.0 else 0.0,
                .Ge => if (vals[n.a] >= vals[n.b]) 1.0 else 0.0,
                .And => if (vals[n.a] != 0.0 and vals[n.b] != 0.0) 1.0 else 0.0,
                .Or => if (vals[n.a] != 0.0 or vals[n.b] != 0.0) 1.0 else 0.0,
                .RSmoothUnion => blk: {
                    const u = vals[n.a];
                    const v = vals[n.b];
                    const k = vals[n.c];
                    if (k <= 1e-15) break :blk @min(u, v);
                    const m = @min(u, v);
                    break :blk m - k * @log(@exp(-(u - m) / k) + @exp(-(v - m) / k));
                },
                .RSmoothIntersect => blk: {
                    const u = -vals[n.a];
                    const v = -vals[n.b];
                    const k = vals[n.c];
                    if (k <= 1e-15) break :blk -@min(u, v);
                    const m = @min(u, v);
                    break :blk -(m - k * @log(@exp(-(u - m) / k) + @exp(-(v - m) / k)));
                },
                .FoldTri => blk: {
                    const xv = vals[n.a];
                    const pv = @max(1e-12, vals[n.b]);
                    const u = @mod(xv, pv);
                    break :blk if (u <= 0.5 * pv) u else pv - u;
                },
                .FieldSample => autodiff.sampleFieldTrilinearScalar(@intFromFloat(@max(0.0, vals[n.a])), vals[n.b], vals[n.c], vals[n.d], vals[n.e]),
                .Probe => if (n.probe_name) |pn| (autodiff.getProbeValue(pn) orelse 0.0) else 0.0,
                .FromId => 0.0,
            };
        }
        return vals[self.root];
    }
};

test "SsaDag deduplicates commutative & repeated expressions preserving extractThinShellCandidates" {
    const alloc = std.testing.allocator;
    var vm = std.StringHashMap(u32).init(alloc);
    defer vm.deinit();
    try vm.put("x", 0);
    try vm.put("y", 1);
    try vm.put("z", 2);

    var expr = try autodiff.compileExpressionWithContext(alloc, "r_intersect(abs_smooth(sin(x)*cos(y) + sin(y)*cos(z), 1e-4) - 0.3, (x*x + y*y) - (y*y + x*x) + z*z - 10)", .field, &vm);
    defer expr.deinit();

    // Preserves extractThinShellCandidates
    const cands = try expr.extractThinShellCandidates(alloc);
    defer {
        for (cands) |*c| c.deinit();
        alloc.free(cands);
    }
    try std.testing.expect(cands.len >= 1);

    var dag = try SsaDag.fromExpression(alloc, &expr);
    defer dag.deinit();

    // x*x and y*y are hash-consed across the repeated subexpressions
    try std.testing.expect(dag.nodes.items.len < expr.instructions.len);

    const p = [_]f64{ 1.2, -0.7, 2.3 };
    try std.testing.expectApproxEqAbs(expr.evalScalar(&p), try dag.evalScalar(&p), 1e-12);
}
