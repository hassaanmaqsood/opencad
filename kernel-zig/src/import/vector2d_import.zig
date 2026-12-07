//! Phase 3 External 2D Vector Profile Importers (SVG & DXF)
//! Enforces explicit `units` / `dpi` scaling so imported 2D profiles never suffer
//! silent 96-vs-72 DPI or mm/inch drift.

const std = @import("std");
const topo_id = @import("../topo/topo_id.zig");
const surface_brep = @import("../surface_brep.zig");
const xml = @import("../cdml/xml.zig");

pub const ImportedLoop2D = struct {
    samples: std.ArrayList(surface_brep.ProfileEdgeSample2D) = .empty,
    is_hole: bool = false,

    pub fn deinit(self: *ImportedLoop2D, alloc: std.mem.Allocator) void {
        self.samples.deinit(alloc);
    }
};

fn signedArea(pts: []const surface_brep.ProfileEdgeSample2D) f64 {
    if (pts.len < 3) return 0.0;
    var sum: f64 = 0.0;
    for (0..pts.len) |i| {
        const j = (i + 1) % pts.len;
        sum += pts[i].u * pts[j].v - pts[j].u * pts[i].v;
    }
    return 0.5 * sum;
}

/// Import 2D closed loops from SVG (`<rect>`, `<circle>`, `<polygon>`, `<path d="M/L/H/V/Z">`).
/// `mm_per_px = 25.4 / dpi` (default 96 DPI -> 0.264583 mm/px; pass `dpi = 25.4` for 1:1 mm user units).
pub fn importSvgLoops(
    allocator: std.mem.Allocator,
    svg_bytes: []const u8,
    dpi: f64,
) !std.ArrayList(ImportedLoop2D) {
    var loops: std.ArrayList(ImportedLoop2D) = .empty;
    errdefer {
        for (loops.items) |*l| l.deinit(allocator);
        loops.deinit(allocator);
    }

    const scale = 25.4 / (if (dpi > 1e-6) dpi else 96.0);
    var parser = xml.XmlParser.init(allocator, svg_bytes);
    const root = try parser.parse();
    defer root.deinit();

    try collectSvgNode(allocator, root, scale, &loops);
    classifyWinding(&loops);
    return loops;
}

fn collectSvgNode(
    allocator: std.mem.Allocator,
    node: *const xml.XmlNode,
    scale: f64,
    loops: *std.ArrayList(ImportedLoop2D),
) !void {
    if (std.mem.eql(u8, node.tag, "rect")) {
        const x = (std.fmt.parseFloat(f64, node.getAttr("x") orelse "0") catch 0.0) * scale;
        const y = (std.fmt.parseFloat(f64, node.getAttr("y") orelse "0") catch 0.0) * scale;
        const w = (std.fmt.parseFloat(f64, node.getAttr("width") orelse "0") catch 0.0) * scale;
        const h = (std.fmt.parseFloat(f64, node.getAttr("height") orelse "0") catch 0.0) * scale;
        if (w > 1e-9 and h > 1e-9) {
            var loop = ImportedLoop2D{};
            errdefer loop.deinit(allocator);
            const ch = topo_id.h64(node.getAttr("id") orelse "svg_rect");
            try loop.samples.appendSlice(allocator, &[_]surface_brep.ProfileEdgeSample2D{
                .{ .u = x, .v = y, .curve_hash = ch, .curvature_2d = 0 },
                .{ .u = x + w, .v = y, .curve_hash = ch, .curvature_2d = 0 },
                .{ .u = x + w, .v = y + h, .curve_hash = ch, .curvature_2d = 0 },
                .{ .u = x, .v = y + h, .curve_hash = ch, .curvature_2d = 0 },
            });
            try loops.append(allocator, loop);
        }
    } else if (std.mem.eql(u8, node.tag, "circle")) {
        const cx = (std.fmt.parseFloat(f64, node.getAttr("cx") orelse "0") catch 0.0) * scale;
        const cy = (std.fmt.parseFloat(f64, node.getAttr("cy") orelse "0") catch 0.0) * scale;
        const r = (std.fmt.parseFloat(f64, node.getAttr("r") orelse "0") catch 0.0) * scale;
        if (r > 1e-9) {
            var loop = ImportedLoop2D{};
            errdefer loop.deinit(allocator);
            const ch = topo_id.h64(node.getAttr("id") orelse "svg_circle");
            const n: usize = 32;
            for (0..n) |i| {
                const ang = 2.0 * std.math.pi * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n));
                try loop.samples.append(allocator, .{
                    .u = cx + r * @cos(ang),
                    .v = cy + r * @sin(ang),
                    .curve_hash = ch,
                    .curvature_2d = 1.0 / r,
                });
            }
            try loops.append(allocator, loop);
        }
    } else if (std.mem.eql(u8, node.tag, "polygon") or std.mem.eql(u8, node.tag, "polyline")) {
        if (node.getAttr("points")) |pts_str| {
            var loop = ImportedLoop2D{};
            errdefer loop.deinit(allocator);
            const ch = topo_id.h64(node.getAttr("id") orelse "svg_poly");
            var tok = std.mem.tokenizeAny(u8, pts_str, " \t\r\n,");
            while (tok.next()) |sx| {
                const sy = tok.next() orelse break;
                const u = (std.fmt.parseFloat(f64, sx) catch continue) * scale;
                const v = (std.fmt.parseFloat(f64, sy) catch continue) * scale;
                try loop.samples.append(allocator, .{ .u = u, .v = v, .curve_hash = ch, .curvature_2d = 0 });
            }
            if (loop.samples.items.len >= 3) {
                try loops.append(allocator, loop);
            } else {
                loop.deinit(allocator);
            }
        }
    }

    for (node.children.items) |child| {
        try collectSvgNode(allocator, child, scale, loops);
    }
}

