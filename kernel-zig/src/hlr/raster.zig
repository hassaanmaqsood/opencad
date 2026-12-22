//! Pure-Zig CPU Software Rasterizer & Zero-Dependency Image Encoders (PPM, BMP, PNG)
//! for Headless / Browser-Free `a3drlib` Rendering in CLI and CI Pipelines.

const std = @import("std");
const hlr = @import("mod.zig");
const section = @import("section.zig");

pub const ImageFormat = enum(u32) {
    ppm = 0,
    bmp = 1,
    png = 2,
};

pub const FLAG_HIDDEN: u32 = 0x01;
pub const FLAG_SHADED: u32 = 0x02;
pub const FLAG_CENTERLINES: u32 = 0x04;
pub const FLAG_HIGHLIGHT_BOUNDARY: u32 = 0x08;
pub const FLAG_HIGHLIGHT_BACKFACE: u32 = 0x10;

const RenderTransform = struct {
    cx: f64,
    cy: f64,
    mid_x: f64,
    mid_y: f64,
    scale: f64,

    fn toPx(self: RenderTransform, x: f64, y: f64) [2]f64 {
        return .{
            self.cx + (x - self.mid_x) * self.scale,
            self.cy - (y - self.mid_y) * self.scale,
        };
    }
};

fn blendPixel(rgb: []u8, width: u32, height: u32, px: i32, py: i32, cr: u8, cg: u8, cb: u8, alpha: f64) void {
    if (px < 0 or py < 0 or px >= @as(i32, @intCast(width)) or py >= @as(i32, @intCast(height))) return;
    if (!(alpha > 0.001)) return;
    const a = std.math.clamp(alpha, 0.0, 1.0);
    const inv = 1.0 - a;
    const idx: usize = (@as(usize, @intCast(py)) * @as(usize, width) + @as(usize, @intCast(px))) * 3;
    const r_f = @as(f64, @floatFromInt(rgb[idx + 0])) * inv + @as(f64, @floatFromInt(cr)) * a;
    const g_f = @as(f64, @floatFromInt(rgb[idx + 1])) * inv + @as(f64, @floatFromInt(cg)) * a;
    const b_f = @as(f64, @floatFromInt(rgb[idx + 2])) * inv + @as(f64, @floatFromInt(cb)) * a;
    rgb[idx + 0] = @intFromFloat(std.math.clamp(@round(r_f), 0.0, 255.0));
    rgb[idx + 1] = @intFromFloat(std.math.clamp(@round(g_f), 0.0, 255.0));
    rgb[idx + 2] = @intFromFloat(std.math.clamp(@round(b_f), 0.0, 255.0));
}

fn drawAntiAliasedSegment(
    rgb: []u8,
    width: u32,
    height: u32,
    x0: f64,
    y0: f64,
    x1: f64,
    y1: f64,
    thickness: f64,
    cr: u8,
    cg: u8,
    cb: u8,
    dash_mode: u8, // 0 = solid, 1 = dashed, 2 = center dash-dot
) void {
    const dx = x1 - x0;
    const dy = y1 - y0;
    const len_sq = dx * dx + dy * dy;
    if (!(len_sq > 1e-9)) return;
    const seg_len = @sqrt(len_sq);
    const half_w = @max(0.35, thickness * 0.5);
    const pad = half_w + 1.0;

    const min_x: i32 = @max(0, @as(i32, @intFromFloat(@floor(@min(x0, x1) - pad))));
    const max_x: i32 = @min(@as(i32, @intCast(width)) - 1, @as(i32, @intFromFloat(@ceil(@max(x0, x1) + pad))));
    const min_y: i32 = @max(0, @as(i32, @intFromFloat(@floor(@min(y0, y1) - pad))));
    const max_y: i32 = @min(@as(i32, @intCast(height)) - 1, @as(i32, @intFromFloat(@ceil(@max(y0, y1) + pad))));

    const inv_len_sq = 1.0 / len_sq;
    var py = min_y;
    while (py <= max_y) : (py += 1) {
        const cy = @as(f64, @floatFromInt(py)) + 0.5;
        var px = min_x;
        while (px <= max_x) : (px += 1) {
            const cx = @as(f64, @floatFromInt(px)) + 0.5;
            const raw_t = ((cx - x0) * dx + (cy - y0) * dy) * inv_len_sq;
            const t = std.math.clamp(raw_t, 0.0, 1.0);
            const proj_x = x0 + t * dx;
            const proj_y = y0 + t * dy;
            const dist = @sqrt((cx - proj_x) * (cx - proj_x) + (cy - proj_y) * (cy - proj_y));
            const cov = std.math.clamp((half_w + 0.5) - dist, 0.0, 1.0);
            if (!(cov > 0.01)) continue;

            if (dash_mode != 0) {
                const arc_pos = t * seg_len;
                if (dash_mode == 1) {
                    const m = @mod(arc_pos, 10.0);
                    if (m > 5.5) continue;
                } else {
                    const m = @mod(arc_pos, 22.0);
                    if ((m > 11.5 and m < 15.0) or m > 18.0) continue;
                }
            }
            blendPixel(rgb, width, height, px, py, cr, cg, cb, cov);
        }
    }
}

fn edgeFn2D(ax: f64, ay: f64, bx: f64, by: f64, px: f64, py: f64) f64 {
    return (px - ax) * (by - ay) - (py - ay) * (bx - ax);
}

