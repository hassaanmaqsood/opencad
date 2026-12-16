const std = @import("std");
const memory = @import("memory.zig");
const autodiff = @import("autodiff.zig");
const dag_mod = @import("autodiff/dag.zig");
const rewrite = @import("autodiff/rewrite.zig");
const reg_tape = @import("autodiff/reg_tape.zig");

pub const GPU_TAPE_MAGIC: u32 = 0x4F435450; // "OCTP"
pub const GPU_TAPE_VERSION: u32 = 1;

/// WebGPU WGSL std140/std430-compatible header packed at the start of `cad_get_implicit_reg_tape_ptr()`.
/// Trailing `clauses: array<vec2<u32>>` begins immediately at byte offset 64.
pub const GpuTapeHeader = extern struct {
    magic: u32,         // 0x00: 0x4F435450 ("OCTP")
    version: u32,       // 0x04: 1
    clause_count: u32,  // 0x08: number of 8-byte RegClause words following header
    reg_count: u32,     // 0x0C: physical registers required (<= 32)
    output_reg: u32,    // 0x10: register holding final SDF value
    l_alg: f32,         // 0x14: certified algebraic Lipschitz upper bound
    _pad0: u32 = 0,     // 0x18: reserved
    _pad1: u32 = 0,     // 0x1C: reserved
    bbox_min: [4]f32,   // 0x20: vec4<f32> (x, y, z, 0)
    bbox_max: [4]f32,   // 0x30: vec4<f32> (x, y, z, 0)

    comptime {
        std.debug.assert(@sizeOf(GpuTapeHeader) == 64);
        std.debug.assert(@offsetOf(GpuTapeHeader, "magic") == 0);
        std.debug.assert(@offsetOf(GpuTapeHeader, "version") == 4);
        std.debug.assert(@offsetOf(GpuTapeHeader, "clause_count") == 8);
        std.debug.assert(@offsetOf(GpuTapeHeader, "reg_count") == 12);
        std.debug.assert(@offsetOf(GpuTapeHeader, "output_reg") == 16);
        std.debug.assert(@offsetOf(GpuTapeHeader, "l_alg") == 20);
        std.debug.assert(@offsetOf(GpuTapeHeader, "bbox_min") == 32);
        std.debug.assert(@offsetOf(GpuTapeHeader, "bbox_max") == 48);
        std.debug.assert(@sizeOf(reg_tape.RegClause) == 8);
        std.debug.assert(@sizeOf(GpuTapeHeader) % 16 == 0);
    }
};

var active_gpu_tape_buf: std.ArrayList(u8) = .empty;
var active_l_alg: f32 = 1.0;

pub fn resetGpuTape() void {
    active_gpu_tape_buf.deinit(memory.persistent_allocator);
    active_gpu_tape_buf = .empty;
    active_l_alg = 1.0;
}

pub fn getTapePtr() ?[*]const u8 {
    if (active_gpu_tape_buf.items.len == 0) return null;
    return active_gpu_tape_buf.items.ptr;
}

pub fn getTapeLen() u32 {
    return @intCast(active_gpu_tape_buf.items.len);
}

pub fn getTapeLAlg() f32 {
    return active_l_alg;
}

pub fn getTapeHeaderPtr() ?*const GpuTapeHeader {
    if (active_gpu_tape_buf.items.len < @sizeOf(GpuTapeHeader)) return null;
    return @ptrCast(@alignCast(active_gpu_tape_buf.items.ptr));
}

pub fn packRegTape(tape: *const reg_tape.RegTape, l_alg: f64, bmin: [3]f64, bmax: [3]f64) !void {
    const alloc = memory.persistent_allocator;
    const total_bytes = @sizeOf(GpuTapeHeader) + tape.clauses.len * @sizeOf(reg_tape.RegClause);
    active_gpu_tape_buf.clearRetainingCapacity();
    try active_gpu_tape_buf.resize(alloc, total_bytes);

    const l_f32: f32 = if (std.math.isFinite(l_alg) and l_alg > 0.0) @floatCast(l_alg) else 1.0;
    active_l_alg = l_f32;

    const hdr = GpuTapeHeader{
        .magic = GPU_TAPE_MAGIC,
        .version = GPU_TAPE_VERSION,
        .clause_count = @intCast(tape.clauses.len),
        .reg_count = tape.reg_count,
        .output_reg = tape.output_reg,
        .l_alg = l_f32,
        .bbox_min = .{ @floatCast(bmin[0]), @floatCast(bmin[1]), @floatCast(bmin[2]), 0.0 },
        .bbox_max = .{ @floatCast(bmax[0]), @floatCast(bmax[1]), @floatCast(bmax[2]), 0.0 },
    };
    @memcpy(active_gpu_tape_buf.items[0..@sizeOf(GpuTapeHeader)], std.mem.asBytes(&hdr));
    if (tape.clauses.len > 0) {
        const clause_bytes = std.mem.sliceAsBytes(tape.clauses);
        @memcpy(active_gpu_tape_buf.items[@sizeOf(GpuTapeHeader)..total_bytes], clause_bytes);
    }
}

pub fn packExpressionTape(expr: *const autodiff.Expression, bmin: [3]f64, bmax: [3]f64) !void {
    const alloc = memory.persistent_allocator;
    var dag = try dag_mod.SsaDag.fromExpression(alloc, expr);
    defer dag.deinit();

    const dom = [3][2]f64{ .{ bmin[0], bmax[0] }, .{ bmin[1], bmax[1] }, .{ bmin[2], bmax[2] } };
    try rewrite.optimizeDag(alloc, &dag, dom);
    const l_alg = try rewrite.computeLipschitzBound(alloc, &dag, dom);

    var tape = try reg_tape.compileFromDag(alloc, &dag, 32);
    defer tape.deinit();
    tape.l_alg = l_alg;

    try packRegTape(&tape, l_alg, bmin, bmax);
}

test "K6 GpuTapeHeader std140/std430 offsets and packed RegTape export verify cleanly" {
    const alloc = std.testing.allocator;
    var vm = std.StringHashMap(u32).init(alloc);
    defer vm.deinit();
    try vm.put("x", 0);
    try vm.put("y", 1);
    try vm.put("z", 2);

    var expr = try autodiff.compileExpressionWithContext(alloc, "sqrt(x*x + y*y + z*z) - 5.0", .field, &vm);
    defer expr.deinit();

    try packExpressionTape(&expr, .{ -10, -10, -10 }, .{ 10, 10, 10 });
    defer resetGpuTape();

    try std.testing.expect(getTapePtr() != null);
    const byte_len = getTapeLen();
    try std.testing.expect(byte_len > @sizeOf(GpuTapeHeader));
    try std.testing.expectEqual(@as(u32, 0), (byte_len - @sizeOf(GpuTapeHeader)) % @sizeOf(reg_tape.RegClause));

    const hdr = getTapeHeaderPtr().?;
    try std.testing.expectEqual(GPU_TAPE_MAGIC, hdr.magic);
    try std.testing.expectEqual(GPU_TAPE_VERSION, hdr.version);
    try std.testing.expect(hdr.clause_count > 0);
    try std.testing.expect(hdr.l_alg >= 1.0);
}
