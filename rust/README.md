# OpenCAD Rust — Pure-WASM Parametric CAD Kernel

Cross-platform Rust bindings for **OpenCAD** with embedded `cad_kernel.wasm` / `cad_kernel_single.wasm` and an optional native `wasmtime` execution backend (`--features wasmtime`).

## Installation

Add directly from GitHub:

```bash
cargo add opencad --git https://github.com/hassaanmaqsood/opencad --branch dist
```

Enable live kernel evaluation via `wasmtime`:

```toml
[dependencies]
opencad = { git = "https://github.com/hassaanmaqsood/opencad", branch = "dist", features = ["wasmtime"] }
```

## Quickstart (`initialize -> cdml -> exports -> clear`)

All solids are built from pure mathematical equations, parametric curves (`<polyline>`, `<line>`, `<curve>`, `<param-curve>`), `SE(3)` sweeps, implicit SDF fields, CSG Booleans, and multi-part assemblies.

```rust
use opencad::{OpenCad, CAD_CORE_WASM};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    println!("Embedded OpenCAD WASM: {} bytes", CAD_CORE_WASM.len());

    let source = r#"
    cdml(version="1.1", units="mm") {
      defs {
        var(id="w", value="60", min="20", max="140");
        var(id="h", value="12", min="4", max="30");
        expr(id="hw", expr="w / 2");
      }
      body {
        sketch(id="sk", chart="XY") {
          wire(id="wo", closed="true", role="outer") {
            polyline(pts="-hw -20; hw -20; hw 20; -hw 20");
          }
          wire(id="wh", closed="true", role="hole") {
            param-curve(id="c_bore", param="t", domain="0 1",
              u-expr="8 * cos(2 * PI * t)", v-expr="8 * sin(2 * PI * t)");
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
    "#;

    let mut cad = OpenCad::initialize(Some(r#"{"eval_fuel_limit":50000000}"#))?;
    cad.cdml(source)?;

    // Zero-re-eval exports from the single build
    let step_ap214 = cad.export_step()?;
    let stl_binary = cad.export_stl(true)?;
    let cutaway_png = cad.export_cutaway_3d_png(
        [1.0, -1.0, 0.8],
        [0.0, 0.0, 1.0],
        [0.0, 0.0, 0.0],
        [0.0, 0.0, 1.0],
        2.0,
        45.0,
        640,
        480,
    )?;

    println!(
        "STEP: {} B, STL: {} B, Cutaway PNG: {} B",
        step_ap214.len(),
        stl_binary.len(),
        cutaway_png.len()
    );
    cad.clear();
    Ok(())
}
```

## License

Apache-2.0
