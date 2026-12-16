import { loadWasmModule } from './loader.js';
export class OpenCadCore {
    exports;
    constructor(exports) {
        this.exports = exports;
        if (this.exports.cad_kernel_init) {
            this.exports.cad_kernel_init();
        }
    }
    static async create(wasmInput) {
        const { exports } = await loadWasmModule(wasmInput);
        return new OpenCadCore(exports);
    }
    generateBox(width, height, depth) {
        if (!this.exports.cad_wasm_generate_box || !this.exports.cad_wasm_get_positions_ptr)
            return null;
        this.exports.cad_wasm_generate_box(width, height, depth);
        const mem = this.exports.memory.buffer;
        const posPtr = this.exports.cad_wasm_get_positions_ptr();
        const posLen = this.exports.cad_wasm_get_positions_len ? this.exports.cad_wasm_get_positions_len() : 0;
        const nrmPtr = this.exports.cad_wasm_get_normals_ptr ? this.exports.cad_wasm_get_normals_ptr() : 0;
        const nrmLen = this.exports.cad_wasm_get_normals_len ? this.exports.cad_wasm_get_normals_len() : 0;
        const idxPtr = this.exports.cad_wasm_get_indices_ptr ? this.exports.cad_wasm_get_indices_ptr() : 0;
        const idxLen = this.exports.cad_wasm_get_indices_len ? this.exports.cad_wasm_get_indices_len() : 0;
        return {
            positions: new Float32Array(mem, posPtr, posLen).slice(),
            normals: new Float32Array(mem, nrmPtr, nrmLen).slice(),
            indices: new Uint32Array(mem, idxPtr, idxLen).slice(),
        };
    }
    getImplicitRegTape(solidHandle) {
        if (!this.exports.cad_prepare_implicit_reg_tape ||
            !this.exports.cad_get_implicit_reg_tape_ptr ||
            !this.exports.cad_get_implicit_reg_tape_len) {
            return null;
        }
        if (this.exports.cad_prepare_implicit_reg_tape(solidHandle) === 0)
            return null;
        const ptr = this.exports.cad_get_implicit_reg_tape_ptr();
        const len = this.exports.cad_get_implicit_reg_tape_len();
        if (!ptr || len <= 0)
            return null;
        const lipschitzBound = this.exports.cad_get_implicit_reg_tape_l_alg
            ? this.exports.cad_get_implicit_reg_tape_l_alg()
            : 1.0;
        return {
            bytes: new Uint8Array(this.exports.memory.buffer, ptr, len).slice(),
            lipschitzBound,
        };
    }
    getLastBoundaryEdgeCount() {
        return this.exports.hlr_get_last_boundary_edge_count
            ? Number(this.exports.hlr_get_last_boundary_edge_count())
            : 0;
    }
}
//# sourceMappingURL=core.js.map