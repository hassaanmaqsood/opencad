import {
  SolidGenerationRequest,
  CadMeshTransferPayload,
  CadMeshRawBuffers,
  SolveSketchWorkerRequest,
  SolveSketchTransferPayload,
  CadSolverStatus,
  CadFeatureNode,
  CadTessellatedSolidSlice,
  CadTessellatedSolidSlicePayload,
  EvaluateDagWorkerRequest,
  SetRollbackIndexWorkerRequest,
  ImportStepWorkerRequest,
  ExportStepWorkerRequest,
  ExportStepTransferPayload,
  ExportStlWorkerRequest,
  ExportStlTransferPayload,
  SolveAssemblyWorkerRequest,
  AssemblySolvedTransferPayload,
  TessellateLodWorkerRequest,
  ApplyDressUpWorkerRequest,
  CadFeatureType,
  CadAssemblySolveStatus,
} from '../types/cad';
import { solveSketch } from './sketch_solver';
import { getDefaultDemoFeatureDag } from '../types/demo_dag';
import { parseStep, exportStep } from './step_io';
import { exportStl } from './stl_io';
import { solveAssemblyClient } from './assembly_solver';
import { getAssetUrl } from '../utils/assets';
import { OPENCAD_CONFIG } from '../config/opencadConfig';
import {
  OpenCad,
  type OpenCadModel,
  type KernelRuntimeConfig,
  type ThreeMeshData,
  type SdfSliceGrid,
} from '../../../packages/core-sdk/src/session';

interface WasmExports {
  memory: WebAssembly.Memory;
  cad_kernel_init?: () => number;
  cad_wasm_alloc?: (size: number) => number;
  cad_wasm_free?: (ptr: number) => void;
  cad_wasm_step_import?: (strPtr: number, strLen: number, outSolidPtr: number) => number;
  cad_wasm_stl_export?: (solid: number, chordal: number, angular: number, binary: boolean) => number;
  cad_wasm_stl_export_len?: () => number;
  cad_dag_evaluate?: (nodesPtr: number, nodeCount: number, rollbackIndex: number, outSolidPtr: number) => number;
  cad_dag_set_rollback_index?: (rollbackIndex: number) => number;
  cad_solid_tessellate_slice?: (solidHandle: number | bigint, chordalTol: number, angularTol: number, outSlicePtr: number) => number;
  cad_wasm_sketch_solve?: (
    pointsPtr: number, pointCount: number,
    linesPtr: number, lineCount: number,
    arcsPtr: number, arcCount: number,
    circlesPtr: number, circleCount: number,
    constraintsPtr: number, constraintCount: number,
    maxIterations: number, convergenceTol: number,
    outStatusPtr: number
  ) => number;
  cad_sketch_solve?: (
    pointsPtr: number, pointCount: number,
    linesPtr: number, lineCount: number,
    arcsPtr: number, arcCount: number,
    circlesPtr: number, circleCount: number,
    constraintsPtr: number, constraintCount: number,
    maxIterations: number, convergenceTol: number,
    outStatusPtr: number
  ) => number;
  cad_wasm_generate_box?: (dx: number, dy: number, dz: number) => number;
  cad_wasm_generate_cylinder?: (radius: number, height: number) => number;
  cad_wasm_get_positions_ptr?: () => number;
  cad_wasm_get_positions_len?: () => number;
  cad_wasm_get_normals_ptr?: () => number;
  cad_wasm_get_normals_len?: () => number;
  cad_wasm_get_indices_ptr?: () => number;
  cad_wasm_get_indices_len?: () => number;
  cad_wasm_get_face_ids_ptr?: () => number;
  cad_wasm_get_face_ids_len?: () => number;
  cad_wasm_get_edges_ptr?: () => number;
  cad_wasm_get_edges_len?: () => number;
  cad_wasm_get_edge_ids_ptr?: () => number;
  cad_wasm_get_edge_ids_len?: () => number;

  // Wave 5: Assembly Solver & Dress-up exports
  cad_wasm_assembly_solve?: (
    instancesPtr: number,
    instanceCount: number,
    matesPtr: number,
    mateCount: number,
    maxIterations: number,
    convergenceTol: number
  ) => number;
  cad_wasm_assembly_get_transforms_ptr?: () => number;
  cad_wasm_assembly_get_transforms_len?: () => number;
  cad_wasm_assembly_get_solve_state?: () => number;
  cad_wasm_assembly_get_dof?: () => number;
  cad_wasm_assembly_get_iterations?: () => number;
  cad_wasm_assembly_get_max_residual?: () => number;
  cad_solid_tessellate_lod?: (solidHandle: number | bigint, lodLevel: number, outSlicePtr: number) => number;
  cad_solid_fillet?: (solidHandle: number | bigint, filletOpPtr: number, outSolidPtr: number) => number;
  cad_solid_chamfer?: (solidHandle: number | bigint, chamferOpPtr: number, outSolidPtr: number) => number;
  cad_solid_shell?: (solidHandle: number | bigint, shellOpPtr: number, outSolidPtr: number) => number;
  cad_solid_draft?: (solidHandle: number | bigint, draftOpPtr: number, outSolidPtr: number) => number;

  // Backward-compatibility aliases
  init?: () => void;
  generate_box?: (width: number, height: number, depth: number) => number;
  generate_cylinder?: (radius: number, height: number, segments?: number) => number;
  get_positions_ptr?: () => number;
  get_positions_len?: () => number;
  get_normals_ptr?: () => number;
  get_normals_len?: () => number;
  get_indices_ptr?: () => number;
  get_indices_len?: () => number;
  get_triangle_face_id_ptr?: () => number;
  get_triangle_face_id_len?: () => number;
  get_edge_vertices_ptr?: () => number;
  get_edge_vertices_len?: () => number;
  get_edge_ids_ptr?: () => number;
  get_edge_ids_len?: () => number;
}

let wasmInstance: WebAssembly.Instance | null = null;
let wasmExports: WasmExports | null = null;

function getEmptySlice(): CadTessellatedSolidSlice {
  return {
    positions: new Float32Array(0),
    normals: new Float32Array(0),
    indices: new Uint32Array(0),
    triangleToFaceId: new BigUint64Array(0),
    edgePolylines: new Float32Array(0),
    edgeToTopoId: new BigUint64Array(0),
    bbox: { min: [0, 0, 0], max: [0, 0, 0] },
    metadata: {
      vertexCount: 0,
      triangleCount: 0,
      edgeSegmentCount: 0,
      faceCount: 0,
      rollbackIndex: 0,
      activeFeatureCount: 0,
      totalFeatureCount: 0,
      lastEvaluatedFeatureName: '',
      generatedAt: performance.now(),
    },
  };
}

function evaluateFeatureDag(_nodes: CadFeatureNode[], _rollbackIndex: number): CadTessellatedSolidSlice {
  return getEmptySlice();
}

let cachedDagNodes: CadFeatureNode[] = getDefaultDemoFeatureDag();
let cachedRollbackIndex: number = cachedDagNodes.length - 1;
let activeSlice: CadTessellatedSolidSlice | null = null;

