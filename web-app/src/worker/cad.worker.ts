/**
 * @file cad.worker.ts
 * Pure URL-Loaded SDK Reference Client running inside an ES Module Web Worker.
 *
 * Canonical 4-stage pipeline:
 *   initialize(config?) -> cdml(source, opts?) -> exports.* -> clear()
 *
 * Memory Guard (Gate 4):
 *   Contains EXACTLY ONE shared WebAssembly memory allocation.
 *   When `crossOriginIsolated` is true, that exact instance is passed into
 *   `sdk.OpenCad.initialize({ wasm: { memory } })` (zero duplicate allocation).
 *   When `crossOriginIsolated` is false, zero shared memory is allocated and the
 *   SDK loads `cad_kernel_single.wasm` with `{ shared: false }`.
 */

import { OPENCAD_CONFIG } from '../config/opencadConfig';

interface SdkModelLike {
  status: number;
  diagnostic: { raw?: string; message?: string; code?: number; name?: string; element_id?: string; line?: number; fix_hint?: string };
  exports: {
    toThreeData(): any;
    check(): any;
    materials(): any;
    probe(id: string): number;
    probeTriangle(triIndex: number): any;
    evalTelemetry(): any;
    toStep(): string;
    toStl(opts?: { binary?: boolean }): Uint8Array | string;
    toImage(opts?: Record<string, any>): Uint8Array;
    toVector(opts?: Record<string, any>): Promise<string | Uint8Array>;
    toSection(opts?: Record<string, any>): string | Uint8Array | { res: number; halfU: number; halfV: number; maxAbs: number; values: Float32Array };
    extractPartEdges(edgeMask?: number, viewDir?: [number, number, number]): Float32Array;
    sectionViews(): any[];
  };
  setVar(id: string, value: number): number;
}

interface SdkSessionLike {
  memory: WebAssembly.Memory;
  memoryMode: 'SAB' | 'Single';
  evalCount: number;
  effectiveConfig(): Record<string, any>;
  autofix(source: string): string;
  cdml(source: string, opts?: Record<string, any>): SdkModelLike;
  clear(): void;
  dispose(): void;
}

interface MeshSnapshot {
  positions: Float32Array<ArrayBuffer>;
  normals: Float32Array<ArrayBuffer>;
  indices: Uint32Array<ArrayBuffer>;
  edgeVertices: Float32Array<ArrayBuffer>;
  vertexCount: number;
  triangleCount: number;
  solidId?: number;
  instanceTemplates?: Array<{
    positions: Float32Array<ArrayBuffer>;
    normals: Float32Array<ArrayBuffer>;
    indices: Uint32Array<ArrayBuffer>;
    instances: Float32Array<ArrayBuffer>;
  }>;
  bbox?: Float64Array<ArrayBuffer>;
}

// Single Gate 4 SharedArrayBuffer allocation — ONLY created when crossOriginIsolated is true.
function allocateSingleSharedMemory(): WebAssembly.Memory | null {
  if (typeof SharedArrayBuffer !== 'function' || (self as any).crossOriginIsolated !== true) {
    return null;
  }
  return new WebAssembly.Memory({
    initial: OPENCAD_CONFIG.wasm.initialMemoryPages,
    maximum: OPENCAD_CONFIG.wasm.maxMemoryPages,
    shared: true,
  });
}

let sharedWasmMemory: WebAssembly.Memory | null = null;
let sdkSession: SdkSessionLike | null = null;
let sdkModel: SdkModelLike | null = null;
let sdkInitPromise: Promise<SdkSessionLike | null> | null = null;
let canaryInstance: WebAssembly.Instance | null = null;

let configuredSdkUrl: string = '';
let configuredWasmUrl: string = '';
let configuredWasmSingleUrl: string = '';
let configuredCanaryUrl: string = '';
let activeKernelConfig: Record<string, any> | undefined = undefined;
let lastEvaluatedXml: string = '';
let lastEvaluatedImports: Record<string, string> | undefined = undefined;
let lastEvaluatedFields: any[] | undefined = undefined;
let lastRunCanary: boolean = false;
let lastActiveProbeIds: string[] = [];
let cachedInstanceMeshForStl: MeshSnapshot | null = null;

self.addEventListener('error', (e: ErrorEvent) => {
  const detail = e.message || (e.error ? e.error.message : '') || 'Unknown worker error';
  console.error(`[cad.worker] Uncaught worker error: ${detail}`, e.error || e);
});

self.addEventListener('unhandledrejection', (e: PromiseRejectionEvent) => {
  const reason = e.reason ? (e.reason.message || String(e.reason)) : 'Unknown rejection';
  console.error(`[cad.worker] Unhandled promise rejection in worker: ${reason}`, e.reason);
});

