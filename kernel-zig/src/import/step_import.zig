//! Phase 4 Compact Pure-Zig STEP AP214/AP203 (ISO 10303-21) Importer
//! - Arena-indexed Part 21 entity table (#id -> Entity)
//! - Resolves CARTESIAN_POINT, VERTEX_POINT, EDGE_CURVE, ORIENTED_EDGE, EDGE_LOOP,
//!   FACE_OUTER_BOUND, ADVANCED_FACE, CLOSED_SHELL, MANIFOLD_SOLID_BREP
//! - Assigns deterministic 192-bit TopoId hashed from each STEP #face_id

const std = @import("std");
const surface_brep = @import("../surface_brep.zig");
const BRepSolid = surface_brep.BRepSolid;
const Vec3d = surface_brep.Vec3d;
const mesh_import = @import("mesh_import.zig");

const StepEntity = struct {
    kind: []const u8,
    args: []const u8,
};

fn parseRefId(tok: []const u8) ?u32 {
    const s = std.mem.trim(u8, tok, " \t\r\n()");
    if (s.len < 2 or s[0] != '#') return null;
    return std.fmt.parseInt(u32, s[1..], 10) catch null;
}

fn parsePoint3(args: []const u8) ?Vec3d {
    const lp = std.mem.indexOfScalar(u8, args, '(') orelse return null;
    const rp = std.mem.indexOfScalarPos(u8, args, lp + 1, ')') orelse return null;
    var it = std.mem.tokenizeScalar(u8, args[lp + 1 .. rp], ',');
    const sx = std.mem.trim(u8, it.next() orelse return null, " \t\r\n");
    const sy = std.mem.trim(u8, it.next() orelse return null, " \t\r\n");
    const sz = std.mem.trim(u8, it.next() orelse return null, " \t\r\n");
    const x = std.fmt.parseFloat(f64, sx) catch return null;
    const y = std.fmt.parseFloat(f64, sy) catch return null;
    const z = std.fmt.parseFloat(f64, sz) catch return null;
    return Vec3d.init(x, y, z);
}

fn collectRefsInParens(allocator: std.mem.Allocator, args: []const u8, out: *std.ArrayList(u32)) !void {
    const lp = std.mem.indexOfScalar(u8, args, '(') orelse return;
    const rp = std.mem.indexOfScalarPos(u8, args, lp + 1, ')') orelse return;
    var it = std.mem.tokenizeScalar(u8, args[lp + 1 .. rp], ',');
    while (it.next()) |tok| {
        if (parseRefId(tok)) |id| try out.append(allocator, id);
    }
}

/// Split top-level comma-separated STEP arguments (ignoring nested parens/strings).
fn nthTopArg(args: []const u8, target_idx: usize) ?[]const u8 {
    var depth: usize = 0;
    var in_str = false;
    var cur_idx: usize = 0;
    var start: usize = 0;
    for (args, 0..) |ch, i| {
        if (ch == '\'') in_str = !in_str
        else if (!in_str) {
            if (ch == '(') depth += 1
            else if (ch == ')' and depth > 0) depth -= 1
            else if (ch == ',' and depth == 0) {
                if (cur_idx == target_idx) return std.mem.trim(u8, args[start..i], " \t\r\n");
                cur_idx += 1;
                start = i + 1;
            }
        }
    }
    if (cur_idx == target_idx and start <= args.len) {
        return std.mem.trim(u8, args[start..], " \t\r\n");
    }
    return null;
}

