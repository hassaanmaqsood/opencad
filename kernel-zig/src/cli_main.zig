const std = @import("std");
const k = @import("cad_kernel");

const Command = enum {
    eval,
    check,
    @"export",
    render,
    section,
    info,
    completions,
    help,
    version,
};

const VarOverride = struct {
    id: []const u8,
    val: f64,
};

const ImportBinding = struct {
    rel: []const u8,
    path: []const u8,
};

const FieldBinding = struct {
    slot: u32,
    path: []const u8,
};

const CliOptions = struct {
    cmd: Command = .help,
    input_path: ?[]const u8 = null,
    output_path: ?[]const u8 = null,
    config_path: ?[]const u8 = null,
    format: ?[]const u8 = null,
    view: []const u8 = "iso",
    up: ?[]const u8 = null,
    width: u32 = 1024,
    height: u32 = 768,
    shaded: bool = true,
    include_hidden: bool = false,
    centerlines: bool = false,
    edge_mask: ?u32 = null,
    highlight_open: bool = false,
    highlight_backfaces: bool = false,
    json_out: bool = false,
    chord_tol: f32 = 0.0,
    angle_tol: f32 = 0.0,
    plane: []const u8 = "XY",
    offset: f64 = 0.0,
    origin_str: ?[]const u8 = null,
    normal_str: ?[]const u8 = null,
    hatch_spacing: f64 = 2.0,
    hatch_angle: f64 = 45.0,
    include_bg: bool = true,
    cutaway: bool = false,
    half_u: f64 = 50.0,
    half_v: f64 = 50.0,
    grid_res: u32 = 64,
    completions_shell: ?[]const u8 = null,
    vars: std.ArrayList(VarOverride) = .empty,
    imports: std.ArrayList(ImportBinding) = .empty,
    fields: std.ArrayList(FieldBinding) = .empty,
};

const MeshCheckStats = struct {
    v_count: usize = 0,
    e_count: usize = 0,
    f_count: usize = 0,
    chi: i64 = 0,
    open_edges: usize = 0,
    non_manifold_edges: usize = 0,
    orientation_mismatches: usize = 0,
    degenerate_tris: usize = 0,
    needles: usize = 0,
    max_aspect_ratio: f64 = 0.0,
    signed_volume: f64 = 0.0,
    bbox_min: [3]f64 = .{ 0, 0, 0 },
    bbox_max: [3]f64 = .{ 0, 0, 0 },
};

fn writeOut(io: std.Io, bytes: []const u8) void {
    std.Io.File.stdout().writeStreamingAll(io, bytes) catch {};
}

fn writeErr(io: std.Io, bytes: []const u8) void {
    std.Io.File.stderr().writeStreamingAll(io, bytes) catch {};
}

fn printErrFmt(alloc: std.mem.Allocator, io: std.Io, comptime fmt: []const u8, args: anytype) void {
    const msg = std.fmt.allocPrint(alloc, fmt, args) catch return;
    writeErr(io, msg);
}

fn printOutFmt(alloc: std.mem.Allocator, io: std.Io, comptime fmt: []const u8, args: anytype) void {
    const msg = std.fmt.allocPrint(alloc, fmt, args) catch return;
    writeOut(io, msg);
}

fn writeOutputTarget(io: std.Io, out_path: ?[]const u8, data: []const u8) !void {
    if (out_path == null or std.mem.eql(u8, out_path.?, "-")) {
        std.Io.File.stdout().writeStreamingAll(io, data) catch |err| switch (err) {
            error.BrokenPipe => return,
            else => return err,
        };
    } else {
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = out_path.?, .data = data });
    }
}

fn readInputDocument(alloc: std.mem.Allocator, io: std.Io, input_path: []const u8) ![]u8 {
    if (std.mem.eql(u8, input_path, "-")) {
        var buf: [4096]u8 = undefined;
        var reader = std.Io.File.stdin().readerStreaming(io, &buf);
        return try reader.interface.allocRemaining(alloc, .limited(64 * 1024 * 1024));
    }
    return try std.Io.Dir.cwd().readFileAlloc(io, input_path, alloc, .limited(64 * 1024 * 1024));
}

fn printUsage(io: std.Io) void {
    const help_text =
        \\opencad — Headless Parametric B-Rep, Implicit & a3drlib CLI
        \\
        \\USAGE:
        \\  opencad <command> [options] <input.cdml|->
        \\
        \\COMMANDS:
        \\  eval        Evaluate a CDML/CDML-C document and report probes/diagnostics
        \\  check       Evaluate and verify watertight manifoldness (openE, nmE, om, degen)
        \\  export      Export active solid to STEP, STL, SVG, or DXF
        \\  render      Headless a3drlib CPU software render to PNG, PPM, or BMP
        \\  section     Compute 2D cross-section SVG/DXF or SDF slice grid
        \\  info        Inspect variables, probes, section-views, and mesh statistics
        \\  completions Output shell completions (e.g. `opencad completions bash`)
        \\
        \\COMMON OPTIONS:
        \\  -o, --output <path|->      Output file path, or '-' for stdout
        \\  --config <path.json>       Runtime kernel config JSON overrides
        \\  --var <id=val>             Override parameter variable (repeatable)
        \\  --import <rel=path>        Register external import/asset path (repeatable)
        \\  --field <slot=file.bin>    Load binary OCFD/f32 voxel field into slot (repeatable)
        \\  --chord-tol <mm>           Override tessellation chordal deflection
        \\  --angle-tol <rad>          Override tessellation angular deflection
        \\  --json                     Emit structured JSON report
        \\  -h, --help                 Show this help message
        \\  -V, --version              Show version
        \\
        \\RENDER / HLR OPTIONS:
        \\  --view <preset|dx,dy,dz>   iso (default), front, top, right, or vector dx,dy,dz
        \\  --up <ux,uy,uz>            Custom camera up vector
        \\  --width <px>               Image width in pixels (default: 1024)
        \\  --height <px>              Image height in pixels (default: 768)
        \\  --format <fmt>             Render: png|ppm|bmp; Export: step|stl|stl-ascii|svg|dxf
        \\  --shaded / --no-shaded     Enable/disable shaded Z-buffer fill (default: shaded)
        \\  --hidden                   Include hidden dashed lines
        \\  --centerlines              Include circular hole/shaft centerlines
        \\  --edges <mask|all|none>    Edge mask bitfield (default: all part edges)
        \\  --highlight-open           Overlay unoccluded crimson #E11D48 open boundary edges
        \\  --highlight-backfaces      Tint backward-facing triangles (n.dot(view.dir) < 0)
        \\
        \\SECTION OPTIONS:
        \\  --plane <XY|XZ|YZ>         Section plane preset (default: XY)
        \\  --offset <mm>              Plane offset along normal (default: 0.0)
        \\  --origin <x,y,z>           Explicit section plane origin
        \\  --normal <x,y,z>           Explicit section plane normal
        \\  --hatch-spacing <mm>       Cross-hatch spacing (default: 2.0)
        \\  --hatch-angle <deg>        Cross-hatch angle in degrees (default: 45.0)
        \\  --no-bg                    Disable background HLR edges in section view
        \\  --cutaway                  Render 3D half-space cutaway PNG/PPM/BMP with hatched cut cap
        \\  --half-u <mm>              SDF slice half-extent U (default: 50.0)
        \\  --half-v <mm>              SDF slice half-extent V (default: 50.0)
        \\  --res <N>                  SDF slice grid resolution (default: 64)
        \\
    ;
    writeOut(io, help_text);
}

