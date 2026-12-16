//! OpenCAD Pure-WASM Parametric CAD, B-Rep & Implicit Kernel Bindings for Rust.
//!
//! Embeds `cad_core.wasm` via `include_bytes!`, provides `#[repr(C)]` FFI structs
//! matching `abi/cad_kernel.h` (including `CadGpuTapeHeader` / `CadRegClause`), and
//! offers a parametric CDML v1.0 document builder without fake placeholder STEP/STL generators.

use std::fmt::Write as _;

/// Embedded `cad_core.wasm` binary slice compiled from Zig (`wasm32-freestanding`).
pub const CAD_CORE_WASM: &[u8] = include_bytes!("../cad_core.wasm");

pub const CAD_GPU_TAPE_MAGIC: u32 = 0x4F43_5450; // "OCTP"
pub const CAD_GPU_TAPE_VERSION: u32 = 1;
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
pub struct CadKernelLimits {
    pub max_wasm_memory_bytes: u64,
    pub max_solver_iterations: u32,
    pub max_boolean_faces: u32,
    pub eval_timeout_ms: u32,
    pub _pad: u32,
}

/// 64-byte std140/std430 header matching `cad_gpu_tape_header_t` in `abi/cad_kernel.h`.
#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct CadGpuTapeHeader {
    pub magic: u32,
    pub version: u32,
    pub clause_count: u32,
    pub reg_count: u32,
    pub output_reg: u32,
    pub l_alg: f32,
    pub _pad0: u32,
    pub _pad1: u32,
    pub bbox_min: [f32; 4],
    pub bbox_max: [f32; 4],
}

/// 8-byte register-allocated SSA bytecode instruction matching Zig `RegClause`.
#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CadRegClause {
    pub op: u8,
    pub dst: u8,
    pub src0: u8,
    pub src1: u8,
    pub imm_or_aux: u32,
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

impl CadGpuTapeHeader {
    pub fn from_le_bytes(bytes: &[u8]) -> Option<Self> {
        if bytes.len() < 64 {
            return None;
        }
        let u32_at = |off: usize| -> u32 {
            u32::from_le_bytes([bytes[off], bytes[off + 1], bytes[off + 2], bytes[off + 3]])
        };
        let f32_at = |off: usize| -> f32 { f32::from_bits(u32_at(off)) };
        let magic = u32_at(0);
        if magic != CAD_GPU_TAPE_MAGIC {
            return None;
        }
        Some(Self {
            magic,
            version: u32_at(4),
            clause_count: u32_at(8),
            reg_count: u32_at(12),
            output_reg: u32_at(16),
            l_alg: f32_at(20),
            _pad0: u32_at(24),
            _pad1: u32_at(28),
            bbox_min: [f32_at(32), f32_at(36), f32_at(40), f32_at(44)],
            bbox_max: [f32_at(48), f32_at(52), f32_at(56), f32_at(60)],
        })
    }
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
        self.body.push(format!(
            "    <implicit id=\"{id}\" bounds=\"{} {} {} {} {} {}\" resolution=\"{res}\" kind=\"signed\">\n      <sdf expr=\"{expr}\"/>\n    </implicit>",
            bounds[0], bounds[1], bounds[2], bounds[3], bounds[4], bounds[5],
            id = id, res = resolution, expr = sdf_expr
        ));
        self.last_target = Some(id.to_string());
        self
    }

    pub fn csg(mut self, id: &str, op: &str, left: &str, right: &str) -> Self {
        self.body.push(format!(
            "    <csg id=\"{id}\" op=\"{op}\" left=\"{left}\" right=\"{right}\"/>",
            id = id, op = op, left = left, right = right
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

#[cfg(test)]
mod tests {
    use super::*;
    use std::mem::{offset_of, size_of};

    #[test]
    fn gpu_tape_header_matches_c_abi_layout() {
        assert_eq!(size_of::<CadGpuTapeHeader>(), 64);
        assert_eq!(size_of::<CadRegClause>(), 8);
        assert_eq!(offset_of!(CadGpuTapeHeader, magic), 0);
        assert_eq!(offset_of!(CadGpuTapeHeader, version), 4);
        assert_eq!(offset_of!(CadGpuTapeHeader, clause_count), 8);
        assert_eq!(offset_of!(CadGpuTapeHeader, reg_count), 12);
        assert_eq!(offset_of!(CadGpuTapeHeader, output_reg), 16);
        assert_eq!(offset_of!(CadGpuTapeHeader, l_alg), 20);
        assert_eq!(offset_of!(CadGpuTapeHeader, bbox_min), 32);
        assert_eq!(offset_of!(CadGpuTapeHeader, bbox_max), 48);
    }

    #[test]
    fn gpu_tape_header_parses_octp_blob() {
        let mut raw = [0u8; 64];
        raw[0..4].copy_from_slice(&CAD_GPU_TAPE_MAGIC.to_le_bytes());
        raw[4..8].copy_from_slice(&1u32.to_le_bytes());
        raw[8..12].copy_from_slice(&12u32.to_le_bytes());
        raw[12..16].copy_from_slice(&4u32.to_le_bytes());
        raw[16..20].copy_from_slice(&3u32.to_le_bytes());
        raw[20..24].copy_from_slice(&2.25f32.to_le_bytes());
        let hdr = CadGpuTapeHeader::from_le_bytes(&raw).expect("valid OCTP header");
        assert_eq!(hdr.clause_count, 12);
        assert_eq!(hdr.reg_count, 4);
        assert_eq!(hdr.output_reg, 3);
        assert!((hdr.l_alg - 2.25).abs() < 1e-6);
    }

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
        assert!(xml.contains("<implicit id=\"gyroid\""));
        assert!(xml.contains("<csg id=\"hybrid\" op=\"intersect\" left=\"blk\" right=\"gyroid\"/>"));
        assert!(xml.contains("<step target=\"hybrid\" schema=\"AP214\"/>"));
    }

    #[test]
    fn embedded_wasm_magic_is_valid() {
        assert!(CAD_CORE_WASM.len() > 1024);
        assert_eq!(&CAD_CORE_WASM[0..4], b"\0asm");
    }
}
