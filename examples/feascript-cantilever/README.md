# Closed-Loop Cantilevered Bracket Structural Sizing (Field ABI v1)

This example demonstrates a closed-loop structural co-design workflow between **OpenCAD** and a cantilevered beam von Mises stress solver over the **Bidirectional Solver Field ABI v1 (`OCFD`)** at `0x1F0000` using `Float64Array` precision.

## Workflow

1. OpenCAD evaluates [`cantilever_bracket.cdml`](./cantilever_bracket.cdml) and writes the B-Rep mesh and bounding box to `0x0F0000`.
2. [`cantilever_solver.mjs`](./cantilever_solver.mjs) computes the 3D von Mises stress field under a 1500 N tip load and writes a 64-byte `"OCFD"` v1 header (`dtype = f64`, atomic `generation`) + `Float64Array` voxel grid directly into `0x1F0000`.
3. OpenCAD re-evaluates `<probe id="max_rib_stress">` via `cdml_set_var("rib_t", ...)` and trilinear `field_scalar(0, x, y, z, 0.0)`, resizing `rib_t` monotonically until peak stress $\le 120\text{ MPa}$.

## Run

```bash
node examples/feascript-cantilever/run_cantilever_loop.mjs
```