fn printBashCompletions(io: std.Io, out_path: ?[]const u8) !void {
    const script =
        \\# bash completion for opencad
        \\_opencad_completions() {
        \\  local cur prev words cword
        \\  cur="${COMP_WORDS[COMP_CWORD]}"
        \\  prev="${COMP_WORDS[COMP_CWORD-1]}"
        \\
        \\  local cmds="eval check export render section info completions help version"
        \\  local flags="-o --output --config --var --import --field --chord-tol --angle-tol --json --format --view --up --width --height --shaded --no-shaded --hidden --centerlines --edges --highlight-open --highlight-backfaces --plane --offset --origin --normal --hatch-spacing --hatch-angle --no-bg --cutaway --half-u --half-v --res -h --help -V --version"
        \\
        \\  if [[ ${COMP_CWORD} -eq 1 ]]; then
        \\    COMPREPLY=( $(compgen -W "${cmds}" -- "${cur}") )
        \\    return 0
        \\  fi
        \\
        \\  if [[ "${COMP_WORDS[1]}" == "completions" && ${COMP_CWORD} -eq 2 ]]; then
        \\    COMPREPLY=( $(compgen -W "bash" -- "${cur}") )
        \\    return 0
        \\  fi
        \\
        \\  case "${prev}" in
        \\    --view)
        \\      COMPREPLY=( $(compgen -W "iso front top right" -- "${cur}") )
        \\      return 0 ;;
        \\    --plane)
        \\      COMPREPLY=( $(compgen -W "XY XZ YZ" -- "${cur}") )
        \\      return 0 ;;
        \\    --format)
        \\      COMPREPLY=( $(compgen -W "step stl stl-ascii svg dxf png ppm bmp sdf" -- "${cur}") )
        \\      return 0 ;;
        \\    -o|--output)
        \\      COMPREPLY=( $(compgen -f -- "${cur}") )
        \\      return 0 ;;
        \\  esac
        \\
        \\  if [[ "${cur}" == -* ]]; then
        \\    COMPREPLY=( $(compgen -W "${flags}" -- "${cur}") )
        \\    return 0
        \\  fi
        \\
        \\  COMPREPLY=( $(compgen -f -X '!*.@(cdml|cdmlc|xml)' -- "${cur}") $(compgen -d -- "${cur}") )
        \\  return 0
        \\}
        \\complete -F _opencad_completions opencad
        \\
    ;
    try writeOutputTarget(io, out_path, script);
}

fn parseVec3(s: []const u8) ?[3]f64 {
    var out: [3]f64 = .{ 0, 0, 0 };
    var idx: usize = 0;
    var it = std.mem.tokenizeAny(u8, s, ", \t;");
    while (it.next()) |tok| {
        if (idx >= 3) return null;
        out[idx] = std.fmt.parseFloat(f64, tok) catch return null;
        idx += 1;
    }
    if (idx != 3) return null;
    return out;
}

fn splitKv(arg: []const u8) ?struct { key: []const u8, val: []const u8 } {
    const eq = std.mem.indexOfScalar(u8, arg, '=') orelse return null;
    if (eq == 0) return null;
    return .{ .key = arg[0..eq], .val = arg[eq + 1 ..] };
}

