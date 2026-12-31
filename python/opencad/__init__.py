"""
OpenCAD Python SDK: CDML-backed 4-Step Engineering Surface API.
CDML v1.0 Compliant parametric modeling and zero-primitive mathematical kernel.
Executed natively in-process via Python `wasmtime`.
"""

from __future__ import annotations

import ctypes
import json
import math
import os
import re
import struct
from typing import Any, Dict, List, Optional, Sequence, Tuple, Union
import wasmtime

# Find cad_core.wasm or cad_kernel.wasm (prefer freshly built repo binary, then bundled fallback)
_POSSIBLE_WASM_PATHS = [
    os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "..", "kernel-zig", "zig-out", "bin", "cad_core.wasm")),
    os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "..", "kernel-zig", "zig-out", "bin", "cad_kernel.wasm")),
    os.path.join(os.path.dirname(__file__), "cad_core.wasm"),
    os.path.join(os.path.dirname(__file__), "cad_kernel.wasm"),
    os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "..", "web-app", "public", "cad_core.wasm")),
    os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "..", "web-app", "public", "cad_kernel.wasm")),
]


def _resolve_wasm_path() -> str:
    for p in _POSSIBLE_WASM_PATHS:
        if os.path.exists(p):
            return p
    raise RuntimeError("OpenCAD WebAssembly kernel (cad_kernel.wasm / cad_core.wasm) not found!")


def _fmt_bool(value: Any) -> str:
    if isinstance(value, str):
        return value
    return "true" if value else "false"


def _fmt_attr(key: str, value: Any) -> str:
    """Format an XML attribute pair, preserving single/double quote compatibility for Zig's zero-copy XmlParser."""
    s = str(value)
    if '"' in s and "'" not in s:
        return f"{key}='{s}'"
    return f'{key}="{s.replace(chr(34), chr(39))}"'


def _fmt_vec3_list(pts: Sequence[Sequence[Any]]) -> str:
    return "; ".join(f"{p[0]}, {p[1]}" if len(p) == 2 else f"{p[0]}, {p[1]}, {p[2]}" for p in pts)


def _opt_arg(kwargs: Dict[str, Any], *names: str, default: Any = None) -> Any:
    for n in names:
        if n in kwargs and kwargs[n] is not None:
            return kwargs[n]
    return default


class CdmlEvaluationResult:
    """Encapsulates execution status, diagnostics, probes, and export buffers from WASM."""

    def __init__(self, status: int, diagnostic: str, probes: Dict[str, float], step_data: str, stl_data: bytes):
        self.status = status
        self.diagnostic = diagnostic
        self.probes = probes
        self._step = step_data
        self._stl = stl_data

    def probe(self, probe_id: str) -> float:
        return self.probes.get(probe_id, 0.0)

    def to_step(self) -> str:
        return self._step

    def toStep(self) -> str:
        return self._step

    def to_stl(self) -> bytes:
        return self._stl

    def toStl(self) -> bytes:
        return self._stl

    def __repr__(self) -> str:
        return f"<CdmlEvaluationResult status={self.status} probes={list(self.probes.keys())}>"


class _Chainable:
    """Delegates unknown fluent calls up to parent builder / document."""

    def __init__(self, parent: Any):
        self._parent = parent

    def __getattr__(self, name: str) -> Any:
        return getattr(self._parent, name)


class MaterialBuilder(_Chainable):
    """CDML <material> builder inside <defs>."""

    def __init__(self, doc: CdmlDocument, mat_id: str, props: Optional[Dict[str, Any]] = None):
        super().__init__(doc)
        self.doc = doc
        self.id = mat_id
        self.props: List[str] = []
        if props:
            for name, val in props.items():
                if isinstance(val, tuple) and len(val) == 2:
                    self.prop(name, val[0], unit=val[1])
                elif isinstance(val, dict):
                    self.prop(name, val.get("value", 0.0), unit=val.get("unit"))
                else:
                    self.prop(name, val)

    def prop(self, name: str, value: Any, unit: Optional[str] = None) -> MaterialBuilder:
        attrs = [_fmt_attr("name", name), _fmt_attr("value", value)]
        if unit is not None:
            attrs.append(_fmt_attr("unit", unit))
        self.props.append(f'<prop {" ".join(attrs)}/>')
        return self

    def to_xml(self) -> str:
        if not self.props:
            return f'    <material {_fmt_attr("id", self.id)}/>'
        lines = [f'    <material {_fmt_attr("id", self.id)}>']
        for p in self.props:
            lines.append(f"      {p}")
        lines.append("    </material>")
        return "\n".join(lines)


class ChartBuilder(_Chainable):
    """CDML <chart> datum / reference frame builder inside <body>."""

    def __init__(self, doc: CdmlDocument, chart_id: str, max_iter: Optional[int] = None):
        super().__init__(doc)
        self.doc = doc
        self.id = chart_id
        self.max_iter = max_iter
        self.vars: List[str] = []
        self.constraints: List[str] = []

    def vec3(
        self,
        var_id: str,
        x: Union[float, str] = 0.0,
        y: Union[float, str] = 0.0,
        z: Union[float, str] = 0.0,
        *,
        fixed: Optional[bool] = None,
    ) -> ChartBuilder:
        attrs = [
            _fmt_attr("id", var_id),
            _fmt_attr("x", x),
            _fmt_attr("y", y),
            _fmt_attr("z", z),
        ]
        if fixed is not None:
            attrs.append(_fmt_attr("fixed", _fmt_bool(fixed)))
        self.vars.append(f'<vec3 {" ".join(attrs)}/>')
        return self

    def residual(self, res_id: str, expr: str) -> ChartBuilder:
        self.constraints.append(f'<residual {_fmt_attr("id", res_id)} {_fmt_attr("expr", expr)}/>')
        return self

    def plane(
        self,
        origin: Sequence[Any] = (0.0, 0.0, 0.0),
        x_axis: Sequence[Any] = (1.0, 0.0, 0.0),
        y_axis: Sequence[Any] = (0.0, 1.0, 0.0),
        z_axis: Optional[Sequence[Any]] = (0.0, 0.0, 1.0),
        *,
        fixed: bool = True,
    ) -> ChartBuilder:
        self.vec3("p0", origin[0], origin[1], origin[2], fixed=fixed)
        self.vec3("e1", x_axis[0], x_axis[1], x_axis[2], fixed=fixed)
        self.vec3("e2", y_axis[0], y_axis[1], y_axis[2], fixed=fixed)
        if z_axis is not None:
            self.vec3("n", z_axis[0], z_axis[1], z_axis[2], fixed=fixed)
        return self

    def to_xml(self) -> str:
        attrs = [_fmt_attr("id", self.id)]
        if self.max_iter is not None:
            attrs.append(_fmt_attr("max-iter", self.max_iter))
        lines = [f'    <chart {" ".join(attrs)}>']
        if self.vars:
            lines.append("      <vars>")
            for v in self.vars:
                lines.append(f"        {v}")
            lines.append("      </vars>")
        if self.constraints:
            lines.append("      <constraints>")
            for c in self.constraints:
                lines.append(f"        {c}")
            lines.append("      </constraints>")
        lines.append("    </chart>")
        return "\n".join(lines)


class WireBuilder(_Chainable):
    """CDML <wire> builder inside <sketch>."""

    def __init__(self, sketch: SketchBuilder, wire_id: str, role: Optional[str] = "outer", closed: bool = True):
        super().__init__(sketch)
        self.sketch = sketch
        self.doc = sketch.doc
        self.id = wire_id
        self.role = role
        self.closed = closed
        self.segments: List[str] = []

    def curve(
        self,
        curve_id: str,
        *,
        degree: int = 3,
        ctrl: Any,
        weights: Optional[Sequence[Union[float, str]]] = None,
        knots: Sequence[Union[float, str]],
    ) -> WireBuilder:
        ctrl_str = ctrl if isinstance(ctrl, str) else _fmt_vec3_list(ctrl)
        knots_str = knots if isinstance(knots, str) else " ".join(str(k) for k in knots)
        attrs = [
            _fmt_attr("id", curve_id),
            _fmt_attr("degree", degree),
            _fmt_attr("ctrl", ctrl_str),
        ]
        if weights is not None:
            w_str = weights if isinstance(weights, str) else " ".join(str(w) for w in weights)
            attrs.append(_fmt_attr("weights", w_str))
        attrs.append(_fmt_attr("knots", knots_str))
        self.segments.append(f'<curve {" ".join(attrs)}/>')
        return self

    nurbs_curve = curve
    nurbsCurve = curve

    def param_curve(
        self,
        curve_id: str,
        *,
        param: str = "t",
        domain: str = "0 1",
        u_expr: Optional[str] = None,
        v_expr: Optional[str] = None,
        **kwargs: Any,
    ) -> WireBuilder:
        u_e = u_expr if u_expr is not None else _opt_arg(kwargs, "uExpr", default="0")
        v_e = v_expr if v_expr is not None else _opt_arg(kwargs, "vExpr", default="0")
        attrs = [
            _fmt_attr("id", curve_id),
            _fmt_attr("param", param),
            _fmt_attr("domain", domain),
            _fmt_attr("u-expr", u_e),
            _fmt_attr("v-expr", v_e),
        ]
        self.segments.append(f'<param-curve {" ".join(attrs)}/>')
        return self

    paramCurve = param_curve

    def line(self, p0: Any, p1: Optional[Any] = None, *, id: Optional[str] = None) -> WireBuilder:
        p0_str = p0 if isinstance(p0, str) else ", ".join(str(c) for c in p0)
        attrs = []
        if id is not None:
            attrs.append(_fmt_attr("id", id))
        attrs.append(_fmt_attr("p0", p0_str))
        if p1 is not None:
            p1_str = p1 if isinstance(p1, str) else ", ".join(str(c) for c in p1)
            attrs.append(_fmt_attr("p1", p1_str))
        self.segments.append(f'<line {" ".join(attrs)}/>')
        return self

    def to_xml(self) -> str:
        attrs = [_fmt_attr("id", self.id), _fmt_attr("closed", _fmt_bool(self.closed))]
        if self.role is not None:
            attrs.append(_fmt_attr("role", self.role))
        if not self.segments:
            return f'<wire {" ".join(attrs)}/>'
        lines = [f'<wire {" ".join(attrs)}>']
        for seg in self.segments:
            lines.append(f"  {seg}")
        lines.append("</wire>")
        return "\n".join(lines)


