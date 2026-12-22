//! Exact Triangle-Mesh Section Slicer, Scanline Cross-Hatching, Technical Section SVG/DXF,
//! and 2D Signed Distance Field F(x,y,z) Slice Evaluator.

const std = @import("std");
const HlrMod = @import("mod.zig");
const surface_brep = @import("../surface_brep.zig");
const nurbs = @import("../geom/nurbs.zig");

const Vec3 = HlrMod.Vec3;

pub const SectionSeg2D = struct {
    u0: f64,
    v0: f64,
    u1: f64,
    v1: f64,
};

pub const SectionSliceResult = struct {
    basis: HlrMod.ViewBasis,
    origin: Vec3,
    outline: std.ArrayList(SectionSeg2D),
    hatch: std.ArrayList(SectionSeg2D),
    background: std.ArrayList(HlrMod.HlrSeg),

    pub fn deinit(self: *SectionSliceResult, alloc: std.mem.Allocator) void {
        self.outline.deinit(alloc);
        self.hatch.deinit(alloc);
        self.background.deinit(alloc);
    }
};

inline fn normalizeNormal(raw: [3]f64) Vec3 {
    const len = @sqrt(raw[0] * raw[0] + raw[1] * raw[1] + raw[2] * raw[2]);
    if (len > 1e-12 and std.math.isFinite(len)) {
        return .{ .x = raw[0] / len, .y = raw[1] / len, .z = raw[2] / len };
    }
    return .{ .x = 0.0, .y = 0.0, .z = 1.0 };
}

inline fn projectLocal2D(basis: HlrMod.ViewBasis, origin: Vec3, p: Vec3) struct { u: f64, v: f64 } {
    const d = p.sub(origin);
    return .{
        .u = d.dot(basis.right),
        .v = d.dot(basis.up),
    };
}

/// Symbolic perturbation keeps every non-coplanar vertex strictly above or below d=0,
/// guaranteeing watertight even-odd parity loops with zero duplicate or degenerate cuts.
inline fn signedHeightPerturbed(p: Vec3, origin: Vec3, n: Vec3) f64 {
    const d = p.sub(origin).dot(n);
    if (@abs(d) < 1e-9) return 1e-9;
    return d;
}

/// Slices a closed triangle mesh with plane `(origin, normal)` and projects cut segments
/// onto the plane's orthonormal `(right, up)` 2D frame.
pub fn sliceMeshByPlane(
    alloc: std.mem.Allocator,
    positions: []const f32,
    indices: []const u32,
    origin_in: [3]f64,
    normal_in: [3]f64,
) !struct { basis: HlrMod.ViewBasis, origin: Vec3, outline: std.ArrayList(SectionSeg2D) } {
    const origin = Vec3{ .x = origin_in[0], .y = origin_in[1], .z = origin_in[2] };
    const n = normalizeNormal(normal_in);
    const basis = HlrMod.ViewBasis.fromDir(n);

    var outline: std.ArrayList(SectionSeg2D) = .empty;
    errdefer outline.deinit(alloc);

    const n_verts = positions.len / 3;
    const n_tris = indices.len / 3;

    var t: usize = 0;
    while (t < n_tris) : (t += 1) {
        const idx0 = indices[t * 3 + 0];
        const idx1 = indices[t * 3 + 1];
        const idx2 = indices[t * 3 + 2];
        if (idx0 >= n_verts or idx1 >= n_verts or idx2 >= n_verts) continue;

        const pts = [3]Vec3{
            .{ .x = positions[idx0 * 3 + 0], .y = positions[idx0 * 3 + 1], .z = positions[idx0 * 3 + 2] },
            .{ .x = positions[idx1 * 3 + 0], .y = positions[idx1 * 3 + 1], .z = positions[idx1 * 3 + 2] },
            .{ .x = positions[idx2 * 3 + 0], .y = positions[idx2 * 3 + 1], .z = positions[idx2 * 3 + 2] },
        };
        const ds = [3]f64{
            signedHeightPerturbed(pts[0], origin, n),
            signedHeightPerturbed(pts[1], origin, n),
            signedHeightPerturbed(pts[2], origin, n),
        };

        var cross_pts: [2]Vec3 = undefined;
        var cross_cnt: usize = 0;

        inline for (0..3) |e_idx| {
            const a = e_idx;
            const b = (e_idx + 1) % 3;
            if ((ds[a] > 0.0 and ds[b] < 0.0) or (ds[a] < 0.0 and ds[b] > 0.0)) {
                if (cross_cnt < 2) {
                    const alpha = ds[a] / (ds[a] - ds[b]);
                    cross_pts[cross_cnt] = .{
                        .x = pts[a].x + alpha * (pts[b].x - pts[a].x),
                        .y = pts[a].y + alpha * (pts[b].y - pts[a].y),
                        .z = pts[a].z + alpha * (pts[b].z - pts[a].z),
                    };
                    cross_cnt += 1;
                }
            }
        }

        if (cross_cnt == 2) {
            const p0 = projectLocal2D(basis, origin, cross_pts[0]);
            const p1 = projectLocal2D(basis, origin, cross_pts[1]);
            const du = p1.u - p0.u;
            const dv = p1.v - p0.v;
            if (du * du + dv * dv > 1e-12) {
                try outline.append(alloc, .{
                    .u0 = p0.u,
                    .v0 = p0.v,
                    .u1 = p1.u,
                    .v1 = p1.v,
                });
            }
        }
    }

    return .{ .basis = basis, .origin = origin, .outline = outline };
}

