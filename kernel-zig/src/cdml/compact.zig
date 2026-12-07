//! Bijective Compact Syntax (CDML-C / `.cdmlc`) -> Canonical CDML XML Lowerer
//! Strictly lossless 1:1 surface syntax over canonical `.cdml` XML so both
//! formats compile to the exact same AST & Dual3 SSA kernel with zero semantic drift.
//!
//! Example CDML-C:
//!   cdml(version="1.0", units="mm") {
//!     defs {
//!       var(id="W", value="40");
//!       assert(id="ok", expr="W > 10", error="too small");
//!     }
//!     body {
//!       sketch(id="sk", chart="XY") {
//!         wire(id="w", closed="true", role="outer") {
//!           polyline(pts="-W/2 -W/2; W/2 -W/2; W/2 W/2; -W/2 W/2");
//!         }
//!       }
//!     }
//!   }

const std = @import("std");

pub const CompactError = error{
    InvalidCompactSyntax,
    UnexpectedEof,
    OutOfMemory,
};

const Lexer = struct {
    src: []const u8,
    pos: usize = 0,

    fn skipWs(self: *Lexer) void {
        while (self.pos < self.src.len) {
            const c = self.src[self.pos];
            if (std.ascii.isWhitespace(c)) {
                self.pos += 1;
            } else if (self.pos + 1 < self.src.len and c == '/' and self.src[self.pos + 1] == '/') {
                self.pos += 2;
                while (self.pos < self.src.len and self.src[self.pos] != '\n') self.pos += 1;
            } else {
                break;
            }
        }
    }

    fn readIdent(self: *Lexer) CompactError![]const u8 {
        self.skipWs();
        const start = self.pos;
        while (self.pos < self.src.len) {
            const c = self.src[self.pos];
            if (std.ascii.isAlphanumeric(c) or c == '_' or c == '-' or c == ':') {
                self.pos += 1;
            } else break;
        }
        if (self.pos == start) return CompactError.InvalidCompactSyntax;
        return self.src[start..self.pos];
    }

    fn readString(self: *Lexer) CompactError![]const u8 {
        self.skipWs();
        if (self.pos >= self.src.len) return CompactError.UnexpectedEof;
        const q = self.src[self.pos];
        if (q != '"' and q != '\'') return CompactError.InvalidCompactSyntax;
        self.pos += 1;
        const start = self.pos;
        while (self.pos < self.src.len and self.src[self.pos] != q) {
            self.pos += 1;
        }
        if (self.pos >= self.src.len) return CompactError.UnexpectedEof;
        const val = self.src[start..self.pos];
        self.pos += 1;
        return val;
    }

    fn peek(self: *Lexer) ?u8 {
        self.skipWs();
        if (self.pos < self.src.len) return self.src[self.pos];
        return null;
    }
};

fn emitEscapedXmlAttr(allocator: std.mem.Allocator, out: *std.ArrayList(u8), val: []const u8) !void {
    try out.append(allocator, '"');
    for (val) |c| {
        switch (c) {
            '<' => try out.appendSlice(allocator, "&lt;"),
            '>' => try out.appendSlice(allocator, "&gt;"),
            '&' => try out.appendSlice(allocator, "&amp;"),
            '"' => try out.appendSlice(allocator, "&quot;"),
            else => try out.append(allocator, c),
        }
    }
    try out.append(allocator, '"');
}

fn parseElement(allocator: std.mem.Allocator, lex: *Lexer, out: *std.ArrayList(u8)) CompactError!void {
    const tag = try lex.readIdent();
    try out.append(allocator, '<');
    try out.appendSlice(allocator, tag);

    // Optional attribute list: (key="val", key2="val2")
    if (lex.peek() == '(') {
        lex.pos += 1;
        while (true) {
            const p = lex.peek() orelse return CompactError.UnexpectedEof;
            if (p == ')') {
                lex.pos += 1;
                break;
            }
            const key = try lex.readIdent();
            if (lex.peek() != '=') return CompactError.InvalidCompactSyntax;
            lex.pos += 1;
            const val = try lex.readString();
            try out.append(allocator, ' ');
            try out.appendSlice(allocator, key);
            try out.append(allocator, '=');
            try emitEscapedXmlAttr(allocator, out, val);
            if (lex.peek() == ',') lex.pos += 1;
        }
    }

    const next = lex.peek();
    if (next == ';') {
        lex.pos += 1;
        try out.appendSlice(allocator, "/>\n");
        return;
    } else if (next == '{') {
        lex.pos += 1;
        try out.appendSlice(allocator, ">\n");
        while (true) {
            const p = lex.peek() orelse return CompactError.UnexpectedEof;
            if (p == '}') {
                lex.pos += 1;
                break;
            }
            try parseElement(allocator, lex, out);
        }
        try out.appendSlice(allocator, "</");
        try out.appendSlice(allocator, tag);
        try out.appendSlice(allocator, ">\n");
        return;
    } else if (next == null) {
        try out.appendSlice(allocator, "/>\n");
        return;
    }
    return CompactError.InvalidCompactSyntax;
}

/// Returns true if the trimmed source looks like compact CDML-C (does not start with '<').
pub fn isCompactCdml(src: []const u8) bool {
    const trimmed = std.mem.trim(u8, src, " \t\r\n");
    return trimmed.len > 0 and trimmed[0] != '<';
}

/// Lower a CDML-C (`.cdmlc`) document deterministically into canonical CDML XML.
pub fn compactToXml(allocator: std.mem.Allocator, compact_src: []const u8) CompactError![]u8 {
    var lex = Lexer{ .src = compact_src };
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try parseElement(allocator, &lex, &out);
    return out.toOwnedSlice(allocator);
}

test "CDML-C bijective compact syntax lowers cleanly to valid XML with entity escaping" {
    const alloc = std.testing.allocator;
    const cdmlc =
        \\// Compact CDML-C plate
        \\cdml(version="1.0", units="mm") {
        \\  defs {
        \\    var(id="W", value="40");
        \\    assert(id="fit", expr="W/2 > 10", error="W too small");
        \\  }
        \\  body {
        \\    sketch(id="sk", chart="XY") {
        \\      wire(id="w", closed="true", role="outer") {
        \\        polyline(pts="-W/2 -W/2; W/2 -W/2; W/2 W/2; -W/2 W/2");
        \\      }
        \\    }
        \\  }
        \\}
    ;
    try std.testing.expect(isCompactCdml(cdmlc));
    const xml_out = try compactToXml(alloc, cdmlc);
    defer alloc.free(xml_out);
    try std.testing.expect(std.mem.indexOf(u8, xml_out, "<cdml version=\"1.0\" units=\"mm\">") != null);
    try std.testing.expect(std.mem.indexOf(u8, xml_out, "expr=\"W/2 &gt; 10\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, xml_out, "</cdml>") != null);
}