fn parseArgs(alloc: std.mem.Allocator, raw_args: std.process.Args) !CliOptions {
    var opts = CliOptions{};
    var it = try raw_args.iterateAllocator(alloc);
    defer it.deinit();

    _ = it.skip(); // argv[0]

    var have_cmd = false;
    while (it.next()) |arg_z| {
        const arg: []const u8 = arg_z;
        if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) {
            opts.cmd = .help;
            return opts;
        } else if (std.mem.eql(u8, arg, "-V") or std.mem.eql(u8, arg, "--version")) {
            opts.cmd = .version;
            return opts;
        } else if (std.mem.eql(u8, arg, "-o") or std.mem.eql(u8, arg, "--output")) {
            opts.output_path = it.next() orelse return error.MissingFlagValue;
        } else if (std.mem.eql(u8, arg, "--config")) {
            opts.config_path = it.next() orelse return error.MissingFlagValue;
        } else if (std.mem.eql(u8, arg, "--var")) {
            const kv_str = it.next() orelse return error.MissingFlagValue;
            const kv = splitKv(kv_str) orelse return error.InvalidFlagValue;
            const val = std.fmt.parseFloat(f64, kv.val) catch return error.InvalidFlagValue;
            try opts.vars.append(alloc, .{ .id = kv.key, .val = val });
        } else if (std.mem.eql(u8, arg, "--import")) {
            const kv_str = it.next() orelse return error.MissingFlagValue;
            const kv = splitKv(kv_str) orelse return error.InvalidFlagValue;
            try opts.imports.append(alloc, .{ .rel = kv.key, .path = kv.val });
        } else if (std.mem.eql(u8, arg, "--field")) {
            const kv_str = it.next() orelse return error.MissingFlagValue;
            const kv = splitKv(kv_str) orelse return error.InvalidFlagValue;
            const slot = std.fmt.parseInt(u32, kv.key, 10) catch return error.InvalidFlagValue;
            try opts.fields.append(alloc, .{ .slot = slot, .path = kv.val });
        } else if (std.mem.eql(u8, arg, "--format")) {
            opts.format = it.next() orelse return error.MissingFlagValue;
        } else if (std.mem.eql(u8, arg, "--view")) {
            opts.view = it.next() orelse return error.MissingFlagValue;
        } else if (std.mem.eql(u8, arg, "--up")) {
            opts.up = it.next() orelse return error.MissingFlagValue;
        } else if (std.mem.eql(u8, arg, "--width")) {
            const v = it.next() orelse return error.MissingFlagValue;
            opts.width = std.fmt.parseInt(u32, v, 10) catch return error.InvalidFlagValue;
        } else if (std.mem.eql(u8, arg, "--height")) {
            const v = it.next() orelse return error.MissingFlagValue;
            opts.height = std.fmt.parseInt(u32, v, 10) catch return error.InvalidFlagValue;
        } else if (std.mem.eql(u8, arg, "--shaded")) {
            opts.shaded = true;
        } else if (std.mem.eql(u8, arg, "--no-shaded")) {
            opts.shaded = false;
        } else if (std.mem.eql(u8, arg, "--hidden")) {
            opts.include_hidden = true;
        } else if (std.mem.eql(u8, arg, "--centerlines")) {
            opts.centerlines = true;
        } else if (std.mem.eql(u8, arg, "--edges")) {
            const v = it.next() orelse return error.MissingFlagValue;
            if (std.mem.eql(u8, v, "all")) {
                opts.edge_mask = k.HlrMod.EDGE_ALL_WITH_CENTERLINES;
            } else if (std.mem.eql(u8, v, "part")) {
                opts.edge_mask = k.HlrMod.EDGE_ALL_PART;
            } else if (std.mem.eql(u8, v, "none")) {
                opts.edge_mask = 0;
            } else {
                opts.edge_mask = std.fmt.parseInt(u32, v, 0) catch return error.InvalidFlagValue;
            }
        } else if (std.mem.eql(u8, arg, "--highlight-open")) {
            opts.highlight_open = true;
        } else if (std.mem.eql(u8, arg, "--highlight-backfaces")) {
            opts.highlight_backfaces = true;
        } else if (std.mem.eql(u8, arg, "--json")) {
            opts.json_out = true;
        } else if (std.mem.eql(u8, arg, "--chord-tol")) {
            const v = it.next() orelse return error.MissingFlagValue;
            opts.chord_tol = std.fmt.parseFloat(f32, v) catch return error.InvalidFlagValue;
        } else if (std.mem.eql(u8, arg, "--angle-tol")) {
            const v = it.next() orelse return error.MissingFlagValue;
            opts.angle_tol = std.fmt.parseFloat(f32, v) catch return error.InvalidFlagValue;
        } else if (std.mem.eql(u8, arg, "--plane")) {
            opts.plane = it.next() orelse return error.MissingFlagValue;
        } else if (std.mem.eql(u8, arg, "--offset")) {
            const v = it.next() orelse return error.MissingFlagValue;
            opts.offset = std.fmt.parseFloat(f64, v) catch return error.InvalidFlagValue;
        } else if (std.mem.eql(u8, arg, "--origin")) {
            opts.origin_str = it.next() orelse return error.MissingFlagValue;
        } else if (std.mem.eql(u8, arg, "--normal")) {
            opts.normal_str = it.next() orelse return error.MissingFlagValue;
        } else if (std.mem.eql(u8, arg, "--hatch-spacing")) {
            const v = it.next() orelse return error.MissingFlagValue;
            opts.hatch_spacing = std.fmt.parseFloat(f64, v) catch return error.InvalidFlagValue;
        } else if (std.mem.eql(u8, arg, "--hatch-angle")) {
            const v = it.next() orelse return error.MissingFlagValue;
            opts.hatch_angle = std.fmt.parseFloat(f64, v) catch return error.InvalidFlagValue;
        } else if (std.mem.eql(u8, arg, "--no-bg")) {
            opts.include_bg = false;
        } else if (std.mem.eql(u8, arg, "--cutaway")) {
            opts.cutaway = true;
        } else if (std.mem.eql(u8, arg, "--half-u")) {
            const v = it.next() orelse return error.MissingFlagValue;
            opts.half_u = std.fmt.parseFloat(f64, v) catch return error.InvalidFlagValue;
        } else if (std.mem.eql(u8, arg, "--half-v")) {
            const v = it.next() orelse return error.MissingFlagValue;
            opts.half_v = std.fmt.parseFloat(f64, v) catch return error.InvalidFlagValue;
        } else if (std.mem.eql(u8, arg, "--res")) {
            const v = it.next() orelse return error.MissingFlagValue;
            opts.grid_res = std.fmt.parseInt(u32, v, 10) catch return error.InvalidFlagValue;
        } else if (arg.len > 1 and arg[0] == '-') {
            return error.UnknownFlag;
        } else if (!have_cmd) {
            have_cmd = true;
            if (std.mem.eql(u8, arg, "eval")) opts.cmd = .eval
            else if (std.mem.eql(u8, arg, "check")) opts.cmd = .check
            else if (std.mem.eql(u8, arg, "export")) opts.cmd = .@"export"
            else if (std.mem.eql(u8, arg, "render")) opts.cmd = .render
            else if (std.mem.eql(u8, arg, "section")) opts.cmd = .section
            else if (std.mem.eql(u8, arg, "info")) opts.cmd = .info
            else if (std.mem.eql(u8, arg, "completions")) opts.cmd = .completions
            else if (std.mem.eql(u8, arg, "help")) opts.cmd = .help
            else if (std.mem.eql(u8, arg, "version")) opts.cmd = .version
            else return error.UnknownCommand;
        } else if (opts.cmd == .completions and opts.completions_shell == null) {
            opts.completions_shell = arg;
        } else if (opts.input_path == null) {
            opts.input_path = arg;
        } else {
            return error.UnexpectedArgument;
        }
    }
    return opts;
}

fn autoRegisterRelativeImports(alloc: std.mem.Allocator, io: std.Io, doc_path: []const u8, doc_src: []const u8) void {
    if (std.mem.eql(u8, doc_path, "-")) return;
    const base_dir = std.fs.path.dirname(doc_path) orelse ".";

    var pos: usize = 0;
    while (std.mem.indexOfPos(u8, doc_src, pos, "src=\"")) |found| {
        const start = found + 5;
        const end = std.mem.indexOfScalarPos(u8, doc_src, start, '"') orelse break;
        const rel = doc_src[start..end];
        pos = end + 1;
        if (rel.len == 0) continue;
        if (k.cdml.evaluator.registered_imports) |reg| {
            if (reg.contains(rel)) continue;
        }
        const joined = std.fs.path.join(alloc, &.{ base_dir, rel }) catch continue;
        const bytes = std.Io.Dir.cwd().readFileAlloc(io, joined, alloc, .limited(32 * 1024 * 1024)) catch continue;
        _ = k.cdml_register_import(rel.ptr, rel.len, bytes.ptr, bytes.len);
    }
}

fn loadFieldBindings(alloc: std.mem.Allocator, io: std.Io, fields: []const FieldBinding) !void {
    for (fields) |fb| {
        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, fb.path, alloc, .limited(k.memory_map.FIELD_BUFFER_MAX_BYTES));
        const slot_off = if (fb.slot < k.autodiff.field_slots_config.len)
            k.autodiff.field_slots_config[fb.slot].byte_offset
        else
            0;
        if (slot_off + bytes.len > k.memory_map.FIELD_BUFFER_MAX_BYTES) return error.FieldBufferOverflow;
        const dst = k.memory_map.getMemorySlice(k.memory_map.FIELD_BUFFER_OFFSET + slot_off, bytes.len);
        @memcpy(dst, bytes);
    }
}