class SketchBuilder(_Chainable):
    """CDML <sketch> builder inside <body>."""

    def __init__(self, doc: CdmlDocument, sketch_id: str, chart: str = "c_xy", max_iter: int = 100):
        super().__init__(doc)
        self.doc = doc
        self.id = sketch_id
        self.chart = chart
        self.max_iter = max_iter
        self.vars: List[str] = []
        self.wires: List[Any] = []
        self.constraints: List[str] = []
        self.active_wire: Optional[WireBuilder] = None

    def point2d(
        self,
        var_id: str,
        u: Union[float, str] = 0.0,
        v: Union[float, str] = 0.0,
        *,
        fixed: Optional[bool] = None,
    ) -> SketchBuilder:
        attrs = [_fmt_attr("id", var_id), _fmt_attr("u", u), _fmt_attr("v", v)]
        if fixed is not None:
            attrs.append(_fmt_attr("fixed", _fmt_bool(fixed)))
        self.vars.append(f'<point2d {" ".join(attrs)}/>')
        return self

    def scalar(
        self,
        var_id: str,
        value: Union[float, str] = 0.0,
        *,
        fixed: Optional[bool] = None,
    ) -> SketchBuilder:
        attrs = [_fmt_attr("id", var_id), _fmt_attr("value", value)]
        if fixed is not None:
            attrs.append(_fmt_attr("fixed", _fmt_bool(fixed)))
        self.vars.append(f'<scalar {" ".join(attrs)}/>')
        return self

    def wire(self, wire_id: str, *, role: Optional[str] = "outer", closed: bool = True) -> WireBuilder:
        wb = WireBuilder(self, wire_id, role=role, closed=closed)
        self.wires.append(wb)
        self.active_wire = wb
        return wb

    def rect_wire(
        self,
        wire_id: str,
        *,
        width: Union[float, str],
        height: Union[float, str],
        role: str = "outer",
        cx: Union[float, str] = 0.0,
        cy: Union[float, str] = 0.0,
    ) -> SketchBuilder:
        w = f"({width})"
        h = f"({height})"
        x0 = f"({cx}) - {w}*0.5"
        x1 = f"({cx}) + {w}*0.5"
        y0 = f"({cy}) - {h}*0.5"
        y1 = f"({cy}) + {h}*0.5"

        p0, p1, p2, p3 = f"_{wire_id}_p0", f"_{wire_id}_p1", f"_{wire_id}_p2", f"_{wire_id}_p3"
        self.point2d(p0, x0, y0, fixed=True)
        self.point2d(p1, x1, y0, fixed=True)
        self.point2d(p2, x1, y1, fixed=True)
        self.point2d(p3, x0, y1, fixed=True)

        self.wires.append(
            f'<wire {_fmt_attr("id", wire_id)} closed="true" {_fmt_attr("role", role)}>'
            f'<line p0="{p0}"/><line p0="{p1}"/><line p0="{p2}"/><line p0="{p3}"/>'
            f"</wire>"
        )
        return self

    rectWire = rect_wire

    def circle_wire(
        self,
        wire_id: str,
        *,
        radius: Union[float, str],
        role: str = "outer",
        cx: Union[float, str] = 0.0,
        cy: Union[float, str] = 0.0,
    ) -> SketchBuilder:
        r = f"({radius})"
        cx_s = f"({cx})"
        cy_s = f"({cy})"
        u_expr = f"{cx_s} + {r} * cos(2 * PI * t)"
        v_expr = f"{cy_s} + {r} * sin(2 * PI * t)"
        self.wires.append(
            f'<wire {_fmt_attr("id", wire_id)} closed="true" {_fmt_attr("role", role)}>'
            f'<param-curve id="c_{wire_id}" param="t" domain="0 1" {_fmt_attr("u-expr", u_expr)} {_fmt_attr("v-expr", v_expr)}/>'
            f"</wire>"
        )
        return self

    circleWire = circle_wire

    def nurbs_curve(
        self,
        curve_id: str,
        *,
        degree: int = 3,
        ctrl: Any,
        weights: Optional[Sequence[Union[float, str]]] = None,
        knots: Sequence[Union[float, str]],
        wire_id: Optional[str] = None,
        role: str = "outer",
        closed: bool = True,
    ) -> SketchBuilder:
        wb = WireBuilder(self, wire_id or f"w_{curve_id}", role=role, closed=closed)
        wb.curve(curve_id, degree=degree, ctrl=ctrl, weights=weights, knots=knots)
        self.wires.append(wb)
        self.active_wire = wb
        return self

    nurbsCurve = nurbs_curve

    def param_curve(
        self,
        curve_id: str,
        *,
        param: str = "t",
        domain: str = "0 1",
        u_expr: Optional[str] = None,
        v_expr: Optional[str] = None,
        wire_id: Optional[str] = None,
        role: str = "outer",
        closed: bool = True,
        **kwargs: Any,
    ) -> SketchBuilder:
        wb = WireBuilder(self, wire_id or f"w_{curve_id}", role=role, closed=closed)
        wb.param_curve(curve_id, param=param, domain=domain, u_expr=u_expr, v_expr=v_expr, **kwargs)
        self.wires.append(wb)
        self.active_wire = wb
        return self

    paramCurve = param_curve

    def line(
        self,
        p0: Any,
        p1: Optional[Any] = None,
        *,
        id: Optional[str] = None,
        wire_id: Optional[str] = None,
        role: str = "outer",
        closed: bool = True,
    ) -> SketchBuilder:
        wb = self.wire(wire_id or f"w_line_{len(self.wires) + 1}", role=role, closed=closed)
        wb.line(p0, p1, id=id)
        return self

    def residual(self, res_id: str, expr: str) -> SketchBuilder:
        self.constraints.append(f'<residual {_fmt_attr("id", res_id)} {_fmt_attr("expr", expr)}/>')
        return self

    def to_xml(self) -> str:
        lines = [f'    <sketch {_fmt_attr("id", self.id)} {_fmt_attr("chart", self.chart)} {_fmt_attr("max-iter", self.max_iter)}>']
        if self.vars:
            lines.append("      <vars>")
            for v in self.vars:
                lines.append(f"        {v}")
            lines.append("      </vars>")
        for w in self.wires:
            w_xml = w.to_xml() if hasattr(w, "to_xml") else str(w)
            for wl in w_xml.splitlines():
                lines.append(f"      {wl}")
        if self.constraints:
            lines.append("      <constraints>")
            for c in self.constraints:
                lines.append(f"        {c}")
            lines.append("      </constraints>")
        lines.append("    </sketch>")
        return "\n".join(lines)


class RegionBuilder(_Chainable):
    """CDML <region> algebraic domain qualifier builder."""

    def __init__(self, doc: CdmlDocument, region_id: str):
        super().__init__(doc)
        self.doc = doc
        self.id = region_id
        self._groups: List[Tuple[str, List[str]]] = []

    def and_group(self) -> RegionBuilder:
        self._groups.append(("and", []))
        return self

    andGroup = and_group

    def or_group(self) -> RegionBuilder:
        self._groups.append(("or", []))
        return self

    orGroup = or_group

    def ineq(
        self,
        ineq_id: str,
        expr: str,
        *,
        surface: Optional[str] = None,
        sense: str = "-",
    ) -> RegionBuilder:
        if not self._groups:
            self._groups.append(("and", []))
        attrs = [_fmt_attr("id", ineq_id)]
        if surface is not None:
            attrs.append(_fmt_attr("surface", surface))
        attrs.append(_fmt_attr("sense", sense))
        self._groups[-1][1].append(f'<ineq {" ".join(attrs)}>{expr}</ineq>')
        return self

    def to_xml(self) -> str:
        lines = [f'    <region {_fmt_attr("id", self.id)}>']
        for tag, items in self._groups:
            lines.append(f"      <{tag}>")
            for it in items:
                lines.append(f"        {it}")
            lines.append(f"      </{tag}>")
        lines.append("    </region>")
        return "\n".join(lines)


class SweepBuilder(_Chainable):
    """CDML <sweep> operator builder inside <brep>."""

    def __init__(
        self,
        brep: BrepBuilder,
        op_id: str,
        *,
        sketch: Optional[str] = None,
        wire: Optional[str] = None,
        wires: Optional[Union[str, Sequence[str]]] = None,
        path: Optional[str] = None,
        frame: Optional[str] = None,
        up: Optional[Union[str, Sequence[Any]]] = None,
        continuity: Optional[str] = None,
        cap_ends: bool = True,
        stations: Optional[Union[int, str]] = None,
    ):
        super().__init__(brep)
        self.brep = brep
        self.doc = brep.doc
        self.id = op_id
        self.sketch = sketch
        self.wire = wire
        self.wires = ",".join(wires) if isinstance(wires, (list, tuple)) else wires
        self.path = path
        self.frame = frame
        self.up = f"vec3({up[0]}, {up[1]}, {up[2]})" if isinstance(up, (list, tuple)) else up
        self.continuity = continuity
        self.cap_ends = cap_ends
        self.stations = stations
        self.trajectory_steps: List[str] = []
        self.sections: List[str] = []
        self.twist_node: Optional[str] = None

    def translate(
        self,
        *,
        x: Any = None,
        y: Any = None,
        z: Any = None,
        x_expr: Optional[str] = None,
        y_expr: Optional[str] = None,
        z_expr: Optional[str] = None,
        **kwargs: Any,
    ) -> SweepBuilder:
        attrs = []
        xe = x_expr if x_expr is not None else _opt_arg(kwargs, "xExpr")
        ye = y_expr if y_expr is not None else _opt_arg(kwargs, "yExpr")
        ze = z_expr if z_expr is not None else _opt_arg(kwargs, "zExpr")
        if xe is not None:
            attrs.append(_fmt_attr("x-expr", xe))
        elif x is not None:
            attrs.append(_fmt_attr("x", x))
        if ye is not None:
            attrs.append(_fmt_attr("y-expr", ye))
        elif y is not None:
            attrs.append(_fmt_attr("y", y))
        if ze is not None:
            attrs.append(_fmt_attr("z-expr", ze))
        elif z is not None:
            attrs.append(_fmt_attr("z", z))
        self.trajectory_steps.append(f'<translate {" ".join(attrs)}/>')
        return self

    def rotate(
        self,
        *,
        axis: Union[str, Sequence[Any]],
        angle: Any = None,
        angle_expr: Optional[str] = None,
        **kwargs: Any,
    ) -> SweepBuilder:
        axis_str = axis if isinstance(axis, str) else f"vec3({axis[0]}, {axis[1]}, {axis[2]})"
        attrs = [_fmt_attr("axis", axis_str)]
        ae = angle_expr if angle_expr is not None else _opt_arg(kwargs, "angleExpr")
        if ae is not None:
            attrs.append(_fmt_attr("angle-expr", ae))
        elif angle is not None:
            attrs.append(_fmt_attr("angle", angle))
        self.trajectory_steps.append(f'<rotate {" ".join(attrs)}/>')
        return self

    def scale(
        self,
        *,
        x: Any = None,
        y: Any = None,
        z: Any = None,
        s: Any = None,
        x_expr: Optional[str] = None,
        y_expr: Optional[str] = None,
        z_expr: Optional[str] = None,
        s_expr: Optional[str] = None,
        **kwargs: Any,
    ) -> SweepBuilder:
        attrs = []
        se = s_expr if s_expr is not None else _opt_arg(kwargs, "sExpr")
        xe = x_expr if x_expr is not None else _opt_arg(kwargs, "xExpr")
        ye = y_expr if y_expr is not None else _opt_arg(kwargs, "yExpr")
        ze = z_expr if z_expr is not None else _opt_arg(kwargs, "zExpr")
        if se is not None:
            attrs.append(_fmt_attr("s-expr", se))
        elif s is not None:
            attrs.append(_fmt_attr("s", s))
        if xe is not None:
            attrs.append(_fmt_attr("x-expr", xe))
        elif x is not None:
            attrs.append(_fmt_attr("x", x))
        if ye is not None:
            attrs.append(_fmt_attr("y-expr", ye))
        elif y is not None:
            attrs.append(_fmt_attr("y", y))
        if ze is not None:
            attrs.append(_fmt_attr("z-expr", ze))
        elif z is not None:
            attrs.append(_fmt_attr("z", z))
        self.trajectory_steps.append(f'<scale {" ".join(attrs)}/>')
        return self

    def twist(
        self,
        *,
        angle: Any = None,
        angle_expr: Optional[str] = None,
        **kwargs: Any,
    ) -> SweepBuilder:
        ae = angle_expr if angle_expr is not None else _opt_arg(kwargs, "angleExpr")
        attrs = []
        if ae is not None:
            attrs.append(_fmt_attr("angle-expr", ae))
        elif angle is not None:
            attrs.append(_fmt_attr("angle", angle))
        self.twist_node = f'<twist {" ".join(attrs)}/>'
        return self

    def section(self, v: Union[float, str], *, wire: Optional[str] = None, sketch: Optional[str] = None) -> SweepBuilder:
        attrs = [_fmt_attr("v", v)]
        if wire is not None:
            attrs.append(_fmt_attr("wire", wire))
        if sketch is not None:
            attrs.append(_fmt_attr("sketch", sketch))
        self.sections.append(f'<section {" ".join(attrs)}/>')
        return self

    def to_xml(self) -> str:
        attrs = [_fmt_attr("id", self.id)]
        if self.sketch is not None:
            attrs.append(_fmt_attr("sketch", self.sketch))
        if self.wire is not None:
            attrs.append(_fmt_attr("wire", self.wire))
        if self.wires is not None:
            attrs.append(_fmt_attr("wires", self.wires))
        if self.path is not None:
            attrs.append(_fmt_attr("path", self.path))
        if self.frame is not None:
            attrs.append(_fmt_attr("frame", self.frame))
        if self.up is not None:
            attrs.append(_fmt_attr("up", self.up))
        if self.continuity is not None:
            attrs.append(_fmt_attr("continuity", self.continuity))
        attrs.append(_fmt_attr("cap-ends", _fmt_bool(self.cap_ends)))
        if self.stations is not None and not self.trajectory_steps:
            attrs.append(_fmt_attr("stations", self.stations))

        lines = [f'<sweep {" ".join(attrs)}>']
        if self.trajectory_steps:
            traj_attrs = f' {_fmt_attr("stations", self.stations)}' if self.stations is not None else ""
            lines.append(f"  <trajectory{traj_attrs}>")
            for step in self.trajectory_steps:
                lines.append(f"    {step}")
            lines.append("  </trajectory>")
        if self.twist_node is not None:
            lines.append(f"  {self.twist_node}")
        for sec in self.sections:
            lines.append(f"  {sec}")
        lines.append("</sweep>")
        return "\n".join(lines)


class LoftBuilder(_Chainable):
    """CDML <loft> operator builder inside <brep>."""

    def __init__(
        self,
        brep: BrepBuilder,
        op_id: str,
        *,
        continuity: str = "G1",
        cap_ends: bool = True,
        stations: Optional[Union[int, str]] = None,
    ):
        super().__init__(brep)
        self.brep = brep
        self.doc = brep.doc
        self.id = op_id
        self.continuity = continuity
        self.cap_ends = cap_ends
        self.stations = stations
        self.sections: List[str] = []

    def section(
        self,
        v: Union[float, str],
        *,
        wire: Optional[str] = None,
        sketch: Optional[str] = None,
    ) -> LoftBuilder:
        attrs = [_fmt_attr("v", v)]
        if wire is not None:
            attrs.append(_fmt_attr("wire", wire))
        if sketch is not None:
            attrs.append(_fmt_attr("sketch", sketch))
        self.sections.append(f'<section {" ".join(attrs)}/>')
        return self

    def to_xml(self) -> str:
        attrs = [
            _fmt_attr("id", self.id),
            _fmt_attr("continuity", self.continuity),
            _fmt_attr("cap-ends", _fmt_bool(self.cap_ends)),
        ]
        if self.stations is not None:
            attrs.append(_fmt_attr("stations", self.stations))
        lines = [f'<loft {" ".join(attrs)}>']
        for sec in self.sections:
            lines.append(f"  {sec}")
        lines.append("</loft>")
        return "\n".join(lines)


