//! OpenCAD Pure-WASM Parametric CAD, B-Rep & Implicit Kernel Bindings for Rust.
//!
//! Embeds `cad_core.wasm` via `include_bytes!`, provides `#[repr(C)]` FFI structs
//! matching `abi/cad_kernel.h`, and offers a parametric CDML v1.0 document builder
//! without fake placeholder STEP/STL generators.

use std::fmt::Write as _;

/// Embedded `cad_core.wasm` binary slice compiled from Zig (`wasm32-freestanding`).
pub const CAD_CORE_WASM: &[u8] = include_bytes!("../cad_core.wasm");

pub const CAD_INVALID_HANDLE: u64 = 0;

#[repr(i32)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CadStatus {
    Ok = 0,
    ErrInvalidHandle = 1,
    ErrNullPointer = 2,
    ErrOutOfMemory = 3,
    ErrUnsupportedOp = 4,
    ErrSolverUnderconstrained = 10,
    ErrSolverOverconstrained = 11,
    ErrSolverDiverged = 12,
    ErrTopologicalFailure = 20,
    ErrNonManifold = 21,
    ErrBooleanFailed = 22,
}

#[repr(C)]
#[derive(Debug, Clone, Copy, Default, PartialEq)]
pub struct CadVec3 {
    pub x: f32,
    pub y: f32,
    pub z: f32,
}

#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct CadKernelConfig {
    pub struct_size: u32,
    pub abi_version: u32,
    pub default_octree_depth: u32,
    pub max_octree_depth: u32,
    pub default_qef_reg: f64,
    pub sharp_edge_recovery: u32,
    pub fold_repair_iters: u32,
    pub default_chord_tol_mm: f32,
    pub default_angle_tol_rad: f32,
    pub sliver_cleanup_passes: u32,
    pub viewport_crease_angle_deg: f32,
    pub max_wasm_memory_bytes: u64,
    pub max_active_leaves: u32,
    pub max_output_triangles: u32,
    pub max_solver_iterations: u32,
    pub eval_fuel_limit: u32,
}

impl Default for CadKernelConfig {
    fn default() -> Self {
        Self {
            struct_size: core::mem::size_of::<Self>() as u32,
            abi_version: 1,
            default_octree_depth: 0,
            max_octree_depth: 0,
            default_qef_reg: 0.0,
            sharp_edge_recovery: 0,
            fold_repair_iters: 0,
            default_chord_tol_mm: 0.0,
            default_angle_tol_rad: 0.0,
            sliver_cleanup_passes: 0,
            viewport_crease_angle_deg: 0.0,
            max_wasm_memory_bytes: 0,
            max_active_leaves: 0,
            max_output_triangles: 0,
            max_solver_iterations: 0,
            eval_fuel_limit: 0,
        }
    }
}

#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct CadKernelLimits {
    pub max_wasm_memory_bytes: u64,
    pub max_solver_iterations: u32,
    pub max_boolean_faces: u32,
    pub eval_timeout_ms: u32,
    pub _pad: u32,
}

/// Binary mesh descriptor matching `cad_mesh_t` on 32-bit WASM or native 64-bit ABI.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct CadMesh {
    pub positions: *const f32,
    pub vertex_count: u32,
    pub normals: *const f32,
    pub indices: *const u32,
    pub triangle_count: u32,
    pub triangle_to_face_id: *const u32,
    pub edge_vertices: *const f32,
    pub edge_segment_count: u32,
    pub segment_to_edge_id: *const u32,
    pub bbox_min: CadVec3,
    pub bbox_max: CadVec3,
}

/// Shared Field ABI v1 header ("OCFD") matching `0x1F0000` shared-memory slot descriptors.
#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct CadFieldSlotHeader {
    pub magic: u32,
    pub version: u32,
    pub slot_id: u32,
    pub grid_x: u32,
    pub grid_y: u32,
    pub grid_z: u32,
    pub generation: u32,
    pub _pad: u32,
    pub bbox_min: [f64; 3],
    pub bbox_max: [f64; 3],
}

/// Parametric CDML v1.0 document builder ready for evaluation by `cad_core.wasm` or `opencad` CLI.
#[derive(Debug, Clone)]
pub struct CdmlDocument {
    units: String,
    linear_tol: String,
    angular_tol: String,
    defs: Vec<String>,
    body: Vec<String>,
    exports: Vec<String>,
    next_id: usize,
    last_target: Option<String>,
}

impl CdmlDocument {
    pub fn new(units: impl Into<String>) -> Self {
        Self {
            units: units.into(),
            linear_tol: "1e-7".to_string(),
            angular_tol: "1e-11".to_string(),
            defs: Vec::new(),
            body: vec![
                "    <chart id=\"c_xy\">\n      <vars>\n        <vec3 id=\"p0\" x=\"0\" y=\"0\" z=\"0\" fixed=\"true\"/>\n        <vec3 id=\"e1\" x=\"1\" y=\"0\" z=\"0\" fixed=\"true\"/>\n        <vec3 id=\"e2\" x=\"0\" y=\"1\" z=\"0\" fixed=\"true\"/>\n      </vars>\n    </chart>".to_string(),
            ],
            exports: Vec::new(),
            next_id: 1,
            last_target: None,
        }
    }

    pub fn var(mut self, id: &str, value: f64) -> Self {
        self.defs.push(format!("    <var id=\"{}\" value=\"{}\"/>", id, value));
        self
    }