fn evaluateDocumentWithOptions(alloc: std.mem.Allocator, io: std.Io, opts: *const CliOptions) !u32 {
    const input_path = opts.input_path orelse return error.MissingInput;
    const doc_src = try readInputDocument(alloc, io, input_path);

    for (opts.imports.items) |imp| {
        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, imp.path, alloc, .limited(32 * 1024 * 1024));
        _ = k.cdml_register_import(imp.rel.ptr, imp.rel.len, bytes.ptr, bytes.len);
    }
    autoRegisterRelativeImports(alloc, io, input_path, doc_src);
    try loadFieldBindings(alloc, io, opts.fields.items);

    var status = k.cdml_eval_document(doc_src.ptr, doc_src.len);
    if (status != 0) return status;

    for (opts.vars.items) |v| {
        status = k.cdml_set_var(v.id.ptr, v.id.len, v.val);
        if (status != 0) return status;
    }

    const active_h = k.cdml_get_active_solid();
    if (active_h != 0) {
        const needs_tess = (k.get_positions_len() == 0 and k.get_instance_pack_total_tris() == 0) or
            opts.chord_tol > 0.0 or opts.angle_tol > 0.0;
        if (needs_tess) {
            const c_tol: f32 = if (opts.chord_tol > 0.0) opts.chord_tol else k.tess_export.last_chord_tol;
            const a_tol: f32 = if (opts.angle_tol > 0.0) opts.angle_tol else k.tess_export.last_angle_tol;
            k.solid_tessellate(active_h, c_tol, a_tol);
        }
    }
    return status;
}

fn getDiagnosticJsonSlice() []const u8 {
    const ptr = k.get_string_ptr() orelse return "{}";
    const len = k.get_string_len();
    if (len == 0) return "{}";
    return ptr[0..len];
}

fn analyzeActiveMesh(alloc: std.mem.Allocator) !MeshCheckStats {
    var stats = MeshCheckStats{};

    const pos_ptr = k.get_positions_ptr();
    const pos_len = k.get_positions_len();
    const idx_ptr = k.get_indices_ptr();
    const idx_len = k.get_indices_len();

    var comb_pos: std.ArrayList(f64) = .empty;
    defer comb_pos.deinit(alloc);
    var comb_idx: std.ArrayList(u32) = .empty;
    defer comb_idx.deinit(alloc);

    if (pos_ptr != null and pos_len > 0 and idx_ptr != null and idx_len > 0) {
        try comb_pos.ensureTotalCapacity(alloc, pos_len);
        for (pos_ptr.?[0..pos_len]) |pv| {
            try comb_pos.append(alloc, pv);
        }
        try comb_idx.appendSlice(alloc, idx_ptr.?[0..idx_len]);
    }

    if (k.implicit_field.periodic_pack_store.getPtr(k.tess_export.active_tess_solid_h)) |pack| {
        for (pack.templates.items) |tpl| {
            const inst_cnt = tpl.instances.len / 4;
            const tpl_vc = tpl.positions.len / 3;
            const use_f64 = tpl.positions_f64.len == tpl.positions.len and tpl.instances_f64.len == tpl.instances.len;
            for (0..inst_cnt) |ii| {
                const tx: f64 = if (use_f64) tpl.instances_f64[ii * 4 + 0] else tpl.instances[ii * 4 + 0];
                const ty: f64 = if (use_f64) tpl.instances_f64[ii * 4 + 1] else tpl.instances[ii * 4 + 1];
                const tz: f64 = if (use_f64) tpl.instances_f64[ii * 4 + 2] else tpl.instances[ii * 4 + 2];
                const ts_raw: f64 = if (use_f64) tpl.instances_f64[ii * 4 + 3] else tpl.instances[ii * 4 + 3];
                const ts: f64 = if (ts_raw > 0.0) ts_raw else 1.0;
                const v_off: u32 = @intCast(comb_pos.items.len / 3);
                for (0..tpl_vc) |vi| {
                    const lx: f64 = if (use_f64) tpl.positions_f64[vi * 3 + 0] else tpl.positions[vi * 3 + 0];
                    const ly: f64 = if (use_f64) tpl.positions_f64[vi * 3 + 1] else tpl.positions[vi * 3 + 1];
                    const lz: f64 = if (use_f64) tpl.positions_f64[vi * 3 + 2] else tpl.positions[vi * 3 + 2];
                    try comb_pos.appendSlice(alloc, &[_]f64{
                        lx * ts + tx,
                        ly * ts + ty,
                        lz * ts + tz,
                    });
                }
                for (tpl.indices) |ti| {
                    try comb_idx.append(alloc, v_off + ti);
                }
            }
        }
    }

    const n_verts = comb_pos.items.len / 3;
    const n_tris = comb_idx.items.len / 3;
    if (n_verts == 0 or n_tris == 0) return stats;

    const QuantKey = struct { qx: i64, qy: i64, qz: i64 };
    var vmap = std.AutoHashMap(QuantKey, u32).init(alloc);
    defer vmap.deinit();
    try vmap.ensureTotalCapacity(@intCast(n_verts));

    const canon = try alloc.alloc(u32, n_verts);
    defer alloc.free(canon);

    var bmin = [3]f64{ 1e300, 1e300, 1e300 };
    var bmax = [3]f64{ -1e300, -1e300, -1e300 };

    for (0..n_verts) |vi| {
        const x: f64 = comb_pos.items[vi * 3 + 0];
        const y: f64 = comb_pos.items[vi * 3 + 1];
        const z: f64 = comb_pos.items[vi * 3 + 2];
        if (!std.math.isFinite(x) or !std.math.isFinite(y) or !std.math.isFinite(z)) {
            canon[vi] = 0;
            continue;
        }
        bmin[0] = @min(bmin[0], x);
        bmin[1] = @min(bmin[1], y);
        bmin[2] = @min(bmin[2], z);
        bmax[0] = @max(bmax[0], x);
        bmax[1] = @max(bmax[1], y);
        bmax[2] = @max(bmax[2], z);

        const qk = QuantKey{
            .qx = @intFromFloat(@round(x * 1e5)),
            .qy = @intFromFloat(@round(y * 1e5)),
            .qz = @intFromFloat(@round(z * 1e5)),
        };
        const gop = try vmap.getOrPut(qk);
        if (!gop.found_existing) {
            gop.value_ptr.* = @intCast(stats.v_count);
            stats.v_count += 1;
        }
        canon[vi] = gop.value_ptr.*;
    }
    if (bmin[0] <= bmax[0]) {
        stats.bbox_min = bmin;
        stats.bbox_max = bmax;
    }

    const EdgeKey = struct { lo: u32, hi: u32 };
    const EdgeStat = struct { count: u32 = 0, fwd: u32 = 0, rev: u32 = 0 };
    var emap = std.AutoHashMap(EdgeKey, EdgeStat).init(alloc);
    defer emap.deinit();
    try emap.ensureTotalCapacity(@intCast(n_tris * 2));

    var vol6: f64 = 0.0;
    for (0..n_tris) |t| {
        const idx0 = comb_idx.items[t * 3 + 0];
        const idx1 = comb_idx.items[t * 3 + 1];
        const idx2 = comb_idx.items[t * 3 + 2];
        if (idx0 >= n_verts or idx1 >= n_verts or idx2 >= n_verts) {
            stats.degenerate_tris += 1;
            continue;
        }

        const x0: f64 = comb_pos.items[idx0 * 3 + 0];
        const y0: f64 = comb_pos.items[idx0 * 3 + 1];
        const z0: f64 = comb_pos.items[idx0 * 3 + 2];
        const x1: f64 = comb_pos.items[idx1 * 3 + 0];
        const y1: f64 = comb_pos.items[idx1 * 3 + 1];
        const z1: f64 = comb_pos.items[idx1 * 3 + 2];
        const x2: f64 = comb_pos.items[idx2 * 3 + 0];
        const y2: f64 = comb_pos.items[idx2 * 3 + 1];
        const z2: f64 = comb_pos.items[idx2 * 3 + 2];

        const ax = x1 - x0;
        const ay = y1 - y0;
        const az = z1 - z0;
        const bx = x2 - x1;
        const by = y2 - y1;
        const bz = z2 - z1;
        const cx = x0 - x2;
        const cy = y0 - y2;
        const cz = z0 - z2;
        const ux = x2 - x0;
        const uy = y2 - y0;
        const uz = z2 - z0;
        const nx = ay * uz - az * uy;
        const ny = az * ux - ax * uz;
        const nz = ax * uy - ay * ux;
        const area2 = @sqrt(nx * nx + ny * ny + nz * nz);

        const c0 = canon[idx0];
        const c1 = canon[idx1];
        const c2 = canon[idx2];
        if (c0 == c1 or c1 == c2 or c2 == c0 or !std.math.isFinite(area2) or area2 < 1e-11) {
            stats.degenerate_tris += 1;
            continue;
        }

        stats.f_count += 1;
        vol6 += x0 * (y1 * z2 - y2 * z1) + y0 * (z1 * x2 - z2 * x1) + z0 * (x1 * y2 - x2 * y1);

        const l0 = @sqrt(ax * ax + ay * ay + az * az);
        const l1 = @sqrt(bx * bx + by * by + bz * bz);
        const l2 = @sqrt(cx * cx + cy * cy + cz * cz);
        const lmax = @max(l0, @max(l1, l2));
        const ar = (lmax * lmax) / area2;
        if (ar > stats.max_aspect_ratio) stats.max_aspect_ratio = ar;
        if (ar > 20.0) stats.needles += 1;

        const edges = [3][2]u32{ .{ c0, c1 }, .{ c1, c2 }, .{ c2, c0 } };
        for (edges) |ep| {
            const lo = @min(ep[0], ep[1]);
            const hi = @max(ep[0], ep[1]);
            const gop = try emap.getOrPut(.{ .lo = lo, .hi = hi });
            if (!gop.found_existing) gop.value_ptr.* = .{};
            gop.value_ptr.count += 1;
            if (ep[0] < ep[1]) gop.value_ptr.fwd += 1 else gop.value_ptr.rev += 1;
        }
    }

    var eit = emap.valueIterator();
    while (eit.next()) |es| {
        if (es.count == 1) {
            stats.open_edges += 1;
        } else if (es.count > 2) {
            stats.non_manifold_edges += 1;
        }
        if (es.count == 2 and (es.fwd != 1 or es.rev != 1)) {
            stats.orientation_mismatches += 1;
        }
    }

    stats.e_count = emap.count();
    stats.chi = @as(i64, @intCast(stats.v_count)) - @as(i64, @intCast(stats.e_count)) + @as(i64, @intCast(stats.f_count));
    stats.signed_volume = vol6 / 6.0;
    return stats;
}