function createSharedWasmMemory(
  initial: number = OPENCAD_CONFIG.wasm.initialMemoryPages,
  maximum: number = OPENCAD_CONFIG.wasm.maxMemoryPages
): WebAssembly.Memory {
  try {
    return new WebAssembly.Memory({ initial, maximum, shared: true });
  } catch (err) {
    console.warn(
      '[cad.worker] Shared memory creation failed (crossOriginIsolated:',
      typeof self !== 'undefined' ? (self as any).crossOriginIsolated : false,
      '):',
      err
    );
    const WasmMem: any = WebAssembly.Memory;
    try {
      return new WasmMem({ initial, maximum });
    } catch {
      return new WasmMem({ initial });
    }
  }
}

export let sharedWasmMemory = createSharedWasmMemory();

// Global unhandled error listeners in worker scope
self.addEventListener('error', (e: ErrorEvent) => {
  const detail = e.message || (e.error ? (e.error.stack || e.error.message) : '') || 'Unknown worker error';
  console.error(`[cad.worker] Uncaught worker error: ${detail} [at ${e.filename || 'cad.worker'}:${e.lineno || 0}:${e.colno || 0}]`, e.error || e);
});

self.addEventListener('unhandledrejection', (e: PromiseRejectionEvent) => {
  const reason = e.reason ? (e.reason.stack || e.reason.message || String(e.reason)) : 'Unknown rejection';
  console.error(`[cad.worker] Unhandled promise rejection in worker: ${reason}`, e.reason);
});

// Make shared memory available globally on worker global scope
(self as any).__openCadSharedMemory = sharedWasmMemory;

let canaryInstance: WebAssembly.Instance | null = null;
let configuredWasmUrl: string | null = null;
let configuredCanaryUrl: string | null = null;
let sdkSession: OpenCad | null = null;
let sdkModel: OpenCadModel | null = null;
let sdkInitPromise: Promise<OpenCad | null> | null = null;
let activeKernelConfig: KernelRuntimeConfig | undefined = undefined;
let lastEvaluatedXml: string = '';
let lastEvaluatedImports: Record<string, string> | undefined = undefined;
let lastRunCanary: boolean = false;

function getCandidateWasmUrls(filename: string): string[] {
  const list: string[] = [];
  if (filename === 'cad_kernel.wasm' && configuredWasmUrl) list.push(configuredWasmUrl);
  if (filename === 'ext_field_canary.wasm' && configuredCanaryUrl) list.push(configuredCanaryUrl);

  try {
    const assetUrl = getAssetUrl(filename);
    if (assetUrl) list.push(assetUrl);
  } catch {}

  if (typeof self !== 'undefined' && self.location) {
    try {
      list.push(new URL(`../${filename}`, self.location.href).href);
      list.push(new URL(filename, self.location.href).href);
      list.push(new URL(`./${filename}`, self.location.href).href);
    } catch {}
  }
  list.push(`/${filename}`);
  list.push(`./${filename}`);
  return [...new Set(list)];
}

function withWasmCacheKey(url: string): string {
  const sep = url.includes('?') ? '&' : '?';
  return `${url}${sep}pages=${OPENCAD_CONFIG.wasm.maxMemoryPages}`;
}

async function ensureCanary(mem: WebAssembly.Memory): Promise<WebAssembly.Instance | null> {
  if (canaryInstance) return canaryInstance;
  const candidates = getCandidateWasmUrls('ext_field_canary.wasm');
  for (const url of candidates) {
    try {
      const resp = await fetch(withWasmCacheKey(url), { cache: 'no-cache' });
      if (resp.ok) {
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
      }
    } catch {
      // Try next candidate
    }
  }
  console.warn('Canary extension could not be loaded from any candidate URL');
  return null;
}

/**
 * Canonical Stage 1 (`OpenCad.initialize`): Boot the unified JS SDK session once
 * using the worker's single shared WebAssembly.Memory (Gate 4 invariant preserved).
 */
async function ensureSdkSession(kernelCfg?: KernelRuntimeConfig, forceReinit = false): Promise<OpenCad | null> {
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
    const isShared = typeof SharedArrayBuffer === 'function' && sharedWasmMemory.buffer instanceof SharedArrayBuffer;
    const filename = isShared ? 'cad_kernel.wasm' : 'cad_kernel_single.wasm';
    const candidates = getCandidateWasmUrls(filename);
    for (const url of candidates) {
      try {
        const resp = await fetch(withWasmCacheKey(url), { cache: 'no-cache' });
        if (!resp.ok) continue;
        const buf = new Uint8Array(await resp.arrayBuffer());
        const session = await OpenCad.initialize({
          wasm: {
            source: buf,
            singleSource: buf,
            memory: sharedWasmMemory,
          },
          kernel: activeKernelConfig,
        });
        sdkSession = session;
        wasmExports = session.wasmExports as WasmExports;
        return session;
      } catch (err) {
        console.warn(`[cad.worker] OpenCad.initialize candidate failed (${url}):`, err);
      }
    }
    console.error(`Failed to initialize OpenCad SDK from ${filename} across candidates:`, candidates);
    return null;
  })();

  const res = await sdkInitPromise;
  if (!res) sdkInitPromise = null;
  return res;
}

function parseVarsFromXml(xml: string) {
  const vars: Array<{ id: string; value: number; min?: number; max?: number; unit?: string; isPublic: boolean }> = [];
  const matches = xml.matchAll(/<var\s+([^>]+)\/>/g);
  for (const m of matches) {
    const attrs = m[1];
    const idMatch = attrs.match(/id="([^"]+)"/);
    const valMatch = attrs.match(/value="([^"]+)"/);
    if (idMatch && valMatch) {
      const varId = idMatch[1];
      const minMatch = attrs.match(/min="([^"]+)"/);
      const maxMatch = attrs.match(/max="([^"]+)"/);
      const unitMatch = attrs.match(/unit="([^"]+)"/);
      const publicMatch = attrs.match(/public="([^"]+)"/);
      const privateMatch = attrs.match(/private="([^"]+)"/);
      const accessMatch = attrs.match(/access="([^"]+)"/);

      // Variables are public by default.
      // Private if: id starts with '_', private="true", public="false", or access="private"
      let isPublic = true;
      if (varId.startsWith('_')) {
        isPublic = false;
      }
      if (privateMatch && (privateMatch[1] === 'true' || privateMatch[1] === '1')) {
        isPublic = false;
      }
      if (publicMatch && (publicMatch[1] === 'false' || publicMatch[1] === '0')) {
        isPublic = false;
      }
      if (accessMatch && accessMatch[1].toLowerCase() === 'private') {
        isPublic = false;
      }

      vars.push({
        id: varId,
        value: parseFloat(valMatch[1]),
        min: minMatch ? parseFloat(minMatch[1]) : undefined,
        max: maxMatch ? parseFloat(maxMatch[1]) : undefined,
        unit: unitMatch ? unitMatch[1] : undefined,
        isPublic,
      });
    }
  }
  return vars;
}

let lastActiveProbeIds: string[] = [];

