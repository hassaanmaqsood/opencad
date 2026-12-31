"""Pure-Python OpenCAD WASM CLI (`opencad-py`) powered by wasmtime."""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
from typing import Dict

from . import eval_cdml, export_section_cdml, render_cdml


def _collect_imports(xml_str: str, base_dir: str, seen: set[str] | None = None) -> Dict[str, str]:
    if seen is None:
        seen = set()
    imports_map: Dict[str, str] = {}
    for m in re.finditer(r'<import\s+[^>]*src=["\']([^"\']+)["\']', xml_str):
        rel_src = m.group(1)
        if rel_src in seen:
            continue
        seen.add(rel_src)
        full_path = os.path.abspath(os.path.join(base_dir, rel_src))
        if os.path.exists(full_path):
            with open(full_path, "r", encoding="utf-8") as fh:
                content = fh.read()
            imports_map[rel_src] = content
            imports_map.update(_collect_imports(content, os.path.dirname(full_path), seen))
    return imports_map


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="opencad-py", description="OpenCAD Python WASM CLI")
    sub = parser.add_subparsers(dest="command", required=True)

    p_eval = sub.add_parser("eval", help="Evaluate CDML document and print probes")
    p_eval.add_argument("input", help="Path to .cdml or '-' for stdin")

    p_export = sub.add_parser("export", help="Export STEP or STL via WASM")
    p_export.add_argument("input")
    p_export.add_argument("--format", "-f", choices=["step", "stl"], required=True)
    p_export.add_argument("-o", "--output", default="-")

    p_render = sub.add_parser("render", help="Headless a3drlib software render via WASM")
    p_render.add_argument("input")
    p_render.add_argument("--format", "-f", choices=["png", "ppm", "bmp", "svg", "dxf"], default="png")
    p_render.add_argument("--view", "-v", choices=["iso", "front", "top", "right"], default="iso")
    p_render.add_argument("--width", type=int, default=1024)
    p_render.add_argument("--height", type=int, default=768)
    p_render.add_argument("--highlight-open", action="store_true")
    p_render.add_argument("--highlight-backfaces", action="store_true")
    p_render.add_argument("-o", "--output", required=True)

    p_sec = sub.add_parser("section", help="2D cross-section SVG/DXF export via WASM")
    p_sec.add_argument("input")
    p_sec.add_argument("--format", "-f", choices=["svg", "dxf"], default="svg")
    p_sec.add_argument("--plane", choices=["XY", "XZ", "YZ"], default="XY")
    p_sec.add_argument("--offset", type=float, default=0.0)
    p_sec.add_argument("-o", "--output", default="-")

    args = parser.parse_args(argv)
    if args.input == "-":
        xml_str = sys.stdin.read()
        imports_map: Dict[str, str] = {}
    else:
        abs_in = os.path.abspath(args.input)
        with open(abs_in, "r", encoding="utf-8") as fh:
            xml_str = fh.read()
        imports_map = _collect_imports(xml_str, os.path.dirname(abs_in))

    if args.command == "eval":
        res = eval_cdml(xml_str, imports_map=imports_map)
        print(json.dumps({"status": res.status, "diagnostic": res.diagnostic, "probes": res.probes}))
        return 0 if res.status == 0 else 2

    if args.command == "export":
        res = eval_cdml(xml_str, imports_map=imports_map)
        if res.status != 0:
            print(res.diagnostic, file=sys.stderr)
            return 2
        payload = res.to_step().encode("utf-8") if args.format == "step" else res.to_stl()
        if args.output == "-":
            sys.stdout.buffer.write(payload)
        else:
            with open(args.output, "wb") as fh:
                fh.write(payload)
        return 0

    if args.command == "render":
        r = render_cdml(
            xml_str,
            format=args.format,
            view=args.view,
            width=args.width,
            height=args.height,
            highlight_open=args.highlight_open,
            highlight_backfaces=args.highlight_backfaces,
            imports_map=imports_map,
        )
        if r.status != 0 or not r.data:
            print(r.diagnostic, file=sys.stderr)
            return 2
        with open(args.output, "wb") as fh:
            fh.write(r.data)
        print(json.dumps({"ok": True, "bytes": len(r.data), "boundaryEdges": r.boundary_edge_count}))
        return 0

    if args.command == "section":
        data = export_section_cdml(xml_str, format=args.format, plane=args.plane, offset=args.offset, imports_map=imports_map)
        if args.output == "-":
            sys.stdout.buffer.write(data)
        else:
            with open(args.output, "wb") as fh:
                fh.write(data)
        return 0

    return 1


if __name__ == "__main__":
    raise SystemExit(main())
