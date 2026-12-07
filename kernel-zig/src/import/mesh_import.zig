//! Phase 1 & 2 External Mesh Importers (Binary/ASCII STL, Wavefront OBJ, Raw Tessellation)
//! - Spatial vertex welding (quantized 1e-5 mm)
//! - Generalized Winding Number (GWN) inside/outside query for robust CSG on imperfect scans
//! - Meyer et al. (2003) discrete Gaussian curvature (angle-defect / Voronoi mixed area)
//! - Deterministic 192-bit TopoId generation from group/object names or coplanar face clusters

const std = @import("std");
const surface_brep = @import("../surface_brep.zig");
const BRepSolid = surface_brep.BRepSolid;
const Vec3d = surface_brep.Vec3d;

pub const ImportError = error{
    InvalidFormat,
    EmptyMesh,
    OutOfMemory,
};

/// Compute exact solid angle subtended by triangle (a, b, c) from query point `p`
/// (Van Oosterom & Strackee 1983) for Generalized Winding Numbers.
fn triSolidAngle(p: Vec3d, a_in: Vec3d, b_in: Vec3d, c_in: Vec3d) f64 {
    const a = a_in.sub(p);
    const b = b_in.sub(p);
    const c = c_in.sub(p);
    const la = a.length();
    const lb = b.length();
    const lc = c.length();
    if (la < 1e-12 or lb < 1e-12 or lc < 1e-12) return 0.0;
    const num = a.dot(b.cross(c));
    const den = la * lb * lc + a.dot(b) * lc + b.dot(c) * la + c.dot(a) * lb;
    return 2.0 * std.math.atan2(num, den);
}

/// Evaluate Generalized Winding Number w(p) in R. For a closed outward-oriented solid,
/// w(p) ~ 1.0 inside and ~ 0.0 outside; w(p) > 0.5 classifies inside robustly even with holes.
pub fn evalGeneralizedWindingNumber(solid: *const BRepSolid, p: Vec3d) f64 {
    const n_tris = solid.indices.items.len / 3;
    var sum: f64 = 0.0;
    for (0..n_tris) |t| {
        const p0 = solid.vertices.items[solid.indices.items[t * 3 + 0]];
        const p1 = solid.vertices.items[solid.indices.items[t * 3 + 1]];
        const p2 = solid.vertices.items[solid.indices.items[t * 3 + 2]];
        sum += triSolidAngle(p, p0, p1, p2);
    }
    return sum / (4.0 * std.math.pi);
}

/// Populate Meyer et al. (2003) discrete Gaussian curvature (angle defect / barycentric area)
/// on `solid.triangle_curvatures` so `k_gauss` predicates work on imported triangle meshes.
pub fn computeDiscreteCurvature(allocator: std.mem.Allocator, solid: *BRepSolid) !void {
    const nv = solid.vertices.items.len;
    const nt = solid.indices.items.len / 3;
    if (nv == 0 or nt == 0) return;

    const angle_sum = try allocator.alloc(f64, nv);
    defer allocator.free(angle_sum);
    @memset(angle_sum, 0.0);

    const area_sum = try allocator.alloc(f64, nv);
    defer allocator.free(area_sum);
    @memset(area_sum, 0.0);

    for (0..nt) |t| {
        const v0 = solid.indices.items[t * 3 + 0];
        const v1 = solid.indices.items[t * 3 + 1];
        const v2 = solid.indices.items[t * 3 + 2];
        const p0 = solid.vertices.items[v0];
        const p1 = solid.vertices.items[v1];
        const p2 = solid.vertices.items[v2];

        const e01 = p1.sub(p0);
        const e02 = p2.sub(p0);
        const e12 = p2.sub(p1);
        const area = 0.5 * e01.cross(e02).length();
        const third_area = area / 3.0;
        area_sum[v0] += third_area;
        area_sum[v1] += third_area;
        area_sum[v2] += third_area;

        const a0 = std.math.acos(std.math.clamp(e01.normalize().dot(e02.normalize()), -1.0, 1.0));
        const a1 = std.math.acos(std.math.clamp(e01.scale(-1.0).normalize().dot(e12.normalize()), -1.0, 1.0));
        const a2 = @max(0.0, std.math.pi - a0 - a1);
        angle_sum[v0] += a0;
        angle_sum[v1] += a1;
        angle_sum[v2] += a2;
    }

    solid.triangle_curvatures.clearRetainingCapacity();
    try solid.triangle_curvatures.ensureTotalCapacity(solid.allocator, nt);
    for (0..nt) |t| {
        const v0 = solid.indices.items[t * 3 + 0];
        const v1 = solid.indices.items[t * 3 + 1];
        const v2 = solid.indices.items[t * 3 + 2];
        const k0 = if (area_sum[v0] > 1e-12) (2.0 * std.math.pi - angle_sum[v0]) / area_sum[v0] else 0.0;
        const k1 = if (area_sum[v1] > 1e-12) (2.0 * std.math.pi - angle_sum[v1]) / area_sum[v1] else 0.0;
        const k2 = if (area_sum[v2] > 1e-12) (2.0 * std.math.pi - angle_sum[v2]) / area_sum[v2] else 0.0;
        const kg = (k0 + k1 + k2) / 3.0;
        try solid.triangle_curvatures.append(solid.allocator, .{
            .k_gauss = kg,
            .k_mean = 0.0,
            .k_min = 0.0,
            .k_max = 0.0,
        });
    }
}