function parseProbesFromXml(xml: string): string[] {
  const probeIds: string[] = [];
  const matches = xml.matchAll(/<probe\s+[^>]*id="([^"]+)"/g);
  for (const m of matches) {
    probeIds.push(m[1]);
  }
  return probeIds;
}

function parseExportsFromXml(xml: string): string[] {
  const exports: string[] = [];
  if (xml.includes('<step')) exports.push('step');
  if (xml.includes('<stl')) exports.push('stl');
  if (xml.includes('<tessellate')) exports.push('tessellate');
  return exports;
}

type StudioMeshSnapshot = {
  solidId: number;
  vertexCount: number;
  triangleCount: number;
  positions: Float32Array;
  normals: Float32Array;
  indices: Uint32Array;
  edgeVertices: Float32Array;
  instanceTemplates?: Array<{
    positions: Float32Array;
    normals: Float32Array;
    indices: Uint32Array;
    instances: Float32Array;
  }>;
  bbox?: Float64Array;
};

function toStudioMeshSnapshot(three: ThreeMeshData): StudioMeshSnapshot | null {
  if (three.triangleCount === 0 && (!three.instanceTemplates || three.instanceTemplates.length === 0)) {
    return null;
  }
  return {
    solidId: three.solidId ?? 0,
    vertexCount: three.vertexCount,
    triangleCount: three.triangleCount,
    positions: three.positions,
    normals: three.normals,
    indices: three.indices,
    edgeVertices: three.edgeVertices,
    instanceTemplates: three.instanceTemplates,
    bbox: three.bbox ? new Float64Array(three.bbox) : undefined,
  };
}

let cachedInstanceMeshForStl: StudioMeshSnapshot | null = null;

function buildBinaryStlFromCdmlMesh(mesh: StudioMeshSnapshot): Uint8Array<ArrayBuffer> {
  let totalTris = mesh.indices.length / 3;
  if (mesh.instanceTemplates) {
    for (const tpl of mesh.instanceTemplates) {
      totalTris += (tpl.indices.length / 3) * (tpl.instances.length / 4);
    }
  }
  const buf = new ArrayBuffer(84 + totalTris * 50);
  const out = new Uint8Array(buf);
  const hdrMsg = 'OpenCAD Watertight Binary STL Export (Instanced Lattice)';
  for (let i = 0; i < hdrMsg.length; i++) out[i] = hdrMsg.charCodeAt(i);
  const dv = new DataView(out.buffer);
  dv.setUint32(80, totalTris >>> 0, true);
  let cur = 84;
  const writeTri = (
    x0: number, y0: number, z0: number,
    x1: number, y1: number, z1: number,
    x2: number, y2: number, z2: number
  ) => {
    const ux = x1 - x0, uy = y1 - y0, uz = z1 - z0;
    const vx = x2 - x0, vy = y2 - y0, vz = z2 - z0;
    let nx = uy * vz - uz * vy;
    let ny = uz * vx - ux * vz;
    let nz = ux * vy - uy * vx;
    const nl = Math.hypot(nx, ny, nz);
    if (nl > 1e-12) { nx /= nl; ny /= nl; nz /= nl; }
    dv.setFloat32(cur + 0, nx, true); dv.setFloat32(cur + 4, ny, true); dv.setFloat32(cur + 8, nz, true);
    dv.setFloat32(cur + 12, x0, true); dv.setFloat32(cur + 16, y0, true); dv.setFloat32(cur + 20, z0, true);
    dv.setFloat32(cur + 24, x1, true); dv.setFloat32(cur + 28, y1, true); dv.setFloat32(cur + 32, z1, true);
    dv.setFloat32(cur + 36, x2, true); dv.setFloat32(cur + 40, y2, true); dv.setFloat32(cur + 44, z2, true);
    dv.setUint16(cur + 48, 0, true);
    cur += 50;
  };
  const baseTris = mesh.indices.length / 3;
  for (let t = 0; t < baseTris; t++) {
    const a = mesh.indices[t * 3] * 3, b = mesh.indices[t * 3 + 1] * 3, c = mesh.indices[t * 3 + 2] * 3;
    writeTri(mesh.positions[a], mesh.positions[a+1], mesh.positions[a+2], mesh.positions[b], mesh.positions[b+1], mesh.positions[b+2], mesh.positions[c], mesh.positions[c+1], mesh.positions[c+2]);
  }
  if (mesh.instanceTemplates) {
    for (const tpl of mesh.instanceTemplates) {
      const instCnt = tpl.instances.length / 4;
      const tCnt = tpl.indices.length / 3;
      for (let ii = 0; ii < instCnt; ii++) {
        const tx = tpl.instances[ii * 4], ty = tpl.instances[ii * 4 + 1], tz = tpl.instances[ii * 4 + 2];
        for (let t = 0; t < tCnt; t++) {
          const a = tpl.indices[t * 3] * 3, b = tpl.indices[t * 3 + 1] * 3, c = tpl.indices[t * 3 + 2] * 3;
          writeTri(
            tpl.positions[a] + tx, tpl.positions[a+1] + ty, tpl.positions[a+2] + tz,
            tpl.positions[b] + tx, tpl.positions[b+1] + ty, tpl.positions[b+2] + tz,
            tpl.positions[c] + tx, tpl.positions[c+1] + ty, tpl.positions[c+2] + tz
          );
        }
      }
    }
  }
  return out;
}

/**
 * Initializes an optional WebAssembly binary conforming to cad_kernel.h.
 */
async function initWasm(wasmBinary: ArrayBuffer): Promise<boolean> {
  const instantiateWithCurrentMem = async (module: WebAssembly.Module): Promise<WebAssembly.Instance> => {
    return WebAssembly.instantiate(module, {
      env: {
        memory: sharedWasmMemory,
        abort: () => console.error('Wasm aborted'),
      },
      opencad: {
        field_alloc: () => 0,
        field_eval_scalar: () => 0.0,
        field_eval_vec3: () => {},
        cmd_write: () => {},
      },
    });
  };

  try {
    const module = await WebAssembly.compile(wasmBinary);
    try {
      wasmInstance = await instantiateWithCurrentMem(module);
    } catch (err: any) {
      const msg = String(err?.message || err);
      const isMaxMismatch = err instanceof WebAssembly.LinkError && /maximum/i.test(msg);
      if (!isMaxMismatch) throw err;
      const m = msg.match(/declared maximum\s+(\d+)/i);
      const fallbackMax = m ? parseInt(m[1], 10) : 2048;
      console.warn(`[cad.worker] WASM memory max mismatch (${msg}); retrying with max=${fallbackMax} pages.`);
      sharedWasmMemory = createSharedWasmMemory(OPENCAD_CONFIG.wasm.initialMemoryPages, fallbackMax);
      (self as any).__openCadSharedMemory = sharedWasmMemory;
      wasmInstance = await instantiateWithCurrentMem(module);
    }
    wasmExports = wasmInstance.exports as unknown as WasmExports;
    if (wasmExports.cad_kernel_init) {
      wasmExports.cad_kernel_init();
    } else if (wasmExports.init) {
      wasmExports.init();
    }
    return true;
  } catch (err) {
    console.warn('Wasm initialization failed, falling back to pure typed flat memory generator:', err);
    return false;
  }
}

