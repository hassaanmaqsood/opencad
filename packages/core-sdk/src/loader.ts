/**
 * @file loader.ts
 * Isomorphic WebAssembly Loader supporting Browser, Web Workers, Node.js, and Bun.
 * Supports `shared: 'auto' | true | false` with automatic non-COOP/COEP fallback
 * to `cad_kernel_single.wasm` (`shared: false`).
 */

import type { CadCoreWasmExports } from './types.js';

export type WasmBinarySource =
  | string
  | URL
  | ArrayBuffer
  | Uint8Array
  | WebAssembly.Module;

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

function isNodeLike(): boolean {
  const proc = (globalThis as any).process;
  return typeof proc !== 'undefined' && Boolean(proc.versions?.node);
}

function isBrowserContext(): boolean {
  return typeof (globalThis as any).window !== 'undefined' || typeof (globalThis as any).document !== 'undefined';
}

function canUseSharedMemory(): boolean {
  if (typeof SharedArrayBuffer !== 'function') return false;
  if (typeof (globalThis as any).crossOriginIsolated === 'boolean') {
    return (globalThis as any).crossOriginIsolated === true;
  }
  if (isBrowserContext()) {
    return (globalThis as any).crossOriginIsolated === true;
  }
  return true;
}

function defaultRelativeWasmUrl(filename: string): WasmBinarySource {
  try {
    const base = import.meta.url;
    const rel = base.includes('/dist/') ? `../${filename}` : `./${filename}`;
    return new URL(rel, base);
  } catch {
    return `/${filename}`;
  }
}

function deriveSingleSource(source?: WasmBinarySource): WasmBinarySource | undefined {
  if (!source) return undefined;
  if (typeof source === 'string') {
    if (source.endsWith('cad_kernel_single.wasm')) return source;
    if (source.endsWith('cad_kernel.wasm')) return source.replace(/cad_kernel\.wasm$/, 'cad_kernel_single.wasm');
    if (source.endsWith('cad_core.wasm')) return source.replace(/cad_core\.wasm$/, 'cad_kernel_single.wasm');
    return undefined;
  }
  if (source instanceof URL) {
    const href = source.href;
    if (href.endsWith('cad_kernel_single.wasm')) return source;
    if (href.endsWith('cad_kernel.wasm')) return new URL(href.replace(/cad_kernel\.wasm$/, 'cad_kernel_single.wasm'));
    if (href.endsWith('cad_core.wasm')) return new URL(href.replace(/cad_core\.wasm$/, 'cad_kernel_single.wasm'));
  }
  return undefined;
}

async function resolveDefaultNodeWasmPath(filename: string): Promise<string | null> {
  if (!isNodeLike()) return null;
  try {
    const urlMod = await (Function('return import("node:url")')() as Promise<any>);
    const pathMod = await (Function('return import("node:path")')() as Promise<any>);
    const fsMod = await (Function('return import("node:fs")')() as Promise<any>);
    const scriptDir = pathMod.dirname(urlMod.fileURLToPath(import.meta.url));
    const repoRoot = pathMod.resolve(scriptDir, '..', '..', '..');
    const fallbackNames = filename === 'cad_kernel_single.wasm'
      ? ['cad_kernel_single.wasm']
      : [filename, 'cad_kernel.wasm', 'cad_core.wasm'];
    const candidates: string[] = [];
    for (const fname of fallbackNames) {
      candidates.push(
        pathMod.resolve(repoRoot, 'kernel-zig', 'zig-out', 'bin', fname),
        pathMod.resolve(scriptDir, '..', fname),
        pathMod.resolve(scriptDir, fname),
        pathMod.resolve(repoRoot, 'web-app', 'public', fname),
      );
    }
    for (const p of candidates) {
      if (fsMod.existsSync(p)) return p;
    }
  } catch {
    return null;
  }
  return null;
}

async function fetchOrReadWasmBytes(source: WasmBinarySource): Promise<Uint8Array | WebAssembly.Module> {
  if (source instanceof WebAssembly.Module) return source;
  if (source instanceof Uint8Array) return source;
  if (source instanceof ArrayBuffer) return new Uint8Array(source);

  const urlOrPath = source.toString();

  if (urlOrPath.startsWith('file://') && isNodeLike()) {
    const urlMod = await (Function('return import("node:url")')() as Promise<any>);
    const nodeFs = await (Function('return import("node:fs")')() as Promise<any>);
    const filePath = urlMod.fileURLToPath(urlOrPath);
    return new Uint8Array(nodeFs.readFileSync(filePath));
  }

  if (
    typeof fetch === 'function' &&
    (urlOrPath.startsWith('http://') ||
      urlOrPath.startsWith('https://') ||
      isBrowserContext())
  ) {
    const resp = await fetch(urlOrPath);
    if (!resp.ok) {
      throw new Error(`Failed to fetch WASM binary '${urlOrPath}' (HTTP ${resp.status})`);
    }
    return new Uint8Array(await resp.arrayBuffer());
  }

  if (typeof (globalThis as any).Bun !== 'undefined') {
    const bunFile = (globalThis as any).Bun.file(urlOrPath);
    return new Uint8Array(await bunFile.arrayBuffer());
  }

  const nodeFs = await (Function('return import("node:fs")')() as Promise<any>);
  return new Uint8Array(nodeFs.readFileSync(urlOrPath));
}