fn rasterizeShadedMesh(
    rgb: []u8,
    zbuf: []f32,
    width: u32,
    height: u32,
    mesh: *const hlr.PartEdgeMesh,
    view: hlr.ViewBasis,
    xf: RenderTransform,
    shaded_fill: bool,
    highlight_backface: bool,
) void {
    const w_i: i32 = @intCast(width);
    const h_i: i32 = @intCast(height);

    // Key light in view frame (top-right-front + fill light)
    const lx = 0.42;
    const ly = 0.74;
    const lz = 0.52;

    for (mesh.tris.items, 0..) |tri, ti| {
        const v0 = mesh.verts.items[tri.i0];
        const v1 = mesh.verts.items[tri.i1];
        const v2 = mesh.verts.items[tri.i2];

        const p0Right = v0.dot(view.right);
        const p0Up = v0.dot(view.up);
        const p0Depth: f32 = @floatCast(-v0.dot(view.dir));

        const p1Right = v1.dot(view.right);
        const p1Up = v1.dot(view.up);
        const p1Depth: f32 = @floatCast(-v1.dot(view.dir));

        const p2Right = v2.dot(view.right);
        const p2Up = v2.dot(view.up);
        const p2Depth: f32 = @floatCast(-v2.dot(view.dir));

        const s0 = xf.toPx(p0Right, p0Up);
        const s1 = xf.toPx(p1Right, p1Up);
        const s2 = xf.toPx(p2Right, p2Up);

        const area2 = edgeFn2D(s0[0], s0[1], s1[0], s1[1], s2[0], s2[1]);
        if (@abs(area2) < 1e-6) continue;
        const inv_area2 = 1.0 / area2;

        // Compute clean cool studio shading or backface warning tint from triangle normal in camera coordinates
        const n = mesh.normals.items[ti];
        const nr = n.dot(view.right);
        const nu = n.dot(view.up);
        const ndir = n.dot(view.dir);
        const is_backface = ndir < 0.0;
        if (!shaded_fill and !(highlight_backface and is_backface)) continue;

        const ncam = @abs(ndir);
        const ndotl = @max(0.0, nr * lx + nu * ly + ncam * lz);
        var shade_r: u8 = undefined;
        var shade_g: u8 = undefined;
        var shade_b: u8 = undefined;
        if (highlight_backface and is_backface) {
            const warm = 0.35 * ncam + 0.65 * ndotl;
            shade_r = @intFromFloat(std.math.clamp(@round(240.0 + 15.0 * warm), 220.0, 255.0));
            shade_g = @intFromFloat(std.math.clamp(@round(118.0 + 48.0 * warm), 96.0, 180.0));
            shade_b = @intFromFloat(std.math.clamp(@round(24.0 + 26.0 * warm), 16.0, 64.0));
        } else {
            const lum = 204.0 + 42.0 * (0.35 * ncam + 0.65 * ndotl);
            shade_r = @intFromFloat(std.math.clamp(@round(lum - 4.0), 170.0, 248.0));
            shade_g = @intFromFloat(std.math.clamp(@round(lum - 2.0), 174.0, 250.0));
            shade_b = @intFromFloat(std.math.clamp(@round(lum + 4.0), 182.0, 255.0));
        }

        const min_x = @max(0, @as(i32, @intFromFloat(@floor(@min(s0[0], @min(s1[0], s2[0]))))));
        const max_x = @min(w_i - 1, @as(i32, @intFromFloat(@ceil(@max(s0[0], @max(s1[0], s2[0]))))));
        const min_y = @max(0, @as(i32, @intFromFloat(@floor(@min(s0[1], @min(s1[1], s2[1]))))));
        const max_y = @min(h_i - 1, @as(i32, @intFromFloat(@ceil(@max(s0[1], @max(s1[1], s2[1]))))));

        var py = min_y;
        while (py <= max_y) : (py += 1) {
            const cy = @as(f64, @floatFromInt(py)) + 0.5;
            var px = min_x;
            while (px <= max_x) : (px += 1) {
                const cx = @as(f64, @floatFromInt(px)) + 0.5;
                const w0 = edgeFn2D(s1[0], s1[1], s2[0], s2[1], cx, cy) * inv_area2;
                const w1 = edgeFn2D(s2[0], s2[1], s0[0], s0[1], cx, cy) * inv_area2;
                const w2 = edgeFn2D(s0[0], s0[1], s1[0], s1[1], cx, cy) * inv_area2;
                if (w0 >= -1e-4 and w1 >= -1e-4 and w2 >= -1e-4) {
                    const z: f32 = @as(f32, @floatCast(w0)) * p0Depth +
                        @as(f32, @floatCast(w1)) * p1Depth +
                        @as(f32, @floatCast(w2)) * p2Depth;
                    const pidx = @as(usize, @intCast(py)) * @as(usize, width) + @as(usize, @intCast(px));
                    if (z < zbuf[pidx]) {
                        zbuf[pidx] = z;
                        rgb[pidx * 3 + 0] = shade_r;
                        rgb[pidx * 3 + 1] = shade_g;
                        rgb[pidx * 3 + 2] = shade_b;
                    }
                }
            }
        }
    }
}

/// Encode RGB pixel buffer to binary PPM (`P6`).
pub fn encodePpm(allocator: std.mem.Allocator, width: u32, height: u32, rgb: []const u8) ![]u8 {
    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(allocator);
    try buf.ensureTotalCapacity(allocator, 32 + rgb.len);
    try buf.print(allocator, "P6\n{d} {d}\n255\n", .{ width, height });
    try buf.appendSlice(allocator, rgb);
    return buf.toOwnedSlice(allocator);
}

/// Encode RGB pixel buffer to 24-bit uncompressed Windows BMP (BGR bottom-up).
pub fn encodeBmp(allocator: std.mem.Allocator, width: u32, height: u32, rgb: []const u8) ![]u8 {
    const w: usize = width;
    const h: usize = height;
    const row_raw = w * 3;
    const row_pad = (4 - (row_raw & 3)) & 3;
    const row_stride = row_raw + row_pad;
    const pixel_bytes = row_stride * h;
    const file_size = 54 + pixel_bytes;

    var out = try allocator.alloc(u8, file_size);
    @memset(out, 0);

    // BITMAPFILEHEADER (14 bytes)
    out[0] = 'B';
    out[1] = 'M';
    std.mem.writeInt(u32, out[2..6], @intCast(file_size), .little);
    std.mem.writeInt(u32, out[10..14], 54, .little);

    // BITMAPINFOHEADER (40 bytes)
    std.mem.writeInt(u32, out[14..18], 40, .little);
    std.mem.writeInt(i32, out[18..22], @intCast(width), .little);
    std.mem.writeInt(i32, out[22..26], @intCast(height), .little);
    std.mem.writeInt(u16, out[26..28], 1, .little);
    std.mem.writeInt(u16, out[28..30], 24, .little);
    std.mem.writeInt(u32, out[34..38], @intCast(pixel_bytes), .little);

    for (0..h) |y| {
        const src_y = h - 1 - y;
        const src_row = rgb[src_y * w * 3 .. (src_y + 1) * w * 3];
        const dst_off = 54 + y * row_stride;
        for (0..w) |x| {
            out[dst_off + x * 3 + 0] = src_row[x * 3 + 2];
            out[dst_off + x * 3 + 1] = src_row[x * 3 + 1];
            out[dst_off + x * 3 + 2] = src_row[x * 3 + 0];
        }
    }
    return out;
}

fn appendPngChunk(
    allocator: std.mem.Allocator,
    buf: *std.ArrayList(u8),
    chunk_type: *const [4]u8,
    data: []const u8,
) !void {
    var len_be: [4]u8 = undefined;
    std.mem.writeInt(u32, &len_be, @intCast(data.len), .big);
    try buf.appendSlice(allocator, &len_be);
    try buf.appendSlice(allocator, chunk_type);
    try buf.appendSlice(allocator, data);

    var crc = std.hash.Crc32.init();
    crc.update(chunk_type);
    crc.update(data);
    var crc_be: [4]u8 = undefined;
    std.mem.writeInt(u32, &crc_be, crc.final(), .big);
    try buf.appendSlice(allocator, &crc_be);
}

fn adler32(data: []const u8) u32 {
    const MOD_ADLER: u32 = 65521;
    var a: u32 = 1;
    var b: u32 = 0;
    for (data) |byte| {
        a = (a + byte) % MOD_ADLER;
        b = (b + a) % MOD_ADLER;
    }
    return (b << 16) | a;
}

