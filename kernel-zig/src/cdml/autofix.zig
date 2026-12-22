//! Deterministic Fault-Tolerant CDML / CDML-C Auto-Fixer (`cdml_autofix`)
//! Repairs common small-LLM syntax defects (markdown fences, prose wrappers, smart quotes,
//! missing XML/version headers, unescaped `<`/`>`/`&` inside attribute values, unclosed
//! leaf/container tags, and CDML-C missing semicolons/braces/typos) WITHOUT mutating valid
//! mathematical expressions.

const std = @import("std");
const compact = @import("compact.zig");

const LEAF_TAGS = [_][]const u8{
    "var",
    "expr",
    "assert",
    "point2d",
    "vec3",
    "line",
    "arc",
    "circle",
    "polyline",
    "translate",
    "rotate",
    "scale",
    "domain",
    "field",
    "boolean",
    "probe",
    "tessellate",
    "step",
    "stl",
    "prop",
    "config",
    "solver-policy",
    "section-view",
    "import",
    "field-slot",
    "def",
    "layer",
    "constraint",
    "revolve",
};

fn isLeafTag(tag: []const u8) bool {
    for (LEAF_TAGS) |lt| {
        if (std.mem.eql(u8, tag, lt)) return true;
    }
    return false;
}

fn isXmlEntityAt(s: []const u8, idx: usize) bool {
    const rest = s[idx..];
    if (std.mem.startsWith(u8, rest, "&lt;") or
        std.mem.startsWith(u8, rest, "&gt;") or
        std.mem.startsWith(u8, rest, "&amp;") or
        std.mem.startsWith(u8, rest, "&quot;") or
        std.mem.startsWith(u8, rest, "&apos;"))
    {
        return true;
    }
    if (std.mem.startsWith(u8, rest, "&#")) {
        var j: usize = 2;
        while (j < rest.len and j < 10) : (j += 1) {
            if (rest[j] == ';') return j > 2;
            if (!std.ascii.isHex(rest[j]) and rest[j] != 'x' and rest[j] != 'X') break;
        }
    }
    return false;
}

/// Normalize UTF-8 BOM and typographic smart quotes / dashes into clean ASCII.
fn normalizePunctuation(alloc: std.mem.Allocator, raw: []const u8) ![]u8 {
    var src = raw;
    if (src.len >= 3 and src[0] == 0xEF and src[1] == 0xBB and src[2] == 0xBF) {
        src = src[3..];
    }
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    try out.ensureTotalCapacity(alloc, src.len);

    var i: usize = 0;
    while (i < src.len) {
        if (i + 2 < src.len and src[i] == 0xE2 and src[i + 1] == 0x80) {
            const b2 = src[i + 2];
            if (b2 == 0x9C or b2 == 0x9D) { // “ or ”
                try out.append(alloc, '"');
                i += 3;
                continue;
            } else if (b2 == 0x98 or b2 == 0x99) { // ‘ or ’
                try out.append(alloc, '\'');
                i += 3;
                continue;
            } else if (b2 == 0x93 or b2 == 0x94) { // – or —
                try out.append(alloc, '-');
                i += 3;
                continue;
            }
        }
        try out.append(alloc, src[i]);
        i += 1;
    }
    return out.toOwnedSlice(alloc);
}