class BrepBuilder(_Chainable):
    """CDML <brep> solid body builder inside <body>."""

    def __init__(
        self,
        doc: CdmlDocument,
        brep_id: str,
        material: Optional[str] = None,
        region: Optional[str] = None,
    ):
        super().__init__(doc)
        self.doc = doc
        self.id = brep_id
        self.material = material
        self.region = region
        self.operations: List[Any] = []

    def sweep(
        self,
        op_id: str,
        *,
        sketch: Optional[str] = None,
        wire: Optional[str] = None,
        wires: Optional[Union[str, Sequence[str]]] = None,
        path: Optional[str] = None,
        frame: Optional[str] = None,
        up: Optional[Union[str, Sequence[Any]]] = None,
        continuity: Optional[str] = None,
        cap_ends: Optional[bool] = None,
        stations: Optional[Union[int, str]] = None,
        **kwargs: Any,
    ) -> SweepBuilder:
        cap = _opt_arg(kwargs, "capEnds", default=True) if cap_ends is None else cap_ends
        sb = SweepBuilder(
            self,
            op_id,
            sketch=sketch,
            wire=wire,
            wires=wires,
            path=path,
            frame=frame,
            up=up,
            continuity=continuity,
            cap_ends=cap,
            stations=stations,
        )
        self.operations.append(sb)
        return sb

    def sweep_extrude(
        self,
        op_id: str,
        *,
        sketch: Optional[str] = None,
        wire: Optional[str] = None,
        wires: Optional[Union[str, Sequence[str]]] = None,
        z_expr: Optional[str] = None,
        x_expr: Optional[str] = None,
        y_expr: Optional[str] = None,
        cap_ends: Optional[bool] = None,
        stations: Optional[Union[int, str]] = None,
        scale: Any = None,
        twist: Any = None,
        frame: Optional[str] = None,
        up: Optional[Union[str, Sequence[Any]]] = None,
        continuity: Optional[str] = None,
        **kwargs: Any,
    ) -> BrepBuilder:
        ze = z_expr if z_expr is not None else _opt_arg(kwargs, "zExpr")
        xe = x_expr if x_expr is not None else _opt_arg(kwargs, "xExpr")
        ye = y_expr if y_expr is not None else _opt_arg(kwargs, "yExpr")
        cap = _opt_arg(kwargs, "capEnds", default=True) if cap_ends is None else cap_ends
        sb = SweepBuilder(
            self,
            op_id,
            sketch=sketch,
            wire=wire,
            wires=wires,
            frame=frame,
            up=up,
            continuity=continuity,
            cap_ends=cap,
            stations=stations,
        )
        sb.translate(
            x=0 if xe is None else None,
            y=0 if ye is None else None,
            x_expr=xe,
            y_expr=ye,
            z_expr=ze,
        )
        if scale is not None:
            if isinstance(scale, str):
                sb.scale(s_expr=scale)
            else:
                sb.scale(s=scale)
        if twist is not None:
            if isinstance(twist, str):
                sb.twist(angle_expr=twist)
            else:
                sb.twist(angle=twist)
        self.operations.append(sb)
        return self

    sweepExtrude = sweep_extrude

    def loft(
        self,
        op_id: str,
        *,
        continuity: str = "G1",
        cap_ends: Optional[bool] = None,
        stations: Optional[Union[int, str]] = None,
        **kwargs: Any,
    ) -> LoftBuilder:
        cap = _opt_arg(kwargs, "capEnds", default=True) if cap_ends is None else cap_ends
        lb = LoftBuilder(self, op_id, continuity=continuity, cap_ends=cap, stations=stations)
        self.operations.append(lb)
        return lb

    def solid_extrude(
        self,
        op_id: Optional[str] = None,
        *,
        sketch: str,
        distance: Union[float, str],
        direction: Union[str, Sequence[Any]] = "vec3(0, 0, 1)",
    ) -> BrepBuilder:
        dir_str = direction if isinstance(direction, str) else f"vec3({direction[0]}, {direction[1]}, {direction[2]})"
        attrs = []
        if op_id is not None:
            attrs.append(_fmt_attr("id", op_id))
        attrs.extend([
            _fmt_attr("sketch", sketch),
            _fmt_attr("distance", distance),
            _fmt_attr("direction", dir_str),
        ])
        self.operations.append(f'<solid_extrude {" ".join(attrs)}/>')
        return self

    solidExtrude = solid_extrude
    extrude = solid_extrude

    def solid_revolve(
        self,
        op_id: Optional[str] = None,
        *,
        sketch: str,
        angle: Union[float, str] = 360.0,
        axis_origin: Union[str, Sequence[Any]] = "vec3(0, 0, 0)",
        axis_direction: Union[str, Sequence[Any]] = "vec3(0, 1, 0)",
        **kwargs: Any,
    ) -> BrepBuilder:
        orig = _opt_arg(kwargs, "axisOrigin", default=axis_origin)
        dir_val = _opt_arg(kwargs, "axisDirection", default=axis_direction)
        orig_str = orig if isinstance(orig, str) else f"vec3({orig[0]}, {orig[1]}, {orig[2]})"
        dir_str = dir_val if isinstance(dir_val, str) else f"vec3({dir_val[0]}, {dir_val[1]}, {dir_val[2]})"
        attrs = []
        if op_id is not None:
            attrs.append(_fmt_attr("id", op_id))
        attrs.extend([
            _fmt_attr("sketch", sketch),
            _fmt_attr("axis_origin", orig_str),
            _fmt_attr("axis_direction", dir_str),
            _fmt_attr("angle", angle),
        ])
        self.operations.append(f'<solid_revolve {" ".join(attrs)}/>')
        return self

    solidRevolve = solid_revolve
    revolve = solid_revolve

    def fillet(
        self,
        op_id: str,
        *,
        edge_predicate: Optional[str] = None,
        radius: Optional[Union[float, str]] = None,
        radius_expr: Optional[str] = None,
        **kwargs: Any,
    ) -> BrepBuilder:
        ep = edge_predicate if edge_predicate is not None else _opt_arg(kwargs, "edgePredicate", default="")
        re_expr = radius_expr if radius_expr is not None else _opt_arg(kwargs, "radiusExpr")
        attrs = [_fmt_attr("id", op_id), _fmt_attr("edge-predicate", ep)]
        if re_expr is not None:
            attrs.append(_fmt_attr("radius-expr", re_expr))
        elif radius is not None:
            if isinstance(radius, str) and not _is_simple_number(radius):
                attrs.append(_fmt_attr("radius-expr", radius))
            else:
                attrs.append(_fmt_attr("radius", radius))
        self.operations.append(f'<fillet {" ".join(attrs)}/>')
        return self

    def to_xml(self) -> str:
        attrs = [_fmt_attr("id", self.id)]
        if self.material:
            attrs.append(_fmt_attr("material", self.material))
        if self.region:
            attrs.append(_fmt_attr("region", self.region))
        lines = [f'    <brep {" ".join(attrs)}>']
        for op in self.operations:
            op_xml = op.to_xml() if hasattr(op, "to_xml") else str(op)
            for line in op_xml.splitlines():
                lines.append(f"      {line}")
        lines.append("    </brep>")
        return "\n".join(lines)


class ImplicitBuilder(_Chainable):
    """CDML <implicit> signed-distance / TPMS lattice field builder inside <body>."""

    def __init__(self, doc: CdmlDocument, implicit_id: str, region: Optional[str] = None):
        super().__init__(doc)
        self.doc = doc
        self.id = implicit_id
        self.region = region
        self._domain: Optional[str] = None
        self.defs: List[str] = []
        self._field: Optional[str] = None

    def domain(
        self,
        xmin: Union[float, str],
        xmax: Union[float, str],
        ymin: Union[float, str],
        ymax: Union[float, str],
        zmin: Union[float, str],
        zmax: Union[float, str],
        *,
        octree_depth: Optional[int] = None,
        qef_reg: Optional[Union[float, str]] = None,
        **kwargs: Any,
    ) -> ImplicitBuilder:
        depth = octree_depth if octree_depth is not None else _opt_arg(kwargs, "octreeDepth")
        qef = qef_reg if qef_reg is not None else _opt_arg(kwargs, "qefReg")
        attrs = [
            _fmt_attr("xmin", xmin),
            _fmt_attr("xmax", xmax),
            _fmt_attr("ymin", ymin),
            _fmt_attr("ymax", ymax),
            _fmt_attr("zmin", zmin),
            _fmt_attr("zmax", zmax),
        ]
        if depth is not None:
            attrs.append(_fmt_attr("octree-depth", depth))
        if qef is not None:
            attrs.append(_fmt_attr("qef-reg", qef))
        self._domain = f'<domain {" ".join(attrs)}/>'
        return self

    def define(self, name: str, expr: str) -> ImplicitBuilder:
        self.defs.append(f'<def {_fmt_attr("name", name)} {_fmt_attr("expr", expr)}/>')
        return self

    def_var = define
    defVar = define

    def field(self, expr: str) -> ImplicitBuilder:
        self._field = f'<field {_fmt_attr("expr", expr)}/>'
        return self

    def to_xml(self) -> str:
        attrs = [_fmt_attr("id", self.id)]
        if self.region:
            attrs.append(_fmt_attr("region", self.region))
        lines = [f'    <implicit {" ".join(attrs)}>']
        if self._domain:
            lines.append(f"      {self._domain}")
        for d in self.defs:
            lines.append(f"      {d}")
        if self._field:
            lines.append(f"      {self._field}")
        lines.append("    </implicit>")
        return "\n".join(lines)


class CsgBuilder(_Chainable):
    """CDML <csg> exact hybrid B-Rep / Implicit boolean builder inside <body>."""

    def __init__(self, doc: CdmlDocument, csg_id: str):
        super().__init__(doc)
        self.doc = doc
        self.id = csg_id
        self.operations: List[str] = []

    def boolean(
        self,
        op_id: Optional[str] = None,
        *,
        op: str,
        left: str,
        right: str,
        preserve_brep_tags: Optional[bool] = None,
        collar_tol: Optional[Union[float, str]] = None,
        **kwargs: Any,
    ) -> CsgBuilder:
        preserve = _opt_arg(kwargs, "preserveBrepTags") if preserve_brep_tags is None else preserve_brep_tags
        collar = _opt_arg(kwargs, "collarTol") if collar_tol is None else collar_tol
        attrs = []
        if op_id is not None:
            attrs.append(_fmt_attr("id", op_id))
        attrs.extend([
            _fmt_attr("op", op),
            _fmt_attr("left", left),
            _fmt_attr("right", right),
        ])
        if preserve is not None:
            attrs.append(_fmt_attr("preserve-brep-tags", _fmt_bool(preserve)))
        if collar is not None:
            attrs.append(_fmt_attr("collar-tol", collar))
        self.operations.append(f'<boolean {" ".join(attrs)}/>')
        return self

    def union(
        self,
        op_id: Optional[str],
        left: str,
        right: str,
        *,
        preserve_brep_tags: Optional[bool] = None,
        collar_tol: Optional[Union[float, str]] = None,
        **kwargs: Any,
    ) -> CsgBuilder:
        return self.boolean(
            op_id,
            op="union",
            left=left,
            right=right,
            preserve_brep_tags=preserve_brep_tags,
            collar_tol=collar_tol,
            **kwargs,
        )

    def subtract(
        self,
        op_id: Optional[str],
        left: str,
        right: str,
        *,
        preserve_brep_tags: Optional[bool] = None,
        collar_tol: Optional[Union[float, str]] = None,
        **kwargs: Any,
    ) -> CsgBuilder:
        return self.boolean(
            op_id,
            op="subtract",
            left=left,
            right=right,
            preserve_brep_tags=preserve_brep_tags,
            collar_tol=collar_tol,
            **kwargs,
        )

    def intersect(
        self,
        op_id: Optional[str],
        left: str,
        right: str,
        *,
        preserve_brep_tags: Optional[bool] = None,
        collar_tol: Optional[Union[float, str]] = None,
        **kwargs: Any,
    ) -> CsgBuilder:
        return self.boolean(
            op_id,
            op="intersect",
            left=left,
            right=right,
            preserve_brep_tags=preserve_brep_tags,
            collar_tol=collar_tol,
            **kwargs,
        )

    def to_xml(self) -> str:
        lines = [f'    <csg {_fmt_attr("id", self.id)}>']
        for op in self.operations:
            lines.append(f"      {op}")
        lines.append("    </csg>")
        return "\n".join(lines)