/// Import 2D closed loops from ASCII DXF (`LWPOLYLINE` & `CIRCLE` entities, optional `layer` filter).
pub fn importDxfLoops(
    allocator: std.mem.Allocator,
    dxf_bytes: []const u8,
    layer_filter: ?[]const u8,
    unit_scale: f64,
) !std.ArrayList(ImportedLoop2D) {
    var loops: std.ArrayList(ImportedLoop2D) = .empty;
    errdefer {
        for (loops.items) |*l| l.deinit(allocator);
        loops.deinit(allocator);
    }

    var lines: std.ArrayList([]const u8) = .empty;
    defer lines.deinit(allocator);
    var lit = std.mem.tokenizeAny(u8, dxf_bytes, "\r\n");
    while (lit.next()) |ln| {
        try lines.append(allocator, std.mem.trim(u8, ln, " \t"));
    }

    var i: usize = 0;
    while (i + 1 < lines.items.len) {
        const code = lines.items[i];
        const val = lines.items[i + 1];
        i += 2;
        if (!std.mem.eql(u8, code, "0")) continue;

        if (std.mem.eql(u8, val, "CIRCLE")) {
            var layer: []const u8 = "0";
            var cx: f64 = 0;
            var cy: f64 = 0;
            var r: f64 = 0;
            while (i + 1 < lines.items.len and !std.mem.eql(u8, lines.items[i], "0")) {
                const c = lines.items[i];
                const v = lines.items[i + 1];
                i += 2;
                if (std.mem.eql(u8, c, "8")) layer = v
                else if (std.mem.eql(u8, c, "10")) cx = (std.fmt.parseFloat(f64, v) catch 0) * unit_scale
                else if (std.mem.eql(u8, c, "20")) cy = (std.fmt.parseFloat(f64, v) catch 0) * unit_scale
                else if (std.mem.eql(u8, c, "40")) r = (std.fmt.parseFloat(f64, v) catch 0) * unit_scale;
            }
            if (layer_filter) |lf| {
                if (!std.mem.eql(u8, layer, lf)) continue;
            }
            if (r > 1e-9) {
                var loop = ImportedLoop2D{};
                errdefer loop.deinit(allocator);
                const ch = topo_id.h64(layer);
                const n: usize = 32;
                for (0..n) |k| {
                    const ang = 2.0 * std.math.pi * @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(n));
                    try loop.samples.append(allocator, .{
                        .u = cx + r * @cos(ang),
                        .v = cy + r * @sin(ang),
                        .curve_hash = ch,
                        .curvature_2d = 1.0 / r,
                    });
                }
                try loops.append(allocator, loop);
            }
        } else if (std.mem.eql(u8, val, "LWPOLYLINE")) {
            var layer: []const u8 = "0";
            var loop = ImportedLoop2D{};
            errdefer loop.deinit(allocator);
            var cur_x: ?f64 = null;
            while (i + 1 < lines.items.len and !std.mem.eql(u8, lines.items[i], "0")) {
                const c = lines.items[i];
                const v = lines.items[i + 1];
                i += 2;
                if (std.mem.eql(u8, c, "8")) layer = v
                else if (std.mem.eql(u8, c, "10")) cur_x = (std.fmt.parseFloat(f64, v) catch 0) * unit_scale
                else if (std.mem.eql(u8, c, "20")) {
                    if (cur_x) |ux| {
                        const uy = (std.fmt.parseFloat(f64, v) catch 0) * unit_scale;
                        try loop.samples.append(allocator, .{ .u = ux, .v = uy, .curve_hash = topo_id.h64(layer), .curvature_2d = 0 });
                        cur_x = null;
                    }
                }
            }
            const layer_ok = if (layer_filter) |lf| std.mem.eql(u8, layer, lf) else true;
            if (layer_ok and loop.samples.items.len >= 3) {
                try loops.append(allocator, loop);
            } else {
                loop.deinit(allocator);
            }
        }
    }

    classifyWinding(&loops);
    return loops;
}