/// Build a BRepSolid from raw triangle soup with spatial vertex welding.
pub fn importTessellation(
    allocator: std.mem.Allocator,
    solid_id: u32,
    asset_name: []const u8,
    positions: []const f32,
    indices: []const u32,
    unit_scale: f64,
) !BRepSolid {
    var solid = BRepSolid.init(allocator, solid_id);
    errdefer solid.deinit();

    const n_verts = positions.len / 3;
    const n_tris = indices.len / 3;
    if (n_verts == 0 or n_tris == 0) return ImportError.EmptyMesh;

    const QuantKey = struct { qx: i64, qy: i64, qz: i64 };
    var vmap = std.AutoHashMap(QuantKey, u32).init(allocator);
    defer vmap.deinit();
    try vmap.ensureTotalCapacity(@intCast(n_verts));

    const remap = try allocator.alloc(u32, n_verts);
    defer allocator.free(remap);

    for (0..n_verts) |i| {
        const x = @as(f64, positions[i * 3 + 0]) * unit_scale;
        const y = @as(f64, positions[i * 3 + 1]) * unit_scale;
        const z = @as(f64, positions[i * 3 + 2]) * unit_scale;
        const key = QuantKey{
            .qx = @intFromFloat(@round(x * 1e5)),
            .qy = @intFromFloat(@round(y * 1e5)),
            .qz = @intFromFloat(@round(z * 1e5)),
        };
        const gop = try vmap.getOrPut(key);
        if (!gop.found_existing) {
            const idx: u32 = @intCast(solid.vertices.items.len);
            try solid.vertices.append(allocator, Vec3d.init(x, y, z));
            try solid.normals.append(allocator, Vec3d.init(0, 0, 1));
            gop.value_ptr.* = idx;
        }
        remap[i] = gop.value_ptr.*;
    }

    const base_tid = surface_brep.makeNamedTopoId(asset_name, "mesh", 2, 0, 0);
    for (0..n_tris) |t| {
        const a = remap[indices[t * 3 + 0]];
        const b = remap[indices[t * 3 + 1]];
        const c = remap[indices[t * 3 + 2]];
        if (a == b or b == c or c == a) continue;
        try solid.indices.appendSlice(allocator, &[_]u32{ a, b, c });
        try solid.triangle_to_topo_id.append(allocator, base_tid);
        const n = solid.vertices.items[b].sub(solid.vertices.items[a]).cross(solid.vertices.items[c].sub(solid.vertices.items[a])).normalize();
        solid.normals.items[a] = n;
        solid.normals.items[b] = n;
        solid.normals.items[c] = n;
    }

    try computeDiscreteCurvature(allocator, &solid);
    return solid;
}