/// Encode RGB pixel buffer to valid 8-bit RGB PNG using uncompressed RFC-1950 zlib deflate blocks.
pub fn encodePng(allocator: std.mem.Allocator, width: u32, height: u32, rgb: []const u8) ![]u8 {
    const w: usize = width;
    const h: usize = height;
    const scan_stride = 1 + w * 3;
    const raw_len = scan_stride * h;

    const raw_scan = try allocator.alloc(u8, raw_len);
    defer allocator.free(raw_scan);
    for (0..h) |y| {
        const dst_off = y * scan_stride;
        raw_scan[dst_off] = 0; // filter type 0 (None)
        const src_off = y * w * 3;
        @memcpy(raw_scan[dst_off + 1 .. dst_off + scan_stride], rgb[src_off .. src_off + w * 3]);
    }

    const max_block: usize = 65535;
    const num_blocks = @max(@as(usize, 1), (raw_len + max_block - 1) / max_block);
    const idat_payload = try allocator.alloc(u8, 2 + num_blocks * 5 + raw_len + 4);
    defer allocator.free(idat_payload);

    // Zlib header (CMF=0x78, FLG=0x01: deflate 32K window, FCHECK valid: 0x7801 % 31 == 0)
    idat_payload[0] = 0x78;
    idat_payload[1] = 0x01;
    var cursor: usize = 2;
    var src_cursor: usize = 0;
    var bi: usize = 0;
    while (bi < num_blocks) : (bi += 1) {
        const remaining = raw_len - src_cursor;
        const blk_len: u16 = @intCast(@min(max_block, remaining));
        const is_final: u8 = if (bi + 1 == num_blocks) 1 else 0;
        idat_payload[cursor] = is_final; // BFINAL | BTYPE=00 (stored)
        cursor += 1;
        std.mem.writeInt(u16, idat_payload[cursor..][0..2], blk_len, .little);
        cursor += 2;
        std.mem.writeInt(u16, idat_payload[cursor..][0..2], ~blk_len, .little);
        cursor += 2;
        @memcpy(idat_payload[cursor .. cursor + blk_len], raw_scan[src_cursor .. src_cursor + blk_len]);
        cursor += blk_len;
        src_cursor += blk_len;
    }
    std.mem.writeInt(u32, idat_payload[cursor..][0..4], adler32(raw_scan), .big);

    var png: std.ArrayList(u8) = .empty;
    errdefer png.deinit(allocator);
    try png.ensureTotalCapacity(allocator, 64 + idat_payload.len);

    // PNG Signature
    try png.appendSlice(allocator, &[_]u8{ 0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A });

    // IHDR chunk (13 bytes)
    var ihdr: [13]u8 = undefined;
    std.mem.writeInt(u32, ihdr[0..4], width, .big);
    std.mem.writeInt(u32, ihdr[4..8], height, .big);
    ihdr[8] = 8; // bit depth = 8
    ihdr[9] = 2; // color type = 2 (RGB truecolor)
    ihdr[10] = 0; // compression = deflate
    ihdr[11] = 0; // filter = 0
    ihdr[12] = 0; // interlace = none
    try appendPngChunk(allocator, &png, "IHDR", &ihdr);
    try appendPngChunk(allocator, &png, "IDAT", idat_payload);
    try appendPngChunk(allocator, &png, "IEND", &[_]u8{});

    return png.toOwnedSlice(allocator);
}

/// Render an evaluated PartEdgeMesh + HLR vector segments purely in Zig CPU memory to PNG, BMP, or PPM.
pub fn renderToImage(
    allocator: std.mem.Allocator,
    mesh: *const hlr.PartEdgeMesh,
    view: hlr.ViewBasis,
    segs: []const hlr.HlrSeg,
    req_width: u32,
    req_height: u32,
    format: ImageFormat,
    shaded_fill: bool,
) ![]u8 {
    return renderToImageWithFlags(
        allocator,
        mesh,
        view,
        segs,
        req_width,
        req_height,
        format,
        if (shaded_fill) FLAG_SHADED else 0,
    );
}

pub fn renderToImageWithFlags(
    allocator: std.mem.Allocator,
    mesh: *const hlr.PartEdgeMesh,
    view: hlr.ViewBasis,
    segs: []const hlr.HlrSeg,
    req_width: u32,
    req_height: u32,
    format: ImageFormat,
    flags: u32,
) ![]u8 {
    const shaded_fill = (flags & FLAG_SHADED) != 0;
    const highlight_boundary = (flags & FLAG_HIGHLIGHT_BOUNDARY) != 0;
    const highlight_backface = (flags & FLAG_HIGHLIGHT_BACKFACE) != 0;

    const width: u32 = std.math.clamp(req_width, 64, 4096);
    const height: u32 = std.math.clamp(req_height, 64, 4096);
    const pixel_count: usize = @as(usize, width) * @as(usize, height);

    const rgb = try allocator.alloc(u8, pixel_count * 3);
    defer allocator.free(rgb);
    @memset(rgb, 0xFF); // Crisp white engineering drafting backdrop

    var minx: f64 = 1e300;
    var maxx: f64 = -1e300;
    var miny: f64 = 1e300;
    var maxy: f64 = -1e300;
    for (mesh.verts.items) |v| {
        const px = v.dot(view.right);
        const py = v.dot(view.up);
        minx = @min(minx, px);
        maxx = @max(maxx, px);
        miny = @min(miny, py);
        maxy = @max(maxy, py);
    }
    for (segs) |s| {
        minx = @min(minx, @min(s.ax, s.bx));
        maxx = @max(maxx, @max(s.ax, s.bx));
        miny = @min(miny, @min(s.ay, s.by));
        maxy = @max(maxy, @max(s.ay, s.by));
    }
    if (!(maxx > minx) and !(maxy > miny)) {
        minx = 0;
        maxx = 100;
        miny = 0;
        maxy = 100;
    }

    const span_x = @max(1e-6, maxx - minx);
    const span_y = @max(1e-6, maxy - miny);
    const avail_w = @as(f64, @floatFromInt(width)) * 0.84;
    const avail_h = @as(f64, @floatFromInt(height)) * 0.84;
    const scale = @min(avail_w / span_x, avail_h / span_y);

    const xf = RenderTransform{
        .cx = @as(f64, @floatFromInt(width)) * 0.5,
        .cy = @as(f64, @floatFromInt(height)) * 0.5,
        .mid_x = 0.5 * (minx + maxx),
        .mid_y = 0.5 * (miny + maxy),
        .scale = scale,
    };

    if ((shaded_fill or highlight_backface) and mesh.tris.items.len > 0) {
        const zbuf = try allocator.alloc(f32, pixel_count);
        defer allocator.free(zbuf);
        @memset(zbuf, std.math.inf(f32));
        rasterizeShadedMesh(rgb, zbuf, width, height, mesh, view, xf, shaded_fill, highlight_backface);
    }

    const stroke_base = @max(1.0, @as(f64, @floatFromInt(@min(width, height))) / 640.0);

    // Draw layered strokes in semantic painter order: hidden -> centerline -> visible -> silhouette
    for (segs) |s| {
        if (s.layer != .hidden) continue;
        const p0 = xf.toPx(s.ax, s.ay);
        const p1 = xf.toPx(s.bx, s.by);
        drawAntiAliasedSegment(rgb, width, height, p0[0], p0[1], p1[0], p1[1], 0.9 * stroke_base, 0x9C, 0xA3, 0xAF, 1);
    }
    for (segs) |s| {
        if (s.layer != .centerline) continue;
        const p0 = xf.toPx(s.ax, s.ay);
        const p1 = xf.toPx(s.bx, s.by);
        drawAntiAliasedSegment(rgb, width, height, p0[0], p0[1], p1[0], p1[1], 0.95 * stroke_base, 0x0C, 0x71, 0xE4, 2);
    }
    for (segs) |s| {
        if (s.layer != .visible) continue;
        const p0 = xf.toPx(s.ax, s.ay);
        const p1 = xf.toPx(s.bx, s.by);
        drawAntiAliasedSegment(rgb, width, height, p0[0], p0[1], p1[0], p1[1], 1.25 * stroke_base, 0x18, 0x18, 0x1B, 0);
    }
    for (segs) |s| {
        if (s.layer != .silhouette) continue;
        const p0 = xf.toPx(s.ax, s.ay);
        const p1 = xf.toPx(s.bx, s.by);
        drawAntiAliasedSegment(rgb, width, height, p0[0], p0[1], p1[0], p1[1], 1.60 * stroke_base, 0x09, 0x09, 0x0B, 0);
    }

    // Unoccluded crimson (#E11D48) boundary overlay for open/non-manifold defect inspection
    if (highlight_boundary) {
        for (mesh.edges.items) |e| {
            if ((e.flags & hlr.EDGE_BOUNDARY) == 0) continue;
            const va = mesh.verts.items[e.v0];
            const vb = mesh.verts.items[e.v1];
            const p0 = xf.toPx(va.dot(view.right), va.dot(view.up));
            const p1 = xf.toPx(vb.dot(view.right), vb.dot(view.up));
            drawAntiAliasedSegment(rgb, width, height, p0[0], p0[1], p1[0], p1[1], 2.4 * stroke_base, 0xE1, 0x1D, 0x48, 0);
        }
    }

    return switch (format) {
        .ppm => try encodePpm(allocator, width, height, rgb),
        .bmp => try encodeBmp(allocator, width, height, rgb),
        .png => try encodePng(allocator, width, height, rgb),
    };
}

