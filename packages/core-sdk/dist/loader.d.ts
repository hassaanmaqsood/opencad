/**
 * @file loader.ts
 * Isomorphic WebAssembly Loader supporting Browser, Web Workers, Node.js, and Bun.
 * Supports `shared: 'auto' | true | false` with automatic non-COOP/COEP fallback
 * to `cad_kernel_single.wasm` (`shared: false`).
 */
import type { CadCoreWasmExports } from './types.js';
export type WasmBinarySource = string | URL | ArrayBuffer | Uint8Array | WebAssembly.Module;
export interface WasmInstanceBundle {
    instance: WebAssembly.Instance;
    module: WebAssembly.Module;
    exports: CadCoreWasmExports;
    memory?: WebAssembly.Memory;
    shared?: boolean;
}
export interface LoadKernelWasmOptions {
    /** Primary WASM URL, filesystem path, bytes, or compiled Module (defaults to cad_kernel.wasm). */
    source?: WasmBinarySource;
    /** Optional explicit non-shared single-threaded WASM source (defaults to sibling cad_kernel_single.wasm). */
    singleSource?: WasmBinarySource;
    /** Initial WebAssembly memory pages (64 KiB each). Default: 128 (8 MiB). */
    initialMemoryPages?: number;
    /** Maximum WebAssembly memory pages (64 KiB each). Default: 4096 (256 MiB), max 8192 (512 MiB). */
    maxMemoryPages?: number;
    /**
     * SharedArrayBuffer memory mode:
     * - `'auto'` (default): uses `shared: true` when `SharedArrayBuffer` & cross-origin isolation (or Node.js) allow;
     *   otherwise loads `cad_kernel_single.wasm` with `shared: false` (zero LinkError, zero console errors).
     * - `true`: force shared memory (`cad_kernel.wasm`).
     * - `false`: force non-shared memory (`cad_kernel_single.wasm`).
     */
    shared?: 'auto' | boolean;
    /** Optional pre-allocated WebAssembly.Memory instance to import into `env.memory`. */
    memory?: WebAssembly.Memory;
    /** Optional extra WebAssembly imports (merged with default `env` and `opencad` host shims). */
    imports?: WebAssembly.Imports;
}
/**
 * Isomorphic OpenCAD Kernel WebAssembly loader supporting `shared: 'auto' | true | false`.
 */
export declare function loadKernelWasm(options?: LoadKernelWasmOptions): Promise<WasmInstanceBundle>;
/**
 * Legacy helper: loads and instantiates the cad_core WebAssembly binary across runtime environments.
 */
export declare function loadCoreWasm(source?: WasmBinarySource, importObject?: WebAssembly.Imports): Promise<WasmInstanceBundle>;
//# sourceMappingURL=loader.d.ts.map