function resolveWorkerDefaultUrl(rel: string): string {
  try {
    // Worker bundles live in `<base>/assets/cad.worker-*.js`; default assets sit in `<base>/`.
    const base = new URL('../', self.location.href);
    return new URL(rel, base).href;
  } catch {
    return rel;
  }
}

function getEffectiveMemoryMode(): 'SAB' | 'Single' {
  if (sdkSession) return sdkSession.memoryMode;
  return typeof SharedArrayBuffer === 'function' && (self as any).crossOriginIsolated === true ? 'SAB' : 'Single';
}

async function ensureCanary(mem: WebAssembly.Memory): Promise<WebAssembly.Instance | null> {
  if (canaryInstance) return canaryInstance;
  const candidates = [
    configuredCanaryUrl,
    resolveWorkerDefaultUrl('ext_field_canary.wasm'),
    '/ext_field_canary.wasm',
  ].filter(Boolean);
  for (const url of [...new Set(candidates)]) {
    try {
      const resp = await fetch(url, { cache: 'no-cache' });
      if (!resp.ok) continue;
      const buf = await resp.arrayBuffer();
      const mod = await WebAssembly.compile(buf);
      canaryInstance = await WebAssembly.instantiate(mod, {
        env: { memory: mem },
        opencad: {
          field_alloc: () => 0,
          field_eval_scalar: () => 0.0,
          field_eval_vec3: () => {},
          cmd_write: () => {},
        },
      });
      return canaryInstance;
    } catch {
      // try next candidate
    }
  }
  return null;
}

async function ensureSdkSession(
  kernelCfg?: Record<string, any>,
  forceReinit = false
): Promise<SdkSessionLike | null> {
  if (forceReinit) {
    if (sdkSession) {
      sdkSession.clear();
      sdkSession.dispose();
      sdkSession = null;
      sdkModel = null;
    }
    sdkInitPromise = null;
    activeKernelConfig = kernelCfg;
  }
  if (sdkSession) return sdkSession;
  if (sdkInitPromise) return sdkInitPromise;

  sdkInitPromise = (async () => {
    const sdkUrl = configuredSdkUrl || resolveWorkerDefaultUrl('sdk/opencad.mjs');
    const wasmUrl = configuredWasmUrl || resolveWorkerDefaultUrl('cad_kernel.wasm');
    const wasmSingleUrl = configuredWasmSingleUrl || resolveWorkerDefaultUrl('cad_kernel_single.wasm');

    const sdkMod = await import(/* @vite-ignore */ sdkUrl);
    if (typeof sdkMod?.OpenCad?.initialize !== 'function') {
      throw new Error(`Loaded SDK module does not export OpenCad.initialize: ${sdkUrl}`);
    }

    const canSab = typeof SharedArrayBuffer === 'function' && (self as any).crossOriginIsolated === true;
    let wasmOptions: Record<string, any>;
    if (canSab) {
      if (!sharedWasmMemory) {
        sharedWasmMemory = allocateSingleSharedMemory();
        (self as any).__openCadSharedMemory = sharedWasmMemory;
      }
      wasmOptions = {
        source: wasmUrl,
        memory: sharedWasmMemory,
      };
    } else {
      wasmOptions = {
        source: wasmUrl,
        singleSource: wasmSingleUrl,
        shared: false,
      };
    }

    const session = (await sdkMod.OpenCad.initialize({
      wasm: wasmOptions,
      kernel: activeKernelConfig,
    })) as SdkSessionLike;
    sdkSession = session;
    return session;
  })();

  try {
    const res = await sdkInitPromise;
    if (!res) sdkInitPromise = null;
    return res;
  } catch (err) {
    sdkInitPromise = null;
    throw err;
  }
}

function parseVarsFromXml(xml: string) {
  const vars: Array<{ id: string; value: number; min?: number; max?: number; unit?: string; isPublic: boolean }> = [];
  for (const m of xml.matchAll(/<var\s+([^>]+)\/>/g)) {
    const attrs = m[1];
    const idMatch = attrs.match(/id="([^"]+)"/);
    const valMatch = attrs.match(/value="([^"]+)"/);
    if (!idMatch || !valMatch) continue;
    const varId = idMatch[1];
    const minMatch = attrs.match(/min="([^"]+)"/);
    const maxMatch = attrs.match(/max="([^"]+)"/);
    const unitMatch = attrs.match(/unit="([^"]+)"/);
    const publicMatch = attrs.match(/public="([^"]+)"/);
    const privateMatch = attrs.match(/private="([^"]+)"/);
    const accessMatch = attrs.match(/access="([^"]+)"/);
    let isPublic = !varId.startsWith('_');
    if (privateMatch && (privateMatch[1] === 'true' || privateMatch[1] === '1')) isPublic = false;
    if (publicMatch && (publicMatch[1] === 'false' || publicMatch[1] === '0')) isPublic = false;
    if (accessMatch && accessMatch[1].toLowerCase() === 'private') isPublic = false;
    vars.push({
      id: varId,
      value: parseFloat(valMatch[1]),
      min: minMatch ? parseFloat(minMatch[1]) : undefined,
      max: maxMatch ? parseFloat(maxMatch[1]) : undefined,
      unit: unitMatch ? unitMatch[1] : undefined,
      isPublic,
    });
  }
  return vars;
}