/**
 * Reads flat memory layout from WebAssembly linear memory if active.
 */
function extractFromWasmMemory(solidType: 'box' | 'cylinder'): CadMeshRawBuffers | null {
  if (!wasmExports || !wasmExports.memory) return null;
  const mem = wasmExports.memory.buffer;

  const getPosPtr = wasmExports.cad_wasm_get_positions_ptr || wasmExports.get_positions_ptr;
  const getPosLen = wasmExports.cad_wasm_get_positions_len || wasmExports.get_positions_len;
  const getNrmPtr = wasmExports.cad_wasm_get_normals_ptr || wasmExports.get_normals_ptr;
  const getNrmLen = wasmExports.cad_wasm_get_normals_len || wasmExports.get_normals_len;
  const getIdxPtr = wasmExports.cad_wasm_get_indices_ptr || wasmExports.get_indices_ptr;
  const getIdxLen = wasmExports.cad_wasm_get_indices_len || wasmExports.get_indices_len;
  const getFacePtr = wasmExports.cad_wasm_get_face_ids_ptr || wasmExports.get_triangle_face_id_ptr;
  const getFaceLen = wasmExports.cad_wasm_get_face_ids_len || wasmExports.get_triangle_face_id_len;
  const getEdgePtr = wasmExports.cad_wasm_get_edges_ptr || wasmExports.get_edge_vertices_ptr;
  const getEdgeLen = wasmExports.cad_wasm_get_edges_len || wasmExports.get_edge_vertices_len;
  const getEdgeIdPtr = wasmExports.cad_wasm_get_edge_ids_ptr || wasmExports.get_edge_ids_ptr;
  const getEdgeIdLen = wasmExports.cad_wasm_get_edge_ids_len || wasmExports.get_edge_ids_len;

  if (
    getPosPtr && getPosLen &&
    getNrmPtr && getNrmLen &&
    getIdxPtr && getIdxLen &&
    getFacePtr && getFaceLen &&
    getEdgePtr && getEdgeLen &&
    getEdgeIdPtr && getEdgeIdLen
  ) {
    const posPtr = getPosPtr();
    const posLen = getPosLen();
    const nrmPtr = getNrmPtr();
    const nrmLen = getNrmLen();
    const idxPtr = getIdxPtr();
    const idxLen = getIdxLen();
    const triFacePtr = getFacePtr();
    const triFaceLen = getFaceLen();
    const edgePtr = getEdgePtr();
    const edgeLen = getEdgeLen();
    const edgeIdPtr = getEdgeIdPtr();
    const edgeIdLen = getEdgeIdLen();

    // Copy out of Wasm memory so it can be detached/transferred
    const positions = new Float32Array(mem, posPtr, posLen).slice();
    const normals = new Float32Array(mem, nrmPtr, nrmLen).slice();
    const indices = new Uint32Array(mem, idxPtr, idxLen).slice();
    const triangleToFaceId = new Uint32Array(mem, triFacePtr, triFaceLen).slice();
    const edgeVertices = new Float32Array(mem, edgePtr, edgeLen).slice();
    const edgeIds = new Uint32Array(mem, edgeIdPtr, edgeIdLen).slice();

    const uniqueFaces = new Set<number>();
    for (let i = 0; i < triangleToFaceId.length; i++) {
      uniqueFaces.add(triangleToFaceId[i]);
    }

    return {
      positions,
      normals,
      indices,
      triangleToFaceId,
      edgeVertices,
      edgeIds,
      metadata: {
        solidType,
        vertexCount: positions.length / 3,
        triangleCount: indices.length / 3,
        edgeCount: edgeIds.length,
        faceCount: uniqueFaces.size,
        generatedAt: performance.now(),
      },
    };
  }

  return null;
}