/// Strip markdown ``` fences and leading/trailing conversational prose.
fn stripMarkdownAndProse(src: []const u8) []const u8 {
    var s = std.mem.trim(u8, src, " \t\r\n");

    // 1. Extract fenced code block if present
    if (std.mem.indexOf(u8, s, "```")) |fence_start| {
        const after_fence = s[fence_start + 3 ..];
        const nl = std.mem.indexOfScalar(u8, after_fence, '\n');
        const body_start = if (nl) |nl_idx| blk: {
            const first_line = std.mem.trim(u8, after_fence[0..nl_idx], " \t\r");
            const is_lang_tag = first_line.len == 0 or
                (std.mem.indexOfAny(u8, first_line, "<({;") == null and first_line.len <= 24);
            break :blk if (is_lang_tag) after_fence[nl_idx + 1 ..] else after_fence;
        } else after_fence;
        if (std.mem.indexOf(u8, body_start, "```")) |fence_end| {
            s = std.mem.trim(u8, body_start[0..fence_end], " \t\r\n");
        } else {
            s = std.mem.trim(u8, body_start, " \t\r\n");
        }
    }

    // 2. If XML appears after leading prose, slice from <?xml or <cdml or <defs or <body
    const xml_start = std.mem.indexOf(u8, s, "<?xml") orelse
        std.mem.indexOf(u8, s, "<cdml") orelse
        std.mem.indexOf(u8, s, "<defs") orelse
        std.mem.indexOf(u8, s, "<body");

    const cdmlc_start = blk: {
        if (std.mem.indexOf(u8, s, "cdml(")) |idx| break :blk idx;
        if (std.mem.indexOf(u8, s, "cdml {")) |idx| break :blk idx;
        if (std.mem.indexOf(u8, s, "cdml{")) |idx| break :blk idx;
        break :blk null;
    };

    if (xml_start != null and (cdmlc_start == null or xml_start.? < cdmlc_start.?)) {
        var sub = s[xml_start.?..];
        if (std.mem.lastIndexOf(u8, sub, "</cdml>")) |end_idx| {
            sub = sub[0 .. end_idx + "</cdml>".len];
        } else if (std.mem.lastIndexOfScalar(u8, sub, '>')) |gt_idx| {
            sub = sub[0 .. gt_idx + 1];
        }
        return std.mem.trim(u8, sub, " \t\r\n");
    }

    if (cdmlc_start) |cs| {
        var sub = s[cs..];
        if (std.mem.lastIndexOfScalar(u8, sub, '}')) |rb| {
            sub = sub[0 .. rb + 1];
        }
        return std.mem.trim(u8, sub, " \t\r\n");
    }

    return s;
}

fn looksLikeCompact(src: []const u8) bool {
    const trimmed = std.mem.trim(u8, src, " \t\r\n");
    if (trimmed.len == 0) return false;
    if (trimmed[0] == '<') return false;
    if (compact.isCompactCdml(trimmed)) return true;
    return std.mem.startsWith(u8, trimmed, "cdml") or
        std.mem.indexOf(u8, trimmed, "defs {") != null or
        std.mem.indexOf(u8, trimmed, "body {") != null;
}