    pub fn add_box(mut self, id: &str, dx: f64, dy: f64, dz: f64) -> Self {
        let sk_id = format!("sk_{}", self.next_id);
        let sw_id = format!("sw_{}", self.next_id);
        self.next_id += 1;
        let hx = dx * 0.5;
        let hy = dy * 0.5;
        let hz = dz * 0.5;
        self.body.push(format!(
            "    <sketch id=\"{sk}\" chart=\"c_xy\">\n      <vars>\n        <point2d id=\"{sk}_0\" u=\"{hx_n}\" v=\"{hy_n}\" fixed=\"true\"/>\n        <point2d id=\"{sk}_1\" u=\"{hx}\" v=\"{hy_n}\" fixed=\"true\"/>\n        <point2d id=\"{sk}_2\" u=\"{hx}\" v=\"{hy}\" fixed=\"true\"/>\n        <point2d id=\"{sk}_3\" u=\"{hx_n}\" v=\"{hy}\" fixed=\"true\"/>\n      </vars>\n      <wire id=\"{sk}_w\" closed=\"true\" role=\"outer\">\n        <line p0=\"{sk}_0\" p1=\"{sk}_1\"/><line p0=\"{sk}_1\" p1=\"{sk}_2\"/><line p0=\"{sk}_2\" p1=\"{sk}_3\"/><line p0=\"{sk}_3\" p1=\"{sk}_0\"/>\n      </wire>\n    </sketch>\n    <brep id=\"{id}\">\n      <sweep id=\"{sw}\" sketch=\"{sk}\" cap-ends=\"true\">\n        <trajectory><translate x=\"0\" y=\"0\" z-expr=\"{dz} * v - {hz}\"/></trajectory>\n      </sweep>\n    </brep>",
            sk = sk_id, id = id, sw = sw_id, hx = hx, hx_n = -hx, hy = hy, hy_n = -hy, dz = dz, hz = hz
        ));
        self.last_target = Some(id.to_string());
        self
    }

    pub fn add_implicit(
        mut self,
        id: &str,
        bounds: [f64; 6],
        resolution: u32,
        sdf_expr: &str,
    ) -> Self {
        let depth = ((resolution.max(8) as f64).log2().round() as u32).clamp(3, 6);
        self.body.push(format!(
            "    <implicit id=\"{id}\">\n      <domain xmin=\"{}\" xmax=\"{}\" ymin=\"{}\" ymax=\"{}\" zmin=\"{}\" zmax=\"{}\" octree-depth=\"{depth}\"/>\n      <field expr=\"{expr}\"/>\n    </implicit>",
            bounds[0], bounds[3], bounds[1], bounds[4], bounds[2], bounds[5],
            id = id, depth = depth, expr = sdf_expr
        ));
        self.last_target = Some(id.to_string());
        self
    }

    pub fn csg(mut self, id: &str, op: &str, left: &str, right: &str) -> Self {
        let op_norm = match op {
            "difference" => "subtract",
            other => other,
        };
        self.body.push(format!(
            "    <csg id=\"{id}\">\n      <boolean id=\"{id}_op\" op=\"{op}\" left=\"{left}\" right=\"{right}\"/>\n    </csg>",
            id = id, op = op_norm, left = left, right = right
        ));
        self.last_target = Some(id.to_string());
        self
    }

    pub fn probe_volume(mut self, probe_id: &str, target: &str) -> Self {
        self.body.push(format!(
            "    <probe id=\"{}\" type=\"volume\" target=\"{}\"/>",
            probe_id, target
        ));
        self
    }

    pub fn export_step(mut self, target: &str) -> Self {
        self.exports.push(format!("    <step target=\"{}\" schema=\"AP214\"/>", target));
        self
    }

    pub fn export_tessellate(mut self, target: &str, chord_tol: f64, angle_tol: f64) -> Self {
        self.exports.push(format!(
            "    <tessellate target=\"{}\" chord-tol=\"{}\" angle-tol=\"{}\"/>",
            target, chord_tol, angle_tol
        ));
        self
    }

    pub fn to_cdml(&self) -> String {
        let mut out = String::from("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n");
        let _ = writeln!(
            out,
            "<cdml version=\"1.0\" units=\"{}\" linear_tol=\"{}\" angular_tol=\"{}\">",
            self.units, self.linear_tol, self.angular_tol
        );
        if !self.defs.is_empty() {
            out.push_str("  <defs>\n");
            for d in &self.defs {
                out.push_str(d);
                out.push('\n');
            }
            out.push_str("  </defs>\n");
        }
        out.push_str("  <body>\n");
        for b in &self.body {
            out.push_str(b);
            out.push('\n');
        }
        out.push_str("  </body>\n");
        let mut exports = self.exports.clone();
        if exports.is_empty() {
            if let Some(t) = &self.last_target {
                exports.push(format!("    <tessellate target=\"{}\" chord-tol=\"0.02\" angle-tol=\"0.05\"/>", t));
            }
        }
        if !exports.is_empty() {
            out.push_str("  <exports>\n");
            for e in exports {
                out.push_str(&e);
                out.push('\n');
            }
            out.push_str("  </exports>\n");
        }
        out.push_str("</cdml>\n");
        out
    }
}

/// Optional in-process stateful WebAssembly runtime backed by `wasmtime` (`--features wasmtime`).
#[cfg(feature = "wasmtime")]
pub mod runtime {
    use super::CAD_CORE_WASM;
    use wasmtime::{
        Config, Engine, ExternType, Instance, Linker, Memory, Module, SharedMemory, Store, Val,
    };

    enum WasmMem {
        Shared(SharedMemory),
        Local(Memory),
    }