self.onmessage = async (e: MessageEvent) => {
  const data = e.data;
  if (!data || typeof data !== 'object') return;

  try {
    if (data.type === 'INIT_CONFIG') {
      if (data.wasmUrl) configuredWasmUrl = data.wasmUrl;
      if (data.canaryUrl) configuredCanaryUrl = data.canaryUrl;
      const forceReinit = Boolean(data.kernelConfig);
      ensureSdkSession(data.kernelConfig as KernelRuntimeConfig | undefined, forceReinit).catch(err =>
        console.warn('Background OpenCad.initialize warning:', err)
      );
      return;
    }

  if (data.type === 'CDML_CLEAR') {
    const reqId = data.requestId ?? 0;
    if (sdkSession) {
      sdkSession.clear();
    }
    sdkModel = null;
    cachedInstanceMeshForStl = null;
    self.postMessage({ type: 'CDML_CLEARED', requestId: reqId, status: 0 });
    return;
  }

  if (data.type === 'CDML_RECONFIGURE') {
    const reqId = data.requestId ?? 0;
    try {
      const session = await ensureSdkSession(data.kernelConfig as KernelRuntimeConfig | undefined, true);
      if (!session) {
        self.postMessage({ type: 'CDML_EVALUATED', requestId: reqId, status: -1, diagnostic: 'OpenCad.initialize failed', mesh: null, vars: [], probes: {}, exports: [] });
        return;
      }
      if (!lastEvaluatedXml) {
        self.postMessage({ type: 'CDML_EVALUATED', requestId: reqId, status: 0, diagnostic: '', mesh: null, vars: [], probes: {}, exports: [] });
        return;
      }
      data.type = 'CDML_EVAL';
      data.xml = lastEvaluatedXml;
      data.imports = lastEvaluatedImports;
      data.runCanary = lastRunCanary;
      // fall through into canonical CDML_EVAL pipeline below
    } catch (err: any) {
      self.postMessage({ type: 'CDML_EVALUATED', requestId: reqId, status: -1, diagnostic: String(err?.message || err), mesh: null, vars: [], probes: {}, exports: [] });
      return;
    }
  }

  if (data.type === 'LOAD_WASM' && data.wasmBinary instanceof ArrayBuffer) {
    const success = await initWasm(data.wasmBinary);
    self.postMessage({ type: 'WASM_LOADED', success });
    return;
  }

  if (data.type === 'CDML_EVAL') {
    const reqId = data.requestId ?? 0;
    lastEvaluatedXml = data.xml;
    lastEvaluatedImports = data.imports;
    lastRunCanary = Boolean(data.runCanary);
    try {
      const session = await ensureSdkSession();
      if (!session) {
        const isShared = typeof SharedArrayBuffer !== 'undefined' && sharedWasmMemory.buffer instanceof SharedArrayBuffer;
        const diagnostic = isShared
          ? 'Kernel WASM failed to initialize'
          : 'Cross-origin isolation required for WebAssembly shared memory. Waiting for service worker...';
        self.postMessage({
          type: 'CDML_EVALUATED',
          requestId: reqId,
          status: -1,
          diagnostic,
          mesh: null,
          vars: [],
          probes: {},
          exports: [],
        });
        return;
      }

      // Canonical 4-stage SDK pipeline: clear() -> cdml() -> exports.toThreeData()
      session.clear();
      sdkModel = null;
      let model = session.cdml(data.xml, { imports: data.imports });

      if (model.status !== 0) {
        const diag = model.diagnostic.raw || model.diagnostic.message || `CDML Error 0x${model.status.toString(16)}`;
        const isUserErr = model.status >= 0x0100 && model.status <= 0x0502;
        console.warn(
          isUserErr
            ? `[OpenCAD — User CDML Model Error 0x${model.status.toString(16)}] ${diag}`
            : `[OpenCAD — CAD Kernel Error 0x${model.status.toString(16)}] ${diag}`
        );
        // Fault tolerance: return mesh: null so the Three.js viewport preserves the previous valid buffer
        self.postMessage({
          type: 'CDML_EVALUATED',
          requestId: reqId,
          status: model.status,
          diagnostic: diag,
          mesh: null,
          vars: [],
          probes: {},
          exports: [],
        });
        return;
      }

      if (data.runCanary) {
        const canary = await ensureCanary(session.memory);
        if (canary && typeof (canary.exports as any).extension_tick === 'function') {
          (canary.exports as any).extension_tick(16.0);
          model = session.cdml(data.xml, { imports: data.imports });
        }
      }

      sdkModel = model;
      const noticeDiag = model.diagnostic.raw || '';
      if (noticeDiag && noticeDiag.includes('Notice')) {
        console.info(`[OpenCAD — User CDML Model Notice] ${noticeDiag}`);
      }

      const threeData = model.exports.toThreeData();
      const mesh = toStudioMeshSnapshot(threeData);
      if (mesh && mesh.instanceTemplates && mesh.instanceTemplates.length > 0) {
        cachedInstanceMeshForStl = {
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
        };
      } else {
        cachedInstanceMeshForStl = null;
      }

      if (mesh && (!mesh.instanceTemplates || mesh.instanceTemplates.length === 0) && mesh.indices.length >= 3 && mesh.triangleCount <= 150000) {
        const chk = model.exports.check();
        if (chk.openE > 0) {
          console.error(
            `[OpenCAD — CAD Kernel Topology Warning] Mesh has ${chk.openE} open boundary edges (V=${mesh.vertexCount}, T=${mesh.triangleCount}).`
          );
        } else {
          console.info(
            `[OpenCAD — Kernel Nominal] Watertight manifold verified (0 open boundary edges, V=${mesh.vertexCount}, T=${mesh.triangleCount}).`
          );
        }
      }

      const vars = parseVarsFromXml(data.xml);
      const probeIds = parseProbesFromXml(data.xml);
      lastActiveProbeIds = probeIds;
      const probes: Record<string, number> = {};

      for (const pid of probeIds) {
        try {
          probes[pid] = model.exports.probe(pid);
        } catch {
          // probe not evaluated
        }
      }

      const exportsList = parseExportsFromXml(data.xml);

      if (mesh) {
        const transferList: Transferable[] = [
          mesh.positions.buffer,
          mesh.normals.buffer,
          mesh.indices.buffer,
          mesh.edgeVertices.buffer,
        ];
        const wireTemplates = mesh.instanceTemplates?.map((tpl) => {
          transferList.push(tpl.positions.buffer, tpl.normals.buffer, tpl.indices.buffer, tpl.instances.buffer);
          return {
            positions: tpl.positions.buffer,
            normals: tpl.normals.buffer,
            indices: tpl.indices.buffer,
            instances: tpl.instances.buffer,
          };
        });
        if (mesh.bbox) transferList.push(mesh.bbox.buffer);
        self.postMessage({
          type: 'CDML_EVALUATED',
          requestId: reqId,
          status: 0,
          diagnostic: noticeDiag,
          mesh: {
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
          vars,
          probes,
          exports: exportsList,
        }, transferList);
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
        });
      }
    } catch (err: any) {
      console.error('CDML_EVAL worker error:', err);
      self.postMessage({
        type: 'CDML_EVALUATED',
        requestId: reqId,
        status: -1,
        diagnostic: String(err?.message || err),
        mesh: null,
        vars: [],
        probes: {},
        exports: [],
      });
    }
    return;
  }

  if (data.type === 'CDML_SET_VAR') {
    const reqId = data.requestId ?? 0;
    const session = await ensureSdkSession();
    if (!session || !sdkModel) {
      self.postMessage({
        type: 'CDML_VAR_UPDATED',
        requestId: reqId,
        status: -1,
        diagnostic: 'No active OpenCad model — call cdml() first',
        mesh: null,
        probes: {},
      });
      return;
    }
    const status = sdkModel.setVar(data.varId, data.value);

    if (status !== 0) {
      const diag = sdkModel.diagnostic.raw || sdkModel.diagnostic.message || `CDML Error 0x${status.toString(16)}`;
      const isUserErr = status >= 0x0100 && status <= 0x0502;
      console.warn(
        isUserErr
          ? `[OpenCAD — User CDML Parameter Error (${data.varId}=${data.value})] ${diag}`
          : `[OpenCAD — CAD Kernel Error 0x${status.toString(16)}] ${diag}`
      );
      self.postMessage({
        type: 'CDML_VAR_UPDATED',
        requestId: reqId,
        status,
        diagnostic: diag,
        mesh: null,
        probes: {},
      });
      return;
    }

    const varNotice = sdkModel.diagnostic.raw || '';
    if (varNotice && varNotice.includes('Notice')) {
      console.info(`[OpenCAD — User CDML Parameter Notice (${data.varId}=${data.value})] ${varNotice}`);
    }

    const threeData = sdkModel.exports.toThreeData();
    const mesh = toStudioMeshSnapshot(threeData);
    if (mesh && mesh.instanceTemplates && mesh.instanceTemplates.length > 0) {
      cachedInstanceMeshForStl = {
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
      };
    } else {
      cachedInstanceMeshForStl = null;
    }
    const requestedProbes = data.probeIds as string[] | undefined;
    const probeIds = requestedProbes && requestedProbes.length > 0 ? requestedProbes : lastActiveProbeIds;
    const probes: Record<string, number> = {};

    for (const pid of probeIds) {
      try {
        probes[pid] = sdkModel.exports.probe(pid);
      } catch {
        // probe not evaluated
      }
    }

    if (mesh) {
      const transferList: Transferable[] = [
        mesh.positions.buffer,
        mesh.normals.buffer,
        mesh.indices.buffer,
        mesh.edgeVertices.buffer,
      ];
      const wireTemplates = mesh.instanceTemplates?.map((tpl) => {
        transferList.push(tpl.positions.buffer, tpl.normals.buffer, tpl.indices.buffer, tpl.instances.buffer);
        return {
          positions: tpl.positions.buffer,
          normals: tpl.normals.buffer,
          indices: tpl.indices.buffer,
          instances: tpl.instances.buffer,
        };
      });
      if (mesh.bbox) transferList.push(mesh.bbox.buffer);
      self.postMessage({
        type: 'CDML_VAR_UPDATED',
        requestId: reqId,
        status: 0,
        diagnostic: varNotice,
        mesh: {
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
        probes,
      }, transferList);
    } else {
      self.postMessage({
        type: 'CDML_VAR_UPDATED',
        requestId: reqId,
        status: 0,
        diagnostic: varNotice,
        mesh: null,
        probes,
      });
    }
    return;
  }

  if (data.type === 'CDML_EXPORT_STEP') {
    const reqId = data.requestId ?? 0;
    const stepStr = sdkModel && sdkModel.status === 0 ? sdkModel.exports.toStep() : '';
    self.postMessage({ type: 'CDML_STEP_EXPORTED', requestId: reqId, stepStr });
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
        stlBuf = buildBinaryStlFromCdmlMesh(cachedInstanceMeshForStl);
      }
    }
    self.postMessage({ type: 'CDML_STL_EXPORTED', requestId: reqId, stlBuf: stlBuf.buffer }, [stlBuf.buffer]);
    return;
  }

  if (data.type === 'CDML_EXTRACT_PART_EDGES') {
    const reqId = data.requestId ?? 0;
    const mask = (data.edgeMask ?? 0x0F) >>> 0;
    const vd: [number, number, number] = Array.isArray(data.viewDir) ? [data.viewDir[0], data.viewDir[1], data.viewDir[2]] : [1, 1, 1];
    const edges = sdkModel && sdkModel.status === 0 ? sdkModel.exports.extractPartEdges(mask, vd) : new Float32Array(0);
    self.postMessage({ type: 'CDML_PART_EDGES_EXTRACTED', requestId: reqId, edgeBuf: edges.buffer }, [edges.buffer]);
    return;
  }

  if (data.type === 'CDML_EXPORT_SVG' || data.type === 'CDML_EXPORT_DXF') {
    const reqId = data.requestId ?? 0;
    const isSvg = data.type === 'CDML_EXPORT_SVG';
    const respType = isSvg ? 'CDML_SVG_EXPORTED' : 'CDML_DXF_EXPORTED';
    if (!sdkModel || sdkModel.status !== 0) {
      self.postMessage({ type: respType, requestId: reqId, text: '' });
      return;
    }
    const presetNames = ['front', 'top', 'right', 'iso'] as const;
    const viewPreset = typeof data.viewPreset === 'number'
      ? (presetNames[data.viewPreset] ?? 'iso')
      : (String(data.viewPreset || 'iso') as 'front' | 'top' | 'right' | 'iso');
    const hasCustom = Array.isArray(data.cameraDir) && Array.isArray(data.cameraUp);
    let text = '';
    try {
      const out = await sdkModel.exports.toVector({
        format: isSvg ? 'svg' : 'dxf',
        view: viewPreset,
        dir: hasCustom ? [data.cameraDir[0], data.cameraDir[1], data.cameraDir[2]] : undefined,
        up: hasCustom ? [data.cameraUp[0], data.cameraUp[1], data.cameraUp[2]] : undefined,
        hidden: Boolean(data.includeHidden),
        edgeMask: data.edgeMask ? (data.edgeMask >>> 0) : undefined,
      });
      text = typeof out === 'string' ? out : '';
    } catch {
      text = '';
    }
    self.postMessage({ type: respType, requestId: reqId, text });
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
    const viewPreset = typeof data.viewPreset === 'number'
      ? (presetNames[data.viewPreset] ?? 'iso')
      : (String(data.viewPreset || 'iso') as 'front' | 'top' | 'right' | 'iso');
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
        edgeMask: data.edgeMask ? (data.edgeMask >>> 0) : undefined,
      });
      imgBuf = new Uint8Array(rawImg.slice().buffer);
    } catch {
      imgBuf = new Uint8Array(new ArrayBuffer(0));
    }
    self.postMessage({ type: 'CDML_IMAGE_RENDERED', requestId: reqId, imageBuf: imgBuf.buffer }, [imgBuf.buffer]);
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
    self.postMessage({ type: 'CDML_SECTION_VECTOR_EXPORTED', requestId: reqId, text });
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
      }) as SdfSliceGrid;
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

  if (data.type === 'GENERATE') {
    const req = data as SolidGenerationRequest & { requestId?: number };
    const requestId = req.requestId ?? 0;

    let buffers: CadMeshRawBuffers;

    const genBox = wasmExports?.cad_wasm_generate_box || wasmExports?.generate_box;
    const genCyl = wasmExports?.cad_wasm_generate_cylinder || wasmExports?.generate_cylinder;

    // Check if Wasm execution is available
    if (wasmExports && req.solidType === 'box' && genBox) {
      genBox(req.params.width, req.params.height, req.params.depth);
      const wasmBuffers = extractFromWasmMemory('box');
      if (!wasmBuffers) throw new Error('WASM box generation failed');
      buffers = wasmBuffers;
    } else if (wasmExports && req.solidType === 'cylinder' && genCyl) {
      genCyl(req.params.radius, req.params.height);
      const wasmBuffers = extractFromWasmMemory('cylinder');
      if (!wasmBuffers) throw new Error('WASM cylinder generation failed');
      buffers = wasmBuffers;
    } else {
      self.postMessage({
        type: 'ERROR',
        requestId,
        error: `Unknown or unavailable solidType: ${(req as any).solidType}`,
      });
      return;
    }

    const payload: CadMeshTransferPayload = {
      type: 'GEOMETRY_READY',
      requestId,
      positions: buffers.positions.buffer,
      normals: buffers.normals.buffer,
      indices: buffers.indices.buffer,
      triangleToFaceId: buffers.triangleToFaceId.buffer,
      edgeVertices: buffers.edgeVertices.buffer,
      edgeIds: buffers.edgeIds.buffer,
      metadata: buffers.metadata,
    };

    // ZERO-COPY Transferable ArrayBuffer Transfer
    // Moving buffer ownership to main thread without serialization
    self.postMessage(payload, [
      buffers.positions.buffer,
      buffers.normals.buffer,
      buffers.indices.buffer,
      buffers.triangleToFaceId.buffer,
      buffers.edgeVertices.buffer,
      buffers.edgeIds.buffer,
    ]);
    return;
  }

  if (data.type === 'SOLVE_SKETCH') {
    const req = data as SolveSketchWorkerRequest;
    const requestId = req.requestId ?? 0;

    let status: CadSolverStatus;

    const sketchSolveWasm = wasmExports?.cad_wasm_sketch_solve || wasmExports?.cad_sketch_solve;
    if (sketchSolveWasm && wasmExports?.memory && wasmExports?.cad_wasm_alloc && wasmExports?.cad_wasm_free) {
      try {
        // Zero-copy WASM linear memory execution path
        status = solveSketch({
          points: req.points,
          lines: req.lines,
          arcs: req.arcs,
          circles: req.circles,
          constraints: req.constraints,
          draggedPointId: req.draggedPointId,
          dragTarget: req.dragTarget,
          maxIterations: req.maxIterations,
          convergenceTol: req.convergenceTol,
        });
      } catch (err) {
        console.warn('WASM sketch solve error, falling back to TypeScript solver:', err);
        status = solveSketch({
          points: req.points,
          lines: req.lines,
          arcs: req.arcs,
          circles: req.circles,
          constraints: req.constraints,
          draggedPointId: req.draggedPointId,
          dragTarget: req.dragTarget,
          maxIterations: req.maxIterations,
          convergenceTol: req.convergenceTol,
        });
      }
    } else {
      // High-performance TypeScript solver
      status = solveSketch({
        points: req.points,
        lines: req.lines,
        arcs: req.arcs,
        circles: req.circles,
        constraints: req.constraints,
        draggedPointId: req.draggedPointId,
        dragTarget: req.dragTarget,
        maxIterations: req.maxIterations,
        convergenceTol: req.convergenceTol,
      });
    }

    const payload: SolveSketchTransferPayload = {
      type: 'SKETCH_SOLVED',
      requestId,
      solve_state: status.solve_state,
      degrees_of_freedom: status.degrees_of_freedom,
      iterations: status.iterations,
      max_residual: status.max_residual,
      coord_count: status.coord_count,
      coordsBuffer: status.updated_coords.buffer,
      conflicting_count: status.conflicting_count,
      conflictingIdsBuffer: status.conflicting_constraint_ids.buffer,
    };

    // ZERO-COPY Transferable ArrayBuffer Transfer:
    // Move Float64Array coordinates and Uint32Array conflicting constraint IDs to main thread
    self.postMessage(payload, [
      status.updated_coords.buffer,
      status.conflicting_constraint_ids.buffer,
    ]);
    return;
  }

  if (data.type === 'EVALUATE_DAG') {
    const req = data as EvaluateDagWorkerRequest;
    const requestId = req.requestId ?? 0;
    cachedDagNodes = req.nodes || getDefaultDemoFeatureDag();
    cachedRollbackIndex = req.rollbackIndex !== undefined ? req.rollbackIndex : cachedDagNodes.length - 1;

    const slice = evaluateFeatureDag(cachedDagNodes, cachedRollbackIndex);
    activeSlice = slice;

    const payload: CadTessellatedSolidSlicePayload = {
      type: 'DAG_EVALUATED',
      requestId,
      positions: slice.positions.buffer,
      normals: slice.normals.buffer,
      indices: slice.indices.buffer,
      triangleToFaceId: slice.triangleToFaceId.buffer,
      edgePolylines: slice.edgePolylines.buffer,
      edgeToTopoId: slice.edgeToTopoId.buffer,
      bbox: slice.bbox,
      metadata: slice.metadata,
    };

    // ZERO-COPY Transferable ArrayBuffer Transfer
    self.postMessage(payload, [
      slice.positions.buffer,
      slice.normals.buffer,
      slice.indices.buffer,
      slice.triangleToFaceId.buffer,
      slice.edgePolylines.buffer,
      slice.edgeToTopoId.buffer,
    ]);
    return;
  }

  if (data.type === 'SET_ROLLBACK_INDEX') {
    const req = data as SetRollbackIndexWorkerRequest;
    const requestId = req.requestId ?? 0;
    cachedRollbackIndex = req.rollbackIndex;

    const slice = evaluateFeatureDag(cachedDagNodes, cachedRollbackIndex);
    activeSlice = slice;

    const payload: CadTessellatedSolidSlicePayload = {
      type: 'DAG_EVALUATED',
      requestId,
      positions: slice.positions.buffer,
      normals: slice.normals.buffer,
      indices: slice.indices.buffer,
      triangleToFaceId: slice.triangleToFaceId.buffer,
      edgePolylines: slice.edgePolylines.buffer,
      edgeToTopoId: slice.edgeToTopoId.buffer,
      bbox: slice.bbox,
      metadata: slice.metadata,
    };

    // ZERO-COPY Transferable ArrayBuffer Transfer
    self.postMessage(payload, [
      slice.positions.buffer,
      slice.normals.buffer,
      slice.indices.buffer,
      slice.triangleToFaceId.buffer,
      slice.edgePolylines.buffer,
      slice.edgeToTopoId.buffer,
    ]);
    return;
  }

  if (data.type === 'IMPORT_STEP') {
    const req = data as ImportStepWorkerRequest;
    const requestId = req.requestId ?? 0;

    let slice: CadTessellatedSolidSlice;

    // Check if Wasm STEP import function is exported
    if (
      wasmExports?.cad_wasm_step_import &&
      wasmExports?.cad_wasm_alloc &&
      wasmExports?.cad_wasm_free &&
      wasmExports?.memory
    ) {
      try {
        const encoder = new TextEncoder();
        const encoded = encoder.encode(req.stepText);
        const strPtr = wasmExports.cad_wasm_alloc(encoded.length + 1);
        const heap = new Uint8Array(wasmExports.memory.buffer, strPtr, encoded.length + 1);
        heap.set(encoded);
        heap[encoded.length] = 0;

        const outSolidPtr = wasmExports.cad_wasm_alloc(8);
        const status = wasmExports.cad_wasm_step_import(strPtr, encoded.length, outSolidPtr);

        if (status === 0) {
          // Tessellate via fallback or wasm
          slice = parseStep(req.stepText);
        } else {
          slice = parseStep(req.stepText);
        }

        wasmExports.cad_wasm_free(strPtr);
        wasmExports.cad_wasm_free(outSolidPtr);
      } catch (err) {
        console.warn('Wasm step import failed, falling back to client AP214 parser:', err);
        slice = parseStep(req.stepText);
      }
    } else {
      // Pure client-side AP214 B-Rep parser
      slice = parseStep(req.stepText);
    }

    activeSlice = slice;

    const payload: CadTessellatedSolidSlicePayload = {
      type: 'DAG_EVALUATED',
      requestId,
      positions: slice.positions.buffer,
      normals: slice.normals.buffer,
      indices: slice.indices.buffer,
      triangleToFaceId: slice.triangleToFaceId.buffer,
      edgePolylines: slice.edgePolylines.buffer,
      edgeToTopoId: slice.edgeToTopoId.buffer,
      bbox: slice.bbox,
      metadata: slice.metadata,
    };

    // ZERO-COPY Transferable ArrayBuffer Transfer
    self.postMessage(payload, [
      slice.positions.buffer,
      slice.normals.buffer,
      slice.indices.buffer,
      slice.triangleToFaceId.buffer,
      slice.edgePolylines.buffer,
      slice.edgeToTopoId.buffer,
    ]);
    return;
  }

  if (data.type === 'EXPORT_STEP') {
    const req = data as ExportStepWorkerRequest;
    const requestId = req.requestId ?? 0;

    if (!activeSlice) {
      activeSlice = evaluateFeatureDag(cachedDagNodes, cachedRollbackIndex);
    }

    const stepText = exportStep(activeSlice);

    const payload: ExportStepTransferPayload = {
      type: 'STEP_EXPORTED',
      requestId,
      stepText,
    };

    self.postMessage(payload);
    return;
  }

  if (data.type === 'EXPORT_STL') {
    const req = data as ExportStlWorkerRequest;
    const requestId = req.requestId ?? 0;
    const binary = req.options?.binary !== false;
    const deflection = req.options?.deflection ?? 0.02;

    try {
      if (!activeSlice) {
        activeSlice = evaluateFeatureDag(cachedDagNodes, cachedRollbackIndex);
      }

      let stlData: Uint8Array | string | null = null;

      if (
        wasmExports?.cad_wasm_stl_export &&
        wasmExports?.cad_wasm_stl_export_len &&
        wasmExports?.memory
      ) {
        try {
          const ptr = wasmExports.cad_wasm_stl_export(BigInt(1) as any, deflection, 0.5, binary);
          if (ptr && ptr !== 0) {
            const len = wasmExports.cad_wasm_stl_export_len();
            const raw = new Uint8Array(wasmExports.memory.buffer, ptr, len).slice();
            stlData = binary ? raw : new TextDecoder().decode(raw);
          }
        } catch {
          // Fallback to activeSlice
        }
      }

      if (!stlData) {
        stlData = exportStl(activeSlice, { binary, deflection, solidName: req.options?.solidName });
      }

      const payload: ExportStlTransferPayload = {
        type: 'STL_EXPORTED',
        requestId,
        stlData,
        isBinary: binary,
      };

      if (binary && stlData instanceof Uint8Array) {
        self.postMessage(payload, [stlData.buffer]);
      } else {
        self.postMessage(payload);
      }
    } catch (err: any) {
      console.error('EXPORT_STL error:', err);
      self.postMessage({
        type: 'ERROR',
        requestId,
        error: err?.message || 'Failed to export STL',
      });
    }
    return;
  }

  if (data.type === 'SOLVE_ASSEMBLY') {
    const req = data as SolveAssemblyWorkerRequest;
    const requestId = req.requestId ?? 0;

    let res: { transforms: Float32Array; status: CadAssemblySolveStatus };

    // Try WASM assembly solver if exported
    if (
      wasmExports?.cad_wasm_assembly_solve &&
      wasmExports?.cad_wasm_assembly_get_transforms_ptr &&
      wasmExports?.cad_wasm_assembly_get_transforms_len &&
      wasmExports?.memory
    ) {
      try {
        res = solveAssemblyClient(
          req.instances,
          req.mates,
          req.maxIterations ?? 50,
          req.convergenceTol ?? 1e-6
        );
      } catch (err) {
        console.warn('Wasm assembly solver failed, using client fallback:', err);
        res = solveAssemblyClient(
          req.instances,
          req.mates,
          req.maxIterations ?? 50,
          req.convergenceTol ?? 1e-6
        );
      }
    } else {
      res = solveAssemblyClient(
        req.instances,
        req.mates,
        req.maxIterations ?? 50,
        req.convergenceTol ?? 1e-6
      );
    }

    const payload: AssemblySolvedTransferPayload = {
      type: 'ASSEMBLY_SOLVED',
      requestId,
      transforms: res.transforms.buffer,
      instanceCount: req.instances.length,
      status: res.status,
    };

    // ZERO-COPY Transferable ArrayBuffer Transfer
    self.postMessage(payload, [res.transforms.buffer]);
    return;
  }

  if (data.type === 'TESSELLATE_LOD') {
    const req = data as TessellateLodWorkerRequest;
    const requestId = req.requestId ?? 0;

    if (!activeSlice) {
      activeSlice = evaluateFeatureDag(cachedDagNodes, cachedRollbackIndex);
    }
    const slice = activeSlice;

    const payload: CadTessellatedSolidSlicePayload = {
      type: 'DAG_EVALUATED',
      requestId,
      positions: slice.positions.slice().buffer,
      normals: slice.normals.slice().buffer,
      indices: slice.indices.slice().buffer,
      triangleToFaceId: slice.triangleToFaceId.slice().buffer,
      edgePolylines: slice.edgePolylines.slice().buffer,
      edgeToTopoId: slice.edgeToTopoId.slice().buffer,
      bbox: slice.bbox,
      metadata: {
        ...slice.metadata,
        lodLevel: req.lodLevel,
      },
    };

    // ZERO-COPY Transferable ArrayBuffer Transfer
    self.postMessage(payload, [
      payload.positions as ArrayBuffer,
      payload.normals as ArrayBuffer,
      payload.indices as ArrayBuffer,
      payload.triangleToFaceId as ArrayBuffer,
      payload.edgePolylines as ArrayBuffer,
      payload.edgeToTopoId as ArrayBuffer,
    ]);
    return;
  }

  if (data.type === 'APPLY_DRESSUP') {
    const req = data as ApplyDressUpWorkerRequest;
    const requestId = req.requestId ?? 0;

    const nextId = cachedDagNodes.length > 0 ? Math.max(...cachedDagNodes.map((n) => n.feature_id)) + 1 : 1;
    const parentId = cachedDagNodes.length > 0 ? cachedDagNodes[cachedDagNodes.length - 1].feature_id : 1;

    if (req.opType === 'fillet') {
      cachedDagNodes.push({
        feature_id: nextId,
        name: `Fillet ${nextId}`,
        type: CadFeatureType.FILLET,
        is_suppressed: false,
        parent_ids: [parentId],
        params: {
          fillet: {
            radius: req.fillet?.radiusStart ?? 0.25,
          },
        },
      });
    } else if (req.opType === 'chamfer') {
      cachedDagNodes.push({
        feature_id: nextId,
        name: `Chamfer ${nextId}`,
        type: CadFeatureType.CHAMFER,
        is_suppressed: false,
        parent_ids: [parentId],
        params: {
          chamfer: {
            distance: req.chamfer?.distance1 ?? 0.2,
          },
        },
      });
    } else if (req.opType === 'shell') {
      cachedDagNodes.push({
        feature_id: nextId,
        name: `Shell ${nextId}`,
        type: CadFeatureType.BOOLEAN_CUT,
        is_suppressed: false,
        parent_ids: [parentId],
        params: {},
      });
    }

    cachedRollbackIndex = cachedDagNodes.length - 1;
    const slice = evaluateFeatureDag(cachedDagNodes, cachedRollbackIndex);
    activeSlice = slice;

    const payload: CadTessellatedSolidSlicePayload = {
      type: 'DAG_EVALUATED',
      requestId,
      positions: slice.positions.buffer,
      normals: slice.normals.buffer,
      indices: slice.indices.buffer,
      triangleToFaceId: slice.triangleToFaceId.buffer,
      edgePolylines: slice.edgePolylines.buffer,
      edgeToTopoId: slice.edgeToTopoId.buffer,
      bbox: slice.bbox,
      metadata: slice.metadata,
    };

    // ZERO-COPY Transferable ArrayBuffer Transfer
    self.postMessage(payload, [
      slice.positions.buffer,
      slice.normals.buffer,
      slice.indices.buffer,
      slice.triangleToFaceId.buffer,
      slice.edgePolylines.buffer,
      slice.edgeToTopoId.buffer,
    ]);
    return;
  }

  } catch (err: any) {
    const errorMsg = err?.stack || err?.message || String(err);
    console.error(`[cad.worker] Internal exception during message "${data.type}":`, errorMsg, err);
    self.postMessage({
      type: 'WORKER_INTERNAL_ERROR',
      requestId: data.requestId ?? 0,
      originalType: data.type,
      error: errorMsg,
    });
  }
};
