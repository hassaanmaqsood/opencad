const std = @import("std");

// ============================================================================
// CDML v1.0 Status Codes & Diagnostic Payloads (§13.1)
// ============================================================================

pub const CDML_OK: u32 = 0x0000;

// Parser & Schema (0x01xx)
pub const ERR_XML_SYNTAX: u32 = 0x0101;
pub const ERR_SCHEMA_VERSION: u32 = 0x0102;
pub const ERR_DAG_CYCLE: u32 = 0x0103;
pub const ERR_UNDEFINED_REF: u32 = 0x0104;
pub const ERR_IMPORT_CONFLICT: u32 = 0x0105;
pub const ERR_IMPORT_NOT_FOUND: u32 = 0x0106;
pub const ERR_ID_HASH_COLLISION: u32 = 0x0107;

// Autodiff & Expression (0x02xx)
pub const ERR_EXPR_DIV_ZERO: u32 = 0x0201;
pub const ERR_EXPR_NAN_INF: u32 = 0x0202;
pub const ERR_ASSERT_VIOLATED: u32 = 0x0203;
pub const ERR_EXPR_CONTEXT: u32 = 0x0204;

// Solver & Sketch (0x03xx)
pub const ERR_SKETCH_CONFLICT: u32 = 0x0301;
pub const ERR_SKETCH_DIVERGED: u32 = 0x0302;
pub const ERR_WIRE_OPEN_OR_SELF_INT: u32 = 0x0303;
pub const ERR_PROFILE_INVALID: u32 = 0x0304;

// B-Rep & Topology (0x04xx)
pub const ERR_SWEEP_SELF_INTERSECT: u32 = 0x0401;
pub const ERR_FILLET_RADIUS_COLLAPSE: u32 = 0x0402;
pub const ERR_SSI_CONVERGENCE: u32 = 0x0403;
pub const ERR_EULER_POINCARE: u32 = 0x0404;
pub const ERR_NON_MANIFOLD_EDGE: u32 = 0x0405;
pub const ERR_REGION_UNBOUNDED: u32 = 0x0406;
pub const ERR_TOPOID_OVERFLOW: u32 = 0x0407;
pub const ERR_BOOLEAN_COPLANAR: u32 = 0x0408;
pub const ERR_BOOLEAN_TANGENT: u32 = 0x0409;
pub const WARN_HELICAL_CURVATURE: u32 = 0x0410;

// Implicit & Field / Probes (0x05xx)
pub const ERR_IMPLICIT_EMPTY_DOMAIN: u32 = 0x0501;
pub const ERR_IMPLICIT_GRAD_ZERO: u32 = 0x0502;
pub const ERR_PROBE_INVALID_TARGET: u32 = 0x0503;
pub const ERR_PROBE_NO_MATCH: u32 = 0x0504;
pub const ERR_FUEL_EXCEEDED: u32 = 0x0511;
pub const CDML_WARN_BUDGET_CLAMPED: u32 = 0x0512;