/// Scanline even-odd cross-hatching strictly clipped inside the sliced contour polygon(s).
pub fn generateClippedHatch(
    alloc: std.mem.Allocator,
    outline: []const SectionSeg2D,
    spacing_in: f64,
    angle_deg: f64,
) !std.ArrayList(SectionSeg2D) {
    var hatch: std.ArrayList(SectionSeg2D) = .empty;
    errdefer hatch.deinit(alloc);
    if (outline.len < 2) return hatch;

    const spacing = @max(0.05, spacing_in);
    const rad = angle_deg * std.math.pi / 180.0;
    const ca = @cos(rad);
    const sa = @sin(rad);

    // Rotate outline segments by -angle so hatch lines become horizontal scanlines t = const.
    const RotSeg = struct { s0: f64, t0: f64, s1: f64, t1: f64 };
    var rot_segs = try alloc.alloc(RotSeg, outline.len);
    defer alloc.free(rot_segs);

    var min_t: f64 = 1e300;
    var max_t: f64 = -1e300;
    for (outline, 0..) |seg, idx| {
        const s0 = seg.u0 * ca + seg.v0 * sa;
        const t0 = -seg.u0 * sa + seg.v0 * ca;
        const s1 = seg.u1 * ca + seg.v1 * sa;
        const t1 = -seg.u1 * sa + seg.v1 * ca;
        rot_segs[idx] = .{ .s0 = s0, .t0 = t0, .s1 = s1, .t1 = t1 };
        min_t = @min(min_t, @min(t0, t1));
        max_t = @max(max_t, @max(t0, t1));
    }

    if (!(max_t > min_t)) return hatch;

    const raw_steps = (max_t - min_t) / spacing;
    const effective_spacing = if (raw_steps > 2000.0) (max_t - min_t) / 2000.0 else spacing;

    var crossings: std.ArrayList(f64) = .empty;
    defer crossings.deinit(alloc);

    const k_start: i64 = @intFromFloat(@ceil(min_t / effective_spacing));
    const k_end: i64 = @intFromFloat(@floor(max_t / effective_spacing));
    var k: i64 = k_start;
    while (k <= k_end) : (k += 1) {
        const t_scan = @as(f64, @floatFromInt(k)) * effective_spacing + 1e-7 * effective_spacing;
        crossings.clearRetainingCapacity();

        for (rot_segs) |rs| {
            // Strict half-open scanline rule eliminates vertex double-counting on closed loops.
            const cond_up = (rs.t0 <= t_scan and t_scan < rs.t1);
            const cond_dn = (rs.t1 <= t_scan and t_scan < rs.t0);
            if (cond_up or cond_dn) {
                const alpha = (t_scan - rs.t0) / (rs.t1 - rs.t0);
                const s_hit = rs.s0 + alpha * (rs.s1 - rs.s0);
                try crossings.append(alloc, s_hit);
            }
        }

        if (crossings.items.len >= 2) {
            std.mem.sort(f64, crossings.items, {}, struct {
                fn lt(_: void, a: f64, b: f64) bool {
                    return a < b;
                }
            }.lt);

            var pair_idx: usize = 0;
            while (pair_idx + 1 < crossings.items.len) : (pair_idx += 2) {
                const s_a = crossings.items[pair_idx];
                const s_b = crossings.items[pair_idx + 1];
                if (s_b - s_a > 1e-6) {
                    const pu0 = s_a * ca - t_scan * sa;
                    const pv0 = s_a * sa + t_scan * ca;
                    const pu1 = s_b * ca - t_scan * sa;
                    const pv1 = s_b * sa + t_scan * ca;
                    try hatch.append(alloc, .{ .u0 = pu0, .v0 = pv0, .u1 = pu1, .v1 = pv1 });
                }
            }
        }
    }

    return hatch;
}