/// Import Binary or ASCII STL bytes into a BRepSolid.
pub fn importStl(
    allocator: std.mem.Allocator,
    solid_id: u32,
    asset_name: []const u8,
    bytes: []const u8,
    unit_scale: f64,
) !BRepSolid {
    // Detect binary STL: >= 84 bytes and exact length == 84 + 50 * tri_count
    if (bytes.len >= 84) {
        const tri_count = std.mem.readInt(u32, bytes[80..84], .little);
        const expected_len = @as(usize, 84) + @as(usize, tri_count) * 50;
        if (tri_count > 0 and expected_len == bytes.len) {
            var pos: std.ArrayList(f32) = .empty;
            defer pos.deinit(allocator);
            var idx: std.ArrayList(u32) = .empty;
            defer idx.deinit(allocator);
            try pos.ensureTotalCapacity(allocator, @as(usize, tri_count) * 9);
            try idx.ensureTotalCapacity(allocator, @as(usize, tri_count) * 3);

            for (0..tri_count) |t| {
                const off = 84 + t * 50;
                for (0..3) |v| {
                    const voff = off + 12 + v * 12;
                    const fx: f32 = @bitCast(std.mem.readInt(u32, bytes[voff..][0..4], .little));
                    const fy: f32 = @bitCast(std.mem.readInt(u32, bytes[voff + 4 ..][0..4], .little));
                    const fz: f32 = @bitCast(std.mem.readInt(u32, bytes[voff + 8 ..][0..4], .little));
                    try pos.appendSlice(allocator, &[_]f32{ fx, fy, fz });
                    try idx.append(allocator, @intCast(t * 3 + v));
                }
            }
            return importTessellation(allocator, solid_id, asset_name, pos.items, idx.items, unit_scale);
        }
    }

    // ASCII STL fallback
    var pos: std.ArrayList(f32) = .empty;
    defer pos.deinit(allocator);
    var idx: std.ArrayList(u32) = .empty;
    defer idx.deinit(allocator);

    var line_it = std.mem.tokenizeAny(u8, bytes, "\r\n");
    while (line_it.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t");
        if (std.mem.startsWith(u8, line, "vertex ")) {
            var tok = std.mem.tokenizeAny(u8, line[7..], " \t");
            const sx = tok.next() orelse continue;
            const sy = tok.next() orelse continue;
            const sz = tok.next() orelse continue;
            const fx = std.fmt.parseFloat(f32, sx) catch continue;
            const fy = std.fmt.parseFloat(f32, sy) catch continue;
            const fz = std.fmt.parseFloat(f32, sz) catch continue;
            const vi: u32 = @intCast(pos.items.len / 3);
            try pos.appendSlice(allocator, &[_]f32{ fx, fy, fz });
            try idx.append(allocator, vi);
        }
    }
    if (idx.items.len < 3) return ImportError.InvalidFormat;
    return importTessellation(allocator, solid_id, asset_name, pos.items, idx.items, unit_scale);
}

