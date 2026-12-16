"""
OpenCAD Python SDK: CDML-backed 4-Step Engineering Surface API.
CDML v1.0 Compliant parametric modeling and zero-primitive mathematical kernel.
Executed natively in-process via Python `wasmtime`.
"""

from __future__ import annotations

import ctypes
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


def prepare_implicit_reg_tape(
    xml_string: str,
    *,
    imports_map: Optional[Dict[str, str]] = None,
) -> tuple[bytes, float]:
    mem, store, exports, _ = _instantiate_kernel(imports_map)
    scratch_cursor = 0x300000

    def write_str(s: str) -> tuple[int, int]:
        nonlocal scratch_cursor
        raw = s.encode("utf-8")
        ptr = scratch_cursor
        _write_mem_bytes(mem, store, ptr, raw)
        scratch_cursor = (scratch_cursor + len(raw) + 16) & ~15
        return ptr, len(raw)

    doc_ptr, doc_len = write_str(xml_string)
    status = int(exports["cdml_eval_document"](store, doc_ptr, doc_len))
    if status != 0:
        raise RuntimeError(f"CDML evaluation failed (status=0x{status:x})")
    solid = int(exports["cdml_get_active_solid"](store))
    if solid == 0 or "cad_prepare_implicit_reg_tape" not in exports:
        return b"", 1.0
    t_len = int(exports["cad_prepare_implicit_reg_tape"](store, solid))
    if t_len == 0:
        return b"", 1.0
    ptr = int(exports["cad_get_implicit_reg_tape_ptr"](store))
    length = int(exports["cad_get_implicit_reg_tape_len"](store))
    l_alg = float(exports["cad_get_implicit_reg_tape_l_alg"](store))
    blob = _read_mem_bytes(mem, store, ptr, length) if (ptr and length > 0) else b""
    return blob, l_alg


__all__ = [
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
    "prepare_implicit_reg_tape",
]