class RepeatBuilder(_Chainable):
    """CDML <repeat> instancing pattern builder inside <body>."""

    def __init__(self, doc: CdmlDocument, repeat_id: str, count: Union[int, str], ref: str, var: Optional[str] = None):
        super().__init__(doc)
        self.doc = doc
        self.id = repeat_id
        self.count = count
        self.ref = ref
        self.var = var
        self.transforms: List[str] = []

    def transform(
        self,
        *,
        translate: Optional[Union[str, Sequence[Any]]] = None,
        rotate: Optional[str] = None,
        scale: Optional[Union[str, Sequence[Any], float]] = None,
    ) -> RepeatBuilder:
        attrs = []
        if translate is not None:
            t_str = translate if isinstance(translate, str) else " ".join(str(c) for c in translate)
            attrs.append(_fmt_attr("translate", t_str))
        if rotate is not None:
            attrs.append(_fmt_attr("rotate", rotate))
        if scale is not None:
            s_str = " ".join(str(c) for c in scale) if isinstance(scale, (list, tuple)) else str(scale)
            attrs.append(_fmt_attr("scale", s_str))
        self.transforms.append(f'<transform {" ".join(attrs)}/>')
        return self

    def translate(self, x: Any = 0.0, y: Any = 0.0, z: Any = 0.0) -> RepeatBuilder:
        return self.transform(translate=f"{x} {y} {z}")

    def rotate(self, axis: Union[str, Sequence[Any]], angle: Union[float, str]) -> RepeatBuilder:
        ax = axis if isinstance(axis, str) else f"vec3({axis[0]}, {axis[1]}, {axis[2]})"
        self.transforms.append(f'<transform {_fmt_attr("rotate", f"{ax} {angle}")}/>')
        return self

    def scale(self, s: Any = None, *, x: Any = None, y: Any = None, z: Any = None) -> RepeatBuilder:
        if x is not None or y is not None or z is not None:
            return self.transform(scale=f"{x if x is not None else 1} {y if y is not None else 1} {z if z is not None else 1}")
        return self.transform(scale=s if s is not None else 1)

    def to_xml(self) -> str:
        attrs = [_fmt_attr("id", self.id), _fmt_attr("count", self.count), _fmt_attr("ref", self.ref)]
        if self.var is not None:
            attrs.append(_fmt_attr("var", self.var))
        lines = [f'    <repeat {" ".join(attrs)}>']
        for t in self.transforms:
            lines.append(f"      {t}")
        lines.append("    </repeat>")
        return "\n".join(lines)


class ComposeBuilder(_Chainable):
    """CDML <compose> multi-material & spatial role stack builder inside <body>."""

    def __init__(self, doc: CdmlDocument, compose_id: str):
        super().__init__(doc)
        self.doc = doc
        self.id = compose_id
        self.layers: List[str] = []

    def layer(
        self,
        *,
        ref: str,
        role: str = "feature",
        inside: Optional[str] = None,
        outside: Optional[str] = None,
    ) -> ComposeBuilder:
        attrs = [_fmt_attr("ref", ref), _fmt_attr("role", role)]
        if inside is not None:
            attrs.append(_fmt_attr("inside", inside))
        if outside is not None:
            attrs.append(_fmt_attr("outside", outside))
        self.layers.append(f'<layer {" ".join(attrs)}/>')
        return self

    def to_xml(self) -> str:
        lines = [f'    <compose {_fmt_attr("id", self.id)}>']
        for layer in self.layers:
            lines.append(f"      {layer}")
        lines.append("    </compose>")
        return "\n".join(lines)


def _is_simple_number(val: str) -> bool:
    try:
        float(val.strip())
        return True
    except ValueError:
        return False


class CdmlDocument:
    """Declarative CDML v1.0 XML Document Builder."""

    def __init__(
        self,
        units: str = "mm",
        linear_tol: str = "1e-7",
        angular_tol: str = "1e-11",
        **kwargs: Any,
    ):
        self.units = units
        self.linear_tol = _opt_arg(kwargs, "linearTol", default=linear_tol)
        self.angular_tol = _opt_arg(kwargs, "angularTol", default=angular_tol)

        self.imports: List[str] = []
        self.defs: List[Any] = []
        self.charts: List[ChartBuilder] = []
        self.sketches: List[SketchBuilder] = []
        self.surfaces: List[str] = []
        self.curves: List[str] = []
        self.points: List[str] = []
        self.regions: List[RegionBuilder] = []
        self.breps: List[BrepBuilder] = []
        self.implicits: List[ImplicitBuilder] = []
        self.csgs: List[CsgBuilder] = []
        self.repeats: List[RepeatBuilder] = []
        self.composes: List[ComposeBuilder] = []
        self.transforms: List[str] = []
        self.assertions: List[str] = []
        self.probes: List[str] = []
        self.exports: List[str] = []
        self.raw_elements: List[str] = []
        self.body_items: List[Any] = []

        self.active_chart: Optional[ChartBuilder] = None
        self.active_sketch: Optional[SketchBuilder] = None
        self.active_region: Optional[RegionBuilder] = None
        self.active_brep: Optional[BrepBuilder] = None
        self.active_implicit: Optional[ImplicitBuilder] = None
        self.active_csg: Optional[CsgBuilder] = None
        self.active_repeat: Optional[RepeatBuilder] = None
        self.active_compose: Optional[ComposeBuilder] = None

    # --- <imports> ---
    def import_doc(
        self,
        src: str,
        *,
        prefix: Optional[str] = None,
        select: Optional[Union[str, Sequence[str]]] = None,
    ) -> CdmlDocument:
        attrs = [_fmt_attr("src", src)]
        if prefix:
            attrs.append(_fmt_attr("prefix", prefix))
        if select:
            sel_str = ",".join(select) if isinstance(select, (list, tuple)) else select
            attrs.append(_fmt_attr("select", sel_str))
        self.imports.append(f'    <import {" ".join(attrs)}/>')
        return self

    importDoc = import_doc

    # --- <defs> ---
    def var(
        self,
        var_id: str,
        value: Any,
        *,
        min: Optional[Any] = None,
        max: Optional[Any] = None,
        step: Optional[Any] = None,
        unit: Optional[str] = "mm",
        visibility: Optional[str] = None,
        public: Optional[bool] = None,
        private: Optional[bool] = None,
    ) -> CdmlDocument:
        attrs = [_fmt_attr("id", var_id), _fmt_attr("value", value)]
        if min is not None:
            attrs.append(_fmt_attr("min", min))
        if max is not None:
            attrs.append(_fmt_attr("max", max))
        if step is not None:
            attrs.append(_fmt_attr("step", step))
        if unit is not None:
            attrs.append(_fmt_attr("unit", unit))
        if visibility is not None:
            attrs.append(_fmt_attr("visibility", visibility))
        if public is not None:
            attrs.append(_fmt_attr("public", _fmt_bool(public)))
        if private is not None:
            attrs.append(_fmt_attr("private", _fmt_bool(private)))
        self.defs.append(f'    <var {" ".join(attrs)}/>')
        return self

    def expr(self, expr_id: str, expr_str: str) -> CdmlDocument:
        self.defs.append(f'    <expr {_fmt_attr("id", expr_id)} {_fmt_attr("expr", expr_str)}/>')
        return self

    def assert_rule(self, assert_id: str, expr_str: str, error: Optional[str] = None) -> CdmlDocument:
        attrs = [_fmt_attr("id", assert_id), _fmt_attr("expr", expr_str)]
        if error is not None:
            attrs.append(_fmt_attr("error", error))
        node = f'    <assert {" ".join(attrs)}/>'
        self.defs.append(node)
        self.assertions.append(node)
        return self

    assertRule = assert_rule
    assert_def = assert_rule
    assertDef = assert_rule

    def material(self, mat_id: str, props: Optional[Dict[str, Any]] = None) -> MaterialBuilder:
        mb = MaterialBuilder(self, mat_id, props=props)
        self.defs.append(mb)
        return mb

    def field_slot(
        self,
        slot_id: str,
        *,
        slot: int = 0,
        semantic: str = "scalar",
        grid_x: int = 16,
        grid_y: int = 16,
        grid_z: int = 16,
        default: float = 0.0,
        **kwargs: Any,
    ) -> CdmlDocument:
        gx = _opt_arg(kwargs, "gridX", default=grid_x)
        gy = _opt_arg(kwargs, "gridY", default=grid_y)
        gz = _opt_arg(kwargs, "gridZ", default=grid_z)
        self.defs.append(
            f'    <field-slot {_fmt_attr("id", slot_id)} slot="{slot}" {_fmt_attr("semantic", semantic)} '
            f'grid-x="{gx}" grid-y="{gy}" grid-z="{gz}" default="{default}"/>'
        )
        return self

    fieldSlot = field_slot

    # --- <body> charts & sketches ---
    def chart(self, chart_id: str, *, max_iter: Optional[int] = None, **kwargs: Any) -> ChartBuilder:
        mi = max_iter if max_iter is not None else _opt_arg(kwargs, "maxIter")
        cb = ChartBuilder(self, chart_id, max_iter=mi)
        self.charts.append(cb)
        self.body_items.append(cb)
        self.active_chart = cb
        return cb

    def chart_xy(self, chart_id: str = "c_xy") -> ChartBuilder:
        cb = self.chart(chart_id)
        cb.plane(fixed=True)
        return cb

    chartXY = chart_xy

    def sketch(self, sketch_id: str, *, chart: str = "c_xy", max_iter: Optional[int] = None, **kwargs: Any) -> SketchBuilder:
        mi = max_iter if max_iter is not None else _opt_arg(kwargs, "maxIter", default=100)
        sb = SketchBuilder(self, sketch_id, chart=chart, max_iter=mi)
        self.sketches.append(sb)
        self.body_items.append(sb)
        self.active_sketch = sb
        return sb

    # --- <body> equation objects ---
    def surface(
        self,
        surface_id: str,
        *,
        eq: Optional[str] = None,
        param: Optional[str] = None,
        domain: Optional[str] = None,
        x_expr: Optional[str] = None,
        y_expr: Optional[str] = None,
        z_expr: Optional[str] = None,
        **kwargs: Any,
    ) -> CdmlDocument:
        xe = x_expr if x_expr is not None else _opt_arg(kwargs, "xExpr")
        ye = y_expr if y_expr is not None else _opt_arg(kwargs, "yExpr")
        ze = z_expr if z_expr is not None else _opt_arg(kwargs, "zExpr")
        attrs = [_fmt_attr("id", surface_id)]
        if param is not None:
            attrs.append(_fmt_attr("param", param))
        if domain is not None:
            attrs.append(_fmt_attr("domain", domain))
        children: List[str] = []
        if eq is not None:
            children.append(f"      <eq>{eq}</eq>")
        if xe is not None:
            children.append(f"      <x>{xe}</x>")
        if ye is not None:
            children.append(f"      <y>{ye}</y>")
        if ze is not None:
            children.append(f"      <z>{ze}</z>")
        if not children:
            node = f'    <surface {" ".join(attrs)}/>'
        else:
            node = "\n".join([f'    <surface {" ".join(attrs)}>'] + children + ["    </surface>"])
        self.surfaces.append(node)
        self.body_items.append(node)
        return self

    def curve(
        self,
        curve_id: str,
        *,
        param: str = "t",
        domain: Optional[str] = "[0, 1]",
        domain_expr: Optional[str] = None,
        x_expr: Optional[str] = None,
        y_expr: Optional[str] = None,
        z_expr: Optional[str] = None,
        eq: Optional[Union[str, Sequence[str]]] = None,
        **kwargs: Any,
    ) -> CdmlDocument:
        de = domain_expr if domain_expr is not None else _opt_arg(kwargs, "domainExpr")
        xe = x_expr if x_expr is not None else _opt_arg(kwargs, "xExpr")
        ye = y_expr if y_expr is not None else _opt_arg(kwargs, "yExpr")
        ze = z_expr if z_expr is not None else _opt_arg(kwargs, "zExpr")
        attrs = [_fmt_attr("id", curve_id), _fmt_attr("param", param)]
        if de is not None:
            attrs.append(_fmt_attr("domain-expr", de))
        elif domain is not None:
            attrs.append(_fmt_attr("domain", domain))
        if xe is not None:
            attrs.append(_fmt_attr("x-expr", xe))
        if ye is not None:
            attrs.append(_fmt_attr("y-expr", ye))
        if ze is not None:
            attrs.append(_fmt_attr("z-expr", ze))
        if eq is not None:
            eq_list = [eq] if isinstance(eq, str) else list(eq)
            lines = [f'    <curve {" ".join(attrs)}>'] + [f"      <eq>{e}</eq>" for e in eq_list] + ["    </curve>"]
            node = "\n".join(lines)
        else:
            node = f'    <curve {" ".join(attrs)}/>'
        self.curves.append(node)
        self.body_items.append(node)
        return self

    curve_3d = curve
    curve3d = curve

    def point(
        self,
        point_id: str,
        *,
        eq: Optional[Union[str, Sequence[str]]] = None,
        hint: Optional[Union[str, Sequence[Any]]] = None,
        x: Any = None,
        y: Any = None,
        z: Any = None,
    ) -> CdmlDocument:
        attrs = [_fmt_attr("id", point_id)]
        if x is not None:
            attrs.append(_fmt_attr("x", x))
        if y is not None:
            attrs.append(_fmt_attr("y", y))
        if z is not None:
            attrs.append(_fmt_attr("z", z))
        children: List[str] = []
        if eq is not None:
            eq_list = [eq] if isinstance(eq, str) else list(eq)
            for e in eq_list:
                children.append(f"      <eq>{e}</eq>")
        if hint is not None:
            h_str = " ".join(str(c) for c in hint) if isinstance(hint, (list, tuple)) else str(hint)
            children.append(f"      <hint>{h_str}</hint>")
        if not children:
            node = f'    <point {" ".join(attrs)}/>'
        else:
            node = "\n".join([f'    <point {" ".join(attrs)}>'] + children + ["    </point>"])
        self.points.append(node)
        self.body_items.append(node)
        return self

    def region(self, region_id: str) -> RegionBuilder:
        rb = RegionBuilder(self, region_id)
        self.regions.append(rb)
        self.body_items.append(rb)
        self.active_region = rb
        return rb

    # --- <body> solids, implicits, CSG ---
    def brep(self, brep_id: str, *, material: Optional[str] = None, region: Optional[str] = None) -> BrepBuilder:
        bb = BrepBuilder(self, brep_id, material=material, region=region)
        self.breps.append(bb)
        self.body_items.append(bb)
        self.active_brep = bb
        return bb

    def implicit(self, implicit_id: str, *, region: Optional[str] = None) -> ImplicitBuilder:
        ib = ImplicitBuilder(self, implicit_id, region=region)
        self.implicits.append(ib)
        self.body_items.append(ib)
        self.active_implicit = ib
        return ib

    def csg(self, csg_id: str) -> CsgBuilder:
        cb = CsgBuilder(self, csg_id)
        self.csgs.append(cb)
        self.body_items.append(cb)
        self.active_csg = cb
        return cb

    # --- <body> composition, patterns, transforms, verification & probes ---
    def repeat(
        self,
        repeat_id: str,
        *,
        count: Union[int, str],
        ref: str,
        var: Optional[str] = None,
    ) -> RepeatBuilder:
        rb = RepeatBuilder(self, repeat_id, count=count, ref=ref, var=var)
        self.repeats.append(rb)
        self.body_items.append(rb)
        self.active_repeat = rb
        return rb

    def compose(self, compose_id: str) -> ComposeBuilder:
        cb = ComposeBuilder(self, compose_id)
        self.composes.append(cb)
        self.body_items.append(cb)
        self.active_compose = cb
        return cb

    def transform(
        self,
        transform_id: Optional[str] = None,
        *,
        ref: Optional[str] = None,
        translate: Optional[Union[str, Sequence[Any]]] = None,
        rotate: Optional[str] = None,
        scale: Optional[Union[str, Sequence[Any], float]] = None,
    ) -> CdmlDocument:
        attrs = []
        if transform_id is not None:
            attrs.append(_fmt_attr("id", transform_id))
        if ref is not None:
            attrs.append(_fmt_attr("ref", ref))
        if translate is not None:
            t_str = translate if isinstance(translate, str) else " ".join(str(c) for c in translate)
            attrs.append(_fmt_attr("translate", t_str))
        if rotate is not None:
            attrs.append(_fmt_attr("rotate", rotate))
        if scale is not None:
            s_str = " ".join(str(c) for c in scale) if isinstance(scale, (list, tuple)) else str(scale)
            attrs.append(_fmt_attr("scale", s_str))
        node = f'    <transform {" ".join(attrs)}/>'
        self.transforms.append(node)
        self.body_items.append(node)
        return self

    def body_assert(self, assert_id: str, expr_str: str, error: Optional[str] = None) -> CdmlDocument:
        attrs = [_fmt_attr("id", assert_id), _fmt_attr("expr", expr_str)]
        if error is not None:
            attrs.append(_fmt_attr("error", error))
        node = f'    <assert {" ".join(attrs)}/>'
        self.assertions.append(node)
        self.body_items.append(node)
        return self

    bodyAssert = body_assert

    def probe(
        self,
        probe_id: str,
        *,
        type: str = "volume",
        target: Optional[str] = None,
        face_predicate: Optional[str] = None,
        edge_predicate: Optional[str] = None,
        quantity: Optional[str] = None,
        x: Optional[Union[float, str]] = None,
        y: Optional[Union[float, str]] = None,
        z: Optional[Union[float, str]] = None,
        **kwargs: Any,
    ) -> CdmlDocument:
        fp = face_predicate if face_predicate is not None else _opt_arg(kwargs, "facePredicate")
        ep = edge_predicate if edge_predicate is not None else _opt_arg(kwargs, "edgePredicate")
        attrs = [_fmt_attr("id", probe_id), _fmt_attr("type", type)]
        if target is not None:
            attrs.append(_fmt_attr("target", target))
        if fp is not None:
            attrs.append(_fmt_attr("face-predicate", fp))
        if ep is not None:
            attrs.append(_fmt_attr("edge-predicate", ep))
        if quantity is not None:
            attrs.append(_fmt_attr("quantity", quantity))
        if x is not None:
            attrs.append(_fmt_attr("x", x))
        if y is not None:
            attrs.append(_fmt_attr("y", y))
        if z is not None:
            attrs.append(_fmt_attr("z", z))
        node = f'    <probe {" ".join(attrs)}/>'
        self.probes.append(node)
        self.body_items.append(node)
        return self

    def raw(self, xml_fragment: str) -> CdmlDocument:
        self.raw_elements.append(xml_fragment)
        self.body_items.append(xml_fragment)
        return self

    raw_body = raw
    rawBody = raw

    # --- <exports> ---
    def export_tessellate(
        self,
        target: str,
        *,
        chord_tol: Optional[float] = None,
        angle_tol: Optional[float] = None,
        **kwargs: Any,
    ) -> CdmlDocument:
        ct = chord_tol if chord_tol is not None else _opt_arg(kwargs, "chordTol", default=0.02)
        at = angle_tol if angle_tol is not None else _opt_arg(kwargs, "angleTol", default=0.05)
        self.exports.append(f'    <tessellate {_fmt_attr("target", target)} chord-tol="{ct}" angle-tol="{at}"/>')
        return self

    exportTessellate = export_tessellate

    def export_step(self, target: str, *, schema: str = "AP214") -> CdmlDocument:
        self.exports.append(f'    <step {_fmt_attr("target", target)} {_fmt_attr("schema", schema)}/>')
        return self

    exportStep = export_step

    def export_stl(
        self,
        target: str,
        *,
        binary: Optional[bool] = None,
        format: Optional[str] = None,
    ) -> CdmlDocument:
        attrs = [_fmt_attr("target", target)]
        if format is not None:
            attrs.append(_fmt_attr("format", format))
        if binary is not None or format is None:
            is_bin = True if binary is None else bool(binary)
            attrs.append(_fmt_attr("binary", _fmt_bool(is_bin)))
        self.exports.append(f'    <stl {" ".join(attrs)}/>')
        return self

    exportStl = export_stl

    # --- Serialization ---
    def to_cdml(self) -> str:
        lines = [
            '<?xml version="1.0" encoding="UTF-8"?>',
            f'<cdml version="1.0" {_fmt_attr("units", self.units)} '
            f'{_fmt_attr("linear_tol", self.linear_tol)} {_fmt_attr("angular_tol", self.angular_tol)}>',
        ]

        if self.imports:
            lines.append("  <imports>")
            lines.extend(self.imports)
            lines.append("  </imports>")

        if self.defs:
            lines.append("  <defs>")
            for d in self.defs:
                lines.append(d.to_xml() if hasattr(d, "to_xml") else str(d))
            lines.append("  </defs>")

        lines.append("  <body>")
        emitted_raw = set()
        for item in self.body_items:
            if isinstance(item, str):
                if item in self.raw_elements:
                    emitted_raw.add(item)
                for ln in item.splitlines():
                    lines.append(ln if ln.startswith("  ") else f"    {ln}")
            elif hasattr(item, "to_xml"):
                lines.append(item.to_xml())
        for r in self.raw_elements:
            if r not in emitted_raw:
                for ln in str(r).splitlines():
                    lines.append(ln if ln.startswith("  ") else f"    {ln}")
        lines.append("  </body>")

        if self.exports:
            lines.append("  <exports>")
            lines.extend(self.exports)
            lines.append("  </exports>")

        lines.append("</cdml>")
        return "\n".join(lines)

    toCDML = to_cdml

    def evaluate(self, imports_map: Optional[Dict[str, str]] = None) -> CdmlEvaluationResult:
        return eval_cdml(self.to_cdml(), imports_map=imports_map)