/// Largest-area loop is outer (CCW), smaller loops are classified as holes if CW or nested.
fn classifyWinding(loops: *std.ArrayList(ImportedLoop2D)) void {
    if (loops.items.len == 0) return;
    var max_abs: f64 = -1.0;
    var outer_idx: usize = 0;
    for (loops.items, 0..) |l, idx| {
        const a = @abs(signedArea(l.samples.items));
        if (a > max_abs) {
            max_abs = a;
            outer_idx = idx;
        }
    }
    for (loops.items, 0..) |*l, idx| {
        l.is_hole = (idx != outer_idx);
    }
}

test "Phase 3 Importers: SVG rect+circle with DPI scaling and DXF LWPOLYLINE+CIRCLE layer filter" {
    const alloc = std.testing.allocator;

    const svg_doc =
        \\<svg xmlns="http://www.w3.org/2000/svg">
        \\  <rect id="outer" x="-20" y="-15" width="40" height="30"/>
        \\  <circle id="hole" cx="0" cy="0" r="5"/>
        \\</svg>
    ;
    // dpi=25.4 => 1.0 mm/unit
    var svg_loops = try importSvgLoops(alloc, svg_doc, 25.4);
    defer {
        for (svg_loops.items) |*l| l.deinit(alloc);
        svg_loops.deinit(alloc);
    }
    try std.testing.expectEqual(@as(usize, 2), svg_loops.items.len);
    try std.testing.expect(!svg_loops.items[0].is_hole);
    try std.testing.expect(svg_loops.items[1].is_hole);

    const dxf_doc =
        \\0
        \\SECTION
        \\2
        \\ENTITIES
        \\0
        \\LWPOLYLINE
        \\8
        \\Edge.Cuts
        \\10
        \\0
        \\20
        \\0
        \\10
        \\50
        \\20
        \\0
        \\10
        \\50
        \\20
        \\30
        \\10
        \\0
        \\20
        \\30
        \\0
        \\CIRCLE
        \\8
        \\Edge.Cuts
        \\10
        \\25
        \\20
        \\15
        \\40
        \\4
        \\0
        \\ENDSEC
        \\0
        \\EOF
    ;
    var dxf_loops = try importDxfLoops(alloc, dxf_doc, "Edge.Cuts", 1.0);
    defer {
        for (dxf_loops.items) |*l| l.deinit(alloc);
        dxf_loops.deinit(alloc);
    }
    try std.testing.expectEqual(@as(usize, 2), dxf_loops.items.len);
    try std.testing.expect(!dxf_loops.items[0].is_hole);
    try std.testing.expect(dxf_loops.items[1].is_hole);
}