    impl WasmMem {
        fn write_bytes(&self, store: &mut Store<()>, offset: usize, bytes: &[u8]) -> Result<(), String> {
            match self {
                WasmMem::Shared(sm) => {
                    let data = sm.data();
                    if offset + bytes.len() > data.len() {
                        return Err(format!(
                            "shared memory write out of bounds: offset={} len={} cap={}",
                            offset,
                            bytes.len(),
                            data.len()
                        ));
                    }
                    // Safety: single-threaded host access between WASM invocations on our owned SharedMemory.
                    unsafe {
                        for (i, &b) in bytes.iter().enumerate() {
                            *data[offset + i].get() = b;
                        }
                    }
                    Ok(())
                }
                WasmMem::Local(m) => m.write(store, offset, bytes).map_err(|e| e.to_string()),
            }
        }

        fn read_bytes(&self, store: &Store<()>, offset: usize, len: usize) -> Result<Vec<u8>, String> {
            match self {
                WasmMem::Shared(sm) => {
                    let data = sm.data();
                    if offset + len > data.len() {
                        return Err(format!(
                            "shared memory read out of bounds: offset={} len={} cap={}",
                            offset,
                            len,
                            data.len()
                        ));
                    }
                    let mut out = vec![0u8; len];
                    // Safety: single-threaded host access between WASM invocations on our owned SharedMemory.
                    unsafe {
                        for i in 0..len {
                            out[i] = *data[offset + i].get();
                        }
                    }
                    Ok(out)
                }
                WasmMem::Local(m) => {
                    let mut out = vec![0u8; len];
                    m.read(store, offset, &mut out).map_err(|e| e.to_string())?;
                    Ok(out)
                }
            }
        }
    }

    /// Stateful OpenCAD runtime session wrapping a single cached `wasmtime` instance.
    /// Canonical 4-stage lifecycle:
    ///   `OpenCad::initialize(config?)` -> `cad.cdml(source)` -> `cad.exports()` -> `cad.clear()`
    pub struct OpenCad {
        store: Store<()>,
        instance: Instance,
        mem: WasmMem,
        scratch_cursor: usize,
        eval_count: usize,
        clear_count: usize,
        active_solid: u64,
    }

