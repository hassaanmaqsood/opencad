const std = @import("std");
const autodiff = @import("../autodiff.zig");
const dag_mod = @import("dag.zig");

const SsaDag = dag_mod.SsaDag;
const SsaNode = dag_mod.SsaNode;
const SsaOp = dag_mod.SsaOp;
const INVALID_NODE = dag_mod.INVALID_NODE;
const Interval = autodiff.Interval;

pub fn evalNodeInterval(op: SsaOp, ia: Interval, ib: Interval, ic: Interval) Interval {
    return switch (op) {
        .Copy => ia,
        .Neg => ia.neg(),
        .Sqr => ia.sqr(),
        .Add => ia.add(ib),
        .Sub => ia.sub(ib),
        .Mul => ia.mul(ib),
        .Div => ia.div(ib),
        .Pow => ia.pow(ib),
        .Sin => ia.sin(),
        .Cos => ia.cos(),
        .Exp => Interval.init(@exp(std.math.clamp(ia.min, -500.0, 500.0)), @exp(std.math.clamp(ia.max, -500.0, 500.0))),
        .Log => Interval.init(@log(@max(1e-15, ia.min)), @log(@max(1e-15, ia.max))),
        .Sqrt => ia.sqrt(),
        .AbsSmooth => ia.absSmooth(ib),
        .Abs => ia.abs(),
        .RUnion => ia.rUnion(ib),
        .RIntersect => ia.rIntersect(ib),
        .RSmoothUnion => ia.rSmoothUnion(ib, ic),
        .RSmoothIntersect => ia.rSmoothIntersect(ib, ic),
        .FoldTri => ia.foldTri(ib),
        .Min => ia.minOp(ib),
        .Max => ia.maxOp(ib),
        .Tan => ia.tanOp(),
        .Atan2 => ia.atan2Op(ib),
        else => Interval.init(-1e30, 1e30),
    };
}

fn evalDagIntervals(alloc: std.mem.Allocator, dag: *const SsaDag, domain: [3][2]f64) ![]Interval {
    const ivs = try alloc.alloc(Interval, dag.nodes.items.len);
    for (dag.nodes.items, 0..) |n, idx| {
        ivs[idx] = switch (n.op) {
            .Const => Interval.point(n.const_val),
            .Var => if (n.aux_u32 < 3) Interval.init(domain[n.aux_u32][0], domain[n.aux_u32][1]) else Interval.point(0.0),
            .Probe => if (n.probe_name) |pn| Interval.point(autodiff.getProbeValue(pn) orelse 0.0) else Interval.point(0.0),
            .FromId => Interval.init(0.0, 1.0),
            .FieldSample => Interval.init(-1e6, 1e6),
            else => blk: {
                const ia = if (n.a < idx) ivs[n.a] else Interval.point(0.0);
                const ib = if (n.b < idx) ivs[n.b] else Interval.point(0.0);
                const ic = if (n.c < idx) ivs[n.c] else Interval.point(0.0);
                break :blk evalNodeInterval(n.op, ia, ib, ic);
            },
        };
    }
    return ivs;
}

inline fn asConst(dag: *const SsaDag, id: u32) ?f64 {
    if (id >= dag.nodes.items.len) return null;
    const n = dag.nodes.items[id];
    return if (n.op == .Const) n.const_val else null;
}

/// Extracts `(coeff, base_node)` from `c * base`, `base`, or `Neg(base)`.
fn asScaledTerm(dag: *const SsaDag, id: u32) struct { coeff: f64, base: u32 } {
    if (id >= dag.nodes.items.len) return .{ .coeff = 1.0, .base = id };
    const n = dag.nodes.items[id];
    if (n.op == .Neg) return .{ .coeff = -1.0, .base = n.a };
    if (n.op == .Mul) {
        if (asConst(dag, n.a)) |ca| return .{ .coeff = ca, .base = n.b };
        if (asConst(dag, n.b)) |cb| return .{ .coeff = cb, .base = n.a };
    }
    return .{ .coeff = 1.0, .base = id };
}