/// Repair common CDML-C syntax typos (missing version, missing semicolons, typo block/call names,
/// unclosed braces) while leaving valid quoted expressions untouched.
fn autofixCompact(alloc: std.mem.Allocator, src: []const u8) ![]u8 {
    // Pass 1: Normalize header and safe keyword typos outside quotes
    var pass1: std.ArrayList(u8) = .empty;
    defer pass1.deinit(alloc);
    try pass1.ensureTotalCapacity(alloc, src.len + 64);

    const trimmed = std.mem.trim(u8, src, " \t\r\n");
    var start_idx: usize = 0;

    // Ensure root cdml(version="1.1", units="mm") { ... } header
    if (std.mem.startsWith(u8, trimmed, "cdml")) {
        var after = trimmed["cdml".len..];
        const ws_skip = trimmed.len - std.mem.trimStart(u8, after, " \t\r\n").len - "cdml".len;
        after = std.mem.trimStart(u8, after, " \t\r\n");
        if (after.len > 0 and after[0] == '{') {
            try pass1.appendSlice(alloc, "cdml(version=\"1.1\", units=\"mm\") ");
            start_idx = "cdml".len + ws_skip;
        } else if (after.len > 0 and after[0] == '(') {
            // Find matching ')' for header attributes
            var j: usize = 1;
            var q: u8 = 0;
            while (j < after.len) : (j += 1) {
                const c = after[j];
                if (q != 0) {
                    if (c == q) q = 0;
                } else {
                    if (c == '"' or c == '\'') q = c else if (c == ')') break;
                }
            }
            if (j < after.len and after[j] == ')') {
                const attrs = after[1..j];
                try pass1.appendSlice(alloc, "cdml(");
                if (std.mem.indexOf(u8, attrs, "version") == null) {
                    try pass1.appendSlice(alloc, "version=\"1.1\"");
                    if (std.mem.trim(u8, attrs, " \t\r\n").len > 0) {
                        try pass1.appendSlice(alloc, ", ");
                    }
                }
                try pass1.appendSlice(alloc, attrs);
                try pass1.append(alloc, ')');
                start_idx = "cdml".len + ws_skip + j + 1;
            }
        }
    } else {
        try pass1.appendSlice(alloc, "cdml(version=\"1.1\", units=\"mm\") {\n");
    }

    // Copy remaining tokens while repairing known typos outside quoted strings
    var i: usize = start_idx;
    var in_q: u8 = 0;
    while (i < trimmed.len) {
        const c = trimmed[i];
        if (in_q != 0) {
            if (c == '&' and i + 1 < trimmed.len and trimmed[i + 1] == '&') {
                try pass1.appendSlice(alloc, " and ");
                i += 2;
                continue;
            }
            if (c == '|' and i + 1 < trimmed.len and trimmed[i + 1] == '|') {
                try pass1.appendSlice(alloc, " or ");
                i += 2;
                continue;
            }
            try pass1.append(alloc, c);
            if (c == in_q) in_q = 0;
            i += 1;
            continue;
        }
        if (c == '"' or c == '\'') {
            in_q = c;
            try pass1.append(alloc, c);
            i += 1;
            continue;
        }
        // Line comment
        if (c == '/' and i + 1 < trimmed.len and trimmed[i + 1] == '/') {
            while (i < trimmed.len and trimmed[i] != '\n') : (i += 1) {
                try pass1.append(alloc, trimmed[i]);
            }
            continue;
        }
        // Identifier token
        if (std.ascii.isAlphabetic(c) or c == '_') {
            const id_start = i;
            while (i < trimmed.len and (std.ascii.isAlphanumeric(trimmed[i]) or trimmed[i] == '_' or trimmed[i] == '-')) : (i += 1) {}
            const ident = trimmed[id_start..i];
            // Peek next non-whitespace char
            var pk = i;
            while (pk < trimmed.len and (trimmed[pk] == ' ' or trimmed[pk] == '\t')) : (pk += 1) {}
            const next_ch: u8 = if (pk < trimmed.len) trimmed[pk] else 0;

            if ((std.mem.eql(u8, ident, "vars") or std.mem.eql(u8, ident, "params") or std.mem.eql(u8, ident, "parameters")) and next_ch == '{') {
                // Only rewrite top-level vars/params blocks if not inside <chart>/<sketch>
                // Check brace depth (skipping strings and // line comments) so sketch/chart `vars {` is preserved!
                var depth: usize = 0;
                var q2: u8 = 0;
                var ci: usize = 0;
                while (ci < pass1.items.len) {
                    const pc = pass1.items[ci];
                    if (q2 != 0) {
                        if (pc == q2) q2 = 0;
                        ci += 1;
                    } else if (pc == '/' and ci + 1 < pass1.items.len and pass1.items[ci + 1] == '/') {
                        while (ci < pass1.items.len and pass1.items[ci] != '\n') : (ci += 1) {}
                    } else if (pc == '"' or pc == '\'') {
                        q2 = pc;
                        ci += 1;
                    } else if (pc == '{') {
                        depth += 1;
                        ci += 1;
                    } else if (pc == '}' and depth > 0) {
                        depth -= 1;
                        ci += 1;
                    } else {
                        ci += 1;
                    }
                }
                if (depth == 1) {
                    try pass1.appendSlice(alloc, "defs");
                } else {
                    try pass1.appendSlice(alloc, ident);
                }
            } else if (std.mem.eql(u8, ident, "extrude") and next_ch == '(') {
                try pass1.appendSlice(alloc, "sweep");
            } else if (std.mem.eql(u8, ident, "diff") and next_ch == '(') {
                try pass1.appendSlice(alloc, "boolean(op=\"subtract\", ");
                i = pk + 1;
            } else {
                try pass1.appendSlice(alloc, ident);
            }
            continue;
        }
        try pass1.append(alloc, c);
        i += 1;
    }

    // Pass 2: Insert missing ';' after `)` when next non-ws char is not '{', ';', or ','
    // and balance unclosed '{' braces at EOF (skipping strings and // line comments).
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    try out.ensureTotalCapacity(alloc, pass1.items.len + 32);

    const p1 = pass1.items;
    var k: usize = 0;
    var q3: u8 = 0;
    var brace_depth: usize = 0;
    while (k < p1.len) {
        const c = p1[k];
        if (q3 != 0) {
            try out.append(alloc, c);
            if (c == q3) q3 = 0;
            k += 1;
            continue;
        }
        if (c == '/' and k + 1 < p1.len and p1[k + 1] == '/') {
            while (k < p1.len and p1[k] != '\n') : (k += 1) {
                try out.append(alloc, p1[k]);
            }
            continue;
        }
        if (c == '"' or c == '\'') {
            q3 = c;
            try out.append(alloc, c);
            k += 1;
            continue;
        }
        if (c == '{') {
            brace_depth += 1;
            try out.append(alloc, c);
            k += 1;
            continue;
        }
        if (c == '}') {
            if (brace_depth > 0) {
                brace_depth -= 1;
                try out.append(alloc, c);
            }
            k += 1;
            continue;
        }
        if (c == ')') {
            try out.append(alloc, c);
            // Peek ahead past whitespace/comments
            var pk = k + 1;
            while (pk < p1.len and std.ascii.isWhitespace(p1[pk])) : (pk += 1) {}
            if (pk < p1.len) {
                const nc = p1[pk];
                if (nc != '{' and nc != ';' and nc != ',') {
                    try out.append(alloc, ';');
                }
            } else {
                try out.append(alloc, ';');
            }
            k += 1;
            continue;
        }
        try out.append(alloc, c);
        k += 1;
    }

    while (brace_depth > 0) : (brace_depth -= 1) {
        try out.appendSlice(alloc, "\n}");
    }

    return out.toOwnedSlice(alloc);
}