function parseProbesFromXml(xml: string): string[] {
  const probes: string[] = [];
  for (const m of xml.matchAll(/<probe\s+([^>]+)\/>/g)) {
    const idMatch = m[1].match(/id="([^"]+)"/);
    if (idMatch) probes.push(idMatch[1]);
  }
  return probes;
}

function parseExportsFromXml(xml: string): string[] {
  const exportsList: string[] = [];
  const blockMatch = xml.match(/<exports>([\s\S]*?)<\/exports>/);
  if (blockMatch) {
    for (const m of blockMatch[1].matchAll(/<(step|stl|3mf)\b/gi)) {
      const fmt = m[1].toLowerCase();
      if (!exportsList.includes(fmt)) exportsList.push(fmt);
    }
  }
  return exportsList;
}

function toUnsharedSnapshot(threeData: any): MeshSnapshot | null {
  if (!threeData) return null;
  const positions = new Float32Array(threeData.positions.slice());
  const normals = new Float32Array(threeData.normals.slice());
  const indices = new Uint32Array(threeData.indices.slice());
  const edgeVertices = new Float32Array((threeData.edgeVertices || new Float32Array(0)).slice());
  const instanceTemplates = Array.isArray(threeData.instanceTemplates)
    ? threeData.instanceTemplates.map((t: any) => ({
        positions: new Float32Array(t.positions.slice()),
        normals: new Float32Array(t.normals.slice()),
        indices: new Uint32Array(t.indices.slice()),
        instances: new Float32Array(t.instances.slice()),
      }))
    : undefined;
  const bbox = threeData.bbox ? new Float64Array(threeData.bbox) : undefined;
  return {
    positions,
    normals,
    indices,
    edgeVertices,
    vertexCount: threeData.vertexCount ?? positions.length / 3,
    triangleCount: threeData.triangleCount ?? indices.length / 3,
    solidId: threeData.solidId,
    instanceTemplates,
    bbox,
  };
}

function buildBinaryStlFromMesh(mesh: MeshSnapshot): Uint8Array<ArrayBuffer> {
  const triCount = Math.floor(mesh.indices.length / 3);
  const out = new ArrayBuffer(84 + triCount * 50);
  const dv = new DataView(out);
  dv.setUint32(80, triCount, true);
  let off = 84;
  for (let t = 0; t < triCount; t++) {
    const i0 = mesh.indices[t * 3] * 3;
    const i1 = mesh.indices[t * 3 + 1] * 3;
    const i2 = mesh.indices[t * 3 + 2] * 3;
    const ax = mesh.positions[i0], ay = mesh.positions[i0 + 1], az = mesh.positions[i0 + 2];
    const bx = mesh.positions[i1], by = mesh.positions[i1 + 1], bz = mesh.positions[i1 + 2];
    const cx = mesh.positions[i2], cy = mesh.positions[i2 + 1], cz = mesh.positions[i2 + 2];
    const ux = bx - ax, uy = by - ay, uz = bz - az;
    const vx = cx - ax, vy = cy - ay, vz = cz - az;
    let nx = uy * vz - uz * vy, ny = uz * vx - ux * vz, nz = ux * vy - uy * vx;
    const nl = Math.hypot(nx, ny, nz) || 1;
    nx /= nl; ny /= nl; nz /= nl;
    dv.setFloat32(off, nx, true); dv.setFloat32(off + 4, ny, true); dv.setFloat32(off + 8, nz, true);
    dv.setFloat32(off + 12, ax, true); dv.setFloat32(off + 16, ay, true); dv.setFloat32(off + 20, az, true);
    dv.setFloat32(off + 24, bx, true); dv.setFloat32(off + 28, by, true); dv.setFloat32(off + 32, bz, true);
    dv.setFloat32(off + 36, cx, true); dv.setFloat32(off + 40, cy, true); dv.setFloat32(off + 44, cz, true);
    off += 50;
  }
  return new Uint8Array(out);
}