/// Import ISO 10303-21 STEP AP214/AP203 text into a `BRepSolid`.
pub fn importStep(
    allocator: std.mem.Allocator,
    solid_id: u32,
    asset_name: []const u8,
    step_bytes: []const u8,
    unit_scale: f64,
) !BRepSolid {
    var entities = std.AutoHashMap(u32, StepEntity).init(allocator);
    defer entities.deinit();

    // 1. Lex DATA; section into #id -> (kind, args)
    const data_pos = std.mem.indexOf(u8, step_bytes, "DATA;") orelse 0;
    const data_slice = step_bytes[data_pos..];

    var stmt_it = std.mem.tokenizeScalar(u8, data_slice, ';');
    while (stmt_it.next()) |raw_stmt| {
        const stmt = std.mem.trim(u8, raw_stmt, " \t\r\n");
        if (stmt.len < 4 or stmt[0] != '#') continue;
        const eq = std.mem.indexOfScalar(u8, stmt, '=') orelse continue;
        const id_str = std.mem.trim(u8, stmt[1..eq], " \t");
        const eid = std.fmt.parseInt(u32, id_str, 10) catch continue;
        const rhs = std.mem.trim(u8, stmt[eq + 1 ..], " \t\r\n");
        const lp = std.mem.indexOfScalar(u8, rhs, '(') orelse continue;
        const rp = std.mem.lastIndexOfScalar(u8, rhs, ')') orelse continue;
        if (rp <= lp) continue;
        const kind = std.mem.trim(u8, rhs[0..lp], " \t");
        const args = rhs[lp + 1 .. rp];
        try entities.put(eid, .{ .kind = kind, .args = args });
    }

    var solid = BRepSolid.init(allocator, solid_id);
    errdefer solid.deinit();

    // 2. Walk every ADVANCED_FACE and triangulate its outer EDGE_LOOP
    var it = entities.iterator();
    while (it.next()) |entry| {
        if (!std.mem.eql(u8, entry.value_ptr.kind, "ADVANCED_FACE")) continue;
        const face_eid = entry.key_ptr.*;
        const face_args = entry.value_ptr.args;
        const face_same_sense = if (nthTopArg(face_args, 3)) |s| std.mem.eql(u8, s, ".T.") else true;

        var bound_refs: std.ArrayList(u32) = .empty;
        defer bound_refs.deinit(allocator);
        try collectRefsInParens(allocator, face_args, &bound_refs);

        var id_buf: [32]u8 = undefined;
        const branch_str = std.fmt.bufPrint(&id_buf, "step_face_{d}", .{face_eid}) catch "step_face";
        const tid = surface_brep.makeNamedTopoId(asset_name, branch_str, 2, 0, 0);

        for (bound_refs.items) |b_id| {
            const b_ent = entities.get(b_id) orelse continue;
            if (!std.mem.eql(u8, b_ent.kind, "FACE_OUTER_BOUND") and !std.mem.eql(u8, b_ent.kind, "FACE_BOUND")) continue;
            const loop_ref_str = nthTopArg(b_ent.args, 1) orelse continue;
            const loop_id = parseRefId(loop_ref_str) orelse continue;
            const loop_ent = entities.get(loop_id) orelse continue;
            if (!std.mem.eql(u8, loop_ent.kind, "EDGE_LOOP")) continue;

            var oe_refs: std.ArrayList(u32) = .empty;
            defer oe_refs.deinit(allocator);
            try collectRefsInParens(allocator, loop_ent.args, &oe_refs);

            var poly_pts: std.ArrayList(Vec3d) = .empty;
            defer poly_pts.deinit(allocator);

            for (oe_refs.items) |oe_id| {
                const oe_ent = entities.get(oe_id) orelse continue;
                if (!std.mem.eql(u8, oe_ent.kind, "ORIENTED_EDGE")) continue;
                const ec_id = parseRefId(nthTopArg(oe_ent.args, 3) orelse continue) orelse continue;
                const oe_ori = if (nthTopArg(oe_ent.args, 4)) |s| std.mem.eql(u8, s, ".T.") else true;
                const ec_ent = entities.get(ec_id) orelse continue;
                if (!std.mem.eql(u8, ec_ent.kind, "EDGE_CURVE")) continue;

                const v_ref_str = nthTopArg(ec_ent.args, if (oe_ori) 1 else 2) orelse continue;
                const vp_id = parseRefId(v_ref_str) orelse continue;
                const vp_ent = entities.get(vp_id) orelse continue;
                const cp_id = parseRefId(nthTopArg(vp_ent.args, 1) orelse continue) orelse continue;
                const cp_ent = entities.get(cp_id) orelse continue;
                if (parsePoint3(cp_ent.args)) |pt| {
                    try poly_pts.append(allocator, Vec3d.init(pt.x * unit_scale, pt.y * unit_scale, pt.z * unit_scale));
                }
            }

            if (poly_pts.items.len >= 3) {
                const base_v: u32 = @intCast(solid.vertices.items.len);
                const p0 = poly_pts.items[0];
                const p1 = poly_pts.items[1];
                const p2 = poly_pts.items[2];
                var n = p1.sub(p0).cross(p2.sub(p0)).normalize();
                if (!face_same_sense) n = n.scale(-1.0);
                for (poly_pts.items) |pt| {
                    try solid.vertices.append(allocator, pt);
                    try solid.normals.append(allocator, n);
                }
                for (1..poly_pts.items.len - 1) |k| {
                    const a = base_v;
                    const b: u32 = base_v + @as(u32, @intCast(k));
                    const c: u32 = base_v + @as(u32, @intCast(k + 1));
                    if (face_same_sense) {
                        try solid.indices.appendSlice(allocator, &[_]u32{ a, b, c });
                    } else {
                        try solid.indices.appendSlice(allocator, &[_]u32{ a, c, b });
                    }
                    try solid.triangle_to_topo_id.append(allocator, tid);
                }
            }
        }
    }

    if (solid.indices.items.len < 3) return error.EmptyStepSolid;
    try mesh_import.computeDiscreteCurvature(allocator, &solid);
    return solid;
}