fn viewPresetId(view: []const u8) ?u32 {
    if (std.ascii.eqlIgnoreCase(view, "front")) return 0;
    if (std.ascii.eqlIgnoreCase(view, "top")) return 1;
    if (std.ascii.eqlIgnoreCase(view, "right")) return 2;
    if (std.ascii.eqlIgnoreCase(view, "iso")) return 3;
    return null;
}

fn inferFormatFromOutput(out_path: ?[]const u8) ?[]const u8 {
    const p = out_path orelse return null;
    if (std.mem.eql(u8, p, "-")) return null;
    const ext = std.fs.path.extension(p);
    if (std.ascii.eqlIgnoreCase(ext, ".step") or std.ascii.eqlIgnoreCase(ext, ".stp")) return "step";
    if (std.ascii.eqlIgnoreCase(ext, ".stl")) return "stl";
    if (std.ascii.eqlIgnoreCase(ext, ".svg")) return "svg";
    if (std.ascii.eqlIgnoreCase(ext, ".dxf")) return "dxf";
    if (std.ascii.eqlIgnoreCase(ext, ".png")) return "png";
    if (std.ascii.eqlIgnoreCase(ext, ".ppm")) return "ppm";
    if (std.ascii.eqlIgnoreCase(ext, ".bmp")) return "bmp";
    if (std.ascii.eqlIgnoreCase(ext, ".json")) return "sdf";
    return null;
}

fn writeJsonString(out: *std.ArrayList(u8), alloc: std.mem.Allocator, s: []const u8) !void {
    try out.append(alloc, '"');
    for (s) |ch| {
        switch (ch) {
            '"' => try out.appendSlice(alloc, "\\\""),
            '\\' => try out.appendSlice(alloc, "\\\\"),
            '\n' => try out.appendSlice(alloc, "\\n"),
            '\r' => try out.appendSlice(alloc, "\\r"),
            '\t' => try out.appendSlice(alloc, "\\t"),
            else => {
                if (ch < 0x20) {
                    try out.print(alloc, "\\u{x:0>4}", .{ch});
                } else {
                    try out.append(alloc, ch);
                }
            },
        }
    }
    try out.append(alloc, '"');
}

fn formatProbesJson(alloc: std.mem.Allocator, out: *std.ArrayList(u8)) !void {
    try out.append(alloc, '{');
    if (k.cdml.evaluator.active_evaluator) |*ev| {
        var it = ev.probes.iterator();
        var first = true;
        while (it.next()) |entry| {
            if (!first) try out.append(alloc, ',');
            first = false;
            try writeJsonString(out, alloc, entry.key_ptr.*);
            try out.print(alloc, ":{d:.6}", .{entry.value_ptr.value});
        }
    }
    try out.append(alloc, '}');
}