/// Single-plane Sutherland-Hodgman half-space clipper retaining triangles behind `d <= 0`
/// for projecting un-occluded background edges in technical section views.
fn clipHalfSpaceTriangles(
    alloc: std.mem.Allocator,
    positions: []const f32,
    indices: []const u32,
    origin: Vec3,
    n: Vec3,
) !struct { pos: std.ArrayList(f32), idx: std.ArrayList(u32) } {
    var out_pos: std.ArrayList(f32) = .empty;
    errdefer out_pos.deinit(alloc);
    var out_idx: std.ArrayList(u32) = .empty;
    errdefer out_idx.deinit(alloc);

    const n_verts = positions.len / 3;
    const n_tris = indices.len / 3;

    const appendTri = struct {
        fn add(a_alloc: std.mem.Allocator, p_buf: *std.ArrayList(f32), i_buf: *std.ArrayList(u32), p0: Vec3, p1: Vec3, p2: Vec3) !void {
            const base: u32 = @intCast(p_buf.items.len / 3);
            try p_buf.appendSlice(a_alloc, &[_]f32{
                @floatCast(p0.x), @floatCast(p0.y), @floatCast(p0.z),
                @floatCast(p1.x), @floatCast(p1.y), @floatCast(p1.z),
                @floatCast(p2.x), @floatCast(p2.y), @floatCast(p2.z),
            });
            try i_buf.appendSlice(a_alloc, &[_]u32{ base, base + 1, base + 2 });
        }
    }.add;

    var t: usize = 0;
    while (t < n_tris) : (t += 1) {
        const idx0 = indices[t * 3 + 0];
        const idx1 = indices[t * 3 + 1];
        const idx2 = indices[t * 3 + 2];
        if (idx0 >= n_verts or idx1 >= n_verts or idx2 >= n_verts) continue;

        const v = [3]Vec3{
            .{ .x = positions[idx0 * 3 + 0], .y = positions[idx0 * 3 + 1], .z = positions[idx0 * 3 + 2] },
            .{ .x = positions[idx1 * 3 + 0], .y = positions[idx1 * 3 + 1], .z = positions[idx1 * 3 + 2] },
            .{ .x = positions[idx2 * 3 + 0], .y = positions[idx2 * 3 + 1], .z = positions[idx2 * 3 + 2] },
        };
        const d = [3]f64{
            v[0].sub(origin).dot(n),
            v[1].sub(origin).dot(n),
            v[2].sub(origin).dot(n),
        };

        var poly: [4]Vec3 = undefined;
        var poly_cnt: usize = 0;
        inline for (0..3) |e| {
            const nxt = (e + 1) % 3;
            const in_curr = d[e] <= 1e-6;
            const in_next = d[nxt] <= 1e-6;
            if (in_curr) {
                poly[poly_cnt] = v[e];
                poly_cnt += 1;
            }
            if (in_curr != in_next) {
                const alpha = d[e] / (d[e] - d[nxt]);
                poly[poly_cnt] = .{
                    .x = v[e].x + alpha * (v[nxt].x - v[e].x),
                    .y = v[e].y + alpha * (v[nxt].y - v[e].y),
                    .z = v[e].z + alpha * (v[nxt].z - v[e].z),
                };
                poly_cnt += 1;
            }
        }
        if (poly_cnt >= 3) {
            try appendTri(alloc, &out_pos, &out_idx, poly[0], poly[1], poly[2]);
        }
        if (poly_cnt == 4) {
            try appendTri(alloc, &out_pos, &out_idx, poly[0], poly[2], poly[3]);
        }
    }

    return .{ .pos = out_pos, .idx = out_idx };
}