fn nextTagIsClosing(src: []const u8, start_pos: usize, tag_name: []const u8) bool {
    var p = start_pos;
    while (p < src.len and std.ascii.isWhitespace(src[p])) : (p += 1) {}
    if (p + 2 + tag_name.len > src.len) return false;
    if (src[p] != '<' or src[p + 1] != '/') return false;
    const candidate = src[p + 2 .. p + 2 + tag_name.len];
    if (!std.mem.eql(u8, candidate, tag_name)) return false;
    const after = p + 2 + tag_name.len;
    if (after < src.len and (src[after] == '>' or std.ascii.isWhitespace(src[after]))) return true;
    return false;
}

/// Repair malformed CDML XML without corrupting valid mathematical expressions.
fn autofixXml(alloc: std.mem.Allocator, src: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    try out.ensureTotalCapacity(alloc, src.len + 128);

    const trimmed = std.mem.trim(u8, src, " \t\r\n");
    const has_xml_decl = std.mem.startsWith(u8, trimmed, "<?xml");
    const has_cdml_root = std.mem.indexOf(u8, trimmed, "<cdml") != null;

    if (!has_xml_decl) {
        try out.appendSlice(alloc, "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n");
    }

    var tag_stack: std.ArrayList([]const u8) = .empty;
    defer tag_stack.deinit(alloc);

    if (!has_cdml_root) {
        try out.appendSlice(alloc, "<cdml version=\"1.1\" units=\"mm\">\n");
        try tag_stack.append(alloc, "cdml");
    }

    var i: usize = 0;
    while (i < trimmed.len) {
        if (trimmed[i] != '<') {
            try out.append(alloc, trimmed[i]);
            i += 1;
            continue;
        }

        // Processing instruction <?...?>
        if (i + 1 < trimmed.len and trimmed[i + 1] == '?') {
            const end_pi = std.mem.indexOfPos(u8, trimmed, i + 2, "?>") orelse trimmed.len;
            const slice_end = if (end_pi < trimmed.len) end_pi + 2 else trimmed.len;
            try out.appendSlice(alloc, trimmed[i..slice_end]);
            i = slice_end;
            continue;
        }

        // Comment <!-- ... -->
        if (i + 3 < trimmed.len and std.mem.startsWith(u8, trimmed[i..], "<!--")) {
            const end_cm = std.mem.indexOfPos(u8, trimmed, i + 4, "-->") orelse trimmed.len;
            const slice_end = if (end_cm < trimmed.len) end_cm + 3 else trimmed.len;
            try out.appendSlice(alloc, trimmed[i..slice_end]);
            i = slice_end;
            continue;
        }

        // Closing tag </name>
        if (i + 1 < trimmed.len and trimmed[i + 1] == '/') {
            const end_gt = std.mem.indexOfScalarPos(u8, trimmed, i + 2, '>') orelse trimmed.len;
            const raw_name = std.mem.trim(u8, trimmed[i + 2 .. end_gt], " \t\r\n");
            // Pop matching tag from stack (closing any unclosed inner tags first)
            var found_idx: ?usize = null;
            var si: usize = tag_stack.items.len;
            while (si > 0) {
                si -= 1;
                if (std.mem.eql(u8, tag_stack.items[si], raw_name)) {
                    found_idx = si;
                    break;
                }
            }
            if (found_idx) |fi| {
                while (tag_stack.items.len > fi + 1) {
                    const unclosed = tag_stack.pop().?;
                    try out.print(alloc, "</{s}>", .{unclosed});
                }
                _ = tag_stack.pop();
                try out.print(alloc, "</{s}>", .{raw_name});
            }
            i = if (end_gt < trimmed.len) end_gt + 1 else trimmed.len;
            continue;
        }

        // Opening or self-closing tag <name ...>
        var j = i + 1;
        while (j < trimmed.len and std.ascii.isWhitespace(trimmed[j])) : (j += 1) {}
        const name_start = j;
        while (j < trimmed.len and (std.ascii.isAlphanumeric(trimmed[j]) or trimmed[j] == '_' or trimmed[j] == '-' or trimmed[j] == ':')) : (j += 1) {}
        const tag_name = trimmed[name_start..j];
        if (tag_name.len == 0) {
            // Stray '<' in text node
            try out.appendSlice(alloc, "&lt;");
            i += 1;
            continue;
        }

        // Scan until matching unquoted '>' (escaping '<', '>', bare '&' inside attribute quotes!)
        var attr_buf: std.ArrayList(u8) = .empty;
        defer attr_buf.deinit(alloc);
        var in_quote: u8 = 0;
        var k = j;
        var found_gt = false;
        while (k < trimmed.len) {
            const ch = trimmed[k];
            if (in_quote != 0) {
                if (ch == in_quote) {
                    in_quote = 0;
                    try attr_buf.append(alloc, ch);
                } else if (ch == '<') {
                    try attr_buf.appendSlice(alloc, "&lt;");
                } else if (ch == '>') {
                    try attr_buf.appendSlice(alloc, "&gt;");
                } else if (ch == '&' and std.mem.startsWith(u8, trimmed[k..], "&amp;&amp;")) {
                    try attr_buf.appendSlice(alloc, " and ");
                    k += "&amp;&amp;".len;
                    continue;
                } else if (ch == '&' and k + 1 < trimmed.len and trimmed[k + 1] == '&') {
                    try attr_buf.appendSlice(alloc, " and ");
                    k += 2;
                    continue;
                } else if (ch == '|' and k + 1 < trimmed.len and trimmed[k + 1] == '|') {
                    try attr_buf.appendSlice(alloc, " or ");
                    k += 2;
                    continue;
                } else if (ch == '&' and !isXmlEntityAt(trimmed, k)) {
                    try attr_buf.appendSlice(alloc, "&amp;");
                } else {
                    try attr_buf.append(alloc, ch);
                }
                k += 1;
                continue;
            }
            if (ch == '"' or ch == '\'') {
                in_quote = ch;
                try attr_buf.append(alloc, ch);
                k += 1;
                continue;
            }
            if (ch == '>') {
                found_gt = true;
                k += 1;
                break;
            }
            // If we hit a newline + '<' while unclosed, stop before the next tag
            if (ch == '<') {
                break;
            }
            try attr_buf.append(alloc, ch);
            k += 1;
        }
        if (in_quote != 0) {
            try attr_buf.append(alloc, in_quote);
        }

        var attr_str = std.mem.trimEnd(u8, attr_buf.items, " \t\r\n");
        var self_closing = false;
        if (attr_str.len > 0 and attr_str[attr_str.len - 1] == '/') {
            self_closing = true;
            attr_str = std.mem.trimEnd(u8, attr_str[0 .. attr_str.len - 1], " \t\r\n");
        }

        // Inject missing version="1.1" on <cdml>
        const needs_version = std.mem.eql(u8, tag_name, "cdml") and std.mem.indexOf(u8, attr_str, "version=") == null;
        const needs_units = std.mem.eql(u8, tag_name, "cdml") and std.mem.indexOf(u8, attr_str, "units=") == null;

        // Auto-self-close unclosed leaf tags (and shorthand <chart base="...">) when not followed by </tag>
        const is_shorthand_chart = std.mem.eql(u8, tag_name, "chart") and std.mem.indexOf(u8, attr_str, "base=") != null;
        if (!self_closing and (isLeafTag(tag_name) or is_shorthand_chart) and !nextTagIsClosing(trimmed, k, tag_name)) {
            self_closing = true;
        }

        try out.append(alloc, '<');
        try out.appendSlice(alloc, tag_name);
        if (needs_version) try out.appendSlice(alloc, " version=\"1.1\"");
        if (needs_units) try out.appendSlice(alloc, " units=\"mm\"");
        if (attr_str.len > 0) {
            if (!std.ascii.isWhitespace(attr_str[0])) try out.append(alloc, ' ');
            try out.appendSlice(alloc, attr_str);
        }
        if (self_closing) {
            try out.appendSlice(alloc, "/>");
        } else {
            try out.append(alloc, '>');
            try tag_stack.append(alloc, tag_name);
        }

        if (!found_gt and k == j) {
            i = j;
        } else {
            i = k;
        }
    }

    // Close any unclosed container tags at EOF
    while (tag_stack.items.len > 0) {
        const unclosed = tag_stack.pop().?;
        try out.print(alloc, "\n</{s}>", .{unclosed});
    }

    return out.toOwnedSlice(alloc);
}