pub fn getErrorName(code: u32) []const u8 {
    return switch (code) {
        CDML_OK => "CDML_OK",
        ERR_XML_SYNTAX => "ERR_XML_SYNTAX",
        ERR_SCHEMA_VERSION => "ERR_SCHEMA_VERSION",
        ERR_DAG_CYCLE => "ERR_DAG_CYCLE",
        ERR_UNDEFINED_REF => "ERR_UNDEFINED_REF",
        ERR_IMPORT_CONFLICT => "ERR_IMPORT_CONFLICT",
        ERR_IMPORT_NOT_FOUND => "ERR_IMPORT_NOT_FOUND",
        ERR_ID_HASH_COLLISION => "ERR_ID_HASH_COLLISION",
        ERR_EXPR_DIV_ZERO => "ERR_EXPR_DIV_ZERO",
        ERR_EXPR_NAN_INF => "ERR_EXPR_NAN_INF",
        ERR_ASSERT_VIOLATED => "ERR_ASSERT_VIOLATED",
        ERR_EXPR_CONTEXT => "ERR_EXPR_CONTEXT",
        ERR_SKETCH_CONFLICT => "ERR_SKETCH_CONFLICT",
        ERR_SKETCH_DIVERGED => "ERR_SKETCH_DIVERGED",
        ERR_WIRE_OPEN_OR_SELF_INT => "ERR_WIRE_OPEN_OR_SELF_INT",
        ERR_PROFILE_INVALID => "ERR_PROFILE_INVALID",
        ERR_SWEEP_SELF_INTERSECT => "ERR_SWEEP_SELF_INTERSECT",
        ERR_FILLET_RADIUS_COLLAPSE => "ERR_FILLET_RADIUS_COLLAPSE",
        ERR_SSI_CONVERGENCE => "ERR_SSI_CONVERGENCE",
        ERR_EULER_POINCARE => "ERR_EULER_POINCARE",
        ERR_NON_MANIFOLD_EDGE => "ERR_NON_MANIFOLD_EDGE",
        ERR_REGION_UNBOUNDED => "ERR_REGION_UNBOUNDED",
        ERR_TOPOID_OVERFLOW => "ERR_TOPOID_OVERFLOW",
        ERR_BOOLEAN_COPLANAR => "ERR_BOOLEAN_COPLANAR",
        ERR_BOOLEAN_TANGENT => "ERR_BOOLEAN_TANGENT",
        WARN_HELICAL_CURVATURE => "WARN_HELICAL_CURVATURE",
        ERR_IMPLICIT_EMPTY_DOMAIN => "ERR_IMPLICIT_EMPTY_DOMAIN",
        ERR_IMPLICIT_GRAD_ZERO => "ERR_IMPLICIT_GRAD_ZERO",
        ERR_PROBE_INVALID_TARGET => "ERR_PROBE_INVALID_TARGET",
        ERR_PROBE_NO_MATCH => "ERR_PROBE_NO_MATCH",
        ERR_FUEL_EXCEEDED => "ERR_FUEL_EXCEEDED",
        CDML_WARN_BUDGET_CLAMPED => "CDML_WARN_BUDGET_CLAMPED",
        else => "ERR_UNKNOWN",
    };
}

pub fn getDefaultFixHint(code: u32) []const u8 {
    return switch (code) {
        CDML_OK => "",
        ERR_XML_SYNTAX => "Run cdml_autofix() or check for unescaped '<'/'>' inside expr=\"...\" attributes and unclosed tags.",
        ERR_SCHEMA_VERSION => "Ensure root element is <cdml version=\"1.1\" units=\"mm\"> or cdml(version=\"1.1\", units=\"mm\") { ... }.",
        ERR_DAG_CYCLE => "Break circular references between <expr> definitions in <defs>.",
        ERR_UNDEFINED_REF => "Declare the referenced identifier in <defs> (<var> or <expr>) before referencing it.",
        ERR_IMPORT_CONFLICT => "Use a distinct prefix=\"...\" on <import> or rename colliding variable IDs.",
        ERR_IMPORT_NOT_FOUND => "Register the imported file via imports map or --import rel=path before evaluating.",
        ERR_ID_HASH_COLLISION => "Rename one of the colliding element IDs so all H64 SHA-256 TopoIds are unique.",
        ERR_EXPR_DIV_ZERO => "Guard denominators against zero (e.g. max(denom, 1e-6)) or adjust parameter bounds.",
        ERR_EXPR_NAN_INF => "Check sqrt()/log() domains and avoid 0/0 singularities on axes.",
        ERR_ASSERT_VIOLATED => "Adjust <var> parameters so the failing <assert expr=\"...\"/> evaluates >= 0 (or true).",
        ERR_EXPR_CONTEXT => "Remove coordinate or predicate-only variables from scalar <expr> definitions.",
        ERR_SKETCH_CONFLICT => "Remove redundant or contradictory geometric constraints in <sketch>.",
        ERR_SKETCH_DIVERGED => "Provide closer initial <point2d> coordinates or check constraint feasibility.",
        ERR_WIRE_OPEN_OR_SELF_INT => "Ensure every <wire closed=\"true\"> forms a non-self-intersecting closed loop.",
        ERR_PROFILE_INVALID => "Provide at least one closed outer <wire role=\"outer\"> with positive area.",
        ERR_SWEEP_SELF_INTERSECT => "Reduce profile radius or increase helical pitch / sweep radius of curvature.",
        ERR_FILLET_RADIUS_COLLAPSE => "Decrease fillet radius below half the smallest adjacent face width.",
        ERR_SSI_CONVERGENCE => "Verify CSG boolean operands are closed, valid, and overlap cleanly.",
        ERR_EULER_POINCARE => "Check solid topology for open edges or degenerate zero-area faces.",
        ERR_NON_MANIFOLD_EDGE => "Avoid edge-to-edge or vertex-only tangent touches in booleans; add small overlap.",
        ERR_REGION_UNBOUNDED => "Bound the <region> with closed half-spaces or explicit <domain> bounds.",
        ERR_TOPOID_OVERFLOW => "Simplify excessive split generations on a single feature.",
        ERR_BOOLEAN_COPLANAR => "Extend the subtracting tool solid by >= 0.5 mm past coplanar target faces.",
        ERR_BOOLEAN_TANGENT => "Offset tangent operand faces slightly (+/- 0.2 mm) to avoid zero-thickness contact.",
        WARN_HELICAL_CURVATURE => "Increase helical pitch or reduce profile radius for smooth curvature.",
        ERR_IMPLICIT_EMPTY_DOMAIN => "Ensure the implicit field F(x,y,z) <= 0 crosses zero inside <domain xmin..zmax>.",
        ERR_IMPLICIT_GRAD_ZERO => "Avoid degenerate constant fields or zero-gradient singularities on F=0.",
        ERR_PROBE_INVALID_TARGET => "Point <probe target=\"...\"/> to an existing solid ID in <body>.",
        ERR_PROBE_NO_MATCH => "Check probe ID spelling or face-predicate filter.",
        ERR_FUEL_EXCEEDED => "Increase eval_fuel_limit in kernel config or reduce octree-depth / mesh complexity.",
        CDML_WARN_BUDGET_CLAMPED => "Increase max_active_leaves / max_output_triangles or lower octree-depth for full detail.",
        else => "Inspect the CDML element near the reported line and re-run cdml_autofix().",
    };
}