pub fn computeSectionSlice(
    alloc: std.mem.Allocator,
    positions: []const f32,
    indices: []const u32,
    origin_in: [3]f64,
    normal_in: [3]f64,
    hatch_spacing: f64,
    hatch_angle_deg: f64,
    include_background: bool,
) !SectionSliceResult {
    var sliced = try sliceMeshByPlane(alloc, positions, indices, origin_in, normal_in);
    errdefer sliced.outline.deinit(alloc);

    var hatch = try generateClippedHatch(alloc, sliced.outline.items, hatch_spacing, hatch_angle_deg);
    errdefer hatch.deinit(alloc);

    var bg: std.ArrayList(HlrMod.HlrSeg) = .empty;
    errdefer bg.deinit(alloc);

    if (include_background and positions.len >= 9 and indices.len >= 3) {
        var clipped = try clipHalfSpaceTriangles(alloc, positions, indices, sliced.origin, sliced.basis.dir);
        defer clipped.pos.deinit(alloc);
        defer clipped.idx.deinit(alloc);

        if (clipped.idx.items.len >= 3) {
            var bg_mesh = try HlrMod.PartEdgeMesh.buildFromTessellation(
                alloc,
                clipped.pos.items,
                clipped.idx.items,
                null,
                35.0,
            );
            defer bg_mesh.deinit();

            var raw_bg = try HlrMod.computeHlr(alloc, &bg_mesh, sliced.basis, HlrMod.EDGE_ALL_PART, false);
            defer raw_bg.deinit(alloc);

            const ou = sliced.origin.dot(sliced.basis.right);
            const ov = sliced.origin.dot(sliced.basis.up);
            for (raw_bg.items) |seg| {
                if (seg.layer == .hidden) continue;
                try bg.append(alloc, .{
                    .ax = seg.ax - ou,
                    .ay = seg.ay - ov,
                    .bx = seg.bx - ou,
                    .by = seg.by - ov,
                    .visible = true,
                    .layer = seg.layer,
                });
            }
        }
    }

    return .{
        .basis = sliced.basis,
        .origin = sliced.origin,
        .outline = sliced.outline,
        .hatch = hatch,
        .background = bg,
    };
}