function buildImportObject(memory: WebAssembly.Memory, extra?: WebAssembly.Imports): WebAssembly.Imports {
  const defaultOpencad: Record<string, any> = {
    field_alloc: () => 0,
    field_eval_scalar: () => 0.0,
    field_eval_vec3: () => {},
    cmd_write: () => {},
  };
  return {
    ...extra,
    env: {
      ...(extra?.env ?? {}),
      memory,
    },
    opencad: {
      ...defaultOpencad,
      ...(extra?.opencad ?? {}),
    },
  };
}

/**
 * Isomorphic OpenCAD Kernel WebAssembly loader supporting `shared: 'auto' | true | false`.
 */
export async function loadKernelWasm(options: LoadKernelWasmOptions = {}): Promise<WasmInstanceBundle> {
  const initialPages = Math.max(128, Math.min(512, Math.round(options.initialMemoryPages ?? 128)));
  const maxPages = Math.max(initialPages, Math.min(8192, Math.round(options.maxMemoryPages ?? 4096)));

  let wantShared: boolean;
  if (options.memory) {
    wantShared = typeof SharedArrayBuffer === 'function' && options.memory.buffer instanceof SharedArrayBuffer;
  } else if (options.shared === true) {
    wantShared = true;
  } else if (options.shared === false) {
    wantShared = false;
  } else {
    wantShared = canUseSharedMemory();
  }

  let selectedSource: WasmBinarySource | undefined;
  if (wantShared) {
    selectedSource = options.source;
    if (!selectedSource) {
      const nodePath = await resolveDefaultNodeWasmPath('cad_kernel.wasm');
      if (nodePath) {
        selectedSource = nodePath;
      } else {
        selectedSource = defaultRelativeWasmUrl('cad_kernel.wasm');
      }
    }
  } else {
    selectedSource = options.singleSource ?? deriveSingleSource(options.source);
    if (!selectedSource) {
      const nodePath = await resolveDefaultNodeWasmPath('cad_kernel_single.wasm');
      if (nodePath) {
        selectedSource = nodePath;
      } else if (options.source && (options.source instanceof Uint8Array || options.source instanceof ArrayBuffer || options.source instanceof WebAssembly.Module)) {
        selectedSource = options.source;
      } else {
        selectedSource = defaultRelativeWasmUrl('cad_kernel_single.wasm');
      }
    }
  }

  const memory =
    options.memory ??
    new WebAssembly.Memory({
      initial: initialPages,
      maximum: maxPages,
      shared: wantShared,
    });

  const importObj = buildImportObject(memory, options.imports);
  const loaded = await fetchOrReadWasmBytes(selectedSource);

  let module: WebAssembly.Module;
  let instance: WebAssembly.Instance;
  if (loaded instanceof WebAssembly.Module) {
    module = loaded;
    instance = await WebAssembly.instantiate(module, importObj);
  } else {
    const res = await WebAssembly.instantiate(loaded.slice().buffer as ArrayBuffer, importObj);
    module = res.module;
    instance = res.instance;
  }

  return {
    instance,
    module,
    exports: instance.exports as unknown as CadCoreWasmExports,
    memory,
    shared: wantShared,
  };
}

/**
 * Legacy helper: loads and instantiates the cad_core WebAssembly binary across runtime environments.
 */
export async function loadCoreWasm(
  source?: WasmBinarySource,
  importObject: WebAssembly.Imports = {}
): Promise<WasmInstanceBundle> {
  if (!source) {
    const nodePath = await resolveDefaultNodeWasmPath('cad_core.wasm');
    if (nodePath) {
      source = nodePath;
    } else {
      try {
        source = new URL('./cad_core.wasm', import.meta.url);
      } catch {
        source = 'cad_core.wasm';
      }
    }
  }

  const loaded = await fetchOrReadWasmBytes(source);
  let module: WebAssembly.Module;
  let instance: WebAssembly.Instance;

  if (loaded instanceof WebAssembly.Module) {
    module = loaded;
    instance = await WebAssembly.instantiate(module, importObject);
  } else {
    const res = await WebAssembly.instantiate(loaded.slice().buffer as ArrayBuffer, importObject);
    module = res.module;
    instance = res.instance;
  }

  return {
    instance,
    module,
    exports: instance.exports as unknown as CadCoreWasmExports,
  };
}