def cdml(
    units: str = "mm",
    linear_tol: str = "1e-7",
    angular_tol: str = "1e-11",
    **kwargs: Any,
) -> CdmlDocument:
    """Create a new CDML v1.0 parametric document builder."""
    return CdmlDocument(units=units, linear_tol=linear_tol, angular_tol=angular_tol, **kwargs)


def _get_base_ptr(mem: Any, store: wasmtime.Store) -> int:
    if isinstance(mem, wasmtime.SharedMemory):
        return ctypes.addressof(mem.data_ptr().contents)
    return ctypes.addressof(mem.data_ptr(store).contents)


def _read_mem_bytes(mem: Any, store: wasmtime.Store, offset: int, length: int) -> bytes:
    base_ptr = _get_base_ptr(mem, store)
    buf = (ctypes.c_ubyte * length).from_address(base_ptr + offset)
    return bytes(buf)


def _write_mem_bytes(mem: Any, store: wasmtime.Store, offset: int, data: bytes) -> None:
    base_ptr = _get_base_ptr(mem, store)
    ctypes.memmove(base_ptr + offset, data, len(data))


def _patch_wasmtime_sharedmemory() -> None:
    if hasattr(wasmtime, "SharedMemory") and hasattr(wasmtime, "_ffi"):
        ffi = wasmtime._ffi

        def _fixed_as_extern(self: Any) -> Any:
            union = ffi.wasmtime_extern_union(sharedmemory=self.ptr())
            return ffi.wasmtime_extern_t(ffi.WASMTIME_EXTERN_SHAREDMEMORY, union)

        wasmtime.SharedMemory._as_extern = _fixed_as_extern


_patch_wasmtime_sharedmemory()


def eval_cdml(xml_string: str, imports_map: Optional[Dict[str, str]] = None) -> CdmlEvaluationResult:
    """Evaluate a raw CDML v1.0 XML document in-process using Python wasmtime."""
    wasm_path = _resolve_wasm_path()

    config = wasmtime.Config()
    config.wasm_threads = True
    config.shared_memory = True
    engine = wasmtime.Engine(config)
    store = wasmtime.Store(engine)
    module = wasmtime.Module.from_file(engine, wasm_path)

    linker = wasmtime.Linker(engine)
    mem: Any = None

    for imp in module.imports:
        if imp.module == "env" and imp.name == "memory":
            if getattr(imp.type, "shared", True):
                mem = wasmtime.SharedMemory(engine, imp.type)
            else:
                mem = wasmtime.Memory(store, imp.type)
            linker.define(store, "env", "memory", mem)

    if mem is None:
        mem = wasmtime.SharedMemory(engine, wasmtime.MemoryType(wasmtime.Limits(128, 4096), shared=True))
        linker.define(store, "env", "memory", mem)

    instance = linker.instantiate(store, module)
    exports = instance.exports(store)

    exports["kernel_init"](store)

    scratch_cursor = 0x300000

    def write_str(s: str) -> tuple[int, int]:
        nonlocal scratch_cursor
        raw = s.encode("utf-8")
        ptr = scratch_cursor
        _write_mem_bytes(mem, store, ptr, raw)
        scratch_cursor = (scratch_cursor + len(raw) + 16) & ~15
        return ptr, len(raw)

    if imports_map:
        reg_fn = exports["cdml_register_import"]
        for path_str, content_str in imports_map.items():
            p_ptr, p_len = write_str(path_str)
            c_ptr, c_len = write_str(content_str)
            reg_fn(store, p_ptr, p_len, c_ptr, c_len)

    doc_ptr, doc_len = write_str(xml_string)
    eval_fn = exports["cdml_eval_document"]
    status = int(eval_fn(store, doc_ptr, doc_len))

    diagnostic = ""
    if status != 0:
        diag_ptr = int(exports["get_string_ptr"](store))
        diag_len = int(exports["get_string_len"](store))
        if diag_ptr and diag_len > 0:
            diagnostic = _read_mem_bytes(mem, store, diag_ptr, diag_len).decode("utf-8", errors="replace")

    probes: Dict[str, float] = {}
    probe_fn = exports["cdml_get_probe_value"]
    for m in re.finditer(r'<probe\s+[^>]*id="([^"]+)"', xml_string):
        pid = m.group(1)
        if pid not in probes:
            p_ptr, p_len = write_str(pid)
            out_ptr = scratch_cursor
            scratch_cursor += 16
            p_res = int(probe_fn(store, p_ptr, p_len, out_ptr))
            if p_res == 0:
                val_bytes = _read_mem_bytes(mem, store, out_ptr, 8)
                probes[pid] = struct.unpack("<d", val_bytes)[0]

    step_str = ""
    step_ptr = int(exports["get_step_ptr"](store))
    step_len = int(exports["get_step_len"](store))
    if step_ptr and step_len > 0:
        step_str = _read_mem_bytes(mem, store, step_ptr, step_len).decode("utf-8", errors="replace")

    stl_bytes = b""
    stl_ptr = int(exports["get_stl_ptr"](store))
    stl_len = int(exports["get_stl_len"](store))
    if stl_ptr and stl_len > 0:
        stl_bytes = _read_mem_bytes(mem, store, stl_ptr, stl_len)

    return CdmlEvaluationResult(
        status=status,
        diagnostic=diagnostic,
        probes=probes,
        step_data=step_str,
        stl_data=stl_bytes,
    )


evalCDML = eval_cdml