/// Exports a dynamic section view to layered engineering SVG (`background`, `section-hatch`, `section-outline`).
pub fn exportSectionSvg(
    alloc: std.mem.Allocator,
    positions: []const f32,
    indices: []const u32,
    origin_in: [3]f64,
    normal_in: [3]f64,
    hatch_spacing: f64,
    hatch_angle_deg: f64,
    include_background: bool,
    scale: f64,
) ![]u8 {
    var sec = try computeSectionSlice(
        alloc,
        positions,
        indices,
        origin_in,
        normal_in,
        hatch_spacing,
        hatch_angle_deg,
        include_background,
    );
    defer sec.deinit(alloc);

    var minx: f64 = 1e300;
    var maxx: f64 = -1e300;
    var miny: f64 = 1e300;
    var maxy: f64 = -1e300;
    for (sec.outline.items) |s| {
        minx = @min(minx, @min(s.u0, s.u1) * scale);
        maxx = @max(maxx, @max(s.u0, s.u1) * scale);
        miny = @min(miny, @min(s.v0, s.v1) * scale);
        maxy = @max(maxy, @max(s.v0, s.v1) * scale);
    }
    for (sec.background.items) |s| {
        minx = @min(minx, @min(s.ax, s.bx) * scale);
        maxx = @max(maxx, @max(s.ax, s.bx) * scale);
        miny = @min(miny, @min(s.ay, s.by) * scale);
        maxy = @max(maxy, @max(s.ay, s.by) * scale);
    }
    if (minx > maxx) {
        minx = -10;
        maxx = 10;
        miny = -10;
        maxy = 10;
    }

    const pad: f64 = @max(2.0, 0.08 * @max(maxx - minx, maxy - miny));
    const vx = minx - pad;
    const vy = -maxy - pad;
    const vw = (maxx - minx) + 2.0 * pad;
    const vh = (maxy - miny) + 2.0 * pad;

    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(alloc);

    try buf.print(alloc,
        \\<?xml version="1.0" encoding="UTF-8"?>
        \\<svg xmlns="http://www.w3.org/2000/svg" viewBox="{d:.3} {d:.3} {d:.3} {d:.3}" width="{d:.2}mm" height="{d:.2}mm">
        \\  <g id="background" stroke="#A1A1AA" stroke-width="0.25" fill="none" stroke-linecap="round">
        \\
    , .{ vx, vy, vw, vh, vw, vh });
    for (sec.background.items) |s| {
        try buf.print(alloc, "    <line x1=\"{d:.4}\" y1=\"{d:.4}\" x2=\"{d:.4}\" y2=\"{d:.4}\"/>\n", .{
            s.ax * scale, -s.ay * scale, s.bx * scale, -s.by * scale,
        });
    }
    try buf.appendSlice(alloc, "  </g>\n  <g id=\"section-hatch\" stroke=\"#52525B\" stroke-width=\"0.22\" fill=\"none\" stroke-linecap=\"round\">\n");
    for (sec.hatch.items) |s| {
        try buf.print(alloc, "    <line x1=\"{d:.4}\" y1=\"{d:.4}\" x2=\"{d:.4}\" y2=\"{d:.4}\"/>\n", .{
            s.u0 * scale, -s.v0 * scale, s.u1 * scale, -s.v1 * scale,
        });
    }
    try buf.appendSlice(alloc, "  </g>\n  <g id=\"section-outline\" stroke=\"#09090B\" stroke-width=\"0.65\" fill=\"none\" stroke-linecap=\"round\">\n");
    for (sec.outline.items) |s| {
        try buf.print(alloc, "    <line x1=\"{d:.4}\" y1=\"{d:.4}\" x2=\"{d:.4}\" y2=\"{d:.4}\"/>\n", .{
            s.u0 * scale, -s.v0 * scale, s.u1 * scale, -s.v1 * scale,
        });
    }
    try buf.appendSlice(alloc, "  </g>\n</svg>\n");
    return buf.toOwnedSlice(alloc);
}

