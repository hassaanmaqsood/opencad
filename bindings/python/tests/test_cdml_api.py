"""Comprehensive verification of Python OpenCAD CDML v1.0 builder and kernel execution."""

import os
import sys
import unittest

sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), "..")))
import opencad as cad


class TestCdmlPythonApi(unittest.TestCase):
    def test_rect_and_hole_extrude_eval(self) -> None:
        doc = (
            cad.cdml("mm")
            .var("W", 80.0, min=40.0, max=120.0)
            .var("H", 20.0)
            .var("R", 10.0)
            .chart_xy("c_xy")
            .sketch("sk1", chart="c_xy")
                .rect_wire("w_out", width="ref(W)", height="50.0", role="outer")
                .circle_wire("w_hole", radius="ref(R)", role="hole")
            .brep("b1")
                .sweep_extrude("sw1", sketch="sk1", z_expr="ref(H) * v")
            .probe("vol", type="volume", target="b1")
            .export_tessellate("b1")
            .export_step("b1")
            .export_stl("b1", binary=True)
        )
        res = doc.evaluate()
        self.assertEqual(res.status, 0, res.diagnostic)
        self.assertGreater(res.probe("vol"), 60000.0)
        self.assertIn("MANIFOLD_SOLID_BREP", res.to_step())
        self.assertGreater(len(res.to_stl()), 84)

    def test_loft_implicit_csg_order_and_eval(self) -> None:
        doc = (
            cad.cdml("mm", linear_tol="1e-7", angular_tol="1e-11")
            .import_doc("lib/bolts.cdml", prefix="m6", select=["m6_bolt"])
            .var("R", 12.0, min=4.0, max=30.0, step=0.5, unit="mm")
            .var("H", 24.0)
            .expr("D", "2 * ref(R)")
            .assert_rule("r_pos", "ref(R) - 2.0", "Radius too small")
            .material("al6061", {"density": (2.7e-6, "kg/mm3")})
                .prop("E", 68900, unit="MPa")
            .field_slot("stress", slot=0, semantic="scalar", grid_x=8, grid_y=8, grid_z=8, default=1.0)
            .chart_xy("ch_0")
            .chart("ch_1")
                .vec3("p0", 0, 0, "ref(H)", fixed=True)
                .vec3("e1", 1, 0, 0, fixed=True)
                .vec3("e2", 0, 1, 0, fixed=True)
            .sketch("sk_bot", chart="ch_0")
                .circle_wire("w_bot", radius="ref(R)")
            .sketch("sk_top", chart="ch_1")
                .circle_wire("w_top", radius="ref(R) * 0.7")
            .brep("shell_solid", material="al6061")
                .loft("lf_cone", continuity="G1", cap_ends=True)
                    .section(0.0, sketch="sk_bot")
                    .section(1.0, sketch="sk_top")
            .probe("pre_probe", type="volume", target="shell_solid")
            .implicit("core_hole")
                .domain(-15, 15, -15, 15, -2, 26, octree_depth=4, qef_reg=1e-4)
                .define("r2", "x^2 + y^2")
                .field("sqrt(r2 + 1e-6) - 4.0")
            .csg("final_part")
                .subtract("op_bore", "shell_solid", "core_hole", preserve_brep_tags=True, collar_tol=0.05)
            .probe("final_vol", type="volume", target="final_part")
            .export_step("final_part")
            .export_stl("final_part", binary=True)
        )
        xml = doc.to_cdml()
        self.assertLess(xml.index('<probe id="pre_probe"'), xml.index('<implicit id="core_hole"'))
        self.assertLess(xml.index('<implicit id="core_hole"'), xml.index('<csg id="final_part"'))

        res = doc.evaluate(
            imports_map={
                "lib/bolts.cdml": '<?xml version="1.0"?><cdml version="1.0"><defs><var id="m6_bolt" value="6.0"/></defs><body/></cdml>'
            }
        )
        self.assertEqual(res.status, 0, res.diagnostic)
        self.assertGreater(res.probe("pre_probe"), res.probe("final_vol"))
        self.assertGreater(res.probe("final_vol"), 1000.0)

    def test_solid_revolve_eval(self) -> None:
        doc = (
            cad.cdml("mm")
            .var("R_maj", 20.0)
            .var("R_min", 5.0)
            .chart("ch_xz")
                .plane(origin=(0, 0, 0), x_axis=(1, 0, 0), y_axis=(0, 0, 1), z_axis=(0, -1, 0), fixed=True)
            .sketch("sk_ring", chart="ch_xz")
                .circle_wire("w_ring", radius="ref(R_min)", cx="ref(R_maj)", cy=0.0)
            .brep("torus_solid")
                .solid_revolve("rev_torus", sketch="sk_ring", axis_origin="vec3(0, 0, 0)", axis_direction="vec3(0, 0, 1)", angle=360.0)
            .probe("vol", type="volume", target="torus_solid")
        )
        res = doc.evaluate()
        self.assertEqual(res.status, 0, res.diagnostic)
        self.assertGreater(res.probe("vol"), 5000.0)

    def test_full_cdml_tags_and_raw_compat(self) -> None:
        doc = (
            cad.cdml("mm")
            .surface("s_plane", eq="z - 5")
            .curve("c_helix", param="t", domain="0 1", x_expr="10*cos(2*PI*t)", y_expr="10*sin(2*PI*t)", z_expr="20*t")
            .point("pt_hit", eq=["x - 1", "y - 2", "z - 3"], hint=[1, 2, 3])
            .region("reg_band")
                .and_group()
                .ineq("z_lo", "z - 2", sense="+")
                .ineq("z_hi", "z - 10", sense="-")
            .brep("b_sweep", region="reg_band")
                .sweep("sw1", wire="w1", frame="rmf", stations=8)
                    .translate(z_expr="20 * v")
                    .rotate(axis="vec3(0,0,1)", angle_expr="0.5 * v")
                    .scale(s_expr="1.0 - 0.1 * v")
                    .twist(angle_expr="0.2 * v")
                .solid_extrude("ex1", sketch="sk1", distance=10.0)
                .fillet("f1", edge_predicate="abs(tz) > 0.9", radius_expr="1.5")
            .repeat("pat1", count=4, ref="b_sweep")
                .rotate("vec3(0,0,1)", 1.57)
            .compose("comp1")
                .layer(ref="b_sweep", role="shell", inside="reg_band")
            .transform("tr1", ref="b_sweep", translate=(1, 2, 3))
            .body_assert("a1", "10.0", "ok")
            .probe("p_pt", type="point", target="b_sweep", quantity="sdf", x=0, y=0, z=0)
            .raw('<probe id="p_raw" type="volume" target="b_sweep"/>')
        )
        doc.raw_elements.append('<!-- custom comment -->')
        xml = doc.to_cdml()
        for snippet in [
            '<surface id="s_plane">',
            '<curve id="c_helix"',
            '<point id="pt_hit">',
            '<region id="reg_band">',
            '<brep id="b_sweep" region="reg_band">',
            '<solid_extrude id="ex1"',
            '<repeat id="pat1" count="4" ref="b_sweep">',
            '<compose id="comp1">',
            '<transform id="tr1" ref="b_sweep" translate="1 2 3"/>',
            '<assert id="a1" expr="10.0" error="ok"/>',
            '<probe id="p_pt" type="point" target="b_sweep" quantity="sdf" x="0" y="0" z="0"/>',
            '<probe id="p_raw" type="volume" target="b_sweep"/>',
            '<!-- custom comment -->',
        ]:
            self.assertIn(snippet, xml)

        # Verify camelCase / snake_case attribute parity on cad.cdml()
        c = cad.cdml()
        expected = [
            "active_brep", "active_sketch", "active_chart", "active_region",
            "active_implicit", "active_csg", "active_repeat", "active_compose",
            "angular_tol", "assertions", "body_assert", "bodyAssert", "body_items",
            "brep", "breps", "chart", "chartXY", "chart_xy", "charts",
            "compose", "composes", "csg", "csgs", "curve", "curve3d", "curve_3d", "curves",
            "defs", "evaluate", "exportStep", "exportStl", "exportTessellate",
            "export_step", "export_stl", "export_tessellate", "exports", "expr",
            "fieldSlot", "field_slot", "implicit", "implicits", "importDoc", "import_doc",
            "imports", "linear_tol", "material", "point", "points", "probe", "probes",
            "raw", "rawBody", "raw_body", "raw_elements", "region", "regions",
            "repeat", "repeats", "sketch", "sketches", "surface", "surfaces",
            "toCDML", "to_cdml", "transform", "transforms", "units", "var",
            "assert_rule", "assertRule",
        ]
        for attr in expected:
            self.assertTrue(hasattr(c, attr), f"Missing attribute/method on CdmlDocument: {attr}")

    def test_render_section_reg_tape_and_cli(self) -> None:
        import tempfile
        from opencad import cli

        doc = (
            cad.cdml("mm")
            .chart_xy("c_xy")
            .sketch("sk1", chart="c_xy")
                .rect_wire("w_out", width=30.0, height=20.0, role="outer")
            .brep("b1")
                .sweep_extrude("sw1", sketch="sk1", z_expr="15.0 * v")
            .implicit("gy")
                .domain(-16, 16, -16, 16, -2, 17, octree_depth=4, qef_reg=1e-4)
                .field("abs(sin(0.35*x)*cos(0.35*y) + sin(0.35*y)*cos(0.35*z) + sin(0.35*z)*cos(0.35*x)) - 0.35")
            .csg("part")
                .intersect("op_in", "b1", "gy", preserve_brep_tags=True, collar_tol=0.05)
            .export_tessellate("part")
        )
        xml = doc.to_cdml()
        ren = cad.render_cdml(xml, format="png", width=320, height=240, highlight_open=True, highlight_backfaces=True)
        self.assertEqual(ren.status, 0, ren.diagnostic)
        self.assertTrue(ren.data.startswith(b"\x89PNG"))
        self.assertEqual(ren.boundary_edge_count, 0)

        sec = cad.export_section_cdml(xml, format="svg", plane="XY", offset=7.5)
        self.assertIn(b"<svg", sec)

        import struct
        tape_blob, l_alg = cad.prepare_implicit_reg_tape(xml)
        self.assertGreaterEqual(len(tape_blob), 64)
        self.assertEqual(struct.unpack("<I", tape_blob[:4])[0], 0x4F435450)
        self.assertGreater(l_alg, 0.0)

        with tempfile.TemporaryDirectory() as tmpdir:
            cdml_path = os.path.join(tmpdir, "part.cdml")
            png_path = os.path.join(tmpdir, "part.png")
            with open(cdml_path, "w", encoding="utf-8") as fh:
                fh.write(xml)
            rc = cli.main(["render", cdml_path, "--highlight-open", "--highlight-backfaces", "-o", png_path])
            self.assertEqual(rc, 0)
            self.assertTrue(os.path.exists(png_path))


if __name__ == "__main__":
    unittest.main()