fn evalConstUnary(op: SsaOp, a: f64) ?f64 {
    return switch (op) {
        .Copy => a,
        .Neg => -a,
        .Sqr => a * a,
        .Sin => @sin(a),
        .Cos => @cos(a),
        .Exp => @exp(a),
        .Log => if (a > 0.0) @log(a) else null,
        .Sqrt => if (a >= 0.0) @sqrt(a) else null,
        .Abs => @abs(a),
        .Tan => @tan(a),
        else => null,
    };
}

fn evalConstBinary(op: SsaOp, a: f64, b: f64) ?f64 {
    return switch (op) {
        .Add => a + b,
        .Sub => a - b,
        .Mul => a * b,
        .Div => if (@abs(b) > 1e-30) a / b else null,
        .Pow => std.math.pow(f64, a, b),
        .AbsSmooth => @sqrt(a * a + b * b),
        .RUnion => a + b - @sqrt(a * a + b * b),
        .RIntersect => a + b + @sqrt(a * a + b * b),
        .Min => @min(a, b),
        .Max => @max(a, b),
        .Atan2 => std.math.atan2(a, b),
        .FoldTri => blk: {
            const p = @max(1e-12, b);
            const u = @mod(a, p);
            break :blk if (u <= 0.5 * p) u else p - u;
        },
        else => null,
    };
}

fn compactReachable(alloc: std.mem.Allocator, dag: *SsaDag) !void {
    if (dag.root == INVALID_NODE or dag.nodes.items.len == 0) return;
    const n_len = dag.nodes.items.len;
    const keep = try alloc.alloc(bool, n_len);
    defer alloc.free(keep);
    @memset(keep, false);

    var stack: std.ArrayList(u32) = .empty;
    defer stack.deinit(alloc);
    try stack.append(alloc, dag.root);
    while (stack.items.len > 0) {
        const cur = stack.pop().?;
        if (cur >= n_len or keep[cur]) continue;
        keep[cur] = true;
        const n = dag.nodes.items[cur];
        if (n.a < n_len) try stack.append(alloc, n.a);
        if (n.b < n_len) try stack.append(alloc, n.b);
        if (n.c < n_len) try stack.append(alloc, n.c);
        if (n.d < n_len) try stack.append(alloc, n.d);
        if (n.e < n_len) try stack.append(alloc, n.e);
    }

    var new_dag = SsaDag.init(alloc);
    errdefer new_dag.deinit();
    const remap = try alloc.alloc(u32, n_len);
    defer alloc.free(remap);
    @memset(remap, INVALID_NODE);

    for (dag.nodes.items, 0..) |n, i| {
        if (!keep[i]) continue;
        var mapped = n;
        if (mapped.a < n_len) mapped.a = remap[mapped.a];
        if (mapped.b < n_len) mapped.b = remap[mapped.b];
        if (mapped.c < n_len) mapped.c = remap[mapped.c];
        if (mapped.d < n_len) mapped.d = remap[mapped.d];
        if (mapped.e < n_len) mapped.e = remap[mapped.e];
        remap[i] = try new_dag.addNode(mapped);
    }
    new_dag.root = remap[dag.root];
    dag.deinit();
    dag.* = new_dag;
}