/// Render a 2D engineering cross-section (background HLR edges + ANSI31 cross-hatch + bold contour)
/// purely in Zig CPU memory to PNG, BMP, or PPM.
pub fn renderSection2DToImage(
    allocator: std.mem.Allocator,
    sec: *const section.SectionSliceResult,
    req_width: u32,
    req_height: u32,
    format: ImageFormat,
) ![]u8 {
    const width: u32 = std.math.clamp(req_width, 64, 4096);
    const height: u32 = std.math.clamp(req_height, 64, 4096);
    const pixel_count: usize = @as(usize, width) * @as(usize, height);

    const rgb = try allocator.alloc(u8, pixel_count * 3);
    defer allocator.free(rgb);
    @memset(rgb, 0xFF); // Crisp white engineering drafting paper

    var minx: f64 = 1e300;
    var maxx: f64 = -1e300;
    var miny: f64 = 1e300;
    var maxy: f64 = -1e300;

    for (sec.outline.items) |s| {
        minx = @min(minx, @min(s.u0, s.u1));
        maxx = @max(maxx, @max(s.u0, s.u1));
        miny = @min(miny, @min(s.v0, s.v1));
        maxy = @max(maxy, @max(s.v0, s.v1));
    }
    for (sec.hatch.items) |s| {
        minx = @min(minx, @min(s.u0, s.u1));
        maxx = @max(maxx, @max(s.u0, s.u1));
        miny = @min(miny, @min(s.v0, s.v1));
        maxy = @max(maxy, @max(s.v0, s.v1));
    }
    for (sec.background.items) |s| {
        minx = @min(minx, @min(s.ax, s.bx));
        maxx = @max(maxx, @max(s.ax, s.bx));
        miny = @min(miny, @min(s.ay, s.by));
        maxy = @max(maxy, @max(s.ay, s.by));
    }
    if (!(maxx > minx) and !(maxy > miny)) {
        minx = -10.0;
        maxx = 10.0;
        miny = -10.0;
        maxy = 10.0;
    }

    const span_x = @max(1e-6, maxx - minx);
    const span_y = @max(1e-6, maxy - miny);
    const avail_w = @as(f64, @floatFromInt(width)) * 0.84;
    const avail_h = @as(f64, @floatFromInt(height)) * 0.84;
    const scale = @min(avail_w / span_x, avail_h / span_y);

    const xf = RenderTransform{
        .cx = @as(f64, @floatFromInt(width)) * 0.5,
        .cy = @as(f64, @floatFromInt(height)) * 0.5,
        .mid_x = 0.5 * (minx + maxx),
        .mid_y = 0.5 * (miny + maxy),
        .scale = scale,
    };

    const stroke_base = @max(1.0, @as(f64, @floatFromInt(@min(width, height))) / 640.0);

    // 1. Background HLR edges (light technical slate)
    for (sec.background.items) |s| {
        const p0 = xf.toPx(s.ax, s.ay);
        const p1 = xf.toPx(s.bx, s.by);
        const dash: u8 = if (s.layer == .hidden) 1 else if (s.layer == .centerline) 2 else 0;
        drawAntiAliasedSegment(rgb, width, height, p0[0], p0[1], p1[0], p1[1], 0.85 * stroke_base, 0x94, 0xA3, 0xB8, dash);
    }

    // 2. ANSI31 cross-hatch lines (Monograph Cobalt Azure #0C71E4)
    for (sec.hatch.items) |h| {
        const p0 = xf.toPx(h.u0, h.v0);
        const p1 = xf.toPx(h.u1, h.v1);
        drawAntiAliasedSegment(rgb, width, height, p0[0], p0[1], p1[0], p1[1], 1.0 * stroke_base, 0x0C, 0x71, 0xE4, 0);
    }

    // 3. Bold section cut contour outline
    for (sec.outline.items) |o| {
        const p0 = xf.toPx(o.u0, o.v0);
        const p1 = xf.toPx(o.u1, o.v1);
        drawAntiAliasedSegment(rgb, width, height, p0[0], p0[1], p1[0], p1[1], 2.0 * stroke_base, 0x09, 0x09, 0x0B, 0);
    }

    return switch (format) {
        .ppm => try encodePpm(allocator, width, height, rgb),
        .bmp => try encodeBmp(allocator, width, height, rgb),
        .png => try encodePng(allocator, width, height, rgb),
    };
}