class CdmlRenderResult:
    def __init__(
        self,
        status: int,
        diagnostic: str,
        format: str,
        view: str,
        data: bytes,
        boundary_edge_count: int = 0,
    ) -> None:
        self.status = status
        self.diagnostic = diagnostic
        self.format = format
        self.view = view
        self.data = data
        self.boundary_edge_count = boundary_edge_count


def _instantiate_kernel(imports_map: Optional[Dict[str, str]] = None) -> tuple[Any, wasmtime.Store, Any, Any]:
    wasm_path = _resolve_wasm_path()
    config = wasmtime.Config()
    config.wasm_threads = True
    config.shared_memory = True
    engine = wasmtime.Engine(config)
    store = wasmtime.Store(engine)
    module = wasmtime.Module.from_file(engine, wasm_path)

    linker = wasmtime.Linker(engine)
    mem: Any = None
    for imp in module.imports:
        if imp.module == "env" and imp.name == "memory":
            if getattr(imp.type, "shared", True):
                mem = wasmtime.SharedMemory(engine, imp.type)
            else:
                mem = wasmtime.Memory(store, imp.type)
            linker.define(store, "env", "memory", mem)
        elif imp.module == "opencad":
            if imp.name == "field_alloc":
                linker.define(store, "opencad", "field_alloc", wasmtime.Func(store, imp.type, lambda *_: 0))
            elif imp.name == "field_eval_scalar":
                linker.define(store, "opencad", "field_eval_scalar", wasmtime.Func(store, imp.type, lambda _s, _x, _y, _z, d: d))
            elif imp.name in ("field_eval_vec3", "cmd_write"):
                linker.define(store, "opencad", imp.name, wasmtime.Func(store, imp.type, lambda *_: None))

    if mem is None:
        mem = wasmtime.SharedMemory(engine, wasmtime.MemoryType(wasmtime.Limits(128, 4096), shared=True))
        linker.define(store, "env", "memory", mem)

    instance = linker.instantiate(store, module)
    exports = instance.exports(store)
    exports["kernel_init"](store)
    return mem, store, exports, imports_map


def render_cdml(
    xml_string: str,
    *,
    format: str = "png",
    view: str = "iso",
    width: int = 1024,
    height: int = 768,
    hidden: bool = False,
    shaded: bool = True,
    centerlines: bool = True,
    highlight_open: bool = False,
    highlight_backfaces: bool = False,
    edge_mask: Optional[int] = None,
    imports_map: Optional[Dict[str, str]] = None,
) -> CdmlRenderResult:
    mem, store, exports, _ = _instantiate_kernel(imports_map)
    scratch_cursor = 0x300000

    def write_str(s: str) -> tuple[int, int]:
        nonlocal scratch_cursor
        raw = s.encode("utf-8")
        ptr = scratch_cursor
        _write_mem_bytes(mem, store, ptr, raw)
        scratch_cursor = (scratch_cursor + len(raw) + 16) & ~15
        return ptr, len(raw)

    if imports_map:
        reg_fn = exports["cdml_register_import"]
        for p_str, c_str in imports_map.items():
            pp, pl = write_str(p_str)
            cp, cl = write_str(c_str)
            reg_fn(store, pp, pl, cp, cl)

    doc_ptr, doc_len = write_str(xml_string)
    status = int(exports["cdml_eval_document"](store, doc_ptr, doc_len))
    diag = ""
    if status != 0:
        dp = int(exports["get_string_ptr"](store))
        dl = int(exports["get_string_len"](store))
        if dp and dl > 0:
            diag = _read_mem_bytes(mem, store, dp, dl).decode("utf-8", errors="replace")
        return CdmlRenderResult(status, diag, format, view, b"", 0)

    view_map = {"front": 0, "top": 1, "right": 2, "iso": 3}
    preset = view_map.get(view.lower(), 3)
    mask = edge_mask if edge_mask is not None else (0x1F if centerlines else 0x0F)
    inc_hidden = 1 if hidden else 0

    out_bytes = b""
    if format in ("svg", "dxf"):
        fn_name = "hlr_project_active_svg" if format == "svg" else "hlr_project_active_dxf"
        r_st = int(exports[fn_name](store, preset, mask, inc_hidden))
        if r_st != 0:
            return CdmlRenderResult(r_st, f"HLR {format} failed", format, view, b"", 0)
        ptr = int(exports["get_hlr_ptr"](store))
        length = int(exports["get_hlr_len"](store))
        if ptr and length > 0:
            out_bytes = _read_mem_bytes(mem, store, ptr, length)
    else:
        fmt_id = {"ppm": 0, "bmp": 1, "png": 2}.get(format.lower(), 2)
        flags = (
            (0x01 if hidden else 0)
            | (0x02 if shaded else 0)
            | (0x04 if centerlines else 0)
            | (0x08 if highlight_open else 0)
            | (0x10 if highlight_backfaces else 0)
        )
        r_st = int(exports["hlr_render_active_image"](store, preset, width, height, fmt_id, mask, flags))
        if r_st != 0:
            return CdmlRenderResult(r_st, f"Render {format} failed", format, view, b"", 0)
        ptr = int(exports["get_render_ptr"](store))
        length = int(exports["get_render_len"](store))
        if ptr and length > 0:
            out_bytes = _read_mem_bytes(mem, store, ptr, length)

    bnd = int(exports["hlr_get_last_boundary_edge_count"](store)) if "hlr_get_last_boundary_edge_count" in exports else 0
    return CdmlRenderResult(0, diag, format, view, out_bytes, bnd)


def export_section_cdml(
    xml_string: str,
    *,
    format: str = "svg",
    plane: str = "XY",
    offset: float = 0.0,
    hatch_spacing: float = 2.0,
    hatch_angle: float = 45.0,
    background: bool = True,
    imports_map: Optional[Dict[str, str]] = None,
) -> bytes:
    mem, store, exports, _ = _instantiate_kernel(imports_map)
    scratch_cursor = 0x300000

    def write_str(s: str) -> tuple[int, int]:
        nonlocal scratch_cursor
        raw = s.encode("utf-8")
        ptr = scratch_cursor
        _write_mem_bytes(mem, store, ptr, raw)
        scratch_cursor = (scratch_cursor + len(raw) + 16) & ~15
        return ptr, len(raw)

    if imports_map:
        reg_fn = exports["cdml_register_import"]
        for p_str, c_str in imports_map.items():
            pp, pl = write_str(p_str)
            cp, cl = write_str(c_str)
            reg_fn(store, pp, pl, cp, cl)

    doc_ptr, doc_len = write_str(xml_string)
    status = int(exports["cdml_eval_document"](store, doc_ptr, doc_len))
    if status != 0:
        raise RuntimeError(f"CDML evaluation failed (status=0x{status:x})")

    n_map = {"XY": (0.0, 0.0, 1.0), "XZ": (0.0, 1.0, 0.0), "YZ": (1.0, 0.0, 0.0)}
    nx, ny, nz = n_map.get(plane.upper(), (0.0, 0.0, 1.0))
    ox, oy, oz = nx * offset, ny * offset, nz * offset
    if format.lower() == "dxf":
        r_st = int(exports["section_slice_active_dxf"](store, ox, oy, oz, nx, ny, nz, hatch_spacing, hatch_angle, 1 if background else 0))
    else:
        r_st = int(exports["section_slice_active_svg"](store, ox, oy, oz, nx, ny, nz, hatch_spacing, hatch_angle, 1 if background else 0, 200.0, 200.0))
    if r_st != 0:
        raise RuntimeError(f"Section export failed (status=0x{r_st:x})")
    ptr = int(exports["get_hlr_ptr"](store))
    length = int(exports["get_hlr_len"](store))
    return _read_mem_bytes(mem, store, ptr, length) if (ptr and length > 0) else b""


def _compute_mesh_check_py(positions: Sequence[float], indices: Sequence[int]) -> Dict[str, Any]:
    n_verts = len(positions) // 3
    n_tris = len(indices) // 3
    if n_verts == 0 or n_tris == 0:
        return {
            "pass": False,
            "V": 0, "E": 0, "F": 0, "chi": 0,
            "openE": 0, "nmE": 0, "om": 0, "degen": 0,
            "needles": 0, "maxAR": 0.0, "signedVolume": 0.0,
            "bbox": [0.0, 0.0, 0.0, 0.0, 0.0, 0.0],
        }

    weld_map: Dict[Tuple[int, int, int], int] = {}
    remap: List[int] = [0] * n_verts
    wpos: List[Tuple[float, float, float]] = []
    min_x = min_y = min_z = float("inf")
    max_x = max_y = max_z = float("-inf")
    for i in range(n_verts):
        x, y, z = positions[i * 3], positions[i * 3 + 1], positions[i * 3 + 2]
        if x < min_x: min_x = x
        if y < min_y: min_y = y
        if z < min_z: min_z = z
        if x > max_x: max_x = x
        if y > max_y: max_y = y
        if z > max_z: max_z = z
        k = (round(x * 1e4), round(y * 1e4), round(z * 1e4))
        wid = weld_map.get(k)
        if wid is None:
            wid = len(wpos)
            weld_map[k] = wid
            wpos.append((x, y, z))
        remap[i] = wid

    edge_cnt: Dict[Tuple[int, int], int] = {}
    edge_dir: Dict[Tuple[int, int], int] = {}
    degen = 0
    needles = 0
    max_ar = 0.0
    vol6 = 0.0
    valid_f = 0

    for t in range(n_tris):
        a = remap[indices[t * 3]]
        b = remap[indices[t * 3 + 1]]
        c = remap[indices[t * 3 + 2]]
        if a == b or b == c or c == a:
            degen += 1
            continue
        ax, ay, az = wpos[a]
        bx, by, bz = wpos[b]
        cx, cy, cz = wpos[c]
        e0x, e0y, e0z = bx - ax, by - ay, bz - az
        e1x, e1y, e1z = cx - ax, cy - ay, cz - az
        e2x, e2y, e2z = cx - bx, cy - by, cz - bz
        crx = e0y * e1z - e0z * e1y
        cry = e0z * e1x - e0x * e1z
        crz = e0x * e1y - e0y * e1x
        area2 = math.sqrt(crx * crx + cry * cry + crz * crz)
        if not (area2 > 1e-12):
            degen += 1
            continue
        valid_f += 1
        vol6 += ax * (by * cz - bz * cy) - ay * (bx * cz - bz * cx) + az * (bx * cy - by * cx)
        lmax = max(
            math.sqrt(e0x * e0x + e0y * e0y + e0z * e0z),
            math.sqrt(e1x * e1x + e1y * e1y + e1z * e1z),
            math.sqrt(e2x * e2x + e2y * e2y + e2z * e2z),
        )
        h_min = area2 / lmax
        ar = (lmax / h_min) if h_min > 1e-12 else 1e6
        if ar > max_ar:
            max_ar = ar
        if ar > 20.0:
            needles += 1
        for u, v in ((a, b), (b, c), (c, a)):
            ek = (u, v) if u < v else (v, u)
            edge_cnt[ek] = edge_cnt.get(ek, 0) + 1
            edge_dir[ek] = edge_dir.get(ek, 0) + (1 if u < v else -1)

    open_e = sum(1 for cnt in edge_cnt.values() if cnt == 1)
    nm_e = sum(1 for cnt in edge_cnt.values() if cnt > 2)
    om = sum(1 for ek, cnt in edge_cnt.items() if cnt == 2 and edge_dir.get(ek, 0) != 0)
    v_cnt = len(wpos)
    e_cnt = len(edge_cnt)
    return {
        "pass": valid_f >= 4 and open_e == 0 and nm_e == 0 and om == 0 and degen == 0,
        "V": v_cnt,
        "E": e_cnt,
        "F": valid_f,
        "chi": v_cnt - e_cnt + valid_f,
        "openE": open_e,
        "nmE": nm_e,
        "om": om,
        "degen": degen,
        "needles": needles,
        "maxAR": max_ar,
        "signedVolume": vol6 / 6.0,
        "bbox": [min_x, min_y, min_z, max_x, max_y, max_z],
    }