fn appendEscapedJsonStr(out_buf: *std.ArrayList(u8), alloc: std.mem.Allocator, s: []const u8) !void {
    try out_buf.append(alloc, '"');
    for (s) |ch| {
        switch (ch) {
            '"' => try out_buf.appendSlice(alloc, "\\\""),
            '\\' => try out_buf.appendSlice(alloc, "\\\\"),
            '\n' => try out_buf.appendSlice(alloc, "\\n"),
            '\r' => try out_buf.appendSlice(alloc, "\\r"),
            '\t' => try out_buf.appendSlice(alloc, "\\t"),
            else => {
                if (ch < 0x20) {
                    try out_buf.print(alloc, "\\u{x:0>4}", .{ch});
                } else {
                    try out_buf.append(alloc, ch);
                }
            },
        }
    }
    try out_buf.append(alloc, '"');
}

pub const Diagnostic = struct {
    code: u32,
    id: []const u8 = "",
    message: []const u8 = "",
    line: u32 = 0,
    fix_hint: []const u8 = "",

    pub fn writeJson(self: Diagnostic, out_buf: *std.ArrayList(u8), alloc: std.mem.Allocator) !void {
        out_buf.clearRetainingCapacity();
        var buf: [32]u8 = undefined;
        const code_hex = std.fmt.bufPrint(&buf, "0x{X:0>4}", .{self.code}) catch "0x0000";
        const hint = if (self.fix_hint.len > 0) self.fix_hint else getDefaultFixHint(self.code);
        try out_buf.print(alloc, "{{\"code\":\"{s}\",\"name\":\"{s}\",\"id\":", .{
            code_hex,
            getErrorName(self.code),
        });
        try appendEscapedJsonStr(out_buf, alloc, self.id);
        try out_buf.appendSlice(alloc, ",\"element_id\":");
        try appendEscapedJsonStr(out_buf, alloc, self.id);
        try out_buf.print(alloc, ",\"line\":{d},\"message\":", .{self.line});
        try appendEscapedJsonStr(out_buf, alloc, self.message);
        try out_buf.appendSlice(alloc, ",\"fix_hint\":");
        try appendEscapedJsonStr(out_buf, alloc, hint);
        try out_buf.append(alloc, '}');
    }
};