fn runEvalOrInfo(alloc: std.mem.Allocator, io: std.Io, opts: *const CliOptions, is_info: bool) !u8 {
    const status = try evaluateDocumentWithOptions(alloc, io, opts);
    if (status != 0) {
        if (opts.json_out) {
            const j = try std.fmt.allocPrint(alloc, "{{\"status\":{d},\"diagnostic\":{s}}}\n", .{ status, getDiagnosticJsonSlice() });
            try writeOutputTarget(io, opts.output_path, j);
        } else {
            printErrFmt(alloc, io, "Error (0x{X:0>4}): {s}\n", .{ status, getDiagnosticJsonSlice() });
        }
        return 1;
    }

    const stats = try analyzeActiveMesh(alloc);
    if (opts.json_out) {
        var buf: std.ArrayList(u8) = .empty;
        try buf.print(alloc, "{{\"status\":0,\"active_solid\":{d},\"probes\":", .{k.cdml_get_active_solid()});
        try formatProbesJson(alloc, &buf);
        if (is_info) {
            try buf.appendSlice(alloc, ",\"vars\":{");
            if (k.cdml.evaluator.active_evaluator) |*ev| {
                var vit = ev.vars.iterator();
                var first = true;
                while (vit.next()) |entry| {
                    if (!first) try buf.append(alloc, ',');
                    first = false;
                    try writeJsonString(&buf, alloc, entry.key_ptr.*);
                    try buf.print(alloc, ":{d:.6}", .{entry.value_ptr.value});
                }
            }
            try buf.appendSlice(alloc, "}");
        }
        const sv_json = if (k.cdml_get_section_view_json_ptr()) |p| p[0..k.cdml_get_section_view_json_len()] else "[]";
        const mat_json = if (k.cdml_get_materials_json_ptr()) |p| p[0..k.cdml_get_materials_json_len()] else "null";
        _ = k.cad_kernel_get_effective_config(null, null);
        const cfg_json = if (k.cad_kernel_get_effective_config_ptr()) |p| p[0..k.cad_kernel_get_effective_config_len()] else "{}";
        try buf.print(
            alloc,
            ",\"section_views\":{s},\"materials\":{s},\"effective_config\":{s},\"mesh\":{{\"V\":{d},\"E\":{d},\"F\":{d},\"chi\":{d},\"openE\":{d},\"nmE\":{d},\"om\":{d},\"degen\":{d},\"needles\":{d},\"maxAR\":{d:.3},\"signedVolume\":{d:.6},\"bbox\":[{d:.4},{d:.4},{d:.4},{d:.4},{d:.4},{d:.4}]}}}}\n",
            .{
                sv_json,
                mat_json,
                cfg_json,
                stats.v_count,
                stats.e_count,
                stats.f_count,
                stats.chi,
                stats.open_edges,
                stats.non_manifold_edges,
                stats.orientation_mismatches,
                stats.degenerate_tris,
                stats.needles,
                stats.max_aspect_ratio,
                stats.signed_volume,
                stats.bbox_min[0],
                stats.bbox_min[1],
                stats.bbox_min[2],
                stats.bbox_max[0],
                stats.bbox_max[1],
                stats.bbox_max[2],
            },
        );
        try writeOutputTarget(io, opts.output_path, buf.items);
    } else {
        var buf: std.ArrayList(u8) = .empty;
        try buf.print(alloc, "status: OK\nactive_solid: {d}\n", .{k.cdml_get_active_solid()});
        if (k.cdml.evaluator.active_evaluator) |*ev| {
            if (is_info and ev.vars.count() > 0) {
                try buf.appendSlice(alloc, "vars:\n");
                var vit = ev.vars.iterator();
                while (vit.next()) |entry| {
                    try buf.print(alloc, "  {s} = {d:.6}\n", .{ entry.key_ptr.*, entry.value_ptr.value });
                }
            }
            if (ev.probes.count() > 0) {
                try buf.appendSlice(alloc, "probes:\n");
                var pit = ev.probes.iterator();
                while (pit.next()) |entry| {
                    try buf.print(alloc, "  {s} = {d:.6}\n", .{ entry.key_ptr.*, entry.value_ptr.value });
                }
            }
        }
        try buf.print(
            alloc,
            "mesh: V={d} E={d} F={d} chi={d} openE={d} nmE={d} om={d} degen={d} needles={d} vol={d:.3}\n",
            .{ stats.v_count, stats.e_count, stats.f_count, stats.chi, stats.open_edges, stats.non_manifold_edges, stats.orientation_mismatches, stats.degenerate_tris, stats.needles, stats.signed_volume },
        );
        try writeOutputTarget(io, opts.output_path, buf.items);
    }
    return 0;
}

fn runCheck(alloc: std.mem.Allocator, io: std.Io, opts: *const CliOptions) !u8 {
    const status = try evaluateDocumentWithOptions(alloc, io, opts);
    if (status != 0) {
        if (opts.json_out) {
            const j = try std.fmt.allocPrint(alloc, "{{\"pass\":false,\"status\":{d},\"diagnostic\":{s}}}\n", .{ status, getDiagnosticJsonSlice() });
            try writeOutputTarget(io, opts.output_path, j);
        } else {
            printErrFmt(alloc, io, "FAIL eval (0x{X:0>4}): {s}\n", .{ status, getDiagnosticJsonSlice() });
        }
        return 1;
    }

    const stats = try analyzeActiveMesh(alloc);
    const pass = (stats.f_count >= 4 and stats.open_edges == 0 and stats.non_manifold_edges == 0 and stats.orientation_mismatches == 0 and stats.degenerate_tris == 0);

    if (opts.json_out) {
        const j = try std.fmt.allocPrint(
            alloc,
            "{{\"pass\":{s},\"V\":{d},\"E\":{d},\"F\":{d},\"chi\":{d},\"openE\":{d},\"nmE\":{d},\"om\":{d},\"degen\":{d},\"needles\":{d},\"maxAR\":{d:.3},\"signedVolume\":{d:.6}}}\n",
            .{
                if (pass) "true" else "false",
                stats.v_count,
                stats.e_count,
                stats.f_count,
                stats.chi,
                stats.open_edges,
                stats.non_manifold_edges,
                stats.orientation_mismatches,
                stats.degenerate_tris,
                stats.needles,
                stats.max_aspect_ratio,
                stats.signed_volume,
            },
        );
        try writeOutputTarget(io, opts.output_path, j);
    } else {
        const line = try std.fmt.allocPrint(
            alloc,
            "[{s}] V={d} E={d} F={d} chi={d} openE={d} nmE={d} om={d} degen={d} needles={d} maxAR={d:.2} vol={d:.2}\n",
            .{
                if (pass) "PASS" else "FAIL",
                stats.v_count,
                stats.e_count,
                stats.f_count,
                stats.chi,
                stats.open_edges,
                stats.non_manifold_edges,
                stats.orientation_mismatches,
                stats.degenerate_tris,
                stats.needles,
                stats.max_aspect_ratio,
                stats.signed_volume,
            },
        );
        try writeOutputTarget(io, opts.output_path, line);
    }
    return if (pass) 0 else 2;
}