/// Exports a dynamic section view to AutoCAD R12 DXF with SECTION_OUTLINE, SECTION_HATCH, and BACKGROUND layers.
pub fn exportSectionDxf(
    alloc: std.mem.Allocator,
    positions: []const f32,
    indices: []const u32,
    origin_in: [3]f64,
    normal_in: [3]f64,
    hatch_spacing: f64,
    hatch_angle_deg: f64,
    include_background: bool,
    scale: f64,
) ![]u8 {
    var sec = try computeSectionSlice(
        alloc,
        positions,
        indices,
        origin_in,
        normal_in,
        hatch_spacing,
        hatch_angle_deg,
        include_background,
    );
    defer sec.deinit(alloc);

    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(alloc);
    try buf.appendSlice(alloc,
        \\0
        \\SECTION
        \\2
        \\TABLES
        \\0
        \\TABLE
        \\2
        \\LTYPE
        \\70
        \\1
        \\0
        \\LTYPE
        \\2
        \\CONTINUOUS
        \\70
        \\0
        \\3
        \\Solid line
        \\72
        \\65
        \\73
        \\0
        \\40
        \\0.0
        \\0
        \\ENDTAB
        \\0
        \\TABLE
        \\2
        \\LAYER
        \\70
        \\3
        \\0
        \\LAYER
        \\2
        \\SECTION_OUTLINE
        \\70
        \\0
        \\62
        \\7
        \\6
        \\CONTINUOUS
        \\0
        \\LAYER
        \\2
        \\SECTION_HATCH
        \\70
        \\0
        \\62
        \\8
        \\6
        \\CONTINUOUS
        \\0
        \\LAYER
        \\2
        \\BACKGROUND
        \\70
        \\0
        \\62
        \\9
        \\6
        \\CONTINUOUS
        \\0
        \\ENDTAB
        \\0
        \\ENDSEC
        \\0
        \\SECTION
        \\2
        \\ENTITIES
        \\
    );

    for (sec.background.items) |s| {
        try buf.print(alloc, "0\nLINE\n8\nBACKGROUND\n10\n{d:.6}\n20\n{d:.6}\n30\n0.0\n11\n{d:.6}\n21\n{d:.6}\n31\n0.0\n", .{
            s.ax * scale, s.ay * scale, s.bx * scale, s.by * scale,
        });
    }
    for (sec.hatch.items) |s| {
        try buf.print(alloc, "0\nLINE\n8\nSECTION_HATCH\n10\n{d:.6}\n20\n{d:.6}\n30\n0.0\n11\n{d:.6}\n21\n{d:.6}\n31\n0.0\n", .{
            s.u0 * scale, s.v0 * scale, s.u1 * scale, s.v1 * scale,
        });
    }
    for (sec.outline.items) |s| {
        try buf.print(alloc, "0\nLINE\n8\nSECTION_OUTLINE\n10\n{d:.6}\n20\n{d:.6}\n30\n0.0\n11\n{d:.6}\n21\n{d:.6}\n31\n0.0\n", .{
            s.u0 * scale, s.v0 * scale, s.u1 * scale, s.v1 * scale,
        });
    }

    try buf.appendSlice(alloc, "0\nENDSEC\n0\nEOF\n");
    return buf.toOwnedSlice(alloc);
}