function packMeshTransfer(mesh: MeshSnapshot): { wire: Record<string, any>; transfer: Transferable[] } {
  const transfer: Transferable[] = [
    mesh.positions.buffer,
    mesh.normals.buffer,
    mesh.indices.buffer,
    mesh.edgeVertices.buffer,
  ];
  const wireTemplates = mesh.instanceTemplates?.map((tpl) => {
    transfer.push(tpl.positions.buffer, tpl.normals.buffer, tpl.indices.buffer, tpl.instances.buffer);
    return {
      positions: tpl.positions.buffer,
      normals: tpl.normals.buffer,
      indices: tpl.indices.buffer,
      instances: tpl.instances.buffer,
    };
  });
  if (mesh.bbox) transfer.push(mesh.bbox.buffer);
  return {
    wire: {
      positions: mesh.positions.buffer,
      normals: mesh.normals.buffer,
      indices: mesh.indices.buffer,
      edgeVertices: mesh.edgeVertices.buffer,
      vertexCount: mesh.vertexCount,
      triangleCount: mesh.triangleCount,
      solidId: mesh.solidId,
      instanceTemplates: wireTemplates,
      bbox: mesh.bbox?.buffer,
    },
    transfer,
  };
}

function readModelMeta(model: SdkModelLike, probeIds: string[]) {
  const probes: Record<string, number> = {};
  for (const pid of probeIds) {
    try {
      probes[pid] = model.exports.probe(pid);
    } catch {
      // probe missing or not evaluated
    }
  }
  let materials: any = null;
  try {
    materials = model.exports.materials();
  } catch {
    materials = null;
  }
  let telemetry: any = null;
  try {
    telemetry = model.exports.evalTelemetry();
  } catch {
    telemetry = null;
  }
  return { probes, materials, telemetry };
}