fn drawDepthTestedSegment3D(
    rgb: []u8,
    zbuf: []f32,
    width: u32,
    height: u32,
    view: hlr.ViewBasis,
    xf: RenderTransform,
    pa: hlr.Vec3,
    pb: hlr.Vec3,
    thickness: f64,
    cr: u8,
    cg: u8,
    cb: u8,
    z_bias: f32,
) void {
    const s0 = xf.toPx(pa.dot(view.right), pa.dot(view.up));
    const s1 = xf.toPx(pb.dot(view.right), pb.dot(view.up));
    const z0: f32 = @floatCast(-pa.dot(view.dir));
    const z1: f32 = @floatCast(-pb.dot(view.dir));

    const dx = s1[0] - s0[0];
    const dy = s1[1] - s0[1];
    const len_sq = dx * dx + dy * dy;
    if (!(len_sq > 1e-9)) return;
    const half_w = @max(0.35, thickness * 0.5);
    const pad = half_w + 1.0;

    const min_x: i32 = @max(0, @as(i32, @intFromFloat(@floor(@min(s0[0], s1[0]) - pad))));
    const max_x: i32 = @min(@as(i32, @intCast(width)) - 1, @as(i32, @intFromFloat(@ceil(@max(s0[0], s1[0]) + pad))));
    const min_y: i32 = @max(0, @as(i32, @intFromFloat(@floor(@min(s0[1], s1[1]) - pad))));
    const max_y: i32 = @min(@as(i32, @intCast(height)) - 1, @as(i32, @intFromFloat(@ceil(@max(s0[1], s1[1]) + pad))));

    const inv_len_sq = 1.0 / len_sq;
    var py = min_y;
    while (py <= max_y) : (py += 1) {
        const cy = @as(f64, @floatFromInt(py)) + 0.5;
        var px = min_x;
        while (px <= max_x) : (px += 1) {
            const cx = @as(f64, @floatFromInt(px)) + 0.5;
            const raw_t = ((cx - s0[0]) * dx + (cy - s0[1]) * dy) * inv_len_sq;
            const t = std.math.clamp(raw_t, 0.0, 1.0);
            const proj_x = s0[0] + t * dx;
            const proj_y = s0[1] + t * dy;
            const dist = @sqrt((cx - proj_x) * (cx - proj_x) + (cy - proj_y) * (cy - proj_y));
            const cov = std.math.clamp((half_w + 0.5) - dist, 0.0, 1.0);
            if (!(cov > 0.01)) continue;

            const z = z0 + @as(f32, @floatCast(t)) * (z1 - z0) - z_bias;
            const pidx = @as(usize, @intCast(py)) * @as(usize, width) + @as(usize, @intCast(px));
            if (z <= zbuf[pidx]) {
                blendPixel(rgb, width, height, px, py, cr, cg, cb, cov);
            }
        }
    }
}

fn rasterizeShadedMeshClipped(
    rgb: []u8,
    zbuf: []f32,
    width: u32,
    height: u32,
    mesh: *const hlr.PartEdgeMesh,
    view: hlr.ViewBasis,
    xf: RenderTransform,
    clip_origin: hlr.Vec3,
    clip_normal: hlr.Vec3,
    shaded_fill: bool,
    highlight_backface: bool,
) void {
    const w_i: i32 = @intCast(width);
    const h_i: i32 = @intCast(height);

    const lx = 0.42;
    const ly = 0.74;
    const lz = 0.52;

    for (mesh.tris.items, 0..) |tri, ti| {
        const v0 = mesh.verts.items[tri.i0];
        const v1 = mesh.verts.items[tri.i1];
        const v2 = mesh.verts.items[tri.i2];

        const d0 = v0.sub(clip_origin).dot(clip_normal);
        const d1 = v1.sub(clip_origin).dot(clip_normal);
        const d2 = v2.sub(clip_origin).dot(clip_normal);
        // Fast reject triangles completely in the clipped half-space (d > 0)
        if (d0 > 1e-6 and d1 > 1e-6 and d2 > 1e-6) continue;

        const s0 = xf.toPx(v0.dot(view.right), v0.dot(view.up));
        const s1 = xf.toPx(v1.dot(view.right), v1.dot(view.up));
        const s2 = xf.toPx(v2.dot(view.right), v2.dot(view.up));

        const p0Depth: f32 = @floatCast(-v0.dot(view.dir));
        const p1Depth: f32 = @floatCast(-v1.dot(view.dir));
        const p2Depth: f32 = @floatCast(-v2.dot(view.dir));

        const area2 = edgeFn2D(s0[0], s0[1], s1[0], s1[1], s2[0], s2[1]);
        if (@abs(area2) < 1e-6) continue;
        const inv_area2 = 1.0 / area2;

        const n = mesh.normals.items[ti];
        const nr = n.dot(view.right);
        const nu = n.dot(view.up);
        const ndir = n.dot(view.dir);
        const is_backface = ndir < 0.0;
        if (!shaded_fill and !(highlight_backface and is_backface)) continue;

        const ncam = @abs(ndir);
        const ndotl = @max(0.0, nr * lx + nu * ly + ncam * lz);
        var shade_r: u8 = undefined;
        var shade_g: u8 = undefined;
        var shade_b: u8 = undefined;
        if (is_backface) {
            // Subtle warm interior cavity shading on cutaway backfaces
            const lum = if (highlight_backface) 235.0 else (186.0 + 36.0 * (0.35 * ncam + 0.65 * ndotl));
            shade_r = @intFromFloat(std.math.clamp(@round(lum + 10.0), 150.0, 252.0));
            shade_g = @intFromFloat(std.math.clamp(@round(lum - 6.0), 120.0, 240.0));
            shade_b = @intFromFloat(std.math.clamp(@round(lum - 18.0), 100.0, 232.0));
        } else {
            const lum = 204.0 + 42.0 * (0.35 * ncam + 0.65 * ndotl);
            shade_r = @intFromFloat(std.math.clamp(@round(lum - 4.0), 170.0, 248.0));
            shade_g = @intFromFloat(std.math.clamp(@round(lum - 2.0), 174.0, 250.0));
            shade_b = @intFromFloat(std.math.clamp(@round(lum + 4.0), 182.0, 255.0));
        }

        const min_x = @max(0, @as(i32, @intFromFloat(@floor(@min(s0[0], @min(s1[0], s2[0]))))));
        const max_x = @min(w_i - 1, @as(i32, @intFromFloat(@ceil(@max(s0[0], @max(s1[0], s2[0]))))));
        const min_y = @max(0, @as(i32, @intFromFloat(@floor(@min(s0[1], @min(s1[1], s2[1]))))));
        const max_y = @min(h_i - 1, @as(i32, @intFromFloat(@ceil(@max(s0[1], @max(s1[1], s2[1]))))));

        var py = min_y;
        while (py <= max_y) : (py += 1) {
            const cy = @as(f64, @floatFromInt(py)) + 0.5;
            var px = min_x;
            while (px <= max_x) : (px += 1) {
                const cx = @as(f64, @floatFromInt(px)) + 0.5;
                const w0 = edgeFn2D(s1[0], s1[1], s2[0], s2[1], cx, cy) * inv_area2;
                const w1 = edgeFn2D(s2[0], s2[1], s0[0], s0[1], cx, cy) * inv_area2;
                const w2 = edgeFn2D(s0[0], s0[1], s1[0], s1[1], cx, cy) * inv_area2;
                if (w0 >= -1e-4 and w1 >= -1e-4 and w2 >= -1e-4) {
                    // Exact per-pixel half-space clip plane discard
                    const d_frag = w0 * d0 + w1 * d1 + w2 * d2;
                    if (d_frag > 1e-6) continue;
                    const z: f32 = @as(f32, @floatCast(w0)) * p0Depth +
                        @as(f32, @floatCast(w1)) * p1Depth +
                        @as(f32, @floatCast(w2)) * p2Depth;
                    const pidx = @as(usize, @intCast(py)) * @as(usize, width) + @as(usize, @intCast(px));
                    if (z < zbuf[pidx]) {
                        zbuf[pidx] = z;
                        rgb[pidx * 3 + 0] = shade_r;
                        rgb[pidx * 3 + 1] = shade_g;
                        rgb[pidx * 3 + 2] = shade_b;
                    }
                }
            }
        }
    }
}

