const std = @import("std");
const memory = @import("../memory.zig");

pub inline fn toF16Floor(v: f64) f16 {
    if (std.math.isNan(v)) return -std.math.inf(f16);
    if (v <= -65504.0) return -std.math.inf(f16);
    if (v >= 65504.0) return @as(f16, 65504.0);
    var h: f16 = @floatCast(v);
    if (@as(f64, h) > v) {
        if (h == 0.0) {
            // Smallest negative subnormal in f16 is 0x8001
            return @bitCast(@as(u16, 0x8001));
        }
        const bits: u16 = @bitCast(h);
        const next_bits: u16 = if ((bits & 0x8000) != 0) bits + 1 else bits - 1;
        h = @bitCast(next_bits);
    }
    return h;
}

pub inline fn toF16Ceil(v: f64) f16 {
    if (std.math.isNan(v)) return std.math.inf(f16);
    if (v >= 65504.0) return std.math.inf(f16);
    if (v <= -65504.0) return @as(f16, -65504.0);
    var h: f16 = @floatCast(v);
    if (@as(f64, h) < v) {
        if (h == 0.0) {
            // Smallest positive subnormal in f16 is 0x0001
            return @bitCast(@as(u16, 0x0001));
        }
        const bits: u16 = @bitCast(h);
        const next_bits: u16 = if ((bits & 0x8000) != 0) bits - 1 else bits + 1;
        h = @bitCast(next_bits);
    }
    return h;
}

inline fn readGridScalar(slice: []const u8, gx: u32, gy: u32, ix: u32, iy: u32, iz: u32, is_f64: bool) f64 {
    const idx = @as(usize, iz) * @as(usize, gy) * @as(usize, gx) + @as(usize, iy) * @as(usize, gx) + @as(usize, ix);
    if (is_f64) {
        const off = idx * 8;
        return @bitCast(std.mem.readInt(u64, slice[off..][0..8], .little));
    } else {
        const off = idx * 4;
        const val_f32: f32 = @bitCast(std.mem.readInt(u32, slice[off..][0..4], .little));
        return @floatCast(val_f32);
    }
}

pub const MipLevel = struct {
    gx: u32,
    gy: u32,
    gz: u32,
    mins: []f16,
    maxs: []f16,
};

