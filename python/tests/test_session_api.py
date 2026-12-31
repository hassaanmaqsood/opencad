import os
import unittest
import opencad as cad

REPO_ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", ".."))

SAMPLE_XML = """<?xml version="1.0" encoding="UTF-8"?>
<cdml version="1.1" units="mm">
  <defs>
    <var id="plate_x" value="40.0"/>
    <var id="plate_y" value="20.0"/>
    <var id="plate_z" value="10.0"/>
    <material id="al6061" name="Al 6061">
      <prop name="rho" value="2.70" unit="g/cm3"/>
    </material>
  </defs>
  <body>
    <sketch id="sk1" chart="XY">
      <wire id="w1" closed="true" role="outer">
        <polyline pts="-plate_x/2 -plate_y/2; plate_x/2 -plate_y/2; plate_x/2 plate_y/2; -plate_x/2 plate_y/2"/>
      </wire>
    </sketch>
    <brep id="b1" material="al6061">
      <sweep id="sw1" sketch="sk1" cap-ends="true">
        <trajectory><translate x="0" y="0" z-expr="plate_z * v - plate_z/2"/></trajectory>
      </sweep>
    </brep>
    <probe id="vol" type="volume" target="b1"/>
  </body>
  <exports><tessellate target="b1"/></exports>
</cdml>"""

SAMPLE_CDMLC = """cdml(version="1.1", units="mm") {
  defs {
    var(id="span_x", value="20");
    var(id="span_z", value="10");
  }
  body {
    sketch(id="skc", chart="XY") {
      wire(id="wc", closed="true", role="outer") {
        polyline(pts="-span_x/2 -10; span_x/2 -10; span_x/2 10; -span_x/2 10");
      }
    }
    brep(id="bc") {
      sweep(id="swc", sketch="skc", cap-ends="true") {
        trajectory { translate(x="0", y="0", z-expr="span_z * v"); }
      }
    }
    probe(id="vol_c", type="volume", target="bc");
  }
}"""