/// Evaluates a 2D signed distance field F(x,y,z) slice on the cutting plane.
/// Header [0..4]: { grid_res, half_u, half_v, max_abs_val }
/// Body [4..]: `grid_res * grid_res` signed scalar values (`<= 0` inside, `> 0` outside).
pub fn evalSdfSliceGrid(
    alloc: std.mem.Allocator,
    solid_h: u64,
    positions: []const f32,
    indices: []const u32,
    origin_in: [3]f64,
    normal_in: [3]f64,
    half_u_in: f64,
    half_v_in: f64,
    grid_res_in: u32,
) ![]f32 {
    const res: usize = std.math.clamp(grid_res_in, 16, 192);
    const half_u: f64 = @max(1.0, half_u_in);
    const half_v: f64 = @max(1.0, half_v_in);
    const origin = Vec3{ .x = origin_in[0], .y = origin_in[1], .z = origin_in[2] };
    const n = normalizeNormal(normal_in);
    const basis = HlrMod.ViewBasis.fromDir(n);

    var out = try alloc.alloc(f32, 4 + res * res);
    errdefer alloc.free(out);

    // Precompute outline only if solid_h == 0 so fallback 2D polygon SDF stays fast.
    var fallback_outline: ?std.ArrayList(SectionSeg2D) = null;
    defer if (fallback_outline) |*o| o.deinit(alloc);
    if (solid_h == 0 and positions.len >= 9 and indices.len >= 3) {
        const sliced = try sliceMeshByPlane(alloc, positions, indices, origin_in, normal_in);
        fallback_outline = sliced.outline;
    }

    var max_abs: f64 = 1e-6;
    const denom: f64 = @floatFromInt(res - 1);

    var iy: usize = 0;
    while (iy < res) : (iy += 1) {
        const tv = (@as(f64, @floatFromInt(iy)) / denom) * 2.0 - 1.0;
        const v_coord = tv * half_v;
        var ix: usize = 0;
        while (ix < res) : (ix += 1) {
            const tu = (@as(f64, @floatFromInt(ix)) / denom) * 2.0 - 1.0;
            const u_coord = tu * half_u;

            var sdf_val: f64 = 1.0;
            if (solid_h != 0) {
                const world_pt = nurbs.Vec3d.init(
                    origin.x + u_coord * basis.right.x + v_coord * basis.up.x,
                    origin.y + u_coord * basis.right.y + v_coord * basis.up.y,
                    origin.z + u_coord * basis.right.z + v_coord * basis.up.z,
                );
                sdf_val = surface_brep.evalSolidSignedDistance(solid_h, world_pt);
            } else if (fallback_outline) |ol| {
                sdf_val = eval2DPolygonSdf(ol.items, u_coord, v_coord);
            }

            if (!std.math.isFinite(sdf_val)) sdf_val = 0.0;
            max_abs = @max(max_abs, @abs(sdf_val));
            out[4 + iy * res + ix] = @floatCast(sdf_val);
        }
    }

    out[0] = @floatFromInt(res);
    out[1] = @floatCast(half_u);
    out[2] = @floatCast(half_v);
    out[3] = @floatCast(max_abs);
    return out;
}

fn eval2DPolygonSdf(segs: []const SectionSeg2D, u: f64, v: f64) f64 {
    if (segs.len == 0) return 1.0;
    var min_d2: f64 = 1e30;
    var inside = false;
    for (segs) |s| {
        const du = s.u1 - s.u0;
        const dv = s.v1 - s.v0;
        const l2 = du * du + dv * dv;
        const t = if (l2 > 1e-18) std.math.clamp(((u - s.u0) * du + (v - s.v0) * dv) / l2, 0.0, 1.0) else 0.0;
        const pu = s.u0 + t * du - u;
        const pv = s.v0 + t * dv - v;
        min_d2 = @min(min_d2, pu * pu + pv * pv);

        if ((s.v0 <= v and v < s.v1) or (s.v1 <= v and v < s.v0)) {
            const hit_u = s.u0 + ((v - s.v0) / (s.v1 - s.v0)) * du;
            if (hit_u > u) inside = !inside;
        }
    }
    const d = @sqrt(min_d2);
    return if (inside) -d else d;
}

// ============================================================================
// Unit Tests
// ============================================================================

fn buildTestBoxMesh(alloc: std.mem.Allocator, hx: f32, hy: f32, hz: f32) !struct { pos: []f32, idx: []u32 } {
    const pos = try alloc.dupe(f32, &[_]f32{
        -hx, -hy, -hz,
        hx,  -hy, -hz,
        hx,  hy,  -hz,
        -hx, hy,  -hz,
        -hx, -hy, hz,
        hx,  -hy, hz,
        hx,  hy,  hz,
        -hx, hy,  hz,
    });
    errdefer alloc.free(pos);
    const idx = try alloc.dupe(u32, &[_]u32{
        0, 2, 1, 0, 3, 2, // -Z
        4, 5, 6, 4, 6, 7, // +Z
        0, 1, 5, 0, 5, 4, // -Y
        2, 3, 7, 2, 7, 6, // +Y
        0, 4, 7, 0, 7, 3, // -X
        1, 2, 6, 1, 6, 5, // +X
    });
    return .{ .pos = pos, .idx = idx };
}