/// Render a 3D cutaway image with exact half-space clip plane `(clip_origin, clip_normal)`
/// and Z-buffered hatched cut-cap polygon projected in the 3D camera frame.
pub fn renderCutawayToImage(
    allocator: std.mem.Allocator,
    mesh: *const hlr.PartEdgeMesh,
    positions: []const f32,
    indices: []const u32,
    view: hlr.ViewBasis,
    clip_origin_in: [3]f64,
    clip_normal_in: [3]f64,
    hatch_spacing: f64,
    hatch_angle_deg: f64,
    req_width: u32,
    req_height: u32,
    format: ImageFormat,
    edge_mask: u8,
    flags: u32,
) ![]u8 {
    const shaded_fill = (flags & FLAG_SHADED) != 0;
    const highlight_backface = (flags & FLAG_HIGHLIGHT_BACKFACE) != 0;
    const width: u32 = std.math.clamp(req_width, 64, 4096);
    const height: u32 = std.math.clamp(req_height, 64, 4096);
    const pixel_count: usize = @as(usize, width) * @as(usize, height);

    const rgb = try allocator.alloc(u8, pixel_count * 3);
    defer allocator.free(rgb);
    @memset(rgb, 0xFF);

    const zbuf = try allocator.alloc(f32, pixel_count);
    defer allocator.free(zbuf);
    @memset(zbuf, std.math.inf(f32));

    const clip_origin = hlr.Vec3{ .x = clip_origin_in[0], .y = clip_origin_in[1], .z = clip_origin_in[2] };
    const n_raw = hlr.Vec3{ .x = clip_normal_in[0], .y = clip_normal_in[1], .z = clip_normal_in[2] };
    const n_len = @sqrt(n_raw.x * n_raw.x + n_raw.y * n_raw.y + n_raw.z * n_raw.z);
    const clip_normal = if (n_len > 1e-12)
        hlr.Vec3{ .x = n_raw.x / n_len, .y = n_raw.y / n_len, .z = n_raw.z / n_len }
    else
        hlr.Vec3{ .x = 0.0, .y = 0.0, .z = 1.0 };

    // Use unclipped mesh bounds so camera framing matches the unclipped 3D view identically
    var minx: f64 = 1e300;
    var maxx: f64 = -1e300;
    var miny: f64 = 1e300;
    var maxy: f64 = -1e300;
    for (mesh.verts.items) |v| {
        const px = v.dot(view.right);
        const py = v.dot(view.up);
        minx = @min(minx, px);
        maxx = @max(maxx, px);
        miny = @min(miny, py);
        maxy = @max(maxy, py);
    }
    if (!(maxx > minx) and !(maxy > miny)) {
        minx = -10.0;
        maxx = 10.0;
        miny = -10.0;
        maxy = 10.0;
    }

    const span_x = @max(1e-6, maxx - minx);
    const span_y = @max(1e-6, maxy - miny);
    const avail_w = @as(f64, @floatFromInt(width)) * 0.84;
    const avail_h = @as(f64, @floatFromInt(height)) * 0.84;
    const scale = @min(avail_w / span_x, avail_h / span_y);

    const xf = RenderTransform{
        .cx = @as(f64, @floatFromInt(width)) * 0.5,
        .cy = @as(f64, @floatFromInt(height)) * 0.5,
        .mid_x = 0.5 * (minx + maxx),
        .mid_y = 0.5 * (miny + maxy),
        .scale = scale,
    };

    // 1. Rasterize clipped 3D mesh into Z-buffer
    if (mesh.tris.items.len > 0) {
        rasterizeShadedMeshClipped(
            rgb,
            zbuf,
            width,
            height,
            mesh,
            view,
            xf,
            clip_origin,
            clip_normal,
            shaded_fill or true,
            highlight_backface,
        );
    }

    // 2. Compute exact section cut polygon + ANSI31 hatch and project onto the cut plane in 3D
    var sliced = try section.sliceMeshByPlane(allocator, positions, indices, clip_origin_in, .{ clip_normal.x, clip_normal.y, clip_normal.z });
    defer sliced.outline.deinit(allocator);
    var hatch = try section.generateClippedHatch(allocator, sliced.outline.items, hatch_spacing, hatch_angle_deg);
    defer hatch.deinit(allocator);

    const toWorldOnCutPlane = struct {
        fn pt(b: hlr.ViewBasis, o: hlr.Vec3, u: f64, v: f64) hlr.Vec3 {
            return .{
                .x = o.x + u * b.right.x + v * b.up.x,
                .y = o.y + u * b.right.y + v * b.up.y,
                .z = o.z + u * b.right.z + v * b.up.z,
            };
        }
    }.pt;

    // 2a. Fill interior cut-cap pixels using even-odd test against sliced.outline on the cut plane
    if (sliced.outline.items.len >= 3) {
        var o_min_u: f64 = 1e300;
        var o_max_u: f64 = -1e300;
        var o_min_v: f64 = 1e300;
        var o_max_v: f64 = -1e300;
        for (sliced.outline.items) |seg| {
            o_min_u = @min(o_min_u, @min(seg.u0, seg.u1));
            o_max_u = @max(o_max_u, @max(seg.u0, seg.u1));
            o_min_v = @min(o_min_v, @min(seg.v0, seg.v1));
            o_max_v = @max(o_max_v, @max(seg.v0, seg.v1));
        }

        // Compute screen bbox of cut-cap corners
        const corners = [4]hlr.Vec3{
            toWorldOnCutPlane(sliced.basis, sliced.origin, o_min_u, o_min_v),
            toWorldOnCutPlane(sliced.basis, sliced.origin, o_max_u, o_min_v),
            toWorldOnCutPlane(sliced.basis, sliced.origin, o_max_u, o_max_v),
            toWorldOnCutPlane(sliced.basis, sliced.origin, o_min_u, o_max_v),
        };
        var s_min_x: f64 = 1e300;
        var s_max_x: f64 = -1e300;
        var s_min_y: f64 = 1e300;
        var s_max_y: f64 = -1e300;
        for (corners) |c| {
            const sp = xf.toPx(c.dot(view.right), c.dot(view.up));
            s_min_x = @min(s_min_x, sp[0]);
            s_max_x = @max(s_max_x, sp[0]);
            s_min_y = @min(s_min_y, sp[1]);
            s_max_y = @max(s_max_y, sp[1]);
        }

        // Invert orthographic ray -> cut plane intersection when view isn't edge-on to cut plane
        const denom = view.dir.dot(clip_normal);
        if (@abs(denom) > 1e-4) {
            const pmin_x: i32 = @max(0, @as(i32, @intFromFloat(@floor(s_min_x - 1.0))));
            const pmax_x: i32 = @min(@as(i32, @intCast(width)) - 1, @as(i32, @intFromFloat(@ceil(s_max_x + 1.0))));
            const pmin_y: i32 = @max(0, @as(i32, @intFromFloat(@floor(s_min_y - 1.0))));
            const pmax_y: i32 = @min(@as(i32, @intCast(height)) - 1, @as(i32, @intFromFloat(@ceil(s_max_y + 1.0))));

            var py = pmin_y;
            while (py <= pmax_y) : (py += 1) {
                const vy = xf.mid_y - ((@as(f64, @floatFromInt(py)) + 0.5) - xf.cy) / xf.scale;
                var px = pmin_x;
                while (px <= pmax_x) : (px += 1) {
                    const vx = xf.mid_x + ((@as(f64, @floatFromInt(px)) + 0.5) - xf.cx) / xf.scale;
                    // Ray point p(t) = vx*right + vy*up + t*view.dir intersects (p - origin).clip_normal = 0
                    const base_pt = hlr.Vec3{
                        .x = vx * view.right.x + vy * view.up.x,
                        .y = vx * view.right.y + vy * view.up.y,
                        .z = vx * view.right.z + vy * view.up.z,
                    };
                    const t_hit = clip_origin.sub(base_pt).dot(clip_normal) / denom;
                    const hit_pt = hlr.Vec3{
                        .x = base_pt.x + t_hit * view.dir.x,
                        .y = base_pt.y + t_hit * view.dir.y,
                        .z = base_pt.z + t_hit * view.dir.z,
                    };
                    const rel = hit_pt.sub(sliced.origin);
                    const u_p = rel.dot(sliced.basis.right);
                    const v_p = rel.dot(sliced.basis.up);
                    if (u_p < o_min_u - 1e-6 or u_p > o_max_u + 1e-6 or v_p < o_min_v - 1e-6 or v_p > o_max_v + 1e-6) continue;

                    // Even-odd point-in-polygon test against sliced.outline
                    var inside = false;
                    for (sliced.outline.items) |seg| {
                        if ((seg.v0 <= v_p and v_p < seg.v1) or (seg.v1 <= v_p and v_p < seg.v0)) {
                            const hit_u = seg.u0 + ((v_p - seg.v0) / (seg.v1 - seg.v0)) * (seg.u1 - seg.u0);
                            if (hit_u > u_p) inside = !inside;
                        }
                    }
                    if (!inside) continue;

                    const z_cap: f32 = @floatCast(-hit_pt.dot(view.dir));
                    const pidx = @as(usize, @intCast(py)) * @as(usize, width) + @as(usize, @intCast(px));
                    if (z_cap <= zbuf[pidx] + 1e-3) {
                        zbuf[pidx] = z_cap;
                        // Crisp engineering cobalt-tinted cut-cap surface
                        rgb[pidx * 3 + 0] = 0xE2;
                        rgb[pidx * 3 + 1] = 0xEB;
                        rgb[pidx * 3 + 2] = 0xFA;
                    }
                }
            }
        }
    }

    const stroke_base = @max(1.0, @as(f64, @floatFromInt(@min(width, height))) / 640.0);
    const z_bias: f32 = @floatCast(@max(1e-3, 0.002 * @max(span_x, span_y)));

    // 3. Draw clipped feature edges (clipped to d <= 0 half-space; suppress edges lying coplanar on the cut plane
    //    so only clean outer/hole section contour polylines + ANSI31 cross-hatch appear on the exposed cut cap)
    const mask: u8 = if (edge_mask == 0) hlr.EDGE_ALL_PART else edge_mask;
    for (mesh.edges.items) |e| {
        if ((e.flags & mask) == 0) continue;
        var va = mesh.verts.items[e.v0];
        var vb = mesh.verts.items[e.v1];
        const da = va.sub(clip_origin).dot(clip_normal);
        const db = vb.sub(clip_origin).dot(clip_normal);
        if (da > 1e-6 and db > 1e-6) continue;
        if (@abs(da) <= 1e-4 and @abs(db) <= 1e-4) continue;
        if (da > 0.0 and db <= 0.0) {
            const alpha = da / (da - db);
            va = .{
                .x = va.x + alpha * (vb.x - va.x),
                .y = va.y + alpha * (vb.y - va.y),
                .z = va.z + alpha * (vb.z - va.z),
            };
        } else if (db > 0.0 and da <= 0.0) {
            const alpha = db / (db - da);
            vb = .{
                .x = vb.x + alpha * (va.x - vb.x),
                .y = vb.y + alpha * (va.y - vb.y),
                .z = vb.z + alpha * (va.z - vb.z),
            };
        }
        drawDepthTestedSegment3D(rgb, zbuf, width, height, view, xf, va, vb, 1.2 * stroke_base, 0x18, 0x18, 0x1B, z_bias);
    }

    // 4. Draw 3D-projected ANSI31 hatch lines and bold cut-cap outline
    for (hatch.items) |h| {
        const pa = toWorldOnCutPlane(sliced.basis, sliced.origin, h.u0, h.v0);
        const pb = toWorldOnCutPlane(sliced.basis, sliced.origin, h.u1, h.v1);
        drawDepthTestedSegment3D(rgb, zbuf, width, height, view, xf, pa, pb, 1.0 * stroke_base, 0x0C, 0x71, 0xE4, z_bias * 1.5);
    }
    for (sliced.outline.items) |o| {
        const pa = toWorldOnCutPlane(sliced.basis, sliced.origin, o.u0, o.v0);
        const pb = toWorldOnCutPlane(sliced.basis, sliced.origin, o.u1, o.v1);
        drawDepthTestedSegment3D(rgb, zbuf, width, height, view, xf, pa, pb, 1.9 * stroke_base, 0x09, 0x09, 0x0B, z_bias * 2.0);
    }

    return switch (format) {
        .ppm => try encodePpm(allocator, width, height, rgb),
        .bmp => try encodeBmp(allocator, width, height, rgb),
        .png => try encodePng(allocator, width, height, rgb),
    };
}