pub const FieldMipPyramid = struct {
    slot: u32,
    generation: u64,
    src_gx: u32,
    src_gy: u32,
    src_gz: u32,
    is_f64: bool,
    levels: std.ArrayList(MipLevel),
    alloc: std.mem.Allocator,

    pub fn deinit(self: *FieldMipPyramid) void {
        for (self.levels.items) |lv| {
            self.alloc.free(lv.mins);
            self.alloc.free(lv.maxs);
        }
        self.levels.deinit(self.alloc);
    }

    pub fn build(
        alloc: std.mem.Allocator,
        slot: u32,
        generation: u64,
        slice: []const u8,
        src_gx: u32,
        src_gy: u32,
        src_gz: u32,
        is_f64: bool,
    ) !FieldMipPyramid {
        var pyr = FieldMipPyramid{
            .slot = slot,
            .generation = generation,
            .src_gx = src_gx,
            .src_gy = src_gy,
            .src_gz = src_gz,
            .is_f64 = is_f64,
            .levels = .empty,
            .alloc = alloc,
        };
        errdefer pyr.deinit();

        // Level 0: 2x2x2 ceil(n/2) summary of raw grid
        const l0_gx = (src_gx + 1) >> 1;
        const l0_gy = (src_gy + 1) >> 1;
        const l0_gz = (src_gz + 1) >> 1;
        const l0_cnt: usize = @as(usize, l0_gx) * @as(usize, l0_gy) * @as(usize, l0_gz);
        const l0_mins = try alloc.alloc(f16, l0_cnt);
        errdefer alloc.free(l0_mins);
        const l0_maxs = try alloc.alloc(f16, l0_cnt);
        errdefer alloc.free(l0_maxs);

        var pz: u32 = 0;
        while (pz < l0_gz) : (pz += 1) {
            const z0 = pz * 2;
            const z1 = @min(src_gz, z0 + 2);
            var py: u32 = 0;
            while (py < l0_gy) : (py += 1) {
                const y0 = py * 2;
                const y1 = @min(src_gy, y0 + 2);
                var px: u32 = 0;
                while (px < l0_gx) : (px += 1) {
                    const x0 = px * 2;
                    const x1 = @min(src_gx, x0 + 2);
                    var lo: f64 = std.math.inf(f64);
                    var hi: f64 = -std.math.inf(f64);
                    var iz = z0;
                    while (iz < z1) : (iz += 1) {
                        var iy = y0;
                        while (iy < y1) : (iy += 1) {
                            var ix = x0;
                            while (ix < x1) : (ix += 1) {
                                const v = readGridScalar(slice, src_gx, src_gy, ix, iy, iz, is_f64);
                                if (v < lo) lo = v;
                                if (v > hi) hi = v;
                            }
                        }
                    }
                    const dst_i = (@as(usize, pz) * @as(usize, l0_gy) + @as(usize, py)) * @as(usize, l0_gx) + @as(usize, px);
                    l0_mins[dst_i] = toF16Floor(lo);
                    l0_maxs[dst_i] = toF16Ceil(hi);
                }
            }
        }
        try pyr.levels.append(alloc, .{ .gx = l0_gx, .gy = l0_gy, .gz = l0_gz, .mins = l0_mins, .maxs = l0_maxs });

        // Higher mip levels via ceil(n/2) downsampling until 1x1x1
        while (true) {
            const prev = pyr.levels.items[pyr.levels.items.len - 1];
            if (prev.gx <= 1 and prev.gy <= 1 and prev.gz <= 1) break;
            if (pyr.levels.items.len >= 12) break;

            const nx = (prev.gx + 1) >> 1;
            const ny = (prev.gy + 1) >> 1;
            const nz = (prev.gz + 1) >> 1;
            const cnt: usize = @as(usize, nx) * @as(usize, ny) * @as(usize, nz);
            const mins = try alloc.alloc(f16, cnt);
            errdefer alloc.free(mins);
            const maxs = try alloc.alloc(f16, cnt);
            errdefer alloc.free(maxs);

            pz = 0;
            while (pz < nz) : (pz += 1) {
                const z0 = pz * 2;
                const z1 = @min(prev.gz, z0 + 2);
                var py: u32 = 0;
                while (py < ny) : (py += 1) {
                    const y0 = py * 2;
                    const y1 = @min(prev.gy, y0 + 2);
                    var px: u32 = 0;
                    while (px < nx) : (px += 1) {
                        const x0 = px * 2;
                        const x1 = @min(prev.gx, x0 + 2);
                        var lo: f16 = std.math.inf(f16);
                        var hi: f16 = -std.math.inf(f16);
                        var iz = z0;
                        while (iz < z1) : (iz += 1) {
                            var iy = y0;
                            while (iy < y1) : (iy += 1) {
                                var ix = x0;
                                while (ix < x1) : (ix += 1) {
                                    const si = (@as(usize, iz) * @as(usize, prev.gy) + @as(usize, iy)) * @as(usize, prev.gx) + @as(usize, ix);
                                    if (prev.mins[si] < lo) lo = prev.mins[si];
                                    if (prev.maxs[si] > hi) hi = prev.maxs[si];
                                }
                            }
                        }
                        const di = (@as(usize, pz) * @as(usize, ny) + @as(usize, py)) * @as(usize, nx) + @as(usize, px);
                        mins[di] = lo;
                        maxs[di] = hi;
                    }
                }
            }
            try pyr.levels.append(alloc, .{ .gx = nx, .gy = ny, .gz = nz, .mins = mins, .maxs = maxs });
        }

        return pyr;
    }

    /// O(1) conservative bounding query over raw lattice node indices `[cx0..cx1] x [cy0..cy1] x [cz0..cz1]` inclusive.
    /// Reads at most 2x2x2 = 8 f16 entries from the coarsest level where the span fits in <= 2 mip cells per axis.
    pub fn queryNodeRangeO1(self: *const FieldMipPyramid, cx0: u32, cx1: u32, cy0: u32, cy1: u32, cz0: u32, cz1: u32) struct { lo: f64, hi: f64 } {
        if (self.levels.items.len == 0) return .{ .lo = -std.math.inf(f64), .hi = std.math.inf(f64) };
        const x0 = @min(cx0, self.src_gx - 1);
        const x1 = @min(cx1, self.src_gx - 1);
        const y0 = @min(cy0, self.src_gy - 1);
        const y1 = @min(cy1, self.src_gy - 1);
        const z0 = @min(cz0, self.src_gz - 1);
        const z1 = @min(cz1, self.src_gz - 1);

        var chosen_lv: usize = self.levels.items.len - 1;
        for (self.levels.items, 0..) |_, li| {
            const shift: u5 = @intCast(li + 1);
            if (((x1 >> shift) - (x0 >> shift) <= 1) and
                ((y1 >> shift) - (y0 >> shift) <= 1) and
                ((z1 >> shift) - (z0 >> shift) <= 1))
            {
                chosen_lv = li;
                break;
            }
        }

        const lv = self.levels.items[chosen_lv];
        const shift: u5 = @intCast(chosen_lv + 1);
        const mx0 = @min(x0 >> shift, lv.gx - 1);
        const mx1 = @min(x1 >> shift, lv.gx - 1);
        const my0 = @min(y0 >> shift, lv.gy - 1);
        const my1 = @min(y1 >> shift, lv.gy - 1);
        const mz0 = @min(z0 >> shift, lv.gz - 1);
        const mz1 = @min(z1 >> shift, lv.gz - 1);

        var lo: f64 = std.math.inf(f64);
        var hi: f64 = -std.math.inf(f64);
        var mz = mz0;
        while (mz <= mz1) : (mz += 1) {
            var my = my0;
            while (my <= my1) : (my += 1) {
                var mx = mx0;
                while (mx <= mx1) : (mx += 1) {
                    const i = (@as(usize, mz) * @as(usize, lv.gy) + @as(usize, my)) * @as(usize, lv.gx) + @as(usize, mx);
                    const v_lo: f64 = @floatCast(lv.mins[i]);
                    const v_hi: f64 = @floatCast(lv.maxs[i]);
                    if (v_lo < lo) lo = v_lo;
                    if (v_hi > hi) hi = v_hi;
                }
            }
        }
        return .{ .lo = lo, .hi = hi };
    }
};