test "Section slicer cuts 10x10x10 box with closed square outline and bounded 45deg hatch" {
    const alloc = std.testing.allocator;
    const box = try buildTestBoxMesh(alloc, 5.0, 5.0, 5.0);
    defer alloc.free(box.pos);
    defer alloc.free(box.idx);

    var sliced = try sliceMeshByPlane(alloc, box.pos, box.idx, .{ 0, 0, 0 }, .{ 0, 0, 1 });
    defer sliced.outline.deinit(alloc);

    try std.testing.expectEqual(@as(usize, 8), sliced.outline.items.len);
    for (sliced.outline.items) |s| {
        try std.testing.expect(@abs(s.u0) <= 5.001 and @abs(s.u1) <= 5.001);
        try std.testing.expect(@abs(s.v0) <= 5.001 and @abs(s.v1) <= 5.001);
    }

    var hatch = try generateClippedHatch(alloc, sliced.outline.items, 2.0, 45.0);
    defer hatch.deinit(alloc);
    try std.testing.expect(hatch.items.len >= 4);
    for (hatch.items) |h| {
        try std.testing.expect(@abs(h.u0) <= 5.001 and @abs(h.u1) <= 5.001);
        try std.testing.expect(@abs(h.v0) <= 5.001 and @abs(h.v1) <= 5.001);
    }
}

test "Section SVG and DXF include outline, hatch, and background layers" {
    const alloc = std.testing.allocator;
    const box = try buildTestBoxMesh(alloc, 8.0, 6.0, 4.0);
    defer alloc.free(box.pos);
    defer alloc.free(box.idx);

    const svg = try exportSectionSvg(alloc, box.pos, box.idx, .{ 0, 0, 0 }, .{ 0, 0, 1 }, 2.0, 45.0, true, 1.0);
    defer alloc.free(svg);
    try std.testing.expect(std.mem.indexOf(u8, svg, "id=\"section-outline\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, svg, "id=\"section-hatch\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, svg, "id=\"background\"") != null);

    const dxf = try exportSectionDxf(alloc, box.pos, box.idx, .{ 0, 0, 0 }, .{ 0, 0, 1 }, 2.0, 45.0, true, 1.0);
    defer alloc.free(dxf);
    try std.testing.expect(std.mem.indexOf(u8, dxf, "SECTION_OUTLINE") != null);
    try std.testing.expect(std.mem.indexOf(u8, dxf, "SECTION_HATCH") != null);
    try std.testing.expect(std.mem.indexOf(u8, dxf, "BACKGROUND") != null);
}

test "evalSdfSliceGrid captures negative interior and positive exterior on 2D slice" {
    const alloc = std.testing.allocator;
    const box = try buildTestBoxMesh(alloc, 5.0, 5.0, 5.0);
    defer alloc.free(box.pos);
    defer alloc.free(box.idx);

    const grid = try evalSdfSliceGrid(alloc, 0, box.pos, box.idx, .{ 0, 0, 0 }, .{ 0, 0, 1 }, 10.0, 10.0, 21);
    defer alloc.free(grid);

    try std.testing.expectEqual(@as(usize, 4 + 21 * 21), grid.len);
    const center_val = grid[4 + 10 * 21 + 10];
    const corner_val = grid[4 + 0 * 21 + 0];
    try std.testing.expect(center_val < -4.5);
    try std.testing.expect(corner_val > 4.0);
}