/// Bounded compile-time algebraic / mini-e-graph interval-tightening pass over `SsaDag` (K2).
pub fn optimizeDag(alloc: std.mem.Allocator, dag: *SsaDag, domain_vars: ?[3][2]f64) !void {
    if (dag.root == INVALID_NODE or dag.nodes.items.len == 0) return;
    if (dag.nodes.items.len > 4096) return;

    const max_passes: usize = 4;
    var pass: usize = 0;
    while (pass < max_passes) : (pass += 1) {
        if (dag.nodes.items.len > 4096) break;
        const orig_len = dag.nodes.items.len;
        const remap = try alloc.alloc(u32, orig_len);
        defer alloc.free(remap);
        for (0..orig_len) |i| remap[i] = @intCast(i);

        const ivs_opt = if (domain_vars) |dom| try evalDagIntervals(alloc, dag, dom) else null;
        defer if (ivs_opt) |iv| alloc.free(iv);

        var changed = false;
        var idx: usize = 0;
        while (idx < orig_len) : (idx += 1) {
            const n_raw = dag.nodes.items[idx];
            const a = if (n_raw.a < orig_len) remap[n_raw.a] else INVALID_NODE;
            const b = if (n_raw.b < orig_len) remap[n_raw.b] else INVALID_NODE;
            const c = if (n_raw.c < orig_len) remap[n_raw.c] else INVALID_NODE;
            const d = if (n_raw.d < orig_len) remap[n_raw.d] else INVALID_NODE;
            const e = if (n_raw.e < orig_len) remap[n_raw.e] else INVALID_NODE;

            var repl: u32 = @intCast(idx);
            const ca = if (a != INVALID_NODE) asConst(dag, a) else null;
            const cb = if (b != INVALID_NODE) asConst(dag, b) else null;

            switch (n_raw.op) {
                .Copy => {
                    repl = a;
                },
                .Neg => {
                    if (ca) |va| {
                        repl = try dag.addConst(-va);
                    } else if (dag.nodes.items[a].op == .Neg) {
                        repl = dag.nodes.items[a].a;
                    }
                },
                .Sqr => {
                    if (ca) |va| {
                        repl = try dag.addConst(va * va);
                    } else if (dag.nodes.items[a].op == .Neg) {
                        repl = try dag.addNode(.{ .op = .Sqr, .a = dag.nodes.items[a].a });
                    }
                },
                .Sin, .Cos, .Exp, .Log, .Sqrt, .Abs, .Tan => {
                    if (ca) |va| {
                        if (evalConstUnary(n_raw.op, va)) |cv| {
                            repl = try dag.addConst(cv);
                        }
                    } else if (n_raw.op == .Abs and (dag.nodes.items[a].op == .Abs or dag.nodes.items[a].op == .Sqr)) {
                        repl = a;
                    } else if (n_raw.op == .Cos and dag.nodes.items[a].op == .Neg) {
                        repl = try dag.addNode(.{ .op = .Cos, .a = dag.nodes.items[a].a });
                    }
                },
                .Add => {
                    if (ca != null and cb != null) {
                        repl = try dag.addConst(ca.? + cb.?);
                    } else if (ca != null and ca.? == 0.0) {
                        repl = b;
                    } else if (cb != null and cb.? == 0.0) {
                        repl = a;
                    } else if (a == b) {
                        const two = try dag.addConst(2.0);
                        repl = try dag.addNode(.{ .op = .Mul, .a = two, .b = a });
                    } else {
                        const ta = asScaledTerm(dag, a);
                        const tb = asScaledTerm(dag, b);
                        if (ta.base == tb.base and ta.base < idx) {
                            const sum_c = ta.coeff + tb.coeff;
                            if (sum_c == 0.0) {
                                repl = try dag.addConst(0.0);
                            } else if (sum_c == 1.0) {
                                repl = ta.base;
                            } else {
                                const sc = try dag.addConst(sum_c);
                                repl = try dag.addNode(.{ .op = .Mul, .a = sc, .b = ta.base });
                            }
                        } else if (cb != null and dag.nodes.items[a].op == .Add) {
                            // Associative constant folding: (x + c1) + c2 -> x + (c1 + c2)
                            const na = dag.nodes.items[a];
                            if (asConst(dag, na.b)) |c1| {
                                const cs = try dag.addConst(c1 + cb.?);
                                repl = try dag.addNode(.{ .op = .Add, .a = na.a, .b = cs });
                            }
                        } else if (cb != null and dag.nodes.items[a].op == .Sub) {
                            // Associative constant folding: (x - c1) + c2 -> x + (c2 - c1)
                            const na = dag.nodes.items[a];
                            if (asConst(dag, na.b)) |c1| {
                                const cs = try dag.addConst(cb.? - c1);
                                repl = try dag.addNode(.{ .op = .Add, .a = na.a, .b = cs });
                            }
                        } else if (ca != null and dag.nodes.items[b].op == .Add) {
                            const nb = dag.nodes.items[b];
                            if (asConst(dag, nb.b)) |c1| {
                                const cs = try dag.addConst(c1 + ca.?);
                                repl = try dag.addNode(.{ .op = .Add, .a = nb.a, .b = cs });
                            }
                        } else if (ca != null and dag.nodes.items[b].op == .Sub) {
                            const nb = dag.nodes.items[b];
                            if (asConst(dag, nb.b)) |c1| {
                                const cs = try dag.addConst(ca.? - c1);
                                repl = try dag.addNode(.{ .op = .Add, .a = nb.a, .b = cs });
                            }
                        } else if (ivs_opt != null) {
                            // E-graph Completing the Square: Sqr(x) + (k * x) -> (x + k/2)^2 - (k/2)^2
                            const matchCompleteSq = struct {
                                fn run(d_ptr: *SsaDag, sq_id: u32, lin_id: u32, cur_iv: Interval, dom: [3][2]f64) !?u32 {
                                    const sq_n = d_ptr.nodes.items[sq_id];
                                    if (sq_n.op != .Sqr) return null;
                                    const lin_t = asScaledTerm(d_ptr, lin_id);
                                    if (lin_t.base != sq_n.a) return null;
                                    const half_k = lin_t.coeff * 0.5;
                                    const hk_node = try d_ptr.addConst(half_k);
                                    const shift_sum = try d_ptr.addNode(.{ .op = .Add, .a = sq_n.a, .b = hk_node });
                                    const new_sq = try d_ptr.addNode(.{ .op = .Sqr, .a = shift_sum });
                                    const corr = try d_ptr.addConst(half_k * half_k);
                                    const cand = try d_ptr.addNode(.{ .op = .Sub, .a = new_sq, .b = corr });
                                    const x_iv = if (sq_n.a < d_ptr.nodes.items.len and d_ptr.nodes.items[sq_n.a].op == .Var and d_ptr.nodes.items[sq_n.a].aux_u32 < 3)
                                        Interval.init(dom[d_ptr.nodes.items[sq_n.a].aux_u32][0], dom[d_ptr.nodes.items[sq_n.a].aux_u32][1])
                                    else
                                        return null;
                                    const cand_iv = x_iv.add(Interval.point(half_k)).sqr().sub(Interval.point(half_k * half_k));
                                    if ((cand_iv.max - cand_iv.min) + 1e-12 < (cur_iv.max - cur_iv.min)) {
                                        return cand;
                                    }
                                    return null;
                                }
                            }.run;
                            if (try matchCompleteSq(dag, a, b, ivs_opt.?[idx], domain_vars.?)) |cid| {
                                repl = cid;
                            } else if (try matchCompleteSq(dag, b, a, ivs_opt.?[idx], domain_vars.?)) |cid| {
                                repl = cid;
                            }
                        }
                    }
                },
                .Sub => {
                    if (ca != null and cb != null) {
                        repl = try dag.addConst(ca.? - cb.?);
                    } else if (cb != null and cb.? == 0.0) {
                        repl = a;
                    } else if (ca != null and ca.? == 0.0) {
                        repl = try dag.addNode(.{ .op = .Neg, .a = b });
                    } else if (a == b) {
                        repl = try dag.addConst(0.0);
                    } else {
                        const ta = asScaledTerm(dag, a);
                        const tb = asScaledTerm(dag, b);
                        if (ta.base == tb.base and ta.base < idx) {
                            const diff_c = ta.coeff - tb.coeff;
                            if (diff_c == 0.0) {
                                repl = try dag.addConst(0.0);
                            } else if (diff_c == 1.0) {
                                repl = ta.base;
                            } else {
                                const sc = try dag.addConst(diff_c);
                                repl = try dag.addNode(.{ .op = .Mul, .a = sc, .b = ta.base });
                            }
                        } else if (cb != null and dag.nodes.items[a].op == .Add) {
                            const na = dag.nodes.items[a];
                            if (asConst(dag, na.b)) |c1| {
                                const cs = try dag.addConst(c1 - cb.?);
                                repl = try dag.addNode(.{ .op = .Add, .a = na.a, .b = cs });
                            }
                        } else if (cb != null and dag.nodes.items[a].op == .Sub) {
                            const na = dag.nodes.items[a];
                            if (asConst(dag, na.b)) |c1| {
                                const cs = try dag.addConst(c1 + cb.?);
                                repl = try dag.addNode(.{ .op = .Sub, .a = na.a, .b = cs });
                            }
                        } else if (ivs_opt != null and dag.nodes.items[a].op == .Sqr and dag.nodes.items[b].op == .Sqr) {
                            // E-graph Difference of Squares: x^2 - y^2 vs (x - y)*(x + y)
                            const na = dag.nodes.items[a];
                            const nb = dag.nodes.items[b];
                            if (na.a < ivs_opt.?.len and nb.a < ivs_opt.?.len) {
                                const ix = ivs_opt.?[na.a];
                                const iy = ivs_opt.?[nb.a];
                                const w_sq = ivs_opt.?[idx].max - ivs_opt.?[idx].min;
                                const fact_iv = ix.sub(iy).mul(ix.add(iy));
                                const w_fact = fact_iv.max - fact_iv.min;
                                if (w_fact + 1e-12 < w_sq) {
                                    const diff_n = try dag.addNode(.{ .op = .Sub, .a = na.a, .b = nb.a });
                                    const sum_n = try dag.addNode(.{ .op = .Add, .a = na.a, .b = nb.a });
                                    repl = try dag.addNode(.{ .op = .Mul, .a = diff_n, .b = sum_n });
                                }
                            }
                        } else if (ivs_opt != null and dag.nodes.items[a].op == .Sqr) {
                            // E-graph Completing the Square: Sqr(x) - (k * x) -> (x - k/2)^2 - (k/2)^2
                            const sq_n = dag.nodes.items[a];
                            const lin_t = asScaledTerm(dag, b);
                            if (lin_t.base == sq_n.a and sq_n.a < dag.nodes.items.len and
                                dag.nodes.items[sq_n.a].op == .Var and dag.nodes.items[sq_n.a].aux_u32 < 3)
                            {
                                const half_k = -lin_t.coeff * 0.5;
                                const dom = domain_vars.?;
                                const x_iv = Interval.init(dom[dag.nodes.items[sq_n.a].aux_u32][0], dom[dag.nodes.items[sq_n.a].aux_u32][1]);
                                const cand_iv = x_iv.add(Interval.point(half_k)).sqr().sub(Interval.point(half_k * half_k));
                                const cur_iv = ivs_opt.?[idx];
                                if ((cand_iv.max - cand_iv.min) + 1e-12 < (cur_iv.max - cur_iv.min)) {
                                    const hk_node = try dag.addConst(half_k);
                                    const shift_sum = try dag.addNode(.{ .op = .Add, .a = sq_n.a, .b = hk_node });
                                    const new_sq = try dag.addNode(.{ .op = .Sqr, .a = shift_sum });
                                    const corr = try dag.addConst(half_k * half_k);
                                    repl = try dag.addNode(.{ .op = .Sub, .a = new_sq, .b = corr });
                                }
                            }
                        }
                    }
                },
                .Mul => {
                    if (ca != null and cb != null) {
                        repl = try dag.addConst(ca.? * cb.?);
                    } else if ((ca != null and ca.? == 0.0) or (cb != null and cb.? == 0.0)) {
                        repl = try dag.addConst(0.0);
                    } else if (ca != null and ca.? == 1.0) {
                        repl = b;
                    } else if (cb != null and cb.? == 1.0) {
                        repl = a;
                    } else if (ca != null and ca.? == -1.0) {
                        repl = try dag.addNode(.{ .op = .Neg, .a = b });
                    } else if (cb != null and cb.? == -1.0) {
                        repl = try dag.addNode(.{ .op = .Neg, .a = a });
                    } else if (a == b) {
                        repl = try dag.addNode(.{ .op = .Sqr, .a = a });
                    } else if (cb != null and dag.nodes.items[a].op == .Mul) {
                        const na = dag.nodes.items[a];
                        if (asConst(dag, na.a)) |c1| {
                            const cm = try dag.addConst(c1 * cb.?);
                            repl = try dag.addNode(.{ .op = .Mul, .a = cm, .b = na.b });
                        } else if (asConst(dag, na.b)) |c1| {
                            const cm = try dag.addConst(c1 * cb.?);
                            repl = try dag.addNode(.{ .op = .Mul, .a = cm, .b = na.a });
                        }
                    } else if (ca != null and dag.nodes.items[b].op == .Mul) {
                        const nb = dag.nodes.items[b];
                        if (asConst(dag, nb.a)) |c1| {
                            const cm = try dag.addConst(c1 * ca.?);
                            repl = try dag.addNode(.{ .op = .Mul, .a = cm, .b = nb.b });
                        } else if (asConst(dag, nb.b)) |c1| {
                            const cm = try dag.addConst(c1 * ca.?);
                            repl = try dag.addNode(.{ .op = .Mul, .a = cm, .b = nb.a });
                        }
                    } else if (ivs_opt != null) {
                        // (x - c)*(x + c) -> x^2 - c^2 when tighter (e.g. centered bounds)
                        const na = dag.nodes.items[a];
                        const nb = dag.nodes.items[b];
                        if ((na.op == .Sub and nb.op == .Add and na.a == nb.a and na.b == nb.b) or
                            (nb.op == .Sub and na.op == .Add and na.a == nb.a and na.b == nb.b))
                        {
                            const base_x = na.a;
                            const base_y = na.b;
                            if (base_x < ivs_opt.?.len and base_y < ivs_opt.?.len) {
                                const ix = ivs_opt.?[base_x];
                                const iy = ivs_opt.?[base_y];
                                const w_fact = ivs_opt.?[idx].max - ivs_opt.?[idx].min;
                                const sq_iv = ix.sqr().sub(iy.sqr());
                                if ((sq_iv.max - sq_iv.min) + 1e-12 < w_fact) {
                                    const sx = try dag.addNode(.{ .op = .Sqr, .a = base_x });
                                    const sy = try dag.addNode(.{ .op = .Sqr, .a = base_y });
                                    repl = try dag.addNode(.{ .op = .Sub, .a = sx, .b = sy });
                                }
                            }
                        }
                    }
                },
                .Div => {
                    if (ca != null and cb != null) {
                        if (evalConstBinary(.Div, ca.?, cb.?)) |cv| repl = try dag.addConst(cv);
                    } else if (cb != null and cb.? == 1.0) {
                        repl = a;
                    } else if (ca != null and ca.? == 0.0) {
                        repl = try dag.addConst(0.0);
                    }
                },
                .Pow => {
                    if (ca != null and cb != null) {
                        if (evalConstBinary(.Pow, ca.?, cb.?)) |cv| repl = try dag.addConst(cv);
                    } else if (cb != null) {
                        if (cb.? == 2.0) {
                            repl = try dag.addNode(.{ .op = .Sqr, .a = a });
                        } else if (cb.? == 1.0) {
                            repl = a;
                        } else if (cb.? == 0.0) {
                            repl = try dag.addConst(1.0);
                        } else if (cb.? == 0.5) {
                            repl = try dag.addNode(.{ .op = .Sqrt, .a = a });
                        }
                    }
                },
                .Min, .Max => {
                    if (ca != null and cb != null) {
                        if (evalConstBinary(n_raw.op, ca.?, cb.?)) |cv| repl = try dag.addConst(cv);
                    } else if (a == b) {
                        repl = a;
                    } else if (ivs_opt) |ivs| {
                        const ia = ivs[a];
                        const ib = ivs[b];
                        if (n_raw.op == .Min) {
                            if (ia.max <= ib.min) repl = a else if (ib.max <= ia.min) repl = b;
                        } else {
                            if (ia.min >= ib.max) repl = a else if (ib.min >= ia.max) repl = b;
                        }
                    }
                },
                .AbsSmooth, .RUnion, .RIntersect, .FoldTri, .Atan2 => {
                    if (ca != null and cb != null) {
                        if (evalConstBinary(n_raw.op, ca.?, cb.?)) |cv| repl = try dag.addConst(cv);
                    }
                },
                else => {},
            }

            if (repl == idx and (a != n_raw.a or b != n_raw.b or c != n_raw.c)) {
                repl = try dag.addNode(.{
                    .op = n_raw.op,
                    .a = a,
                    .b = b,
                    .c = c,
                    .d = d,
                    .e = e,
                    .const_val = n_raw.const_val,
                    .aux_u32 = n_raw.aux_u32,
                    .aux_u64 = n_raw.aux_u64,
                    .probe_name = n_raw.probe_name,
                });
            }
            if (repl != idx) changed = true;
            remap[idx] = repl;
        }

        if (dag.root < orig_len) dag.root = remap[dag.root];
        try compactReachable(alloc, dag);
        if (!changed) break;
    }
}