    /// Zero-re-eval export view borrowing an evaluated `OpenCad` session.
    pub struct OpenCadExports<'a> {
        session: &'a mut OpenCad,
    }

    impl<'a> OpenCadExports<'a> {
        pub fn probe(&mut self, id: &str) -> Result<f64, String> {
            self.session.probe(id)
        }
        pub fn to_stl(&mut self, binary: bool) -> Result<Vec<u8>, String> {
            self.session.export_stl(binary)
        }
        pub fn to_part_stl(&mut self, instance_idx: u32, binary: bool) -> Result<Vec<u8>, String> {
            self.session.export_part_stl(instance_idx, binary)
        }
        pub fn to_step(&mut self) -> Result<String, String> {
            self.session.export_step()
        }
        pub fn bom_json(&mut self) -> Result<Option<String>, String> {
            self.session.bom_json()
        }
        pub fn assembly_json(&mut self) -> Result<Option<String>, String> {
            self.session.assembly_json()
        }
        pub fn set_explode(&mut self, factor: f32) -> Result<u32, String> {
            self.session.set_explode(factor)
        }
        pub fn to_image_png(&mut self, view_preset: u32, width: u32, height: u32) -> Result<Vec<u8>, String> {
            self.session.export_image_png(view_preset, width, height)
        }
        pub fn to_vector_svg(&mut self, view_preset: u32) -> Result<String, String> {
            self.session.export_vector_svg(view_preset)
        }
        pub fn to_section_2d_png(
            &mut self,
            origin: [f64; 3],
            normal: [f64; 3],
            hatch_spacing: f64,
            hatch_angle_deg: f64,
            width: u32,
            height: u32,
        ) -> Result<Vec<u8>, String> {
            self.session.export_section_2d_png(origin, normal, hatch_spacing, hatch_angle_deg, width, height)
        }
        pub fn to_cutaway_3d_png(
            &mut self,
            dir: [f64; 3],
            up: [f64; 3],
            origin: [f64; 3],
            normal: [f64; 3],
            hatch_spacing: f64,
            hatch_angle_deg: f64,
            width: u32,
            height: u32,
        ) -> Result<Vec<u8>, String> {
            self.session.export_cutaway_3d_png(dir, up, origin, normal, hatch_spacing, hatch_angle_deg, width, height)
        }
    }

    impl OpenCad {
        /// Canonical Stage 1: Initialize a stateful OpenCAD session with optional JSON runtime configuration.
        pub fn initialize(config_json: Option<&str>) -> Result<Self, String> {
            Self::init_from_wasm(CAD_CORE_WASM, config_json)
        }

        /// Backward-compatible alias for `OpenCad::initialize(config_json)`.
        pub fn init(config_json: Option<&str>) -> Result<Self, String> {
            Self::initialize(config_json)
        }

        /// Initialize from a custom `cad_kernel.wasm` / `cad_kernel_single.wasm` byte slice.
        pub fn init_from_wasm(wasm_bytes: &[u8], config_json: Option<&str>) -> Result<Self, String> {
            let mut cfg = Config::new();
            // wasmtime 27 enables SharedMemory and shared imports via wasm_threads(true) (no Config::shared_memory method).
            cfg.wasm_threads(true);
            let engine = Engine::new(&cfg).map_err(|e| e.to_string())?;
            let mut store = Store::new(&engine, ());
            let module = Module::new(&engine, wasm_bytes).map_err(|e| e.to_string())?;
            let mut linker = Linker::new(&engine);

            let mut mem_opt: Option<WasmMem> = None;
            for imp in module.imports() {
                if imp.module() == "env" && imp.name() == "memory" {
                    if let ExternType::Memory(mem_ty) = imp.ty() {
                        if mem_ty.is_shared() {
                            let sm = SharedMemory::new(&engine, mem_ty).map_err(|e| e.to_string())?;
                            linker
                                .define(&store, "env", "memory", sm.clone())
                                .map_err(|e| e.to_string())?;
                            mem_opt = Some(WasmMem::Shared(sm));
                        } else {
                            let m = Memory::new(&mut store, mem_ty).map_err(|e| e.to_string())?;
                            linker
                                .define(&store, "env", "memory", m)
                                .map_err(|e| e.to_string())?;
                            mem_opt = Some(WasmMem::Local(m));
                        }
                    }
                }
            }

            let mem = mem_opt.ok_or_else(|| "WASM module missing env.memory import".to_string())?;
            let instance = linker
                .instantiate(&mut store, &module)
                .map_err(|e| e.to_string())?;

            let kernel_init = instance
                .get_typed_func::<(), ()>(&mut store, "kernel_init")
                .map_err(|e| e.to_string())?;
            kernel_init.call(&mut store, ()).map_err(|e| e.to_string())?;

            let mut cad = Self {
                store,
                instance,
                mem,
                scratch_cursor: 0x300000,
                eval_count: 0,
                clear_count: 0,
                active_solid: 0,
            };

            if let Some(json) = config_json {
                let (ptr, len) = cad.write_scratch(json.as_bytes())?;
                let init_json = cad
                    .instance
                    .get_typed_func::<(u32, u32), i32>(&mut cad.store, "cad_kernel_init_json")
                    .map_err(|e| e.to_string())?;
                let rc = init_json
                    .call(&mut cad.store, (ptr, len))
                    .map_err(|e| e.to_string())?;
                if rc != 0 {
                    return Err(format!("cad_kernel_init_json failed (status={})", rc));
                }
            }

            Ok(cad)
        }

        pub fn eval_count(&self) -> usize {
            self.eval_count
        }

        pub fn clear_count(&self) -> usize {
            self.clear_count
        }

        pub fn active_solid(&self) -> u64 {
            self.active_solid
        }

        /// Canonical Stage 3: Access zero-re-eval export methods on the active model.
        pub fn exports(&mut self) -> Result<OpenCadExports<'_>, String> {
            if self.active_solid == 0 {
                return Err("OpenCad::exports: no active model — call cdml() first".to_string());
            }
            Ok(OpenCadExports { session: self })
        }

        /// Canonical Stage 4: Free active solid/tessellation/export state while keeping session & config alive.
        pub fn clear(&mut self) -> Result<(), String> {
            self.clear_count += 1;
            self.active_solid = 0;
            self.scratch_cursor = 0x300000;
            if let Ok(clear_fn) = self
                .instance
                .get_typed_func::<(), i32>(&mut self.store, "cad_kernel_clear")
            {
                let _ = clear_fn.call(&mut self.store, ()).map_err(|e| e.to_string())?;
            } else {
                let zeros = [0u8; 0x80];
                self.mem.write_bytes(&mut self.store, 0x0F0000, &zeros)?;
            }
            Ok(())
        }

        fn write_scratch(&mut self, bytes: &[u8]) -> Result<(u32, u32), String> {
            if bytes.is_empty() {
                return Ok((0x300000, 0));
            }
            self.scratch_cursor = (self.scratch_cursor + 15) & !15;
            if self.scratch_cursor + bytes.len() + 32 > 0x3E8000 {
                self.scratch_cursor = 0x300000;
            }
            let ptr = self.scratch_cursor;
            self.mem.write_bytes(&mut self.store, ptr, bytes)?;
            self.scratch_cursor += bytes.len() + 16;
            Ok((ptr as u32, bytes.len() as u32))
        }

        pub fn effective_config_json(&mut self) -> Result<String, String> {
            let get_cfg = self
                .instance
                .get_typed_func::<(u32, u32), i32>(&mut self.store, "cad_kernel_get_effective_config")
                .map_err(|e| e.to_string())?;
            let rc = get_cfg
                .call(&mut self.store, (0x3E9000, 0x3E9004))
                .map_err(|e| e.to_string())?;
            if rc != 0 {
                return Err(format!("cad_kernel_get_effective_config failed ({})", rc));
            }
            let hdr = self.mem.read_bytes(&self.store, 0x3E9000, 8)?;
            let ptr = u32::from_le_bytes([hdr[0], hdr[1], hdr[2], hdr[3]]) as usize;
            let len = u32::from_le_bytes([hdr[4], hdr[5], hdr[6], hdr[7]]) as usize;
            let raw = self.mem.read_bytes(&self.store, ptr, len)?;
            Ok(String::from_utf8_lossy(&raw).into_owned())
        }

        pub fn autofix(&mut self, source: &str) -> Result<String, String> {
            let (ptr, len) = self.write_scratch(source.as_bytes())?;
            let fix_fn = self
                .instance
                .get_typed_func::<(u32, u32), u32>(&mut self.store, "cdml_autofix")
                .map_err(|e| e.to_string())?;
            let out_len = fix_fn
                .call(&mut self.store, (ptr, len))
                .map_err(|e| e.to_string())? as usize;
            if out_len == 0 {
                return Ok(source.to_string());
            }
            let get_ptr = self
                .instance
                .get_typed_func::<(), u32>(&mut self.store, "get_autofix_ptr")
                .map_err(|e| e.to_string())?;
            let out_ptr = get_ptr.call(&mut self.store, ()).map_err(|e| e.to_string())? as usize;
            let raw = self.mem.read_bytes(&self.store, out_ptr, out_len)?;
            Ok(String::from_utf8_lossy(&raw).into_owned())
        }

        /// Canonical Stage 2: Evaluate a CDML XML or CDML-C document once (clearing any prior active model first).
        pub fn cdml(&mut self, source: &str) -> Result<u32, String> {
            if self.active_solid != 0 {
                self.clear()?;
            }
            let (ptr, len) = self.write_scratch(source.as_bytes())?;
            self.eval_count += 1;
            let eval_fn = self
                .instance
                .get_typed_func::<(u32, u32), u32>(&mut self.store, "cdml_eval_document")
                .map_err(|e| e.to_string())?;
            let status = eval_fn
                .call(&mut self.store, (ptr, len))
                .map_err(|e| e.to_string())?;
            if status == 0 {
                let get_solid = self
                    .instance
                    .get_typed_func::<(), u64>(&mut self.store, "cdml_get_active_solid")
                    .map_err(|e| e.to_string())?;
                self.active_solid = get_solid.call(&mut self.store, ()).map_err(|e| e.to_string())?;
                let get_pos_len = self
                    .instance
                    .get_typed_func::<(), u32>(&mut self.store, "get_positions_len")
                    .map_err(|e| e.to_string())?;
                let pos_len = get_pos_len.call(&mut self.store, ()).map_err(|e| e.to_string())?;
                let hdr = self.mem.read_bytes(&self.store, 0x0F0000, 32)?;
                let tess_lo = u32::from_le_bytes([hdr[0], hdr[1], hdr[2], hdr[3]]) as u64;
                let tess_hi = u32::from_le_bytes([hdr[28], hdr[29], hdr[30], hdr[31]]) as u64;
                let tess_solid = (tess_hi << 32) | tess_lo;
                if self.active_solid != 0 && (pos_len == 0 || tess_solid != self.active_solid) {
                    let tess = self
                        .instance
                        .get_typed_func::<(u64, f32, f32), ()>(&mut self.store, "solid_tessellate")
                        .map_err(|e| e.to_string())?;
                    tess.call(&mut self.store, (self.active_solid, 0.05, 0.1))
                        .map_err(|e| e.to_string())?;
                }
            } else {
                self.active_solid = 0;
            }
            Ok(status)
        }

        /// Backward-compatible alias for `cdml()`.
        pub fn build(&mut self, source: &str) -> Result<u32, String> {
            self.cdml(source)
        }

        pub fn set_var(&mut self, id: &str, value: f64) -> Result<u32, String> {
            let (ptr, len) = self.write_scratch(id.as_bytes())?;
            let set_fn = self
                .instance
                .get_typed_func::<(u32, u32, f64), u32>(&mut self.store, "cdml_set_var")
                .map_err(|e| e.to_string())?;
            let st = set_fn
                .call(&mut self.store, (ptr, len, value))
                .map_err(|e| e.to_string())?;
            if st == 0 {
                let get_solid = self
                    .instance
                    .get_typed_func::<(), u64>(&mut self.store, "cdml_get_active_solid")
                    .map_err(|e| e.to_string())?;
                self.active_solid = get_solid.call(&mut self.store, ()).map_err(|e| e.to_string())?;
                let get_pos_len = self
                    .instance
                    .get_typed_func::<(), u32>(&mut self.store, "get_positions_len")
                    .map_err(|e| e.to_string())?;
                let pos_len = get_pos_len.call(&mut self.store, ()).map_err(|e| e.to_string())?;
                let hdr = self.mem.read_bytes(&self.store, 0x0F0000, 32)?;
                let tess_lo = u32::from_le_bytes([hdr[0], hdr[1], hdr[2], hdr[3]]) as u64;
                let tess_hi = u32::from_le_bytes([hdr[28], hdr[29], hdr[30], hdr[31]]) as u64;
                let tess_solid = (tess_hi << 32) | tess_lo;
                if self.active_solid != 0 && (pos_len == 0 || tess_solid != self.active_solid) {
                    let tess = self
                        .instance
                        .get_typed_func::<(u64, f32, f32), ()>(&mut self.store, "solid_tessellate")
                        .map_err(|e| e.to_string())?;
                    tess.call(&mut self.store, (self.active_solid, 0.05, 0.1))
                        .map_err(|e| e.to_string())?;
                }
            }
            Ok(st)
        }

        pub fn probe(&mut self, id: &str) -> Result<f64, String> {
            let (ptr, len) = self.write_scratch(id.as_bytes())?;
            let probe_fn = self
                .instance
                .get_typed_func::<(u32, u32, u32), u32>(&mut self.store, "cdml_get_probe_value")
                .map_err(|e| e.to_string())?;
            let rc = probe_fn
                .call(&mut self.store, (ptr, len, 0x3EA000))
                .map_err(|e| e.to_string())?;
            if rc != 0 {
                return Err(format!("probe '{}' not found (0x{:x})", id, rc));
            }
            let raw = self.mem.read_bytes(&self.store, 0x3EA000, 8)?;
            Ok(f64::from_le_bytes([
                raw[0], raw[1], raw[2], raw[3], raw[4], raw[5], raw[6], raw[7],
            ]))
        }

        pub fn export_stl(&mut self, binary: bool) -> Result<Vec<u8>, String> {
            let exp_fn = self
                .instance
                .get_typed_func::<(u64, u32), u32>(&mut self.store, "solid_export_stl")
                .map_err(|e| e.to_string())?;
            let len = exp_fn
                .call(&mut self.store, (self.active_solid, if binary { 1 } else { 0 }))
                .map_err(|e| e.to_string())? as usize;
            let get_ptr = self
                .instance
                .get_typed_func::<(), u32>(&mut self.store, "get_stl_ptr")
                .map_err(|e| e.to_string())?;
            let ptr = get_ptr.call(&mut self.store, ()).map_err(|e| e.to_string())? as usize;
            if ptr == 0 || len == 0 {
                return Ok(Vec::new());
            }
            self.mem.read_bytes(&self.store, ptr, len)
        }

        pub fn export_part_stl(&mut self, instance_idx: u32, binary: bool) -> Result<Vec<u8>, String> {
            let exp_fn = self
                .instance
                .get_typed_func::<(u32, u32), u32>(&mut self.store, "cdml_export_part_stl")
                .map_err(|e| e.to_string())?;
            let len = exp_fn
                .call(&mut self.store, (instance_idx, if binary { 1 } else { 0 }))
                .map_err(|e| e.to_string())? as usize;
            let get_ptr = self
                .instance
                .get_typed_func::<(), u32>(&mut self.store, "get_stl_ptr")
                .map_err(|e| e.to_string())?;
            let ptr = get_ptr.call(&mut self.store, ()).map_err(|e| e.to_string())? as usize;
            if ptr == 0 || len == 0 {
                return Ok(Vec::new());
            }
            self.mem.read_bytes(&self.store, ptr, len)
        }

        pub fn bom_json(&mut self) -> Result<Option<String>, String> {
            let get_ptr = self
                .instance
                .get_typed_func::<(), u32>(&mut self.store, "cdml_get_bom_json_ptr")
                .map_err(|e| e.to_string())?;
            let get_len = self
                .instance
                .get_typed_func::<(), u32>(&mut self.store, "cdml_get_bom_json_len")
                .map_err(|e| e.to_string())?;
            let ptr = get_ptr.call(&mut self.store, ()).map_err(|e| e.to_string())? as usize;
            let len = get_len.call(&mut self.store, ()).map_err(|e| e.to_string())? as usize;
            if ptr == 0 || len == 0 {
                return Ok(None);
            }
            let raw = self.mem.read_bytes(&self.store, ptr, len)?;
            Ok(Some(String::from_utf8_lossy(&raw).into_owned()))
        }

        pub fn assembly_json(&mut self) -> Result<Option<String>, String> {
            let get_ptr = self
                .instance
                .get_typed_func::<(), u32>(&mut self.store, "cdml_get_assembly_json_ptr")
                .map_err(|e| e.to_string())?;
            let get_len = self
                .instance
                .get_typed_func::<(), u32>(&mut self.store, "cdml_get_assembly_json_len")
                .map_err(|e| e.to_string())?;
            let ptr = get_ptr.call(&mut self.store, ()).map_err(|e| e.to_string())? as usize;
            let len = get_len.call(&mut self.store, ()).map_err(|e| e.to_string())? as usize;
            if ptr == 0 || len == 0 {
                return Ok(None);
            }
            let raw = self.mem.read_bytes(&self.store, ptr, len)?;
            Ok(Some(String::from_utf8_lossy(&raw).into_owned()))
        }

        pub fn set_explode(&mut self, factor: f32) -> Result<u32, String> {
            let exp_fn = self
                .instance
                .get_typed_func::<f32, u32>(&mut self.store, "cdml_assembly_set_explode")
                .map_err(|e| e.to_string())?;
            exp_fn.call(&mut self.store, factor).map_err(|e| e.to_string())
        }

        pub fn export_step(&mut self) -> Result<String, String> {
            let exp_fn = self
                .instance
                .get_typed_func::<u64, u32>(&mut self.store, "solid_export_step")
                .map_err(|e| e.to_string())?;
            let len = exp_fn
                .call(&mut self.store, self.active_solid)
                .map_err(|e| e.to_string())? as usize;
            let get_ptr = self
                .instance
                .get_typed_func::<(), u32>(&mut self.store, "get_step_ptr")
                .map_err(|e| e.to_string())?;
            let ptr = get_ptr.call(&mut self.store, ()).map_err(|e| e.to_string())? as usize;
            if ptr == 0 || len == 0 {
                return Ok(String::new());
            }
            let raw = self.mem.read_bytes(&self.store, ptr, len)?;
            Ok(String::from_utf8_lossy(&raw).into_owned())
        }

        pub fn export_image_png(&mut self, view_preset: u32, width: u32, height: u32) -> Result<Vec<u8>, String> {
            let render_fn = self
                .instance
                .get_typed_func::<(u32, u32, u32, u32, u32, u32), u32>(&mut self.store, "hlr_render_active_image")
                .map_err(|e| e.to_string())?;
            let rc = render_fn
                .call(&mut self.store, (view_preset, width, height, 2, 0x1F, 0x06))
                .map_err(|e| e.to_string())?;
            if rc != 0 {
                return Err(format!("hlr_render_active_image failed ({})", rc));
            }
            let get_ptr = self
                .instance
                .get_typed_func::<(), u32>(&mut self.store, "get_render_ptr")
                .map_err(|e| e.to_string())?;
            let get_len = self
                .instance
                .get_typed_func::<(), u32>(&mut self.store, "get_render_len")
                .map_err(|e| e.to_string())?;
            let ptr = get_ptr.call(&mut self.store, ()).map_err(|e| e.to_string())? as usize;
            let len = get_len.call(&mut self.store, ()).map_err(|e| e.to_string())? as usize;
            if ptr == 0 || len == 0 {
                return Ok(Vec::new());
            }
            self.mem.read_bytes(&self.store, ptr, len)
        }

        pub fn export_vector_svg(&mut self, view_preset: u32) -> Result<String, String> {
            let proj_fn = self
                .instance
                .get_typed_func::<(u32, u32, u32), u32>(&mut self.store, "hlr_project_active_svg")
                .map_err(|e| e.to_string())?;
            let rc = proj_fn
                .call(&mut self.store, (view_preset, 0x1F, 0))
                .map_err(|e| e.to_string())?;
            if rc != 0 {
                return Err(format!("hlr_project_active_svg failed ({})", rc));
            }
            let get_ptr = self
                .instance
                .get_typed_func::<(), u32>(&mut self.store, "get_hlr_ptr")
                .map_err(|e| e.to_string())?;
            let get_len = self
                .instance
                .get_typed_func::<(), u32>(&mut self.store, "get_hlr_len")
                .map_err(|e| e.to_string())?;
            let ptr = get_ptr.call(&mut self.store, ()).map_err(|e| e.to_string())? as usize;
            let len = get_len.call(&mut self.store, ()).map_err(|e| e.to_string())? as usize;
            let raw = self.mem.read_bytes(&self.store, ptr, len)?;
            Ok(String::from_utf8_lossy(&raw).into_owned())
        }

        pub fn export_section_2d_png(
            &mut self,
            origin: [f64; 3],
            normal: [f64; 3],
            hatch_spacing: f64,
            hatch_angle_deg: f64,
            width: u32,
            height: u32,
        ) -> Result<Vec<u8>, String> {
            let sec_fn = self
                .instance
                .get_typed_func::<(f64, f64, f64, f64, f64, f64, f64, f64, u32, u32, u32, u32), u32>(
                    &mut self.store,
                    "section_render_active_image",
                )
                .map_err(|e| e.to_string())?;
            let rc = sec_fn
                .call(
                    &mut self.store,
                    (
                        origin[0], origin[1], origin[2],
                        normal[0], normal[1], normal[2],
                        hatch_spacing, hatch_angle_deg,
                        1, width, height, 2,
                    ),
                )
                .map_err(|e| e.to_string())?;
            if rc != 0 {
                return Err(format!("section_render_active_image failed ({})", rc));
            }
            let get_ptr = self
                .instance
                .get_typed_func::<(), u32>(&mut self.store, "get_render_ptr")
                .map_err(|e| e.to_string())?;
            let get_len = self
                .instance
                .get_typed_func::<(), u32>(&mut self.store, "get_render_len")
                .map_err(|e| e.to_string())?;
            let ptr = get_ptr.call(&mut self.store, ()).map_err(|e| e.to_string())? as usize;
            let len = get_len.call(&mut self.store, ()).map_err(|e| e.to_string())? as usize;
            self.mem.read_bytes(&self.store, ptr, len)
        }

        pub fn export_cutaway_3d_png(
            &mut self,
            dir: [f64; 3],
            up: [f64; 3],
            origin: [f64; 3],
            normal: [f64; 3],
            hatch_spacing: f64,
            hatch_angle_deg: f64,
            width: u32,
            height: u32,
        ) -> Result<Vec<u8>, String> {
            // 19-parameter export called via untyped Func::call to avoid WasmParams tuple arity limits.
            let cut_fn = self
                .instance
                .get_func(&mut self.store, "hlr_render_active_cutaway_image")
                .ok_or_else(|| "missing hlr_render_active_cutaway_image export".to_string())?;
            let args = [
                Val::F64(dir[0].to_bits()),
                Val::F64(dir[1].to_bits()),
                Val::F64(dir[2].to_bits()),
                Val::F64(up[0].to_bits()),
                Val::F64(up[1].to_bits()),
                Val::F64(up[2].to_bits()),
                Val::F64(origin[0].to_bits()),
                Val::F64(origin[1].to_bits()),
                Val::F64(origin[2].to_bits()),
                Val::F64(normal[0].to_bits()),
                Val::F64(normal[1].to_bits()),
                Val::F64(normal[2].to_bits()),
                Val::F64(hatch_spacing.to_bits()),
                Val::F64(hatch_angle_deg.to_bits()),
                Val::I32(width as i32),
                Val::I32(height as i32),
                Val::I32(2),
                Val::I32(0x0F),
                Val::I32(0x02),
            ];
            let mut results = [Val::I32(0)];
            cut_fn
                .call(&mut self.store, &args, &mut results)
                .map_err(|e| e.to_string())?;
            let rc = results[0].i32().unwrap_or(1);
            if rc != 0 {
                return Err(format!("hlr_render_active_cutaway_image failed ({})", rc));
            }
            let get_ptr = self
                .instance
                .get_typed_func::<(), u32>(&mut self.store, "get_render_ptr")
                .map_err(|e| e.to_string())?;
            let get_len = self
                .instance
                .get_typed_func::<(), u32>(&mut self.store, "get_render_len")
                .map_err(|e| e.to_string())?;
            let ptr = get_ptr.call(&mut self.store, ()).map_err(|e| e.to_string())? as usize;
            let len = get_len.call(&mut self.store, ()).map_err(|e| e.to_string())? as usize;
            self.mem.read_bytes(&self.store, ptr, len)
        }
    }
}

