# OpenCAD Python — Pure-WASM Parametric CAD Kernel

Cross-platform Python bindings for **OpenCAD**, powered by pure WebAssembly (`wasmtime` on Linux, macOS, and Windows) with **zero C++ compilers and zero native shared libraries**.

## Installation

Install directly from GitHub:

```bash
pip install "git+https://github.com/hassaanmaqsood/opencad.git#subdirectory=bindings/python"
```

## Quickstart (`initialize -> cdml -> exports -> clear`)

OpenCAD uses a zero-primitive mathematical kernel: define profiles using `<polyline>`, `<line>`, `<curve>`, or `<param-curve>` (or implicit fields) and evaluate once per model for zero-re-eval exports.

```python
import opencad as cad

source = """
cdml(version="1.1", units="mm") {
  defs {
    var(id="w", value="60", min="20", max="140");
    var(id="h", value="12", min="4", max="30");
    var(id="bore_r", value="8", min="2", max="18");
    expr(id="hw", expr="w / 2");
  }
  body {
    sketch(id="sk", chart="XY") {
      wire(id="wo", closed="true", role="outer") {
        polyline(pts="-hw -20; hw -20; hw 20; -hw 20");
      }
      wire(id="wh", closed="true", role="hole") {
        param-curve(id="c_bore", param="t", domain="0 1",
          u-expr="bore_r * cos(2 * PI * t)", v-expr="bore_r * sin(2 * PI * t)");
      }
    }
    brep(id="plate") {
      sweep(id="sw", sketch="sk", cap-ends="true") {
        trajectory { translate(x="0", y="0", z-expr="h * v"); }
      }
    }
    probe(id="vol", type="volume", target="plate");
  }
  exports { tessellate(target="plate", chord-tol="0.02", angle-tol="0.05"); }
}
"""

with cad.OpenCad(config={"eval_fuel_limit": 50_000_000}) as engine:
    model = engine.cdml(source)
    check = model.check()
    assert check["openE"] == 0 and check["nmE"] == 0

    # Zero-re-eval exports from the single build
    step_text = model.to_step()
    stl_bytes = model.to_stl(binary=True)
    cutaway_png = model.to_section(mode="cutaway3d", format="png")
    section_svg = model.to_section(mode="2d", format="svg")

    with open("plate.step", "w", encoding="utf-8") as f:
        f.write(step_text)
    with open("plate.stl", "wb") as f:
        f.write(stl_bytes)
    with open("plate_cutaway.png", "wb") as f:
        f.write(cutaway_png)

    engine.clear()
```

## Features
- **Pure WebAssembly (`wasmtime`):** Identical deterministic output across Linux, macOS, Windows, and ARM64.
- **Full CDML v1.1 (XML & CDML-C):** Constrained sketches, `SE(3)` sweeps and lofts, rolling-ball fillets, implicit TPMS fields, exact CSG Booleans, and multi-part `<assembly>` mates.
- **Zero-Re-Eval Exports:** Multi-body ISO 10303-21 AP214 STEP, binary/ASCII STL, 4-layer HLR SVG/DXF, pure-Zig `a3drlib` shaded/cutaway PNG, 2D ANSI31 section PNG/SVG/DXF, and BOM JSON.
- **Zero-Copy Field ABI (`0x1F0000`):** Inject external FEM thermal/stress grids directly into implicit fields and `<probe>` queries.

## License

Apache-2.0