fn runExport(alloc: std.mem.Allocator, io: std.Io, opts: *const CliOptions) !u8 {
    const status = try evaluateDocumentWithOptions(alloc, io, opts);
    if (status != 0) {
        printErrFmt(alloc, io, "Error (0x{X:0>4}): {s}\n", .{ status, getDiagnosticJsonSlice() });
        return 1;
    }

    const fmt = opts.format orelse inferFormatFromOutput(opts.output_path) orelse "step";
    const active_h = k.cdml_get_active_solid();
    if (active_h == 0) {
        writeErr(io, "Error: no active solid produced\n");
        return 1;
    }

    if (std.ascii.eqlIgnoreCase(fmt, "step") or std.ascii.eqlIgnoreCase(fmt, "stp")) {
        const len = k.solid_export_step(active_h);
        const ptr = k.get_step_ptr() orelse return error.ExportFailed;
        if (len == 0) return error.ExportFailed;
        try writeOutputTarget(io, opts.output_path, ptr[0..len]);
    } else if (std.ascii.eqlIgnoreCase(fmt, "stl") or std.ascii.eqlIgnoreCase(fmt, "stl-ascii")) {
        const binary = !std.ascii.eqlIgnoreCase(fmt, "stl-ascii");
        const len = k.solid_export_stl(active_h, binary);
        const ptr = k.get_stl_ptr() orelse return error.ExportFailed;
        if (len == 0) return error.ExportFailed;
        try writeOutputTarget(io, opts.output_path, ptr[0..len]);
    } else if (std.ascii.eqlIgnoreCase(fmt, "svg") or std.ascii.eqlIgnoreCase(fmt, "dxf")) {
        const as_dxf = std.ascii.eqlIgnoreCase(fmt, "dxf");
        var edge_mask: u32 = opts.edge_mask orelse k.HlrMod.EDGE_ALL_PART;
        if (opts.centerlines) edge_mask |= k.HlrMod.EDGE_CENTERLINE;
        const inc_hidden: u32 = if (opts.include_hidden) 1 else 0;

        var rc: u32 = 0;
        if (viewPresetId(opts.view)) |pid| {
            rc = if (as_dxf) k.hlr_project_active_dxf(pid, edge_mask, inc_hidden) else k.hlr_project_active_svg(pid, edge_mask, inc_hidden);
        } else {
            const dv = parseVec3(opts.view) orelse return error.InvalidViewVector;
            const uv = if (opts.up) |u| (parseVec3(u) orelse return error.InvalidUpVector) else [3]f64{ 0, 0, 1 };
            rc = if (as_dxf)
                k.hlr_project_active_custom_dxf(dv[0], dv[1], dv[2], uv[0], uv[1], uv[2], edge_mask, inc_hidden)
            else
                k.hlr_project_active_custom_svg(dv[0], dv[1], dv[2], uv[0], uv[1], uv[2], edge_mask, inc_hidden);
        }
        if (rc != 0) return error.ExportFailed;
        const ptr = k.get_hlr_ptr() orelse return error.ExportFailed;
        const len = k.get_hlr_len();
        try writeOutputTarget(io, opts.output_path, ptr[0..len]);
    } else {
        printErrFmt(alloc, io, "Error: unsupported export format '{s}'\n", .{fmt});
        return 1;
    }
    return 0;
}

fn runRender(alloc: std.mem.Allocator, io: std.Io, opts: *const CliOptions) !u8 {
    const status = try evaluateDocumentWithOptions(alloc, io, opts);
    if (status != 0) {
        printErrFmt(alloc, io, "Error (0x{X:0>4}): {s}\n", .{ status, getDiagnosticJsonSlice() });
        return 1;
    }

    const fmt_str = opts.format orelse inferFormatFromOutput(opts.output_path) orelse "png";
    const fmt_id: u32 = if (std.ascii.eqlIgnoreCase(fmt_str, "ppm"))
        0
    else if (std.ascii.eqlIgnoreCase(fmt_str, "bmp"))
        1
    else if (std.ascii.eqlIgnoreCase(fmt_str, "png"))
        2
    else {
        printErrFmt(alloc, io, "Error: unsupported render format '{s}' (expected png, ppm, or bmp)\n", .{fmt_str});
        return 1;
    };

    var flags: u32 = 0;
    if (opts.include_hidden) flags |= k.HlrRaster.FLAG_HIDDEN;
    if (opts.shaded) flags |= k.HlrRaster.FLAG_SHADED;
    if (opts.centerlines) flags |= k.HlrRaster.FLAG_CENTERLINES;
    if (opts.highlight_open) flags |= k.HlrRaster.FLAG_HIGHLIGHT_BOUNDARY;
    if (opts.highlight_backfaces) flags |= k.HlrRaster.FLAG_HIGHLIGHT_BACKFACE;

    const edge_mask: u32 = opts.edge_mask orelse k.HlrMod.EDGE_ALL_PART;
    var rc: u32 = 0;
    if (viewPresetId(opts.view)) |pid| {
        rc = k.hlr_render_active_image(pid, opts.width, opts.height, fmt_id, edge_mask, flags);
    } else {
        const dv = parseVec3(opts.view) orelse return error.InvalidViewVector;
        const uv = if (opts.up) |u| (parseVec3(u) orelse return error.InvalidUpVector) else [3]f64{ 0, 0, 1 };
        rc = k.hlr_render_active_custom_image(dv[0], dv[1], dv[2], uv[0], uv[1], uv[2], opts.width, opts.height, fmt_id, edge_mask, flags);
    }
    if (rc != 0) {
        printErrFmt(alloc, io, "Error: render failed (code={d})\n", .{rc});
        return 1;
    }

    const ptr = k.get_render_ptr() orelse return error.RenderFailed;
    const len = k.get_render_len();
    try writeOutputTarget(io, opts.output_path, ptr[0..len]);

    const b_edges = k.hlr_get_last_boundary_edge_count();
    const is_file = opts.output_path != null and !std.mem.eql(u8, opts.output_path.?, "-");
    if (opts.json_out and is_file) {
        printOutFmt(
            alloc,
            io,
            "{{\"status\":0,\"format\":\"{s}\",\"width\":{d},\"height\":{d},\"bytes\":{d},\"boundary_edges\":{d}}}\n",
            .{ fmt_str, opts.width, opts.height, len, b_edges },
        );
    } else if (is_file) {
        printErrFmt(
            alloc,
            io,
            "Rendered {s} ({d}x{d}, {d} bytes, boundary_edges={d}) -> {s}\n",
            .{ fmt_str, opts.width, opts.height, len, b_edges, opts.output_path.? },
        );
    }
    return 0;
}