self.onmessage = async (e: MessageEvent) => {
  const data = e.data;
  if (!data || typeof data !== 'object') return;

  try {
    if (data.type === 'INIT_SDK' || data.type === 'INIT_CONFIG') {
      const reqId = data.requestId ?? 0;
      if (data.sdkUrl) configuredSdkUrl = data.sdkUrl;
      if (data.wasmUrl) configuredWasmUrl = data.wasmUrl;
      if (data.wasmSingleUrl) configuredWasmSingleUrl = data.wasmSingleUrl;
      if (data.canaryUrl) configuredCanaryUrl = data.canaryUrl;
      const forceReinit = Boolean(data.kernelConfig || data.forceReinit);
      const t0 = performance.now();
      const session = await ensureSdkSession(data.kernelConfig, forceReinit);
      if (data.type === 'INIT_SDK') {
        self.postMessage({
          type: 'SDK_INITIALIZED',
          requestId: reqId,
          ok: Boolean(session),
          memoryMode: getEffectiveMemoryMode(),
          effectiveConfig: session ? session.effectiveConfig() : null,
          evalCount: session ? session.evalCount : 0,
          elapsedMs: performance.now() - t0,
        });
      }
      return;
    }

    if (data.type === 'CDML_CLEAR') {
      const reqId = data.requestId ?? 0;
      if (sdkSession) sdkSession.clear();
      sdkModel = null;
      cachedInstanceMeshForStl = null;
      self.postMessage({
        type: 'CDML_CLEARED',
        requestId: reqId,
        status: 0,
        memoryMode: getEffectiveMemoryMode(),
        evalCount: sdkSession ? sdkSession.evalCount : 0,
      });
      return;
    }

    if (data.type === 'CDML_AUTOFIX') {
      const reqId = data.requestId ?? 0;
      const session = await ensureSdkSession();
      if (!session) {
        self.postMessage({ type: 'CDML_AUTOFIXED', requestId: reqId, fixed: data.source || '', changed: false });
        return;
      }
      const fixed = session.autofix(String(data.source ?? ''));
      self.postMessage({
        type: 'CDML_AUTOFIXED',
        requestId: reqId,
        fixed,
        changed: fixed !== data.source,
      });
      return;
    }

    if (data.type === 'CDML_GET_EVAL_COUNT') {
      const reqId = data.requestId ?? 0;
      self.postMessage({
        type: 'CDML_EVAL_COUNT',
        requestId: reqId,
        evalCount: sdkSession ? sdkSession.evalCount : 0,
        memoryMode: getEffectiveMemoryMode(),
      });
      return;
    }

    if (data.type === 'CDML_RECONFIGURE') {
      const reqId = data.requestId ?? 0;
      const session = await ensureSdkSession(data.kernelConfig, true);
      if (!session) {
        self.postMessage({
          type: 'CDML_EVALUATED',
          requestId: reqId,
          status: -1,
          diagnostic: 'OpenCad.initialize failed',
          mesh: null,
          vars: [],
          probes: {},
          exports: [],
          memoryMode: getEffectiveMemoryMode(),
          evalCount: 0,
        });
        return;
      }
      if (!lastEvaluatedXml) {
        self.postMessage({
          type: 'CDML_EVALUATED',
          requestId: reqId,
          status: 0,
          diagnostic: '',
          mesh: null,
          vars: [],
          probes: {},
          exports: [],
          memoryMode: session.memoryMode,
          evalCount: session.evalCount,
        });
        return;
      }
      data.type = 'CDML_EVAL';
      data.xml = lastEvaluatedXml;
      data.imports = lastEvaluatedImports;
      data.fields = lastEvaluatedFields;
      data.runCanary = lastRunCanary;
    }

    if (data.type === 'CDML_EVAL') {
      const reqId = data.requestId ?? 0;
      const t0 = performance.now();
      lastEvaluatedXml = data.xml;
      lastEvaluatedImports = data.imports;
      lastEvaluatedFields = data.fields;
      lastRunCanary = Boolean(data.runCanary);

      const session = await ensureSdkSession();
      if (!session) {
        self.postMessage({
          type: 'CDML_EVALUATED',
          requestId: reqId,
          status: -1,
          diagnostic: 'OpenCAD SDK failed to initialize',
          mesh: null,
          vars: [],
          probes: {},
          exports: [],
          memoryMode: getEffectiveMemoryMode(),
          evalCount: 0,
        });
        return;
      }

      session.clear();
      sdkModel = null;
      const buildOpts: Record<string, any> = {
        imports: data.imports,
        fields: data.fields,
      };
      let model = session.cdml(data.xml, buildOpts);

      if (model.status !== 0) {
        const diag = model.diagnostic.raw || model.diagnostic.message || `CDML Error 0x${model.status.toString(16)}`;
        self.postMessage({
          type: 'CDML_EVALUATED',
          requestId: reqId,
          status: model.status,
          diagnostic: diag,
          mesh: null,
          vars: [],
          probes: {},
          exports: [],
          materials: null,
          telemetry: null,
          memoryMode: session.memoryMode,
          evalCount: session.evalCount,
          elapsedMs: performance.now() - t0,
        });
        return;
      }

      if (data.runCanary && session.memoryMode === 'SAB') {
        const canary = await ensureCanary(session.memory);
        if (canary && typeof (canary.exports as any).extension_tick === 'function') {
          (canary.exports as any).extension_tick(16.0);
          model = session.cdml(data.xml, buildOpts);
        }
      }

      sdkModel = model;
      const noticeDiag = model.diagnostic.raw || '';
      const threeData = model.exports.toThreeData();
      const mesh = toUnsharedSnapshot(threeData);
      cachedInstanceMeshForStl =
        mesh && mesh.instanceTemplates && mesh.instanceTemplates.length > 0
          ? {
              ...mesh,
              positions: mesh.positions.slice(),
              normals: mesh.normals.slice(),
              indices: mesh.indices.slice(),
              edgeVertices: mesh.edgeVertices.slice(),
              instanceTemplates: mesh.instanceTemplates.map((t) => ({
                positions: t.positions.slice(),
                normals: t.normals.slice(),
                indices: t.indices.slice(),
                instances: t.instances.slice(),
              })),
              bbox: mesh.bbox ? mesh.bbox.slice() : undefined,
            }
          : null;

      const vars = parseVarsFromXml(data.xml);
      const probeIds = parseProbesFromXml(data.xml);
      lastActiveProbeIds = probeIds;
      const { probes, materials, telemetry } = readModelMeta(model, probeIds);
      const exportsList = parseExportsFromXml(data.xml);

      if (mesh) {
        const { wire, transfer } = packMeshTransfer(mesh);
        self.postMessage(
          {
            type: 'CDML_EVALUATED',
            requestId: reqId,
            status: 0,
            diagnostic: noticeDiag,
            mesh: wire,
            vars,
            probes,
            exports: exportsList,
            materials,
            telemetry,
            memoryMode: session.memoryMode,
            evalCount: session.evalCount,
            elapsedMs: performance.now() - t0,
          },
          transfer
        );
      } else {
        self.postMessage({
          type: 'CDML_EVALUATED',
          requestId: reqId,
          status: 0,
          diagnostic: noticeDiag,
          mesh: null,
          vars,
          probes,
          exports: exportsList,
          materials,
          telemetry,
          memoryMode: session.memoryMode,
          evalCount: session.evalCount,
          elapsedMs: performance.now() - t0,
        });
      }
      return;
    }

    if (data.type === 'CDML_SET_VAR') {
      const reqId = data.requestId ?? 0;
      const t0 = performance.now();
      const session = await ensureSdkSession();
      if (!session || !sdkModel) {
        self.postMessage({
          type: 'CDML_VAR_UPDATED',
          requestId: reqId,
          status: -1,
          diagnostic: 'No active OpenCAD model — run cdml() first',
          mesh: null,
          probes: {},
          memoryMode: getEffectiveMemoryMode(),
          evalCount: session ? session.evalCount : 0,
        });
        return;
      }

      const status = sdkModel.setVar(data.varId, data.value);
      if (status !== 0) {
        const diag = sdkModel.diagnostic.raw || sdkModel.diagnostic.message || `CDML Error 0x${status.toString(16)}`;
        self.postMessage({
          type: 'CDML_VAR_UPDATED',
          requestId: reqId,
          status,
          diagnostic: diag,
          mesh: null,
          probes: {},
          memoryMode: session.memoryMode,
          evalCount: session.evalCount,
          elapsedMs: performance.now() - t0,
        });
        return;
      }

      const threeData = sdkModel.exports.toThreeData();
      const mesh = toUnsharedSnapshot(threeData);
      const requestedProbes = data.probeIds as string[] | undefined;
      const probeIds = requestedProbes && requestedProbes.length > 0 ? requestedProbes : lastActiveProbeIds;
      const { probes, materials, telemetry } = readModelMeta(sdkModel, probeIds);

      if (mesh) {
        const { wire, transfer } = packMeshTransfer(mesh);
        self.postMessage(
          {
            type: 'CDML_VAR_UPDATED',
            requestId: reqId,
            status: 0,
            diagnostic: sdkModel.diagnostic.raw || '',
            mesh: wire,
            probes,
            materials,
            telemetry,
            memoryMode: session.memoryMode,
            evalCount: session.evalCount,
            elapsedMs: performance.now() - t0,
          },
          transfer
        );
      } else {
        self.postMessage({
          type: 'CDML_VAR_UPDATED',
          requestId: reqId,
          status: 0,
          diagnostic: sdkModel.diagnostic.raw || '',
          mesh: null,
          probes,
          materials,
          telemetry,
          memoryMode: session.memoryMode,
          evalCount: session.evalCount,
          elapsedMs: performance.now() - t0,
        });
      }
      return;
    }

    if (data.type === 'CDML_PROBE_TRIANGLE') {
      const reqId = data.requestId ?? 0;
      const probe = sdkModel && sdkModel.status === 0 ? sdkModel.exports.probeTriangle(data.triIndex >>> 0) : null;
      self.postMessage({
        type: 'CDML_TRIANGLE_PROBED',
        requestId: reqId,
        probe,
        evalCount: sdkSession ? sdkSession.evalCount : 0,
      });
      return;
    }

    if (data.type === 'CDML_GET_MATERIALS') {
      const reqId = data.requestId ?? 0;
      const materials = sdkModel && sdkModel.status === 0 ? sdkModel.exports.materials() : null;
      self.postMessage({
        type: 'CDML_MATERIALS_READY',
        requestId: reqId,
        materials,
        evalCount: sdkSession ? sdkSession.evalCount : 0,
      });
      return;
    }

    if (data.type === 'CDML_EXPORT_STEP') {
      const reqId = data.requestId ?? 0;
      const stepStr = sdkModel && sdkModel.status === 0 ? sdkModel.exports.toStep() : '';
      self.postMessage({
        type: 'CDML_STEP_EXPORTED',
        requestId: reqId,
        stepStr,
        evalCount: sdkSession ? sdkSession.evalCount : 0,
      });
      return;
    }

    if (data.type === 'CDML_EXPORT_STL') {
      const reqId = data.requestId ?? 0;
      let stlBuf: Uint8Array<ArrayBuffer> = new Uint8Array(new ArrayBuffer(0));
      if (sdkModel && sdkModel.status === 0) {
        const raw = sdkModel.exports.toStl({ binary: true });
        if (raw instanceof Uint8Array && raw.length > 0) {
          stlBuf = new Uint8Array(raw.slice().buffer);
        } else if (cachedInstanceMeshForStl) {
          stlBuf = buildBinaryStlFromMesh(cachedInstanceMeshForStl);
        }
      }
      self.postMessage(
        {
          type: 'CDML_STL_EXPORTED',
          requestId: reqId,
          stlBuf: stlBuf.buffer,
          evalCount: sdkSession ? sdkSession.evalCount : 0,
        },
        [stlBuf.buffer]
      );
      return;
    }

    if (data.type === 'CDML_EXTRACT_PART_EDGES') {
      const reqId = data.requestId ?? 0;
      const mask = (data.edgeMask ?? 0x0F) >>> 0;
      const vd: [number, number, number] = Array.isArray(data.viewDir)
        ? [data.viewDir[0], data.viewDir[1], data.viewDir[2]]
        : [1, 1, 1];
      const edges =
        sdkModel && sdkModel.status === 0 ? sdkModel.exports.extractPartEdges(mask, vd) : new Float32Array(0);
      self.postMessage({ type: 'CDML_PART_EDGES_EXTRACTED', requestId: reqId, edgeBuf: edges.buffer }, [edges.buffer]);
      return;
    }

    if (data.type === 'CDML_EXPORT_SVG' || data.type === 'CDML_EXPORT_DXF') {
      const reqId = data.requestId ?? 0;
      const isSvg = data.type === 'CDML_EXPORT_SVG';
      const respType = isSvg ? 'CDML_SVG_EXPORTED' : 'CDML_DXF_EXPORTED';
      if (!sdkModel || sdkModel.status !== 0) {
        self.postMessage({ type: respType, requestId: reqId, text: '', evalCount: sdkSession ? sdkSession.evalCount : 0 });
        return;
      }
      const presetNames = ['front', 'top', 'right', 'iso'] as const;
      const viewPreset =
        typeof data.viewPreset === 'number' ? presetNames[data.viewPreset] ?? 'iso' : String(data.viewPreset || 'iso');
      const hasCustom = Array.isArray(data.cameraDir) && Array.isArray(data.cameraUp);
      let text = '';
      try {
        const out = await sdkModel.exports.toVector({
          format: isSvg ? 'svg' : 'dxf',
          view: viewPreset,
          dir: hasCustom ? [data.cameraDir[0], data.cameraDir[1], data.cameraDir[2]] : undefined,
          up: hasCustom ? [data.cameraUp[0], data.cameraUp[1], data.cameraUp[2]] : undefined,
          hidden: Boolean(data.includeHidden),
          edgeMask: data.edgeMask ? data.edgeMask >>> 0 : undefined,
        });
        text = typeof out === 'string' ? out : '';
      } catch {
        text = '';
      }
      self.postMessage({ type: respType, requestId: reqId, text, evalCount: sdkSession ? sdkSession.evalCount : 0 });
      return;
    }

    if (data.type === 'CDML_RENDER_IMAGE') {
      const reqId = data.requestId ?? 0;
      if (!sdkModel || sdkModel.status !== 0) {
        const empty = new Uint8Array(0);
        self.postMessage({ type: 'CDML_IMAGE_RENDERED', requestId: reqId, imageBuf: empty.buffer }, [empty.buffer]);
        return;
      }
      const presetNames = ['front', 'top', 'right', 'iso'] as const;
      const viewPreset =
        typeof data.viewPreset === 'number' ? presetNames[data.viewPreset] ?? 'iso' : String(data.viewPreset || 'iso');
      const fmtNames = ['ppm', 'bmp', 'png'] as const;
      const format = fmtNames[data.formatId ?? 2] ?? 'png';
      const flags = (data.flags ?? 0x06) >>> 0;
      const hasCustom = Array.isArray(data.cameraDir) && Array.isArray(data.cameraUp);
      let imgBuf: Uint8Array<ArrayBuffer> = new Uint8Array(new ArrayBuffer(0));
      try {
        const rawImg = sdkModel.exports.toImage({
          format,
          view: viewPreset,
          dir: hasCustom ? [data.cameraDir[0], data.cameraDir[1], data.cameraDir[2]] : undefined,
          up: hasCustom ? [data.cameraUp[0], data.cameraUp[1], data.cameraUp[2]] : undefined,
          width: (data.width ?? 1024) >>> 0,
          height: (data.height ?? 768) >>> 0,
          hidden: (flags & 0x01) !== 0,
          shaded: (flags & 0x02) !== 0,
          centerlines: (flags & 0x04) !== 0,
          highlightOpen: (flags & 0x08) !== 0,
          highlightBackfaces: (flags & 0x10) !== 0,
          edgeMask: data.edgeMask ? data.edgeMask >>> 0 : undefined,
        });
        imgBuf = new Uint8Array(rawImg.slice().buffer);
      } catch {
        imgBuf = new Uint8Array(new ArrayBuffer(0));
      }
      self.postMessage(
        {
          type: 'CDML_IMAGE_RENDERED',
          requestId: reqId,
          imageBuf: imgBuf.buffer,
          evalCount: sdkSession ? sdkSession.evalCount : 0,
        },
        [imgBuf.buffer]
      );
      return;
    }

    if (data.type === 'CDML_SECTION_VIEWS') {
      const reqId = data.requestId ?? 0;
      const sectionViews = sdkModel && sdkModel.status === 0 ? sdkModel.exports.sectionViews() : [];
      self.postMessage({ type: 'CDML_SECTION_VIEWS_READY', requestId: reqId, sectionViews });
      return;
    }

    if (data.type === 'CDML_SECTION_SLICE_VECTOR') {
      const reqId = data.requestId ?? 0;
      if (!sdkModel || sdkModel.status !== 0) {
        self.postMessage({ type: 'CDML_SECTION_VECTOR_EXPORTED', requestId: reqId, text: '' });
        return;
      }
      let text = '';
      try {
        const res = sdkModel.exports.toSection({
          format: data.format === 'dxf' ? 'dxf' : 'svg',
          origin: Array.isArray(data.origin) ? [data.origin[0], data.origin[1], data.origin[2]] : [0, 0, 0],
          normal: Array.isArray(data.normal) ? [data.normal[0], data.normal[1], data.normal[2]] : [0, 0, 1],
          hatchSpacing: Number(data.hatchSpacing ?? 2.0),
          hatchAngle: Number(data.hatchAngle ?? 45.0),
          background: data.background !== false,
        });
        text = typeof res === 'string' ? res : '';
      } catch {
        text = '';
      }
      self.postMessage({
        type: 'CDML_SECTION_VECTOR_EXPORTED',
        requestId: reqId,
        text,
        evalCount: sdkSession ? sdkSession.evalCount : 0,
      });
      return;
    }

    if (data.type === 'CDML_SECTION_IMAGE' || data.type === 'CDML_CUTAWAY_IMAGE') {
      const reqId = data.requestId ?? 0;
      const mode = data.type === 'CDML_CUTAWAY_IMAGE' ? 'cutaway3d' : '2d';
      const respType = data.type === 'CDML_CUTAWAY_IMAGE' ? 'CDML_CUTAWAY_IMAGE_READY' : 'CDML_SECTION_IMAGE_READY';
      if (!sdkModel || sdkModel.status !== 0) {
        const empty = new Uint8Array(0);
        self.postMessage({ type: respType, requestId: reqId, imageBuf: empty.buffer }, [empty.buffer]);
        return;
      }
      let imgBuf: Uint8Array<ArrayBuffer> = new Uint8Array(new ArrayBuffer(0));
      try {
        const raw = sdkModel.exports.toSection({
          format: 'png',
          mode,
          origin: Array.isArray(data.origin) ? [data.origin[0], data.origin[1], data.origin[2]] : [0, 0, 0],
          normal: Array.isArray(data.normal) ? [data.normal[0], data.normal[1], data.normal[2]] : [0, 0, 1],
          hatchSpacing: Number(data.hatchSpacing ?? 2.0),
          hatchAngle: Number(data.hatchAngle ?? 45.0),
          background: data.background !== false,
          width: (data.width ?? 640) >>> 0,
          height: (data.height ?? 480) >>> 0,
          dir: Array.isArray(data.cameraDir) ? [data.cameraDir[0], data.cameraDir[1], data.cameraDir[2]] : undefined,
          up: Array.isArray(data.cameraUp) ? [data.cameraUp[0], data.cameraUp[1], data.cameraUp[2]] : undefined,
          view: data.viewPreset || 'iso',
        });
        if (raw instanceof Uint8Array && raw.length > 0) {
          imgBuf = new Uint8Array(raw.slice().buffer);
        }
      } catch {
        imgBuf = new Uint8Array(new ArrayBuffer(0));
      }
      self.postMessage(
        {
          type: respType,
          requestId: reqId,
          imageBuf: imgBuf.buffer,
          evalCount: sdkSession ? sdkSession.evalCount : 0,
        },
        [imgBuf.buffer]
      );
      return;
    }

    if (data.type === 'CDML_EVAL_SDF_SLICE') {
      const reqId = data.requestId ?? 0;
      if (!sdkModel || sdkModel.status !== 0) {
        const empty = new Float32Array(0);
        self.postMessage({ type: 'CDML_SDF_SLICE_EVALUATED', requestId: reqId, gridBuf: empty.buffer }, [empty.buffer]);
        return;
      }
      let grid = new Float32Array(0);
      try {
        const sdf = sdkModel.exports.toSection({
          format: 'sdf',
          origin: Array.isArray(data.origin) ? [data.origin[0], data.origin[1], data.origin[2]] : [0, 0, 0],
          normal: Array.isArray(data.normal) ? [data.normal[0], data.normal[1], data.normal[2]] : [0, 0, 1],
          halfU: Number(data.halfU ?? 20.0),
          halfV: Number(data.halfV ?? 20.0),
          res: (data.gridRes ?? 64) >>> 0,
        }) as { res: number; halfU: number; halfV: number; maxAbs: number; values: Float32Array };
        grid = new Float32Array(4 + sdf.values.length);
        grid[0] = sdf.res;
        grid[1] = sdf.halfU;
        grid[2] = sdf.halfV;
        grid[3] = sdf.maxAbs;
        grid.set(sdf.values, 4);
      } catch {
        grid = new Float32Array(0);
      }
      self.postMessage({ type: 'CDML_SDF_SLICE_EVALUATED', requestId: reqId, gridBuf: grid.buffer }, [grid.buffer]);
      return;
    }
  } catch (err: any) {
    console.error('[cad.worker] Message handling error:', err);
    self.postMessage({
      type: 'ERROR',
      requestId: data.requestId ?? 0,
      error: String(err?.message || err),
    });
  }
};
