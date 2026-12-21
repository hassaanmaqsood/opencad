/**
 * @file loader.ts
 * Isomorphic WebAssembly Loader supporting Browser, Web Workers, Node.js, and Bun.
 * Supports `shared: 'auto' | true | false` with automatic non-COOP/COEP fallback
 * to `cad_kernel_single.wasm` (`shared: false`).
 */
function isNodeLike() {
    const proc = globalThis.process;
    return typeof proc !== 'undefined' && Boolean(proc.versions?.node);
}
function isBrowserContext() {
    return typeof globalThis.window !== 'undefined' || typeof globalThis.document !== 'undefined';
}
function canUseSharedMemory() {
    if (typeof SharedArrayBuffer !== 'function')
        return false;
    if (typeof globalThis.crossOriginIsolated === 'boolean') {
        return globalThis.crossOriginIsolated === true;
    }
    if (isBrowserContext()) {
        return globalThis.crossOriginIsolated === true;
    }
    return true;
}
function defaultRelativeWasmUrl(filename) {
    try {
        const base = import.meta.url;
        const rel = base.includes('/dist/') ? `../${filename}` : `./${filename}`;
        return new URL(rel, base);
    }
    catch {
        return `/${filename}`;
    }
}
function deriveSingleSource(source) {
    if (!source)
        return undefined;
    if (typeof source === 'string') {
        if (source.endsWith('cad_kernel_single.wasm'))
            return source;
        if (source.endsWith('cad_kernel.wasm'))
            return source.replace(/cad_kernel\.wasm$/, 'cad_kernel_single.wasm');
        if (source.endsWith('cad_core.wasm'))
            return source.replace(/cad_core\.wasm$/, 'cad_kernel_single.wasm');
        return undefined;
    }
    if (source instanceof URL) {
        const href = source.href;
        if (href.endsWith('cad_kernel_single.wasm'))
            return source;
        if (href.endsWith('cad_kernel.wasm'))
            return new URL(href.replace(/cad_kernel\.wasm$/, 'cad_kernel_single.wasm'));
        if (href.endsWith('cad_core.wasm'))
            return new URL(href.replace(/cad_core\.wasm$/, 'cad_kernel_single.wasm'));
    }
    return undefined;
}
async function resolveDefaultNodeWasmPath(filename) {
    if (!isNodeLike())
        return null;
    try {
        const urlMod = await Function('return import("node:url")')();
        const pathMod = await Function('return import("node:path")')();
        const fsMod = await Function('return import("node:fs")')();
        const scriptDir = pathMod.dirname(urlMod.fileURLToPath(import.meta.url));
        const repoRoot = pathMod.resolve(scriptDir, '..', '..', '..');
        const fallbackNames = filename === 'cad_kernel_single.wasm'
            ? ['cad_kernel_single.wasm']
            : [filename, 'cad_kernel.wasm', 'cad_core.wasm'];
        const candidates = [];
        for (const fname of fallbackNames) {
            candidates.push(pathMod.resolve(repoRoot, 'kernel-zig', 'zig-out', 'bin', fname), pathMod.resolve(scriptDir, '..', fname), pathMod.resolve(scriptDir, fname), pathMod.resolve(repoRoot, 'web-app', 'public', fname));
        }
        for (const p of candidates) {
            if (fsMod.existsSync(p))
                return p;
        }
    }
    catch {
        return null;
    }
    return null;
}
async function fetchOrReadWasmBytes(source) {
    if (source instanceof WebAssembly.Module)
        return source;
    if (source instanceof Uint8Array)
        return source;
    if (source instanceof ArrayBuffer)
        return new Uint8Array(source);
    const urlOrPath = source.toString();
    if (urlOrPath.startsWith('file://') && isNodeLike()) {
        const urlMod = await Function('return import("node:url")')();
        const nodeFs = await Function('return import("node:fs")')();
        const filePath = urlMod.fileURLToPath(urlOrPath);
        return new Uint8Array(nodeFs.readFileSync(filePath));
    }
    if (typeof fetch === 'function' &&
        (urlOrPath.startsWith('http://') ||
            urlOrPath.startsWith('https://') ||
            isBrowserContext())) {
        const resp = await fetch(urlOrPath);
        if (!resp.ok) {
            throw new Error(`Failed to fetch WASM binary '${urlOrPath}' (HTTP ${resp.status})`);
        }
        return new Uint8Array(await resp.arrayBuffer());
    }
    if (typeof globalThis.Bun !== 'undefined') {
        const bunFile = globalThis.Bun.file(urlOrPath);
        return new Uint8Array(await bunFile.arrayBuffer());
    }
    const nodeFs = await Function('return import("node:fs")')();
    return new Uint8Array(nodeFs.readFileSync(urlOrPath));
}
function buildImportObject(memory, extra) {
    const defaultOpencad = {
        field_alloc: () => 0,
        field_eval_scalar: () => 0.0,
        field_eval_vec3: () => { },
        cmd_write: () => { },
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
export async function loadKernelWasm(options = {}) {
    const initialPages = Math.max(128, Math.min(512, Math.round(options.initialMemoryPages ?? 128)));
    const maxPages = Math.max(initialPages, Math.min(8192, Math.round(options.maxMemoryPages ?? 4096)));
    let wantShared;
    if (options.memory) {
        wantShared = typeof SharedArrayBuffer === 'function' && options.memory.buffer instanceof SharedArrayBuffer;
    }
    else if (options.shared === true) {
        wantShared = true;
    }
    else if (options.shared === false) {
        wantShared = false;
    }
    else {
        wantShared = canUseSharedMemory();
    }
    let selectedSource;
    if (wantShared) {
        selectedSource = options.source;
        if (!selectedSource) {
            const nodePath = await resolveDefaultNodeWasmPath('cad_kernel.wasm');
            if (nodePath) {
                selectedSource = nodePath;
            }
            else {
                selectedSource = defaultRelativeWasmUrl('cad_kernel.wasm');
            }
        }
    }
    else {
        selectedSource = options.singleSource ?? deriveSingleSource(options.source);
        if (!selectedSource) {
            const nodePath = await resolveDefaultNodeWasmPath('cad_kernel_single.wasm');
            if (nodePath) {
                selectedSource = nodePath;
            }
            else if (options.source && (options.source instanceof Uint8Array || options.source instanceof ArrayBuffer || options.source instanceof WebAssembly.Module)) {
                selectedSource = options.source;
            }
            else {
                selectedSource = defaultRelativeWasmUrl('cad_kernel_single.wasm');
            }
        }
    }
    const memory = options.memory ??
        new WebAssembly.Memory({
            initial: initialPages,
            maximum: maxPages,
            shared: wantShared,
        });
    const importObj = buildImportObject(memory, options.imports);
    const loaded = await fetchOrReadWasmBytes(selectedSource);
    let module;
    let instance;
    if (loaded instanceof WebAssembly.Module) {
        module = loaded;
        instance = await WebAssembly.instantiate(module, importObj);
    }
    else {
        const res = await WebAssembly.instantiate(loaded.slice().buffer, importObj);
        module = res.module;
        instance = res.instance;
    }
    return {
        instance,
        module,
        exports: instance.exports,
        memory,
        shared: wantShared,
    };
}
/**
 * Legacy helper: loads and instantiates the cad_core WebAssembly binary across runtime environments.
 */
export async function loadCoreWasm(source, importObject = {}) {
    if (!source) {
        const nodePath = await resolveDefaultNodeWasmPath('cad_core.wasm');
        if (nodePath) {
            source = nodePath;
        }
        else {
            try {
                source = new URL('./cad_core.wasm', import.meta.url);
            }
            catch {
                source = 'cad_core.wasm';
            }
        }
    }
    const loaded = await fetchOrReadWasmBytes(source);
    let module;
    let instance;
    if (loaded instanceof WebAssembly.Module) {
        module = loaded;
        instance = await WebAssembly.instantiate(module, importObject);
    }
    else {
        const res = await WebAssembly.instantiate(loaded.slice().buffer, importObject);
        module = res.module;
        instance = res.instance;
    }
    return {
        instance,
        module,
        exports: instance.exports,
    };
}
//# sourceMappingURL=loader.js.map