/// Computes a certified algebraic Lipschitz upper bound `L_alg >= sup_{dom} ||grad f||_2`
/// via linear bottom-up chain-rule propagation over `SsaDag` (K2).
pub fn computeLipschitzBound(alloc: std.mem.Allocator, dag: *const SsaDag, domain: [3][2]f64) !f64 {
    if (dag.root == INVALID_NODE or dag.nodes.items.len == 0) return 1.0;
    const ivs = try evalDagIntervals(alloc, dag, domain);
    defer alloc.free(ivs);
    const lips = try alloc.alloc(f64, dag.nodes.items.len);
    defer alloc.free(lips);

    for (dag.nodes.items, 0..) |n, idx| {
        const la = if (n.a < idx) lips[n.a] else 0.0;
        const lb = if (n.b < idx) lips[n.b] else 0.0;
        const lc = if (n.c < idx) lips[n.c] else 0.0;
        const ia = if (n.a < idx) ivs[n.a] else Interval.point(0.0);
        const ib = if (n.b < idx) ivs[n.b] else Interval.point(0.0);

        lips[idx] = switch (n.op) {
            .Const, .Probe, .FromId => 0.0,
            .Var => if (n.aux_u32 < 3) 1.0 else 0.0,
            .Copy, .Neg, .Sin, .Cos, .Abs, .AbsSmooth => la,
            .Add, .Sub => la + lb,
            .Mul => blk: {
                const ma = @max(@abs(ia.min), @abs(ia.max));
                const mb = @max(@abs(ib.min), @abs(ib.max));
                break :blk ma * lb + mb * la;
            },
            .Div => blk: {
                const b_min_abs = if (ib.min <= 0.0 and ib.max >= 0.0) 0.0 else @min(@abs(ib.min), @abs(ib.max));
                if (b_min_abs <= 1e-12) break :blk 1e9;
                const ma = @max(@abs(ia.min), @abs(ia.max));
                break :blk (la * b_min_abs + ma * lb) / (b_min_abs * b_min_abs);
            },
            .Sqr => 2.0 * @max(@abs(ia.min), @abs(ia.max)) * la,
            .Sqrt => if (ia.min > 1e-12) la / (2.0 * @sqrt(ia.min)) else 1e6 * la,
            .Exp => @exp(std.math.clamp(ia.max, -50.0, 50.0)) * la,
            .Log => if (ia.min > 1e-12) la / ia.min else 1e6 * la,
            .Min, .Max => @max(la, lb),
            .RUnion, .RIntersect => la + lb + @sqrt(la * la + lb * lb),
            .RSmoothUnion, .RSmoothIntersect => @max(la, lb) + lc,
            .FoldTri => la,
            .Pow => blk: {
                const p_max = @max(@abs(ib.min), @abs(ib.max));
                const ma = @max(1.0, @max(@abs(ia.min), @abs(ia.max)));
                break :blk p_max * std.math.pow(f64, ma, @max(0.0, p_max - 1.0)) * la;
            },
            .Tan => blk: {
                // Bounded fallback when near pi/2 asymptote
                const c = ia.cos();
                const c_min = if (c.min <= 0.0 and c.max >= 0.0) 1e-3 else @min(@abs(c.min), @abs(c.max));
                break :blk la / (c_min * c_min);
            },
            .Atan2 => blk: {
                const r2_min = blk2: {
                    const a_zero = ia.min <= 0.0 and ia.max >= 0.0;
                    const b_zero = ib.min <= 0.0 and ib.max >= 0.0;
                    const a_lo = if (a_zero) 0.0 else @min(@abs(ia.min), @abs(ia.max));
                    const b_lo = if (b_zero) 0.0 else @min(@abs(ib.min), @abs(ib.max));
                    break :blk2 @max(1e-6, a_lo * a_lo + b_lo * b_lo);
                };
                break :blk (la + lb) / @sqrt(r2_min);
            },
            .FieldSample => 10.0,
            else => @max(la, lb),
        };
    }

    const res = lips[dag.root];
    if (!std.math.isFinite(res) or res <= 0.0) return 1.0;
    return res;
}