class OpenCad:
    """Stateful zero-re-eval OpenCAD Python session backed by a cached wasmtime instance.

    Canonical 4-stage lifecycle (View strictly separated from Data):
        OpenCad.initialize(config?) -> cad.cdml(source, ...) -> exports(...) -> cad.clear()
    """

    @classmethod
    def initialize(
        cls,
        config: Optional[Dict[str, Any]] = None,
        *,
        wasm_path: Optional[str] = None,
        dwg_converter: Optional[Any] = None,
    ) -> "OpenCad":
        """Canonical Stage 1: Boot WASM once with optional runtime configuration."""
        return cls(config=config, wasm_path=wasm_path, dwg_converter=dwg_converter)

    def __init__(
        self,
        config: Optional[Dict[str, Any]] = None,
        *,
        wasm_path: Optional[str] = None,
        dwg_converter: Optional[Any] = None,
    ) -> None:
        self._wasm_path = wasm_path or _resolve_wasm_path()
        self._dwg_converter = dwg_converter
        self._eval_count = 0
        self._clear_count = 0
        self._active_model: Optional[OpenCadModel] = None
        self._scratch_cursor = 0x300000
        self._closed = False

        wcfg = wasmtime.Config()
        wcfg.wasm_threads = True
        wcfg.shared_memory = True
        self._engine = wasmtime.Engine(wcfg)
        self._store = wasmtime.Store(self._engine)
        self._module = wasmtime.Module.from_file(self._engine, self._wasm_path)
        linker = wasmtime.Linker(self._engine)

        self._mem: Any = None
        for imp in self._module.imports:
            if imp.module == "env" and imp.name == "memory":
                if getattr(imp.type, "shared", True):
                    self._mem = wasmtime.SharedMemory(self._engine, imp.type)
                else:
                    self._mem = wasmtime.Memory(self._store, imp.type)
                linker.define(self._store, "env", "memory", self._mem)
            elif imp.module == "opencad":
                if imp.name == "field_alloc":
                    linker.define(self._store, "opencad", "field_alloc", wasmtime.Func(self._store, imp.type, lambda *_: 0))
                elif imp.name == "field_eval_scalar":
                    linker.define(self._store, "opencad", "field_eval_scalar", wasmtime.Func(self._store, imp.type, lambda _s, _x, _y, _z, d: d))
                elif imp.name in ("field_eval_vec3", "cmd_write"):
                    linker.define(self._store, "opencad", imp.name, wasmtime.Func(self._store, imp.type, lambda *_: None))

        if self._mem is None:
            self._mem = wasmtime.SharedMemory(self._engine, wasmtime.MemoryType(wasmtime.Limits(128, 8192), shared=True))
            linker.define(self._store, "env", "memory", self._mem)

        self._instance = linker.instantiate(self._store, self._module)
        self._exports = self._instance.exports(self._store)
        self._exports["kernel_init"](self._store)

        if config and "cad_kernel_init_json" in self._exports:
            raw = json.dumps(config).encode("utf-8")
            ptr, ln = self._write_bytes(raw)
            rc = int(self._exports["cad_kernel_init_json"](self._store, ptr, ln))
            if rc != 0:
                raise RuntimeError(f"cad_kernel_init_json failed (status={rc})")

    @property
    def eval_count(self) -> int:
        return self._eval_count

    @property
    def clear_count(self) -> int:
        return self._clear_count

    @property
    def active_model(self) -> Optional["OpenCadModel"]:
        return self._active_model

    @property
    def exports(self) -> "OpenCadExports":
        if self._active_model is None:
            raise RuntimeError("OpenCad.exports: no active model — call cdml(source, ...) first")
        return self._active_model.exports

    def __enter__(self) -> OpenCad:
        return self

    def __exit__(self, exc_type: Any, exc: Any, tb: Any) -> None:
        self.dispose()

    def _write_bytes(self, data: bytes) -> Tuple[int, int]:
        if not data:
            return 0x300000, 0
        self._scratch_cursor = (self._scratch_cursor + 15) & ~15
        if self._scratch_cursor + len(data) + 32 > 0x3E8000:
            self._scratch_cursor = 0x300000
        ptr = self._scratch_cursor
        _write_mem_bytes(self._mem, self._store, ptr, data)
        self._scratch_cursor += len(data) + 16
        return ptr, len(data)

    def _read_diagnostic(self) -> Dict[str, Any]:
        raw = ""
        dp = int(self._exports["get_string_ptr"](self._store))
        dl = int(self._exports["get_string_len"](self._store))
        if dp and dl > 0:
            raw = _read_mem_bytes(self._mem, self._store, dp, dl).decode("utf-8", errors="replace")
        if raw.startswith("{"):
            try:
                parsed = json.loads(raw)
                parsed["raw"] = raw
                return parsed
            except Exception:
                pass
        return {"message": raw, "raw": raw}

    def effective_config(self) -> Dict[str, Any]:
        out_ptr_addr = 0x3E9000
        out_len_addr = 0x3E9004
        rc = int(self._exports["cad_kernel_get_effective_config"](self._store, out_ptr_addr, out_len_addr))
        if rc != 0:
            raise RuntimeError(f"cad_kernel_get_effective_config failed ({rc})")
        hdr = _read_mem_bytes(self._mem, self._store, out_ptr_addr, 8)
        ptr, ln = struct.unpack("<II", hdr)
        raw = _read_mem_bytes(self._mem, self._store, ptr, ln).decode("utf-8", errors="replace")
        return json.loads(raw)

    def autofix(self, source: str) -> str:
        ptr, ln = self._write_bytes(source.encode("utf-8"))
        out_len = int(self._exports["cdml_autofix"](self._store, ptr, ln))
        if out_len <= 0:
            return source
        out_ptr = int(self._exports["get_autofix_ptr"](self._store))
        if not out_ptr:
            return source
        return _read_mem_bytes(self._mem, self._store, out_ptr, out_len).decode("utf-8", errors="replace")

    def clear(self) -> None:
        """Canonical Stage 4: Free active solid/tessellation/export state while keeping session & config alive."""
        if self._closed:
            return
        self._clear_count += 1
        if self._active_model is not None:
            self._active_model._mark_cleared()
            self._active_model = None
        self._scratch_cursor = 0x300000
        if "cad_kernel_clear" in self._exports:
            self._exports["cad_kernel_clear"](self._store)
        else:
            _write_mem_bytes(self._mem, self._store, 0x0F0000, bytes(0x80))

    def cdml(
        self,
        source: Union[str, CdmlDocument],
        *,
        vars: Optional[Dict[str, float]] = None,
        imports: Optional[Dict[str, Union[str, bytes]]] = None,
        chord_tol: Optional[float] = None,
        angle_tol: Optional[float] = None,
        autofix: bool = False,
    ) -> "OpenCadModel":
        """Canonical Stage 2: Compile/evaluate CDML XML or CDML-C (clearing any prior active model first)."""
        if self._closed:
            raise RuntimeError("OpenCad session has been disposed")
        if self._active_model is not None:
            self.clear()
        src_str = source.to_cdml() if isinstance(source, CdmlDocument) else str(source)
        if autofix:
            src_str = self.autofix(src_str)

        if imports:
            reg_fn = self._exports["cdml_register_import"]
            for rel, content in imports.items():
                pp, pl = self._write_bytes(rel.encode("utf-8"))
                raw_c = content.encode("utf-8") if isinstance(content, str) else content
                cp, cl = self._write_bytes(raw_c)
                reg_fn(self._store, pp, pl, cp, cl)

        dp, dl = self._write_bytes(src_str.encode("utf-8"))
        self._eval_count += 1
        status = int(self._exports["cdml_eval_document"](self._store, dp, dl))

        if status == 0 and vars:
            for k_id, v_val in vars.items():
                kp, kl = self._write_bytes(k_id.encode("utf-8"))
                status = int(self._exports["cdml_set_var"](self._store, kp, kl, float(v_val)))
                if status != 0:
                    break

        active_solid = (int(self._exports["cdml_get_active_solid"](self._store)) & 0xFFFFFFFFFFFFFFFF) if status == 0 else 0
        if status == 0 and active_solid != 0:
            pos_len = int(self._exports["get_positions_len"](self._store))
            pack_tris = int(self._exports["get_instance_pack_total_tris"](self._store)) if "get_instance_pack_total_tris" in self._exports else 0
            hdr = _read_mem_bytes(self._mem, self._store, 0x0F0000, 32)
            tess_lo = struct.unpack_from("<I", hdr, 0)[0]
            tess_hi = struct.unpack_from("<I", hdr, 28)[0]
            tess_solid = (tess_hi << 32) | tess_lo
            needs_tess = (pos_len == 0 and pack_tris == 0) or (pack_tris == 0 and tess_solid != active_solid)
            if needs_tess or chord_tol is not None or angle_tol is not None:
                eff = self.effective_config()
                ct = float(chord_tol if chord_tol is not None else eff["default_chord_tol_mm"])
                at = float(angle_tol if angle_tol is not None else eff["default_angle_tol_rad"])
                self._exports["solid_tessellate"](self._store, active_solid, ct, at)

        model = OpenCadModel(self, status, self._read_diagnostic(), active_solid, self._dwg_converter)
        self._active_model = model if status == 0 else None
        return model

    def build(
        self,
        source: Union[str, CdmlDocument],
        *,
        vars: Optional[Dict[str, float]] = None,
        imports: Optional[Dict[str, Union[str, bytes]]] = None,
        chord_tol: Optional[float] = None,
        angle_tol: Optional[float] = None,
        autofix: bool = False,
    ) -> "OpenCadModel":
        """Backward-compatible alias for `cdml()`."""
        return self.cdml(
            source,
            vars=vars,
            imports=imports,
            chord_tol=chord_tol,
            angle_tol=angle_tol,
            autofix=autofix,
        )

    def dispose(self) -> None:
        if not self._closed:
            if self._active_model is not None:
                self._active_model._mark_cleared()
                self._active_model = None
            self._closed = True
            if "cad_kernel_deinit" in self._exports:
                try:
                    self._exports["cad_kernel_deinit"](self._store)
                except Exception:
                    pass


class OpenCadExports:
    """Zero-re-eval export view bound to an evaluated `OpenCadModel`."""

    def __init__(self, model: "OpenCadModel") -> None:
        self._model = model

    def to_tessellation(self) -> Dict[str, Any]:
        return self._model.to_tessellation()

    def to_three_data(self) -> Dict[str, Any]:
        return self._model.to_tessellation()

    def to_stl(self, *, binary: bool = True) -> Union[bytes, str]:
        return self._model.to_stl(binary=binary)

    def to_step(self) -> str:
        return self._model.to_step()

    def to_image(self, **kwargs: Any) -> bytes:
        return self._model.to_image(**kwargs)

    def to_vector(self, **kwargs: Any) -> Union[str, bytes]:
        return self._model.to_vector(**kwargs)

    def to_section(self, **kwargs: Any) -> Union[str, bytes]:
        return self._model.to_section(**kwargs)

    def check(self) -> Dict[str, Any]:
        return self._model.check()

    def materials(self) -> Dict[str, Any]:
        return self._model.materials()

    def bom(self) -> Optional[Dict[str, Any]]:
        return self._model.bom()

    def assembly(self) -> Optional[Dict[str, Any]]:
        return self._model.assembly()

    def set_explode(self, factor: float) -> Optional[Dict[str, Any]]:
        return self._model.set_explode(factor)

    def to_part_stl(self, instance_idx: int, *, binary: bool = True) -> Union[bytes, str]:
        return self._model.to_part_stl(instance_idx, binary=binary)

    def probe(self, probe_id: str) -> float:
        return self._model.probe(probe_id)