fn runSection(alloc: std.mem.Allocator, io: std.Io, opts: *const CliOptions) !u8 {
    const status = try evaluateDocumentWithOptions(alloc, io, opts);
    if (status != 0) {
        printErrFmt(alloc, io, "Error (0x{X:0>4}): {s}\n", .{ status, getDiagnosticJsonSlice() });
        return 1;
    }

    var normal = [3]f64{ 0, 0, 1 };
    if (std.ascii.eqlIgnoreCase(opts.plane, "XY")) {
        normal = .{ 0, 0, 1 };
    } else if (std.ascii.eqlIgnoreCase(opts.plane, "XZ")) {
        normal = .{ 0, 1, 0 };
    } else if (std.ascii.eqlIgnoreCase(opts.plane, "YZ")) {
        normal = .{ 1, 0, 0 };
    } else {
        printErrFmt(alloc, io, "Error: unknown plane '{s}' (expected XY, XZ, or YZ)\n", .{opts.plane});
        return 1;
    }
    var origin = [3]f64{ normal[0] * opts.offset, normal[1] * opts.offset, normal[2] * opts.offset };

    if (opts.normal_str) |ns| {
        normal = parseVec3(ns) orelse return error.InvalidNormalVector;
    }
    if (opts.origin_str) |os| {
        origin = parseVec3(os) orelse return error.InvalidOriginVector;
    }

    const fmt = opts.format orelse inferFormatFromOutput(opts.output_path) orelse (if (opts.cutaway) "png" else "svg");
    const inc_bg: u32 = if (opts.include_bg) 1 else 0;

    if (std.ascii.eqlIgnoreCase(fmt, "png") or std.ascii.eqlIgnoreCase(fmt, "ppm") or std.ascii.eqlIgnoreCase(fmt, "bmp")) {
        const fmt_id: u32 = if (std.ascii.eqlIgnoreCase(fmt, "ppm")) 0 else if (std.ascii.eqlIgnoreCase(fmt, "bmp")) 1 else 2;
        var rc: u32 = 0;
        if (opts.cutaway) {
            var dir: [3]f64 = .{ 1.0, -1.0, 0.75 };
            var up_v: [3]f64 = .{ 0.0, 0.0, 1.0 };
            if (viewPresetId(opts.view)) |pid| {
                const vb = switch (pid) {
                    0 => k.HlrMod.ViewBasis.fromPreset(.front),
                    1 => k.HlrMod.ViewBasis.fromPreset(.top),
                    2 => k.HlrMod.ViewBasis.fromPreset(.right),
                    else => k.HlrMod.ViewBasis.fromPreset(.iso),
                };
                dir = .{ vb.dir.x, vb.dir.y, vb.dir.z };
                up_v = .{ vb.up.x, vb.up.y, vb.up.z };
            } else if (parseVec3(opts.view)) |dv| {
                dir = dv;
                if (opts.up) |u| {
                    if (parseVec3(u)) |uv| up_v = uv;
                }
            }
            var flags: u32 = 0;
            if (opts.shaded) flags |= k.HlrRaster.FLAG_SHADED;
            if (opts.highlight_backfaces) flags |= k.HlrRaster.FLAG_HIGHLIGHT_BACKFACE;
            const mask: u32 = opts.edge_mask orelse k.HlrMod.EDGE_ALL_PART;
            rc = k.hlr_render_active_cutaway_image(
                dir[0], dir[1], dir[2],
                up_v[0], up_v[1], up_v[2],
                origin[0], origin[1], origin[2],
                normal[0], normal[1], normal[2],
                opts.hatch_spacing,
                opts.hatch_angle,
                opts.width,
                opts.height,
                fmt_id,
                mask,
                flags,
            );
        } else {
            rc = k.section_render_active_image(
                origin[0], origin[1], origin[2],
                normal[0], normal[1], normal[2],
                opts.hatch_spacing,
                opts.hatch_angle,
                inc_bg,
                opts.width,
                opts.height,
                fmt_id,
            );
        }
        if (rc != 0) return error.SectionFailed;
        const ptr = k.get_render_ptr() orelse return error.SectionFailed;
        try writeOutputTarget(io, opts.output_path, ptr[0..k.get_render_len()]);
    } else if (std.ascii.eqlIgnoreCase(fmt, "svg")) {
        const rc = k.section_slice_active_svg(
            origin[0],
            origin[1],
            origin[2],
            normal[0],
            normal[1],
            normal[2],
            opts.hatch_spacing,
            opts.hatch_angle,
            inc_bg,
            0,
            0,
        );
        if (rc != 0) return error.SectionFailed;
        const ptr = k.get_hlr_ptr() orelse return error.SectionFailed;
        try writeOutputTarget(io, opts.output_path, ptr[0..k.get_hlr_len()]);
    } else if (std.ascii.eqlIgnoreCase(fmt, "dxf")) {
        const rc = k.section_slice_active_dxf(
            origin[0],
            origin[1],
            origin[2],
            normal[0],
            normal[1],
            normal[2],
            opts.hatch_spacing,
            opts.hatch_angle,
            inc_bg,
        );
        if (rc != 0) return error.SectionFailed;
        const ptr = k.get_hlr_ptr() orelse return error.SectionFailed;
        try writeOutputTarget(io, opts.output_path, ptr[0..k.get_hlr_len()]);
    } else if (std.ascii.eqlIgnoreCase(fmt, "sdf")) {
        const cnt = k.section_eval_sdf_slice(
            origin[0],
            origin[1],
            origin[2],
            normal[0],
            normal[1],
            normal[2],
            opts.half_u,
            opts.half_v,
            opts.grid_res,
        );
        if (cnt < 4) return error.SectionFailed;
        const ptr = k.get_sdf_slice_ptr() orelse return error.SectionFailed;
        const vals = ptr[0..cnt];
        var jbuf: std.ArrayList(u8) = .empty;
        try jbuf.print(
            alloc,
            "{{\"grid_res\":{d},\"min_val\":{d:.6},\"max_val\":{d:.6},\"half_u\":{d:.4},\"half_v\":{d:.4},\"values\":[",
            .{ opts.grid_res, vals[1], vals[2], opts.half_u, opts.half_v },
        );
        for (vals[4..], 0..) |v, idx| {
            if (idx > 0) try jbuf.append(alloc, ',');
            try jbuf.print(alloc, "{d:.5}", .{v});
        }
        try jbuf.appendSlice(alloc, "]}\n");
        try writeOutputTarget(io, opts.output_path, jbuf.items);
    } else {
        printErrFmt(alloc, io, "Error: unsupported section format '{s}' (expected svg, dxf, or sdf)\n", .{fmt});
        return 1;
    }
    return 0;
}

pub fn main(init: std.process.Init) !u8 {
    const alloc = init.arena.allocator();
    const io = init.io;

    const opts = parseArgs(alloc, init.minimal.args) catch |err| {
        printErrFmt(alloc, io, "Argument error: {s}\n\n", .{@errorName(err)});
        printUsage(io);
        return 1;
    };

    if (opts.cmd == .help) {
        printUsage(io);
        return 0;
    }
    if (opts.cmd == .version) {
        writeOut(io, "opencad 0.1.0\n");
        return 0;
    }
    if (opts.cmd == .completions) {
        const sh = opts.completions_shell orelse "bash";
        if (!std.mem.eql(u8, sh, "bash")) {
            printErrFmt(alloc, io, "Unsupported shell '{s}' (supported: bash)\n", .{sh});
            return 1;
        }
        try printBashCompletions(io, opts.output_path);
        return 0;
    }

    if (opts.input_path == null) {
        writeErr(io, "Error: missing input <file.cdml|->\n\n");
        printUsage(io);
        return 1;
    }

    k.kernel_init();
    defer _ = k.cad_kernel_deinit();
    defer _ = k.cad_kernel_clear();

    if (opts.config_path) |cfg_path| {
        const cfg_bytes = std.Io.Dir.cwd().readFileAlloc(io, cfg_path, alloc, .limited(1024 * 1024)) catch |err| {
            printErrFmt(alloc, io, "Error: could not read --config '{s}': {s}\n", .{ cfg_path, @errorName(err) });
            return 1;
        };
        if (k.cad_kernel_init_json(cfg_bytes.ptr, @intCast(cfg_bytes.len)) != .Ok) {
            printErrFmt(alloc, io, "Error: invalid JSON in --config '{s}'\n", .{cfg_path});
            return 1;
        }
    }

    return switch (opts.cmd) {
        .eval => try runEvalOrInfo(alloc, io, &opts, false),
        .info => try runEvalOrInfo(alloc, io, &opts, true),
        .check => try runCheck(alloc, io, &opts),
        .@"export" => try runExport(alloc, io, &opts),
        .render => try runRender(alloc, io, &opts),
        .section => try runSection(alloc, io, &opts),
        else => 0,
    };
}