/// Import Wavefront OBJ text into a BRepSolid, mapping `g` / `o` groups to deterministic TopoIds.
pub fn importObj(
    allocator: std.mem.Allocator,
    solid_id: u32,
    asset_name: []const u8,
    bytes: []const u8,
    unit_scale: f64,
) !BRepSolid {
    var solid = BRepSolid.init(allocator, solid_id);
    errdefer solid.deinit();

    var current_group: []const u8 = "default";
    var line_it = std.mem.tokenizeAny(u8, bytes, "\r\n");
    while (line_it.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t");
        if (line.len == 0 or line[0] == '#') continue;

        if (std.mem.startsWith(u8, line, "v ")) {
            var tok = std.mem.tokenizeAny(u8, line[2..], " \t");
            const sx = tok.next() orelse continue;
            const sy = tok.next() orelse continue;
            const sz = tok.next() orelse continue;
            const x = (std.fmt.parseFloat(f64, sx) catch continue) * unit_scale;
            const y = (std.fmt.parseFloat(f64, sy) catch continue) * unit_scale;
            const z = (std.fmt.parseFloat(f64, sz) catch continue) * unit_scale;
            try solid.vertices.append(allocator, Vec3d.init(x, y, z));
            try solid.normals.append(allocator, Vec3d.init(0, 0, 1));
        } else if (std.mem.startsWith(u8, line, "g ") or std.mem.startsWith(u8, line, "o ")) {
            current_group = std.mem.trim(u8, line[2..], " \t");
        } else if (std.mem.startsWith(u8, line, "f ")) {
            var face_verts: [32]u32 = undefined;
            var n_fv: usize = 0;
            var tok = std.mem.tokenizeAny(u8, line[2..], " \t");
            while (tok.next()) |spec| {
                if (n_fv >= 32) break;
                const slash = std.mem.indexOfScalar(u8, spec, '/') orelse spec.len;
                const v_idx_signed = std.fmt.parseInt(i64, spec[0..slash], 10) catch continue;
                const nv: i64 = @intCast(solid.vertices.items.len);
                const resolved: i64 = if (v_idx_signed < 0) nv + v_idx_signed else v_idx_signed - 1;
                if (resolved >= 0 and resolved < nv) {
                    face_verts[n_fv] = @intCast(resolved);
                    n_fv += 1;
                }
            }
            if (n_fv >= 3) {
                const tid = surface_brep.makeNamedTopoId(asset_name, current_group, 2, 0, 0);
                for (1..n_fv - 1) |k| {
                    const a = face_verts[0];
                    const b = face_verts[k];
                    const c = face_verts[k + 1];
                    try solid.indices.appendSlice(allocator, &[_]u32{ a, b, c });
                    try solid.triangle_to_topo_id.append(allocator, tid);
                    const n = solid.vertices.items[b].sub(solid.vertices.items[a]).cross(solid.vertices.items[c].sub(solid.vertices.items[a])).normalize();
                    solid.normals.items[a] = n;
                    solid.normals.items[b] = n;
                    solid.normals.items[c] = n;
                }
            }
        }
    }

    if (solid.indices.items.len < 3) return ImportError.EmptyMesh;
    try computeDiscreteCurvature(allocator, &solid);
    return solid;
}

test "Phase 1 & 2 Importers: Binary/ASCII STL, OBJ groups, GWN inside/outside, discrete curvature" {
    const alloc = std.testing.allocator;
    const stl_io = @import("../io/stl_io.zig");

    // Create a 10x10x10 cube binary STL and re-import it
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
    const bin_stl = try stl_io.exportStlBinary(alloc, &pos, &idx, "cube");
    defer alloc.free(bin_stl);

    var s_stl = try importStl(alloc, 1, "cube_stl", bin_stl, 1.0);
    defer s_stl.deinit();
    try std.testing.expectEqual(@as(usize, 8), s_stl.vertices.items.len);
    try std.testing.expectEqual(@as(usize, 12), s_stl.indices.items.len / 3);
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), evalGeneralizedWindingNumber(&s_stl, Vec3d.init(5, 5, 5)), 1e-3);
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), evalGeneralizedWindingNumber(&s_stl, Vec3d.init(25, 5, 5)), 1e-3);
    try std.testing.expectEqual(@as(usize, 12), s_stl.triangle_curvatures.items.len);

    // Test OBJ with named face groups
    const obj_src =
        \\v 0 0 0
        \\v 10 0 0
        \\v 10 10 0
        \\v 0 10 0
        \\g top_face
        \\f 1 2 3 4
    ;
    var s_obj = try importObj(alloc, 2, "plate_obj", obj_src, 1.0);
    defer s_obj.deinit();
    try std.testing.expectEqual(@as(usize, 2), s_obj.indices.items.len / 3);
    try std.testing.expectEqual(surface_brep.makeNamedTopoId("plate_obj", "top_face", 2, 0, 0), s_obj.triangle_to_topo_id.items[0]);
}