#[cfg(feature = "wasmtime")]
pub use runtime::{OpenCad, OpenCadExports};

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cdml_document_builder_emits_valid_hybrid_xml() {
        let xml = CdmlDocument::new("mm")
            .var("w", 30.0)
            .add_box("blk", 30.0, 30.0, 20.0)
            .add_implicit("gyroid", [-16.0, -16.0, -16.0, 16.0, 16.0, 16.0], 32, "sin(x)*cos(y) + sin(y)*cos(z) + sin(z)*cos(x)")
            .csg("hybrid", "intersect", "blk", "gyroid")
            .probe_volume("vol", "hybrid")
            .export_step("hybrid")
            .to_cdml();
        assert!(xml.contains("<cdml version=\"1.0\""));
        assert!(xml.contains("<brep id=\"blk\">"));
        assert!(xml.contains("<implicit id=\"gyroid\">"));
        assert!(xml.contains("<domain xmin=\"-16\" xmax=\"16\""));
        assert!(xml.contains("<field expr=\"sin(x)*cos(y) + sin(y)*cos(z) + sin(z)*cos(x)\"/>"));
        assert!(xml.contains("<csg id=\"hybrid\">"));
        assert!(xml.contains("<boolean id=\"hybrid_op\" op=\"intersect\" left=\"blk\" right=\"gyroid\"/>"));
        assert!(xml.contains("<step target=\"hybrid\" schema=\"AP214\"/>"));
    }

    #[test]
    fn embedded_wasm_magic_is_valid() {
        assert!(CAD_CORE_WASM.len() > 1024);
        assert_eq!(&CAD_CORE_WASM[0..4], b"\0asm");
    }

    #[cfg(feature = "wasmtime")]
    #[test]
    fn wasmtime_stateful_session_zero_reeval_and_cutaway() {
        let mut cad = OpenCad::init(Some(r#"{"max_octree_depth":99,"eval_fuel_limit":50000000}"#))
            .expect("OpenCad::init should succeed");
        let eff = cad.effective_config_json().expect("effective_config_json");
        assert!(eff.contains("\"max_octree_depth\":7"));

        let xml = CdmlDocument::new("mm")
            .var("plate_x", 30.0)
            .add_box("blk", 30.0, 20.0, 10.0)
            .probe_volume("vol", "blk")
            .to_cdml();

        assert_eq!(cad.build(&xml).expect("build"), 0);
        assert_eq!(cad.eval_count(), 1);

        let stl = cad.export_stl(true).expect("export_stl");
        assert!(stl.len() > 84);
        let step = cad.export_step().expect("export_step");
        assert!(step.contains("MANIFOLD_SOLID_BREP"));
        let png = cad.export_image_png(3, 128, 96).expect("export_image_png");
        assert_eq!(&png[0..4], b"\x89PNG");
        let svg = cad.export_vector_svg(3).expect("export_vector_svg");
        assert!(svg.contains("<svg"));
        let sec = cad
            .export_section_2d_png([0.0, 0.0, 0.0], [0.0, 0.0, 1.0], 2.0, 45.0, 128, 96)
            .expect("export_section_2d_png");
        assert_eq!(&sec[0..4], b"\x89PNG");
        let cut = cad
            .export_cutaway_3d_png(
                [1.0, -1.0, 0.8],
                [0.0, 0.0, 1.0],
                [0.0, 0.0, 0.0],
                [0.0, 0.0, 1.0],
                2.0,
                45.0,
                128,
                96,
            )
            .expect("export_cutaway_3d_png");
        assert_eq!(&cut[0..4], b"\x89PNG");
        assert_ne!(png, cut);

        // Zero re-eval proof across 6 exports!
        assert_eq!(cad.eval_count(), 1);
        let vol = cad.probe("vol").expect("probe vol");
        assert!((vol - 6000.0).abs() < 20.0);

        // Stateful set_var + autofix parity without re-instantiating WASM
        let parametric_cdmlc = r#"```cdmlc
cdml(units="mm") {
  defs { var(id="span_x", value="20") }
  body {
    sketch(id="sk", chart="XY") { wire(id="wo", closed="true", role="outer") { polyline(pts="0 0; span_x 0; span_x 10; 0 10") } }
    brep(id="blk") { sweep(id="sw", sketch="sk", cap-ends="true") { trajectory { translate(x="0", y="0", z-expr="10 * v") } } }
    probe(id="vol", type="volume", target="blk")
  }
}
```"#;
        let fixed = cad.autofix(parametric_cdmlc).expect("autofix");
        assert_eq!(cad.build(&fixed).expect("build fixed"), 0);
        let v1 = cad.probe("vol").expect("probe vol before set_var");
        assert!((v1 - 2000.0).abs() < 20.0);
        assert_eq!(cad.set_var("span_x", 40.0).expect("set_var"), 0);
        let v2 = cad.probe("vol").expect("probe vol after set_var");
        assert!((v2 - 4000.0).abs() < 20.0);

        // Canonical initialize -> cdml -> exports -> clear -> cdml lifecycle check
        let mut session = OpenCad::initialize(Some(r#"{"eval_fuel_limit":42000000}"#))
            .expect("OpenCad::initialize should succeed");
        assert_eq!(session.cdml(&xml).expect("cdml"), 0);
        assert!(session.exports().expect("exports").to_step().expect("step").contains("MANIFOLD_SOLID_BREP"));
        session.clear().expect("clear");
        assert_eq!(session.active_solid(), 0);
        assert!(session.exports().is_err());
        assert!(session.effective_config_json().expect("cfg").contains("\"eval_fuel_limit\":42000000"));
        assert_eq!(session.cdml(&xml).expect("cdml after clear"), 0);
        assert!((session.exports().expect("exports").probe("vol").expect("vol") - 6000.0).abs() < 20.0);
    }
}