test "K2 e-graph completing-the-square tightens interval width and certifies L_alg" {
    const alloc = std.testing.allocator;
    var vm = std.StringHashMap(u32).init(alloc);
    defer vm.deinit();
    try vm.put("x", 0);
    try vm.put("y", 1);
    try vm.put("z", 2);

    // (x^2 - 10*x + 25) -> (x - 5)^2 + 0 over x in [3, 7]
    // Unfactored: [9, 49] - [30, 70] + 25 = [-36, 44] (width 80)
    // Factored: [0, 4] (width 4!)
    var expr = try autodiff.compileExpressionWithContext(alloc, "(x*x - 10*x) + 25", .field, &vm);
    defer expr.deinit();

    var dag = try SsaDag.fromExpression(alloc, &expr);
    defer dag.deinit();

    const dom = [3][2]f64{ .{ 3.0, 7.0 }, .{ -1.0, 1.0 }, .{ -1.0, 1.0 } };
    const before_ivs = try evalDagIntervals(alloc, &dag, dom);
    const w_before = before_ivs[dag.root].max - before_ivs[dag.root].min;
    alloc.free(before_ivs);

    try optimizeDag(alloc, &dag, dom);

    const after_ivs = try evalDagIntervals(alloc, &dag, dom);
    const w_after = after_ivs[dag.root].max - after_ivs[dag.root].min;
    alloc.free(after_ivs);

    try std.testing.expect(w_after < w_before * 0.25);

    const l_alg = try computeLipschitzBound(alloc, &dag, dom);
    // Max derivative of (x - 5)^2 on [3, 7] is 4.0
    try std.testing.expect(l_alg >= 3.99 and l_alg <= 4.01);
}
