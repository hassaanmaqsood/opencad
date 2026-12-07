# Archived Non-Core Zig Modules

These modules were moved out of active `kernel-zig/src/` builds during Milestone 1 core hygiene so `cad_core.wasm` stays focused on OpenCAD's mathematical core (B-Rep, Implicit Fields, CSG, CDML, HLR, and I/O):

- `fea_flexure/`: Standalone in-kernel Tet4/compliance/optimizer prototype. Superseded by OpenCAD's `<field-slot>` (`0x1F0000`) external solver architecture (e.g., FEAScript).
- `sheetmetal/`: K-factor bend allowance and flat-pattern prototype. Not part of CDML v1.0; can be restored as an optional extension.
- `cam_hlr/`: Legacy CAM (`cnc_cam.zig`, `gcode.zig`, `nest.zig`) and superseded box-only HLR (`hlr.zig`, `svg.zig`, `dxf.zig`, replaced by `a3drlib` in `kernel-zig/src/hlr/`). `stl_io.zig`, `threemf.zig`, and `section.zig` were kept and moved to `kernel-zig/src/io/`.
- `tests/`: Corresponding Wave 7, 8, and 10 test suites.
