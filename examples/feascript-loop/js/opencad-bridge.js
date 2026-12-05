/**
 * @module opencad-bridge
 * Drop-in WebAssembly bridge for OpenCAD (`cad_kernel.wasm` / `cad_core.wasm`).
 * Manages SharedArrayBuffer lifecycle, CDML evaluation, 0x0F0000 tessellation slices,
 * 0x1F0000 voxel field injection, <probe> queries, and STEP / STL exports.
 */

export const TESS_HEADER_OFFSET = 0x0F0000;
export const FIELD_BUFFER_OFFSET = 0x1F0000;
export const SCRATCH_DOC_OFFSET = 0x5A0000;
export const SCRATCH_PROBE_NAME_OFFSET = 0x5E8000;
export const SCRATCH_PROBE_OUT_OFFSET = 0x5E9000;

export class OpenCadBridge {
  /**
   * @param {WebAssembly.Exports} api
   * @param {WebAssembly.Memory} memory
   */
  constructor(api, memory) {
    this.api = api;
    this.memory = memory;
  }

  /**
   * Instantiates the OpenCAD WebAssembly kernel using SharedArrayBuffer.
   * @param {Object} [options]
   * @param {string[]} [options.wasmUrls]
   * @returns {Promise<OpenCadBridge>}
   */
  static async create(options = {}) {
    const candidates = options.wasmUrls || [
      "./cad_kernel.wasm",
      "./cad_core.wasm",
      "../../web-app/public/cad_kernel.wasm",
      "https://cdn.jsdelivr.net/gh/hassaanmaqsood/opencad@dist/cad_core.wasm",
    ];
    const canShare = typeof SharedArrayBuffer !== "undefined" && self.crossOriginIsolated;
    let lastErr;
    for (const url of candidates) {
      try {
        const resp = await fetch(url);
        if (!resp.ok) continue;
        const bytes = await resp.arrayBuffer();
        let wasmBytes = bytes;
        let memory;
        if (canShare) {
          memory = new WebAssembly.Memory({ initial: 128, maximum: 2048, shared: true });
        } else {
          // Patch WASM import section ("env"."memory" kind=0x02 flag=0x03 -> flag=0x01) so plain WebAssembly.Memory works without COOP/COEP
          const u8 = new Uint8Array(bytes.slice(0));
          const sig = [0x6d, 0x65, 0x6d, 0x6f, 0x72, 0x79, 0x02, 0x03]; // "memory", kind=memory, flag=shared+max
          for (let i = 8; i < Math.min(u8.length - 8, 4096); i++) {
            if (sig.every((b, k) => u8[i + k] === b)) {
              u8[i + 7] = 0x01;
              break;
            }
          }
          wasmBytes = u8.buffer;
          memory = new WebAssembly.Memory({ initial: 128, maximum: 2048, shared: false });
        }
        const { instance } = await WebAssembly.instantiate(wasmBytes, {
          env: {
            memory,
            abort: () => { throw new Error("OpenCAD WASM abort"); },
          },
          opencad: {
            field_alloc: () => 0,
            field_eval_scalar: (_s, _x, _y, _z, defVal) => defVal,
            field_eval_vec3: () => {},
            cmd_write: () => {},
          },
        });
        instance.exports.kernel_init();
        return new OpenCadBridge(instance.exports, memory);
      } catch (err) {
        lastErr = err;
      }
    }
    throw lastErr || new Error("Failed to load cad_kernel.wasm");
  }

  writeString(str, offset = SCRATCH_DOC_OFFSET) {
    const bytes = new TextEncoder().encode(str);
    new Uint8Array(this.memory.buffer, offset, bytes.length).set(bytes);
    return { ptr: offset, len: bytes.length };
  }

  /**
   * Reads a named <probe> value from the last evaluated CDML document.
   * @param {string} probeId
   * @returns {number}
   */
  readProbe(probeId) {
    const p = this.writeString(probeId, SCRATCH_PROBE_NAME_OFFSET);
    if (this.api.cdml_get_probe_value(p.ptr, p.len, SCRATCH_PROBE_OUT_OFFSET) !== 0) {
      return NaN;
    }
    return new DataView(this.memory.buffer).getFloat64(SCRATCH_PROBE_OUT_OFFSET, true);
  }

  /**
   * Evaluates a CDML v1.0 XML string and returns the tessellated 3D B-Rep mesh and probes.
   * @param {string} xml
   * @param {string[]} [probeIds]
   */
  evalCdml(xml, probeIds = ['plate_volume', 'mean_bore_temp']) {
    const s = this.writeString(xml, SCRATCH_DOC_OFFSET);
    const status = this.api.cdml_eval_document(s.ptr, s.len);
    if (status !== 0) {
      throw new Error(`OpenCAD error 0x${status.toString(16)}`);
    }
    const hdr = new DataView(this.memory.buffer, TESS_HEADER_OFFSET, 128);
    const vertexCount = hdr.getUint32(0x04, true);
    const triangleCount = hdr.getUint32(0x08, true);
    const posOffset = hdr.getUint32(0x0C, true);
    const idxOffset = hdr.getUint32(0x14, true);
    const bbox = [
      hdr.getFloat64(0x20, true), hdr.getFloat64(0x28, true), hdr.getFloat64(0x30, true),
      hdr.getFloat64(0x38, true), hdr.getFloat64(0x40, true), hdr.getFloat64(0x48, true),
    ];

    const probes = {};
    for (const id of probeIds) {
      probes[id] = this.readProbe(id);
    }

    return {
      vertexCount,
      triangleCount,
      positions: new Float32Array(new Float32Array(this.memory.buffer, posOffset, vertexCount * 3)),
      indices: new Uint32Array(new Uint32Array(this.memory.buffer, idxOffset, triangleCount * 3)),
      bbox,
      probes,
      volume: probes.plate_volume ?? NaN,
      boreTempProbe: probes.mean_bore_temp ?? NaN,
    };
  }

  /**
   * Writes a 3D Float32Array voxel grid into OpenCAD's shared Field Buffer at 0x1F0000.
   * @param {Float32Array} gridData
   */
  writeFieldBuffer(gridData) {
    const dest = new Float32Array(this.memory.buffer, FIELD_BUFFER_OFFSET, gridData.length);
    dest.set(gridData);
  }

  /**
   * Returns a copy of the active STEP or STL export buffer.
   * @param {'step'|'stl'} kind
   * @returns {Uint8Array|null}
   */
  getExportBytes(kind) {
    let len = (kind === 'step' ? this.api.get_step_len() : this.api.get_stl_len()) >>> 0;
    if (!len && typeof this.api.cdml_get_active_solid === 'function') {
      const activeH = this.api.cdml_get_active_solid();
      if (activeH) {
        len = (kind === 'step'
          ? this.api.solid_export_step(activeH)
          : this.api.solid_export_stl(activeH, true)) >>> 0;
      }
    }
    const ptr = (kind === 'step' ? this.api.get_step_ptr() : this.api.get_stl_ptr()) >>> 0;
    if (!ptr || !len) return null;
    return new Uint8Array(this.memory.buffer, ptr, len).slice();
  }
}