/// Public entry point: deterministically repair broken CDML XML or CDML-C source.
pub fn autofixCdml(alloc: std.mem.Allocator, raw_src: []const u8) ![]u8 {
    const clean_punct = try normalizePunctuation(alloc, raw_src);
    defer alloc.free(clean_punct);

    const stripped = stripMarkdownAndProse(clean_punct);
    if (stripped.len == 0) {
        return alloc.dupe(u8, "");
    }

    if (looksLikeCompact(stripped)) {
        return autofixCompact(alloc, stripped);
    }
    return autofixXml(alloc, stripped);
}

// ============================================================================
// Unit Tests
// ============================================================================

test "autofixCdml repairs unescaped </>/&, markdown fences, missing version, and unclosed leaf/container tags" {
    const alloc = std.testing.allocator;
    const broken =
        \\Here is your CAD part:
        \\```xml
        \\<cdml units="mm">
        \\  <defs>
        \\    <var id="plate_x" value="40">
        \\    <assert id="a1" expr="plate_x > 10 && plate_x < 100" error="out of bounds">
        \\  </defs>
        \\  <body>
        \\    <sketch id="sk1" chart="XY">
        \\      <wire id="w1" closed="true" role="outer">
        \\        <polyline pts="0 0; plate_x 0; plate_x 20; 0 20">
        \\      </wire>
        \\    </sketch>
        \\    <brep id="blk">
        \\      <sweep id="sw1" sketch="sk1" cap-ends="true">
        \\        <trajectory><translate x="0" y="0" z-expr="10 * v"></trajectory>
        \\      </sweep>
        \\    </brep>
        \\```
        \\Hope this helps!
    ;
    const fixed = try autofixCdml(alloc, broken);
    defer alloc.free(fixed);

    try std.testing.expect(std.mem.startsWith(u8, fixed, "<?xml version=\"1.0\""));
    try std.testing.expect(std.mem.indexOf(u8, fixed, "version=\"1.1\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, fixed, "plate_x &gt; 10  and  plate_x &lt; 100") != null or
        std.mem.indexOf(u8, fixed, "plate_x &gt; 10 and plate_x &lt; 100") != null);
    try std.testing.expect(std.mem.indexOf(u8, fixed, "<var id=\"plate_x\" value=\"40\"/>") != null);
    try std.testing.expect(std.mem.indexOf(u8, fixed, "<translate x=\"0\" y=\"0\" z-expr=\"10 * v\"/>") != null);
    try std.testing.expect(std.mem.indexOf(u8, fixed, "</body>") != null);
    try std.testing.expect(std.mem.indexOf(u8, fixed, "</cdml>") != null);
}

test "autofixCdml repairs CDML-C missing version, semicolons, vars typo, and unclosed braces without mutating valid expressions" {
    const alloc = std.testing.allocator;
    const broken_c =
        \\```cdmlc
        \\cdml(units="mm") {
        \\  vars {
        \\    var(id="span_x", value="30")
        \\    expr(id="half_x", expr="span_x * 0.5 + sin(0.25)")
        \\  }
        \\  body {
        \\    sketch(id="sk", chart="XY") {
        \\      wire(id="w", closed="true", role="outer") {
        \\        polyline(pts="0 0; span_x 0; span_x 20; 0 20")
        \\      }
        \\    }
        \\    brep(id="b1") {
        \\      extrude(id="sw", sketch="sk", cap-ends="true") {
        \\        trajectory { translate(x="0", y="0", z-expr="10 * v") }
        \\      }
        \\    }
        \\  }
        \\```
    ;
    const fixed = try autofixCdml(alloc, broken_c);
    defer alloc.free(fixed);

    try std.testing.expect(std.mem.indexOf(u8, fixed, "cdml(version=\"1.1\", units=\"mm\")") != null);
    try std.testing.expect(std.mem.indexOf(u8, fixed, "defs {") != null);
    try std.testing.expect(std.mem.indexOf(u8, fixed, "sweep(id=\"sw\"") != null);
    // Valid mathematical expression preserved verbatim
    try std.testing.expect(std.mem.indexOf(u8, fixed, "expr=\"span_x * 0.5 + sin(0.25)\"") != null);

    // Lowering fixed CDML-C to XML must succeed cleanly!
    const lowered = try compact.compactToXml(alloc, fixed);
    defer alloc.free(lowered);
    try std.testing.expect(std.mem.indexOf(u8, lowered, "<cdml version=\"1.1\" units=\"mm\">") != null);
}

test "autofixCdml preserves CDML-C // comments with apostrophes/parens and normalizes && in CDML-C asserts" {
    const alloc = std.testing.allocator;
    const tricky =
        \\```cdml(units="mm") {
        \\  // Don't break (note) {
        \\  defs { var(id="w", value="20") assert(id="a1", expr="w > 5 && w < 100", error="bad") }
        \\  body {
        \\    sketch(id="sk", chart="XY") { wire(id="wo", closed="true", role="outer") { polyline(pts="0 0; w 0; w 10; 0 10") } }
        \\  }
        \\}```
    ;
    const fixed = try autofixCdml(alloc, tricky);
    defer alloc.free(fixed);
    try std.testing.expect(std.mem.indexOf(u8, fixed, "cdml(version=\"1.1\", units=\"mm\")") != null);
    try std.testing.expect(std.mem.indexOf(u8, fixed, "w > 5  and  w < 100") != null or
        std.mem.indexOf(u8, fixed, "w > 5 and w < 100") != null);
    const lowered = try compact.compactToXml(alloc, fixed);
    defer alloc.free(lowered);
    try std.testing.expect(std.mem.indexOf(u8, lowered, "<var id=\"w\" value=\"20\"/>") != null);
}