test "a3drlib CPU software rasterizer encodes valid PPM, BMP, and PNG with IHDR/IDAT/IEND" {
    const alloc = std.testing.allocator;
    const pos = [_]f32{
        0, 0, 0,  10, 0, 0,  10, 10, 0,  0, 10, 0,
        0, 0, 10, 10, 0, 10, 10, 10, 10, 0, 10, 10,
    };
    const idx = [_]u32{
        0, 2, 1, 0, 3, 2,
        4, 5, 6, 4, 6, 7,
        0, 1, 5, 0, 5, 4,
        2, 3, 7, 2, 7, 6,
        1, 2, 6, 1, 6, 5,
        3, 0, 4, 3, 4, 7,
    };
    var mesh = try hlr.PartEdgeMesh.buildFromTessellation(alloc, &pos, &idx, null, 25.0);
    defer mesh.deinit();

    const view = hlr.ViewBasis.fromPreset(.iso);
    var segs = try hlr.computeHlr(alloc, &mesh, view, hlr.EDGE_ALL_PART, true);
    defer segs.deinit(alloc);

    const ppm = try renderToImage(alloc, &mesh, view, segs.items, 128, 96, .ppm, true);
    defer alloc.free(ppm);
    try std.testing.expect(std.mem.startsWith(u8, ppm, "P6\n128 96\n255\n"));
    try std.testing.expectEqual(@as(usize, "P6\n128 96\n255\n".len + 128 * 96 * 3), ppm.len);

    const bmp = try renderToImage(alloc, &mesh, view, segs.items, 128, 96, .bmp, false);
    defer alloc.free(bmp);
    try std.testing.expectEqual(@as(u8, 'B'), bmp[0]);
    try std.testing.expectEqual(@as(u8, 'M'), bmp[1]);
    try std.testing.expectEqual(@as(usize, 54 + 128 * 96 * 3), bmp.len);

    const png = try renderToImage(alloc, &mesh, view, segs.items, 128, 96, .png, true);
    defer alloc.free(png);
    try std.testing.expect(std.mem.startsWith(u8, png, &[_]u8{ 0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A }));
    try std.testing.expect(std.mem.indexOf(u8, png, "IHDR") != null);
    try std.testing.expect(std.mem.indexOf(u8, png, "IDAT") != null);
    try std.testing.expect(std.mem.indexOf(u8, png, "IEND") != null);

    // Verify shaded interior pixel is non-white (cube centered near canvas midpoint)
    const header_len = "P6\n128 96\n255\n".len;
    const mid_off = header_len + (48 * 128 + 64) * 3;
    try std.testing.expect(ppm[mid_off] < 255 or ppm[mid_off + 1] < 255 or ppm[mid_off + 2] < 255);
}