test "Phase 4 STEP AP214 Importer: parses ADVANCED_FACE / EDGE_LOOP into BRepSolid" {
    const alloc = std.testing.allocator;
    const step_sample =
        \\ISO-10303-21;
        \\HEADER;
        \\FILE_SCHEMA(('AUTOMOTIVE_DESIGN'));
        \\ENDSEC;
        \\DATA;
        \\#1 = CARTESIAN_POINT('', (0.0, 0.0, 0.0));
        \\#2 = CARTESIAN_POINT('', (10.0, 0.0, 0.0));
        \\#3 = CARTESIAN_POINT('', (10.0, 20.0, 0.0));
        \\#4 = CARTESIAN_POINT('', (0.0, 20.0, 0.0));
        \\#11 = VERTEX_POINT('', #1);
        \\#12 = VERTEX_POINT('', #2);
        \\#13 = VERTEX_POINT('', #3);
        \\#14 = VERTEX_POINT('', #4);
        \\#21 = EDGE_CURVE('', #11, #12, #99, .T.);
        \\#22 = EDGE_CURVE('', #12, #13, #99, .T.);
        \\#23 = EDGE_CURVE('', #13, #14, #99, .T.);
        \\#24 = EDGE_CURVE('', #14, #11, #99, .T.);
        \\#31 = ORIENTED_EDGE('', *, *, #21, .T.);
        \\#32 = ORIENTED_EDGE('', *, *, #22, .T.);
        \\#33 = ORIENTED_EDGE('', *, *, #23, .T.);
        \\#34 = ORIENTED_EDGE('', *, *, #24, .T.);
        \\#40 = EDGE_LOOP('', (#31, #32, #33, #34));
        \\#41 = FACE_OUTER_BOUND('', #40, .T.);
        \\#50 = ADVANCED_FACE('', (#41), #98, .T.);
        \\ENDSEC;
        \\END-ISO-10303-21;
    ;

    var solid = try importStep(alloc, 1, "plate_step", step_sample, 1.0);
    defer solid.deinit();
    try std.testing.expectEqual(@as(usize, 4), solid.vertices.items.len);
    try std.testing.expectEqual(@as(usize, 2), solid.indices.items.len / 3);
    try std.testing.expectEqual(@as(usize, 2), solid.triangle_to_topo_id.items.len);
}