const MAX_SLOTS: usize = 8;
var cached_pyramids: [MAX_SLOTS]?FieldMipPyramid = @splat(null);

pub fn resetAllMipmaps() void {
    for (&cached_pyramids) |*slot_opt| {
        if (slot_opt.*) |*p| {
            p.deinit();
            slot_opt.* = null;
        }
    }
}

pub fn getOrBuildPyramid(
    slot: u32,
    generation: u64,
    slice: []const u8,
    gx: u32,
    gy: u32,
    gz: u32,
    is_f64: bool,
) ?*const FieldMipPyramid {
    const s_idx = if (slot < MAX_SLOTS) slot else 0;
    if (cached_pyramids[s_idx]) |*existing| {
        if (existing.slot == slot and existing.generation == generation and
            existing.src_gx == gx and existing.src_gy == gy and existing.src_gz == gz and
            existing.is_f64 == is_f64)
        {
            return existing;
        }
        existing.deinit();
        cached_pyramids[s_idx] = null;
    }
    const built = FieldMipPyramid.build(memory.persistent_allocator, slot, generation, slice, gx, gy, gz, is_f64) catch return null;
    cached_pyramids[s_idx] = built;
    return &cached_pyramids[s_idx].?;
}

test "K3 outward-rounded f16 mipmap handles non-PoT f32/f64 grids and bounds exact trilinear extrema in O(1)" {
    const alloc = std.testing.allocator;
    // Non-PoT 7x5x3 f64 grid
    const gx: u32 = 7;
    const gy: u32 = 5;
    const gz: u32 = 3;
    const total = gx * gy * gz;
    const buf = try alloc.alloc(u8, total * 8);
    defer alloc.free(buf);

    var iz: u32 = 0;
    while (iz < gz) : (iz += 1) {
        var iy: u32 = 0;
        while (iy < gy) : (iy += 1) {
            var ix: u32 = 0;
            while (ix < gx) : (ix += 1) {
                const v: f64 = 40.0 + 12.3456789 * @as(f64, @floatFromInt(ix)) - 5.4321 * @as(f64, @floatFromInt(iy)) + 3.1415926 * @as(f64, @floatFromInt(iz));
                const idx = (@as(usize, iz) * gy + iy) * gx + ix;
                std.mem.writeInt(u64, buf[idx * 8 ..][0..8], @bitCast(v), .little);
            }
        }
    }

    var pyr = try FieldMipPyramid.build(alloc, 0, 1, buf, gx, gy, gz, true);
    defer pyr.deinit();

    // Non-PoT pyramid dimensions: L0 = 4x3x2, L1 = 2x2x1, L2 = 1x1x1
    try std.testing.expectEqual(@as(usize, 3), pyr.levels.items.len);
    try std.testing.expectEqual(@as(u32, 4), pyr.levels.items[0].gx);
    try std.testing.expectEqual(@as(u32, 3), pyr.levels.items[0].gy);
    try std.testing.expectEqual(@as(u32, 2), pyr.levels.items[0].gz);

    const q = pyr.queryNodeRangeO1(1, 5, 1, 3, 0, 2);
    var exact_lo: f64 = std.math.inf(f64);
    var exact_hi: f64 = -std.math.inf(f64);
    iz = 0;
    while (iz <= 2) : (iz += 1) {
        var iy: u32 = 1;
        while (iy <= 3) : (iy += 1) {
            var ix: u32 = 1;
            while (ix <= 5) : (ix += 1) {
                const v = readGridScalar(buf, gx, gy, ix, iy, iz, true);
                exact_lo = @min(exact_lo, v);
                exact_hi = @max(exact_hi, v);
            }
        }
    }
    // Strictly conservative outward rounding
    try std.testing.expect(q.lo <= exact_lo);
    try std.testing.expect(q.hi >= exact_hi);
    // And tight (not global min/max of entire domain!)
    try std.testing.expect(q.lo > readGridScalar(buf, gx, gy, 0, 4, 0, true));
}