class OpenCadModel:
    """Built CAD model handle reusing cached WASM geometry with zero re-evaluation."""

    _VIEW_PRESETS = {"front": 0, "top": 1, "right": 2, "iso": 3}
    _VIEW_VECS = {
        "front": ((0.0, -1.0, 0.0), (0.0, 0.0, 1.0)),
        "top": ((0.0, 0.0, 1.0), (0.0, 1.0, 0.0)),
        "right": ((1.0, 0.0, 0.0), (0.0, 0.0, 1.0)),
        "iso": ((1.0, -1.0, 0.8), (0.0, 0.0, 1.0)),
    }

    def __init__(
        self,
        session: OpenCad,
        status: int,
        diagnostic: Dict[str, Any],
        active_solid: int,
        dwg_converter: Optional[Any] = None,
    ) -> None:
        self.session = session
        self.status = status
        self.diagnostic = diagnostic
        self.active_solid = active_solid
        self._dwg_converter = dwg_converter
        self._cleared = False
        self.exports = OpenCadExports(self)

    def _mark_cleared(self) -> None:
        self._cleared = True
        self.active_solid = 0

    def clear(self) -> None:
        if self.session._active_model is self:
            self.session.clear()
        else:
            self._mark_cleared()

    def _assert_ok(self, op: str) -> None:
        if self._cleared:
            raise RuntimeError(f"OpenCadModel.{op}: model has been cleared")
        if self.status != 0:
            raise RuntimeError(f"OpenCadModel.{op}: build failed (0x{self.status:x}): {self.diagnostic.get('raw', '')}")

    def set_var(self, var_id: str, value: float) -> int:
        kp, kl = self.session._write_bytes(var_id.encode("utf-8"))
        st = int(self.session._exports["cdml_set_var"](self.session._store, kp, kl, float(value)))
        self.status = st
        self.diagnostic = self.session._read_diagnostic()
        if st == 0:
            self.active_solid = int(self.session._exports["cdml_get_active_solid"](self.session._store)) & 0xFFFFFFFFFFFFFFFF
            pos_len = int(self.session._exports["get_positions_len"](self.session._store))
            pack_tris = int(self.session._exports["get_instance_pack_total_tris"](self.session._store)) if "get_instance_pack_total_tris" in self.session._exports else 0
            hdr = _read_mem_bytes(self.session._mem, self.session._store, 0x0F0000, 32)
            tess_lo = struct.unpack_from("<I", hdr, 0)[0]
            tess_hi = struct.unpack_from("<I", hdr, 28)[0]
            tess_solid = (tess_hi << 32) | tess_lo
            if self.active_solid != 0 and pack_tris == 0 and (pos_len == 0 or tess_solid != self.active_solid):
                eff = self.session.effective_config()
                self.session._exports["solid_tessellate"](
                    self.session._store, self.active_solid, float(eff["default_chord_tol_mm"]), float(eff["default_angle_tol_rad"])
                )
        return st

    def probe(self, probe_id: str) -> float:
        self._assert_ok("probe")
        kp, kl = self.session._write_bytes(probe_id.encode("utf-8"))
        out_addr = 0x3EA000
        rc = int(self.session._exports["cdml_get_probe_value"](self.session._store, kp, kl, out_addr))
        if rc != 0:
            raise KeyError(f"Probe '{probe_id}' not found (0x{rc:x})")
        raw = _read_mem_bytes(self.session._mem, self.session._store, out_addr, 8)
        return struct.unpack("<d", raw)[0]

    def materials(self) -> Dict[str, Any]:
        self._assert_ok("materials")
        exp = self.session._exports
        if "cdml_get_materials_json_ptr" not in exp:
            return {"active_material": None, "volume_mm3": 0.0, "mass_g": None, "materials": []}
        ptr = int(exp["cdml_get_materials_json_ptr"](self.session._store))
        ln = int(exp["cdml_get_materials_json_len"](self.session._store))
        if not ptr or ln == 0:
            return {"active_material": None, "volume_mm3": 0.0, "mass_g": None, "materials": []}
        return json.loads(_read_mem_bytes(self.session._mem, self.session._store, ptr, ln).decode("utf-8"))

    def bom(self) -> Optional[Dict[str, Any]]:
        self._assert_ok("bom")
        exp = self.session._exports
        if "cdml_get_bom_json_ptr" not in exp:
            return None
        ptr = int(exp["cdml_get_bom_json_ptr"](self.session._store))
        ln = int(exp["cdml_get_bom_json_len"](self.session._store))
        if not ptr or ln == 0:
            return None
        return json.loads(_read_mem_bytes(self.session._mem, self.session._store, ptr, ln).decode("utf-8"))

    def assembly(self) -> Optional[Dict[str, Any]]:
        self._assert_ok("assembly")
        exp = self.session._exports
        if "cdml_get_assembly_json_ptr" not in exp:
            return None
        ptr = int(exp["cdml_get_assembly_json_ptr"](self.session._store))
        ln = int(exp["cdml_get_assembly_json_len"](self.session._store))
        if not ptr or ln == 0:
            return None
        return json.loads(_read_mem_bytes(self.session._mem, self.session._store, ptr, ln).decode("utf-8"))

    def set_explode(self, factor: float) -> Optional[Dict[str, Any]]:
        self._assert_ok("set_explode")
        exp = self.session._exports
        if "cdml_assembly_set_explode" not in exp:
            return None
        rc = int(exp["cdml_assembly_set_explode"](self.session._store, float(factor)))
        if rc != 0:
            raise RuntimeError(f"cdml_assembly_set_explode failed (0x{rc:x})")
        return self.assembly()

    def to_part_stl(self, instance_idx: int, *, binary: bool = True) -> Union[bytes, str]:
        self._assert_ok("to_part_stl")
        exp = self.session._exports
        st = self.session._store
        if "cdml_export_part_stl" not in exp:
            return b"" if binary else ""
        ln = int(exp["cdml_export_part_stl"](st, int(instance_idx), 1 if binary else 0))
        ptr = int(exp["get_stl_ptr"](st))
        raw = _read_mem_bytes(self.session._mem, st, ptr, ln) if (ptr and ln > 0) else b""
        return raw if binary else raw.decode("utf-8", errors="replace")

    def to_tessellation(self) -> Dict[str, Any]:
        self._assert_ok("to_tessellation")
        exp = self.session._exports
        st = self.session._store
        pos_ptr = int(exp["get_positions_ptr"](st))
        pos_len = int(exp["get_positions_len"](st))
        nrm_ptr = int(exp["get_normals_ptr"](st))
        nrm_len = int(exp["get_normals_len"](st))
        idx_ptr = int(exp["get_indices_ptr"](st))
        idx_len = int(exp["get_indices_len"](st))

        positions = list(struct.unpack(f"<{pos_len}f", _read_mem_bytes(self.session._mem, st, pos_ptr, pos_len * 4))) if (pos_ptr and pos_len) else []
        normals = list(struct.unpack(f"<{nrm_len}f", _read_mem_bytes(self.session._mem, st, nrm_ptr, nrm_len * 4))) if (nrm_ptr and nrm_len) else []
        indices = list(struct.unpack(f"<{idx_len}I", _read_mem_bytes(self.session._mem, st, idx_ptr, idx_len * 4))) if (idx_ptr and idx_len) else []
        return {
            "positions": positions,
            "normals": normals,
            "indices": indices,
            "vertex_count": pos_len // 3,
            "triangle_count": idx_len // 3,
        }

    def check(self) -> Dict[str, Any]:
        self._assert_ok("check")
        tess = self.to_tessellation()
        return _compute_mesh_check_py(tess["positions"], tess["indices"])

    def to_stl(self, *, binary: bool = True) -> Union[bytes, str]:
        self._assert_ok("to_stl")
        exp = self.session._exports
        st = self.session._store
        ln = int(exp["solid_export_stl"](st, self.active_solid, 1 if binary else 0))
        ptr = int(exp["get_stl_ptr"](st))
        raw = _read_mem_bytes(self.session._mem, st, ptr, ln) if (ptr and ln > 0) else b""
        return raw if binary else raw.decode("utf-8", errors="replace")

    def to_step(self) -> str:
        self._assert_ok("to_step")
        exp = self.session._exports
        st = self.session._store
        ln = int(exp["solid_export_step"](st, self.active_solid))
        ptr = int(exp["get_step_ptr"](st))
        return _read_mem_bytes(self.session._mem, st, ptr, ln).decode("utf-8", errors="replace") if (ptr and ln > 0) else ""

    def to_image(
        self,
        *,
        format: str = "png",
        view: str = "iso",
        dir: Optional[Sequence[float]] = None,
        up: Optional[Sequence[float]] = None,
        width: int = 1024,
        height: int = 768,
        shaded: bool = True,
        hidden: bool = False,
        centerlines: bool = True,
        edge_mask: Optional[int] = None,
        highlight_open: bool = False,
        highlight_backfaces: bool = False,
    ) -> bytes:
        self._assert_ok("to_image")
        exp = self.session._exports
        st = self.session._store
        fmt_id = {"ppm": 0, "bmp": 1, "png": 2}.get(format.lower(), 2)
        mask = edge_mask if edge_mask is not None else (0x1F if centerlines else 0x0F)
        flags = (
            (0x01 if hidden else 0)
            | (0x02 if shaded else 0)
            | (0x04 if centerlines else 0)
            | (0x08 if highlight_open else 0)
            | (0x10 if highlight_backfaces else 0)
        )
        if dir is not None:
            uv = up or (0.0, 0.0, 1.0)
            rc = int(exp["hlr_render_active_custom_image"](
                st, float(dir[0]), float(dir[1]), float(dir[2]),
                float(uv[0]), float(uv[1]), float(uv[2]),
                int(width), int(height), fmt_id, mask, flags
            ))
        else:
            preset = self._VIEW_PRESETS.get(view.lower(), 3)
            rc = int(exp["hlr_render_active_image"](st, preset, int(width), int(height), fmt_id, mask, flags))
        if rc != 0:
            raise RuntimeError(f"to_image failed (code={rc})")
        ptr = int(exp["get_render_ptr"](st))
        ln = int(exp["get_render_len"](st))
        return _read_mem_bytes(self.session._mem, st, ptr, ln) if (ptr and ln > 0) else b""

    def to_vector(
        self,
        *,
        format: str = "svg",
        view: str = "iso",
        dir: Optional[Sequence[float]] = None,
        up: Optional[Sequence[float]] = None,
        hidden: bool = False,
        centerlines: bool = True,
        edge_mask: Optional[int] = None,
    ) -> Union[str, bytes]:
        self._assert_ok("to_vector")
        exp = self.session._exports
        st = self.session._store
        fmt = format.lower()
        as_dxf = fmt in ("dxf", "dwg")
        mask = edge_mask if edge_mask is not None else (0x1F if centerlines else 0x0F)
        inc_h = 1 if hidden else 0
        if dir is not None:
            uv = up or (0.0, 0.0, 1.0)
            fn = "hlr_project_active_custom_dxf" if as_dxf else "hlr_project_active_custom_svg"
            rc = int(exp[fn](st, float(dir[0]), float(dir[1]), float(dir[2]), float(uv[0]), float(uv[1]), float(uv[2]), mask, inc_h))
        else:
            preset = self._VIEW_PRESETS.get(view.lower(), 3)
            fn = "hlr_project_active_dxf" if as_dxf else "hlr_project_active_svg"
            rc = int(exp[fn](st, preset, mask, inc_h))
        if rc != 0:
            raise RuntimeError(f"to_vector({format}) failed (code={rc})")
        ptr = int(exp["get_hlr_ptr"](st))
        ln = int(exp["get_hlr_len"](st))
        raw = _read_mem_bytes(self.session._mem, st, ptr, ln) if (ptr and ln > 0) else b""
        if fmt == "dwg":
            if self._dwg_converter is None:
                raise RuntimeError("to_vector(format='dwg') requires dwg_converter hook on OpenCad(dwg_converter=...)")
            return self._dwg_converter(raw)
        return raw.decode("utf-8", errors="replace")

    def to_section(
        self,
        *,
        format: str = "svg",
        mode: str = "2d",
        plane: str = "XY",
        offset: float = 0.0,
        origin: Optional[Sequence[float]] = None,
        normal: Optional[Sequence[float]] = None,
        hatch_spacing: float = 2.0,
        hatch_angle: float = 45.0,
        background: bool = True,
        width: int = 1024,
        height: int = 768,
        view: str = "iso",
        dir: Optional[Sequence[float]] = None,
        up: Optional[Sequence[float]] = None,
        shaded: bool = True,
        edge_mask: int = 0x0F,
    ) -> Union[str, bytes]:
        self._assert_ok("to_section")
        exp = self.session._exports
        st = self.session._store
        n_map = {"XY": (0.0, 0.0, 1.0), "XZ": (0.0, 1.0, 0.0), "YZ": (1.0, 0.0, 0.0)}
        nx, ny, nz = tuple(normal) if normal is not None else n_map.get(plane.upper(), (0.0, 0.0, 1.0))
        nlen = math.sqrt(nx * nx + ny * ny + nz * nz) or 1.0
        nx, ny, nz = nx / nlen, ny / nlen, nz / nlen
        ox, oy, oz = tuple(origin) if origin is not None else (nx * offset, ny * offset, nz * offset)

        fmt = format.lower()
        if fmt in ("png", "ppm", "bmp"):
            fmt_id = {"ppm": 0, "bmp": 1, "png": 2}[fmt]
            if mode == "cutaway3d":
                cam_dir, cam_up = (tuple(dir), tuple(up or (0.0, 0.0, 1.0))) if dir is not None else self._VIEW_VECS.get(view.lower(), self._VIEW_VECS["iso"])
                flags = 0x02 if shaded else 0
                rc = int(exp["hlr_render_active_cutaway_image"](
                    st,
                    float(cam_dir[0]), float(cam_dir[1]), float(cam_dir[2]),
                    float(cam_up[0]), float(cam_up[1]), float(cam_up[2]),
                    float(ox), float(oy), float(oz),
                    float(nx), float(ny), float(nz),
                    float(hatch_spacing), float(hatch_angle),
                    int(width), int(height), fmt_id, int(edge_mask), flags
                ))
            else:
                rc = int(exp["section_render_active_image"](
                    st,
                    float(ox), float(oy), float(oz),
                    float(nx), float(ny), float(nz),
                    float(hatch_spacing), float(hatch_angle),
                    1 if background else 0,
                    int(width), int(height), fmt_id
                ))
            if rc != 0:
                raise RuntimeError(f"to_section({format}, {mode}) failed (code={rc})")
            ptr = int(exp["get_render_ptr"](st))
            ln = int(exp["get_render_len"](st))
            return _read_mem_bytes(self.session._mem, st, ptr, ln) if (ptr and ln > 0) else b""

        if fmt == "dxf":
            rc = int(exp["section_slice_active_dxf"](st, ox, oy, oz, nx, ny, nz, hatch_spacing, hatch_angle, 1 if background else 0))
        else:
            rc = int(exp["section_slice_active_svg"](st, ox, oy, oz, nx, ny, nz, hatch_spacing, hatch_angle, 1 if background else 0, 200.0, 200.0))
        if rc != 0:
            raise RuntimeError(f"to_section({format}) failed (code={rc})")
        ptr = int(exp["get_hlr_ptr"](st))
        ln = int(exp["get_hlr_len"](st))
        return _read_mem_bytes(self.session._mem, st, ptr, ln).decode("utf-8", errors="replace") if (ptr and ln > 0) else ""


__all__ = [
    "OpenCad",
    "OpenCadModel",
    "OpenCadExports",
    "CdmlEvaluationResult",
    "CdmlRenderResult",
    "MaterialBuilder",
    "ChartBuilder",
    "WireBuilder",
    "SketchBuilder",
    "RegionBuilder",
    "SweepBuilder",
    "LoftBuilder",
    "BrepBuilder",
    "ImplicitBuilder",
    "CsgBuilder",
    "RepeatBuilder",
    "ComposeBuilder",
    "CdmlDocument",
    "cdml",
    "eval_cdml",
    "evalCDML",
    "render_cdml",
    "export_section_cdml",
]