test "a3drlib diagnostic overlays highlight open boundaries in #E11D48 and backfaces in warning tint" {
    const alloc = std.testing.allocator;
    // Open box missing the +Z top face -> 4 open boundary edges AND visible interior backfaces
    const pos = [_]f32{
        0, 0, 0,  10, 0, 0,  10, 10, 0,  0, 10, 0,
        0, 0, 10, 10, 0, 10, 10, 10, 10, 0, 10, 10,
    };
    const idx = [_]u32{
        0, 2, 1, 0, 3, 2,
        0, 1, 5, 0, 5, 4,
        2, 3, 7, 2, 7, 6,
        1, 2, 6, 1, 6, 5,
        3, 0, 4, 3, 4, 7,
    };
    var mesh = try hlr.PartEdgeMesh.buildFromTessellation(alloc, &pos, &idx, null, 25.0);
    defer mesh.deinit();
    try std.testing.expectEqual(@as(u32, 4), mesh.countBoundaryEdges());

    const view = hlr.ViewBasis.fromPreset(.iso);
    var segs = try hlr.computeHlr(alloc, &mesh, view, hlr.EDGE_ALL_PART, true);
    defer segs.deinit(alloc);

    const ppm = try renderToImageWithFlags(
        alloc,
        &mesh,
        view,
        segs.items,
        128,
        96,
        .ppm,
        FLAG_SHADED | FLAG_HIGHLIGHT_BOUNDARY | FLAG_HIGHLIGHT_BACKFACE,
    );
    defer alloc.free(ppm);

    const header_len = "P6\n128 96\n255\n".len;
    const pixels = ppm[header_len..];
    var found_crimson = false;
    var found_backface_tint = false;
    var pi: usize = 0;
    while (pi + 2 < pixels.len) : (pi += 3) {
        const r = pixels[pi + 0];
        const g = pixels[pi + 1];
        const b = pixels[pi + 2];
        if (r > 200 and g < 60 and b >= 50 and b <= 100) found_crimson = true;
        if (r > 220 and g >= 95 and g <= 185 and b <= 70) found_backface_tint = true;
    }
    try std.testing.expect(found_crimson);
    try std.testing.expect(found_backface_tint);
}

test "a3drlib 2D section raster and 3D cutaway PNG render visible hatch and differ from unclipped 3D view" {
    const alloc = std.testing.allocator;
    const pos = [_]f32{
        -10, -10, -10,  10, -10, -10,  10, 10, -10,  -10, 10, -10,
        -10, -10,  10,  10, -10,  10,  10, 10,  10,  -10, 10,  10,
    };
    const idx = [_]u32{
        0, 2, 1, 0, 3, 2,
        4, 5, 6, 4, 6, 7,
        0, 1, 5, 0, 5, 4,
        2, 3, 7, 2, 7, 6,
        1, 2, 6, 1, 6, 5,
        3, 0, 4, 3, 4, 7,
    };
    var mesh = try hlr.PartEdgeMesh.buildFromTessellation(alloc, &pos, &idx, null, 25.0);
    defer mesh.deinit();

    // 1. 2D section PNG + PPM pixel verification (contour + ANSI31 blue hatch pixels)
    var sec = try section.computeSectionSlice(alloc, &pos, &idx, .{ 0, 0, 0 }, .{ 0, 0, 1 }, 2.0, 45.0, true);
    defer sec.deinit(alloc);
    const sec_png = try renderSection2DToImage(alloc, &sec, 128, 128, .png);
    defer alloc.free(sec_png);
    try std.testing.expect(std.mem.startsWith(u8, sec_png, &[_]u8{ 0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A }));

    const sec_ppm = try renderSection2DToImage(alloc, &sec, 128, 128, .ppm);
    defer alloc.free(sec_ppm);
    const sec_hdr = "P6\n128 128\n255\n".len;
    var dark_contour_px: usize = 0;
    var blue_hatch_px: usize = 0;
    var i: usize = sec_hdr;
    while (i + 2 < sec_ppm.len) : (i += 3) {
        const r = sec_ppm[i];
        const g = sec_ppm[i + 1];
        const b = sec_ppm[i + 2];
        if (r < 40 and g < 40 and b < 40) dark_contour_px += 1;
        if (b > 180 and @as(u16, b) > @as(u16, r) + 40) blue_hatch_px += 1;
    }
    try std.testing.expect(dark_contour_px > 50);
    try std.testing.expect(blue_hatch_px > 50);

    // 2. 3D cutaway PNG + PPM vs unclipped 3D PPM from identical camera angle
    const view = hlr.ViewBasis.fromPreset(.iso);
    var segs = try hlr.computeHlr(alloc, &mesh, view, hlr.EDGE_ALL_PART, false);
    defer segs.deinit(alloc);
    const unclipped_ppm = try renderToImage(alloc, &mesh, view, segs.items, 128, 128, .ppm, true);
    defer alloc.free(unclipped_ppm);

    const cut_png = try renderCutawayToImage(alloc, &mesh, &pos, &idx, view, .{ 0, 0, 0 }, .{ 0, 0, 1 }, 2.0, 45.0, 128, 128, .png, hlr.EDGE_ALL_PART, FLAG_SHADED);
    defer alloc.free(cut_png);
    try std.testing.expect(std.mem.startsWith(u8, cut_png, &[_]u8{ 0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A }));

    const cut_ppm = try renderCutawayToImage(alloc, &mesh, &pos, &idx, view, .{ 0, 0, 0 }, .{ 0, 0, 1 }, 2.0, 45.0, 128, 128, .ppm, hlr.EDGE_ALL_PART, FLAG_SHADED);
    defer alloc.free(cut_ppm);

    var diff_pixels: usize = 0;
    var j: usize = sec_hdr;
    while (j + 2 < cut_ppm.len and j + 2 < unclipped_ppm.len) : (j += 3) {
        if (cut_ppm[j] != unclipped_ppm[j] or cut_ppm[j + 1] != unclipped_ppm[j + 1] or cut_ppm[j + 2] != unclipped_ppm[j + 2]) {
            diff_pixels += 1;
        }
    }
    // Cutaway must visibly discard half-space & render hatched cut cap
    try std.testing.expect(diff_pixels > 500);
}