class TestOpenCadStatefulSession(unittest.TestCase):
    def test_zero_reeval_multi_export_and_cutaway3d(self):
        with cad.OpenCad(config={"max_octree_depth": 99, "max_output_triangles": 999999999}) as session:
            eff = session.effective_config()
            self.assertEqual(eff["max_octree_depth"], 7)
            self.assertEqual(eff["max_output_triangles"], 2000000)

            model = session.build(SAMPLE_XML)
            self.assertEqual(model.status, 0, model.diagnostic)
            self.assertEqual(session.eval_count, 1)

            chk = model.check()
            self.assertTrue(chk["pass"])
            self.assertEqual(chk["openE"], 0)
            self.assertEqual(chk["nmE"], 0)

            stl = model.to_stl(binary=True)
            self.assertIsInstance(stl, bytes)
            self.assertGreater(len(stl), 84)

            step = model.to_step()
            self.assertIn("MANIFOLD_SOLID_BREP", step)

            mats = model.materials()
            self.assertEqual(mats["active_material"], "al6061")
            self.assertAlmostEqual(mats["mass_g"], 21.6, delta=0.2)

            full_png = model.to_image(format="png", dir=(1, -1, 0.8), up=(0, 0, 1), width=160, height=120)
            self.assertTrue(full_png.startswith(b"\x89PNG"))

            svg = model.to_vector(format="svg", view="iso")
            self.assertIn("<svg", svg)

            sec2d = model.to_section(format="png", mode="2d", plane="XY", offset=0.0, width=160, height=120)
            self.assertTrue(sec2d.startswith(b"\x89PNG"))

            cut3d = model.to_section(format="png", mode="cutaway3d", plane="XY", offset=0.0, dir=(1, -1, 0.8), up=(0, 0, 1), width=160, height=120)
            self.assertTrue(cut3d.startswith(b"\x89PNG"))
            diff = sum(1 for a, b in zip(full_png, cut3d) if a != b)
            self.assertGreater(diff, 500)

            # Strictly ONE cdml_eval_document call across all 5+ exports!
            self.assertEqual(session.eval_count, 1)

            # set_var updates volume without re-instantiating WASM or incrementing eval_count
            self.assertAlmostEqual(model.probe("vol"), 8000.0, delta=10.0)
            self.assertEqual(model.set_var("plate_z", 20.0), 0)
            self.assertAlmostEqual(model.probe("vol"), 16000.0, delta=10.0)
            self.assertEqual(session.eval_count, 1)

            # CDML-C direct build (no <exports><tessellate>) + set_var mesh refresh check
            c_model = session.build(SAMPLE_CDMLC)
            self.assertEqual(c_model.status, 0, c_model.diagnostic)
            self.assertAlmostEqual(c_model.probe("vol_c"), 4000.0, delta=10.0)
            self.assertAlmostEqual(c_model.check()["signedVolume"], 4000.0, delta=10.0)
            self.assertEqual(c_model.set_var("span_x", 40.0), 0)
            self.assertAlmostEqual(c_model.check()["signedVolume"], 8000.0, delta=10.0)
            self.assertEqual(session.eval_count, 2)

    def test_canonical_initialize_cdml_exports_clear_lifecycle(self):
        with cad.OpenCad.initialize(config={"eval_fuel_limit": 42000000}) as session:
            self.assertEqual(session.effective_config()["eval_fuel_limit"], 42000000)
            self.assertIsNone(session.active_model)

            m1 = session.cdml(SAMPLE_XML)
            self.assertEqual(m1.status, 0, m1.diagnostic)
            self.assertAlmostEqual(m1.exports.probe("vol"), 8000.0, delta=10.0)
            self.assertIn("MANIFOLD_SOLID_BREP", session.exports.to_step())
            self.assertEqual(session.eval_count, 1)

            session.clear()
            self.assertIsNone(session.active_model)
            self.assertEqual(int(session._exports["cdml_get_active_solid"](session._store)), 0)
            self.assertEqual(int(session._exports["get_positions_len"](session._store)), 0)
            self.assertEqual(session.effective_config()["eval_fuel_limit"], 42000000)
            with self.assertRaises(RuntimeError):
                _ = session.exports
            with self.assertRaises(RuntimeError):
                m1.to_step()

            # Consecutive cdml() calls auto-clear prior active model cleanly
            m2 = session.cdml(SAMPLE_CDMLC)
            self.assertEqual(m2.status, 0, m2.diagnostic)
            prev_clears = session.clear_count
            m3 = session.cdml(SAMPLE_XML)
            self.assertEqual(m3.status, 0, m3.diagnostic)
            self.assertEqual(session.clear_count, prev_clears + 1)
            self.assertAlmostEqual(m3.exports.probe("vol"), 8000.0, delta=10.0)

    def test_multipart_assembly_bom_explode_step_and_section(self):
        asm_path = os.path.join(REPO_ROOT, "examples", "assemblies", "bolted_flange_clamp.cdml")
        with open(asm_path, "r", encoding="utf-8") as f:
            asm_xml = f.read()

        with cad.OpenCad.initialize() as session:
            m = session.cdml(asm_xml)
            self.assertEqual(m.status, 0, m.diagnostic)
            self.assertEqual(session.eval_count, 1)

            bom = m.exports.bom()
            self.assertIsNotNone(bom)
            self.assertEqual(bom["assembly_id"], "flange_asm")
            self.assertEqual(bom["total_parts"], 3)
            self.assertEqual(bom["total_instances"], 6)
            self.assertGreater(bom["total_mass_g"], 50.0)

            self.assertAlmostEqual(m.exports.probe("clamp_clearance"), 1.5, delta=0.25)
            self.assertEqual(m.exports.probe("clamp_clash"), 0.0)

            step = m.exports.to_step()
            self.assertIn("NEXT_ASSEMBLY_USAGE_OCCURRENCE", step)
            self.assertIn("ITEM_DEFINED_TRANSFORMATION", step)
            self.assertIn("CONTEXT_DEPENDENT_SHAPE_REPRESENTATION", step)

            p0_stl = m.exports.to_part_stl(0, binary=True)
            self.assertGreater(len(p0_stl), 84)

            sec_svg = m.exports.to_section(format="svg", plane="XZ", offset=0.0)
            self.assertIn('data-part="0"', sec_svg)
            self.assertIn('data-part="1"', sec_svg)

            exp_asm = m.exports.set_explode(1.0)
            self.assertIsNotNone(exp_asm)
            self.assertGreater(len(exp_asm["trails"]), 0)
            self.assertEqual(session.eval_count, 1)


if __name__ == "__main__":
    unittest.main()
