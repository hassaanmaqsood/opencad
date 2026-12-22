/**
 * @file session.ts
 * Unified Stateful OpenCAD SDK Workflow (`OpenCad.init(cfg)` -> `cad.build(source, opts)` -> zero-re-eval exports).
 * Works identically across Browser Main Thread, Web Workers, Node.js, and Bun.
 */

import { loadKernelWasm, type LoadKernelWasmOptions, type WasmBinarySource } from './loader.js';
import type { TriangleDifferentialProbe, EvalTelemetryReport } from './types.js';
export type { TriangleDifferentialProbe, EvalTelemetryReport, SolverDofReport, AssertTelemetryItem } from './types.js';

export interface KernelRuntimeConfig {
  defaultOctreeDepth?: number;
  minOctreeDepth?: number;
  maxOctreeDepth?: number;
  defaultQefReg?: number;
  sharpEdgeRecovery?: boolean;
  foldRepairIters?: number;
  defaultChordTolMm?: number;
  defaultAngleTolRad?: number;
  sliverCleanupPasses?: number;
  viewportCreaseAngleDeg?: number;
  maxWasmMemoryBytes?: number;
  maxActiveLeaves?: number;
  maxOutputTriangles?: number;
  maxSolverIterations?: number;
  evalFuelLimit?: number;
}

export interface EffectiveKernelConfig {
  abi_version: number;
  min_octree_depth: number;
  default_octree_depth: number;
  max_octree_depth: number;
  default_qef_reg: number;
  sharp_edge_recovery: boolean;
  fold_repair_enabled: boolean;
  fold_repair_iters: number;
  default_chord_tol_mm: number;
  default_angle_tol_rad: number;
  sliver_cleanup_enabled: boolean;
  sliver_cleanup_passes: number;
  viewport_crease_angle_deg: number;
  max_wasm_memory_bytes: number;
  max_active_leaves: number;
  max_output_triangles: number;
  max_solver_iterations: number;
  eval_fuel_limit: number;
  wasm_initial_memory_pages: number;
  wasm_max_memory_pages: number;
}

export type DwgConverterHook = (dxfBytes: Uint8Array) => Uint8Array | Promise<Uint8Array>;

export interface OpenCadInitConfig {
  wasm?: LoadKernelWasmOptions | WasmBinarySource;
  kernel?: KernelRuntimeConfig;
  /** Optional Option-A Apache-2.0-clean converter hook turning 4-layer DXF bytes into DWG bytes. */
  dwgConverter?: DwgConverterHook;
}

export interface FieldUploadDescriptor {
  slot: number;
  data: Float32Array | Float64Array;
  grid: [number, number, number];
  bbox?: [number, number, number, number, number, number];
  semantic?: number;
}

export interface BuildOptions {
  vars?: Record<string, number>;
  imports?: Record<string, string | Uint8Array>;
  fields?: FieldUploadDescriptor[];
  chordTol?: number;
  angleTol?: number;
  /** When true, runs kernel `cdml_autofix` before compiling. Default: false. */
  autofix?: boolean;
}

export interface MeshCheckReport {
  pass: boolean;
  V: number;
  E: number;
  F: number;
  chi: number;
  openE: number;
  nmE: number;
  om: number;
  degen: number;
  needles: number;
  maxAR: number;
  signedVolume: number;
  bbox: [number, number, number, number, number, number];
}

export interface InstanceTemplateData {
  positions: Float32Array;
  normals: Float32Array;
  indices: Uint32Array;
  instances: Float32Array;
}

export interface TessellationData {
  positions: Float32Array;
  normals: Float32Array;
  indices: Uint32Array;
  faceIds: BigUint64Array;
  edgeVertices: Float32Array;
  bbox: [number, number, number, number, number, number];
  vertexCount: number;
  triangleCount: number;
  solidId?: number;
  instanceTemplates?: InstanceTemplateData[];
}

export interface ThreeMeshData extends TessellationData {
  transferables: ArrayBuffer[];
}

export interface OpenCadModelExports {
  readonly three: ThreeMeshData;
  toThreeData(): ThreeMeshData;
  toTessellation(): TessellationData;
  toStl(opts?: { binary?: boolean }): Uint8Array | string;
  toStep(): string;
  toImage(opts?: ImageExportOptions): Uint8Array;
  toVector(opts?: VectorExportOptions): Promise<string | Uint8Array>;
  toSection(opts?: SectionQueryOptions): string | Uint8Array | SdfSliceGrid;
  extractPartEdges(edgeMask?: number, viewDir?: [number, number, number]): Float32Array;
  sectionViews(): any[];
  check(): MeshCheckReport;
  materials(): MaterialsReport;
  probe(probeId: string): number;
  probeTriangle(triIndex: number): TriangleDifferentialProbe | null;
  evalTelemetry(): EvalTelemetryReport;
}

export interface MaterialPropertyReport {
  id: string;
  name: string;
  color?: string;
  mass_g: number | null;
  props: Record<string, number | string>;
}

export interface MaterialsReport {
  active_material: string | null;
  volume_mm3: number;
  mass_g: number | null;
  materials: MaterialPropertyReport[];
}

export type ViewPreset = 'front' | 'top' | 'right' | 'iso';

export interface ImageExportOptions {
  format?: 'png' | 'ppm' | 'bmp';
  view?: ViewPreset;
  dir?: [number, number, number];
  up?: [number, number, number];
  width?: number;
  height?: number;
  shaded?: boolean;
  hidden?: boolean;
  centerlines?: boolean;
  edgeMask?: number;
  highlightOpen?: boolean;
  highlightBackfaces?: boolean;
}

export interface VectorExportOptions {
  format?: 'svg' | 'dxf' | 'dwg';
  view?: ViewPreset;
  dir?: [number, number, number];
  up?: [number, number, number];
  hidden?: boolean;
  centerlines?: boolean;
  edgeMask?: number;
  /** Optional per-call Option-A Apache-2.0-clean converter hook turning 4-layer DXF bytes into DWG bytes. */
  dwgConverter?: DwgConverterHook;
}

export interface SectionQueryOptions {
  format?: 'svg' | 'dxf' | 'png' | 'ppm' | 'bmp' | 'sdf';
  mode?: '2d' | 'cutaway3d';
  plane?: 'XY' | 'XZ' | 'YZ';
  offset?: number;
  origin?: [number, number, number];
  normal?: [number, number, number];
  hatchSpacing?: number;
  hatchAngle?: number;
  background?: boolean;
  width?: number;
  height?: number;
  view?: ViewPreset;
  dir?: [number, number, number];
  up?: [number, number, number];
  shaded?: boolean;
  edgeMask?: number;
  halfU?: number;
  halfV?: number;
  res?: number;
}

export interface SdfSliceGrid {
  res: number;
  halfU: number;
  halfV: number;
  maxAbs: number;
  values: Float32Array;
}

export interface DiagnosticInfo {
  code?: string;
  name?: string;
  id?: string;
  element_id?: string;
  line?: number;
  message?: string;
  fix_hint?: string;
  raw: string;
}

const VIEW_PRESET_ID: Record<ViewPreset, number> = {
  front: 0,
  top: 1,
  right: 2,
  iso: 3,
};

const VIEW_PRESET_VECS: Record<ViewPreset, { dir: [number, number, number]; up: [number, number, number] }> = {
  front: { dir: [0, -1, 0], up: [0, 0, 1] },
  top: { dir: [0, 0, 1], up: [0, 1, 0] },
  right: { dir: [1, 0, 0], up: [0, 0, 1] },
  iso: { dir: [1, -1, 0.8], up: [0, 0, 1] },
};

function resolveSectionPlane(opts: SectionQueryOptions): { origin: [number, number, number]; normal: [number, number, number] } {
  let normal: [number, number, number] = [0, 0, 1];
  if (opts.plane === 'XZ') normal = [0, 1, 0];
  else if (opts.plane === 'YZ') normal = [1, 0, 0];
  if (opts.normal) normal = [opts.normal[0], opts.normal[1], opts.normal[2]];

  const len = Math.hypot(normal[0], normal[1], normal[2]) || 1;
  normal = [normal[0] / len, normal[1] / len, normal[2] / len];

  let origin: [number, number, number] = [0, 0, 0];
  if (opts.origin) {
    origin = [opts.origin[0], opts.origin[1], opts.origin[2]];
  } else if (opts.offset !== undefined) {
    origin = [normal[0] * opts.offset, normal[1] * opts.offset, normal[2] * opts.offset];
  }
  return { origin, normal };
}

/**
 * Pure Three.js BufferGeometry adapter (zero primitive geometry synthesis — consumes kernel buffers directly).
 */
export function buildThreeGroup(
  THREE: any,
  data: TessellationData,
  opts: { color?: number; edgeColor?: number; metalness?: number; roughness?: number } = {}
): any {
  const group = new THREE.Group();
  const geom = new THREE.BufferGeometry();
  geom.setAttribute('position', new THREE.BufferAttribute(data.positions, 3));
  if (data.normals.length === data.positions.length) {
    geom.setAttribute('normal', new THREE.BufferAttribute(data.normals, 3));
  }
  geom.setIndex(new THREE.BufferAttribute(data.indices, 1));
  geom.computeBoundingBox();
  geom.computeBoundingSphere();

  const mat = new THREE.MeshStandardMaterial({
    color: opts.color ?? 0x94a3b8,
    metalness: opts.metalness ?? 0.25,
    roughness: opts.roughness ?? 0.45,
    side: THREE.FrontSide,
  });
  const mesh = new THREE.Mesh(geom, mat);
  mesh.name = 'opencad_solid';
  mesh.userData = { faceIds: data.faceIds, bbox: data.bbox };
  group.add(mesh);

  if (data.edgeVertices.length >= 6) {
    const edgeGeom = new THREE.BufferGeometry();
    edgeGeom.setAttribute('position', new THREE.BufferAttribute(data.edgeVertices, 3));
    const edgeMat = new THREE.LineBasicMaterial({ color: opts.edgeColor ?? 0x0f172a });
    const lines = new THREE.LineSegments(edgeGeom, edgeMat);
    lines.name = 'opencad_edges';
    group.add(lines);
  }
  return group;
}

function computeMeshCheckFromBuffers(positions: Float32Array, indices: Uint32Array): MeshCheckReport {
  const nVerts = Math.floor(positions.length / 3);
  const nTris = Math.floor(indices.length / 3);
  if (nVerts === 0 || nTris === 0) {
    return {
      pass: false,
      V: 0,
      E: 0,
      F: 0,
      chi: 0,
      openE: 0,
      nmE: 0,
      om: 0,
      degen: 0,
      needles: 0,
      maxAR: 0,
      signedVolume: 0,
      bbox: [0, 0, 0, 0, 0, 0],
    };
  }

  // Quantize vertices to 1e-4 mm so split crease normals weld cleanly for Euler-Poincaré check
  const weldMap = new Map<string, number>();
  const vertRemap = new Uint32Array(nVerts);
  const weldedPos: number[] = [];
  let minX = Infinity, minY = Infinity, minZ = Infinity;
  let maxX = -Infinity, maxY = -Infinity, maxZ = -Infinity;

  for (let i = 0; i < nVerts; i++) {
    const x = positions[i * 3 + 0];
    const y = positions[i * 3 + 1];
    const z = positions[i * 3 + 2];
    if (x < minX) minX = x;
    if (y < minY) minY = y;
    if (z < minZ) minZ = z;
    if (x > maxX) maxX = x;
    if (y > maxY) maxY = y;
    if (z > maxZ) maxZ = z;
    const key = `${Math.round(x * 1e4)},${Math.round(y * 1e4)},${Math.round(z * 1e4)}`;
    let wid = weldMap.get(key);
    if (wid === undefined) {
      wid = weldedPos.length / 3;
      weldMap.set(key, wid);
      weldedPos.push(x, y, z);
    }
    vertRemap[i] = wid;
  }

  // Edge incidence tracking: undirected key -> [fwdCount, bwdCount]
  const edgeCounts = new Map<string, number>();
  const edgeDir = new Map<string, number>();
  let degen = 0;
  let needles = 0;
  let maxAR = 0;
  let vol6 = 0;
  let validFaces = 0;

  for (let t = 0; t < nTris; t++) {
    const a = vertRemap[indices[t * 3 + 0]];
    const b = vertRemap[indices[t * 3 + 1]];
    const c = vertRemap[indices[t * 3 + 2]];
    if (a === b || b === c || c === a) {
      degen++;
      continue;
    }
    const ax = weldedPos[a * 3], ay = weldedPos[a * 3 + 1], az = weldedPos[a * 3 + 2];
    const bx = weldedPos[b * 3], by = weldedPos[b * 3 + 1], bz = weldedPos[b * 3 + 2];
    const cx = weldedPos[c * 3], cy = weldedPos[c * 3 + 1], cz = weldedPos[c * 3 + 2];

    const e0x = bx - ax, e0y = by - ay, e0z = bz - az;
    const e1x = cx - ax, e1y = cy - ay, e1z = cz - az;
    const e2x = cx - bx, e2y = cy - by, e2z = cz - bz;
    const crx = e0y * e1z - e0z * e1y;
    const cry = e0z * e1x - e0x * e1z;
    const crz = e0x * e1y - e0y * e1x;
    const area2 = Math.hypot(crx, cry, crz);
    if (!(area2 > 1e-12)) {
      degen++;
      continue;
    }
    validFaces++;
    vol6 += ax * (by * cz - bz * cy) - ay * (bx * cz - bz * cx) + az * (bx * cy - by * cx);

    const l0 = Math.hypot(e0x, e0y, e0z);
    const l1 = Math.hypot(e1x, e1y, e1z);
    const l2 = Math.hypot(e2x, e2y, e2z);
    const lmax = Math.max(l0, l1, l2);
    const hMin = area2 / lmax;
    const ar = hMin > 1e-12 ? lmax / hMin : 1e6;
    if (ar > maxAR) maxAR = ar;
    if (ar > 20.0) needles++;

    const edges: [number, number][] = [[a, b], [b, c], [c, a]];
    for (const [u, v] of edges) {
      const lo = u < v ? u : v;
      const hi = u < v ? v : u;
      const k = `${lo}:${hi}`;
      edgeCounts.set(k, (edgeCounts.get(k) ?? 0) + 1);
      const delta = u < v ? 1 : -1;
      edgeDir.set(k, (edgeDir.get(k) ?? 0) + delta);
    }
  }

  let openE = 0;
  let nmE = 0;
  let om = 0;
  for (const [k, cnt] of edgeCounts.entries()) {
    if (cnt === 1) openE++;
    else if (cnt > 2) nmE++;
    else if (cnt === 2 && (edgeDir.get(k) ?? 0) !== 0) om++;
  }

  const V = weldedPos.length / 3;
  const E = edgeCounts.size;
  const F = validFaces;
  const chi = V - E + F;
  const pass = F >= 4 && openE === 0 && nmE === 0 && om === 0 && degen === 0;

  return {
    pass,
    V,
    E,
    F,
    chi,
    openE,
    nmE,
    om,
    degen,
    needles,
    maxAR,
    signedVolume: vol6 / 6.0,
    bbox: [minX, minY, minZ, maxX, maxY, maxZ],
  };
}

/**
 * Stateful OpenCAD session holding a single cached WebAssembly instance.
 * Canonical 4-stage lifecycle (View strictly separated from Data):
 *   `OpenCad.initialize(cfg?)` -> `cad.cdml(source, opts?)` -> `exports(...)` -> `cad.clear()`
 * Backward-compatible aliases `init` / `build` / `dispose` remain supported.
 */
export class OpenCad {
  public readonly memory: WebAssembly.Memory;
  public readonly wasmExports: any;
  public readonly shared: boolean;
  private readonly dwgConverter?: DwgConverterHook;
  private _evalCount = 0;
  private _clearCount = 0;
  private _disposed = false;
  private _activeModel: OpenCadModel | null = null;
  private readonly enc = new TextEncoder();
  private readonly dec = new TextDecoder();
  private scratchCursor = 0x300000;

  private constructor(
    wasmExports: any,
    memory: WebAssembly.Memory,
    shared: boolean,
    dwgConverter?: DwgConverterHook
  ) {
    this.wasmExports = wasmExports;
    this.memory = memory;
    this.shared = shared;
    this.dwgConverter = dwgConverter;
  }

  /** Memory mode indicator derived from the backing WebAssembly.Memory buffer. */
  public get memoryMode(): 'SAB' | 'Single' {
    return typeof SharedArrayBuffer === 'function' && this.memory.buffer instanceof SharedArrayBuffer ? 'SAB' : 'Single';
  }

  /** Number of times `cdml_eval_document` has been invoked on this WASM instance. */
  public get evalCount(): number {
    return this._evalCount;
  }

  /** Number of times `clear()` has been invoked on this session. */
  public get clearCount(): number {
    return this._clearCount;
  }

  /** Active evaluated model handle, or null after `clear()` / before first `cdml()`. */
  public get activeModel(): OpenCadModel | null {
    return this._activeModel;
  }

  /** Zero-re-eval export accessors for the currently active model. */
  public get exports(): OpenCadModelExports {
    if (!this._activeModel) {
      throw new Error('OpenCad.exports: no active model — call cdml(source, opts?) first');
    }
    return this._activeModel.exports;
  }

  /** Canonical Stage 1: Boot WASM once with optional runtime config (`shared: 'auto'`). */
  public static async initialize(cfg: OpenCadInitConfig = {}): Promise<OpenCad> {
    const wasmOpts: LoadKernelWasmOptions =
      cfg.wasm && typeof cfg.wasm === 'object' && !(cfg.wasm instanceof URL) && !(cfg.wasm instanceof Uint8Array) && !(cfg.wasm instanceof ArrayBuffer) && !(cfg.wasm instanceof WebAssembly.Module)
        ? (cfg.wasm as LoadKernelWasmOptions)
        : { source: cfg.wasm as WasmBinarySource | undefined };

    const bundle = await loadKernelWasm(wasmOpts);
    const api = bundle.exports as any;
    const mem = bundle.memory ?? (api.memory as WebAssembly.Memory);
    if (!mem) {
      throw new Error('OpenCad.initialize: WebAssembly.Memory unavailable');
    }

    if (typeof api.kernel_init === 'function') {
      api.kernel_init();
    } else if (typeof api.cad_kernel_init === 'function') {
      api.cad_kernel_init();
    }

    const session = new OpenCad(api, mem, Boolean(bundle.shared), cfg.dwgConverter);

    if (cfg.kernel && typeof api.cad_kernel_init_json === 'function') {
      const jsonStr = JSON.stringify(cfg.kernel);
      const { ptr, len } = session.writeBytes(session.enc.encode(jsonStr));
      const rc = Number(api.cad_kernel_init_json(ptr, len));
      if (rc !== 0) {
        throw new Error(`OpenCad.initialize: cad_kernel_init_json failed (status=${rc})`);
      }
    }

    return session;
  }

  /** Backward-compatible alias for `OpenCad.initialize(cfg?)`. */
  public static async init(cfg: OpenCadInitConfig = {}): Promise<OpenCad> {
    return OpenCad.initialize(cfg);
  }

  /** Allocate/write temporary bytes inside WASM linear memory (prefers cad_shared_alloc, falls back to scratch). */
  public writeBytes(bytes: Uint8Array): { ptr: number; len: number; heapAllocated: boolean } {
    const api = this.wasmExports;
    if (bytes.length === 0) return { ptr: 0x300000, len: 0, heapAllocated: false };
    if (typeof api.cad_shared_alloc === 'function' && bytes.length > 0x70000) {
      const ptr = Number(api.cad_shared_alloc(bytes.length));
      if (ptr) {
        new Uint8Array(this.memory.buffer, ptr, bytes.length).set(bytes);
        return { ptr, len: bytes.length, heapAllocated: true };
      }
    }
    this.scratchCursor = (this.scratchCursor + 15) & ~15;
    if (this.scratchCursor + bytes.length + 32 > 0x3E8000) {
      this.scratchCursor = 0x300000;
    }
    const ptr = this.scratchCursor;
    new Uint8Array(this.memory.buffer, ptr, bytes.length).set(bytes);
    this.scratchCursor += bytes.length + 16;
    return { ptr, len: bytes.length, heapAllocated: false };
  }

  public freeBytes(buf: { ptr: number; len: number; heapAllocated: boolean }): void {
    if (buf.heapAllocated && buf.ptr && typeof this.wasmExports.cad_shared_free === 'function') {
      this.wasmExports.cad_shared_free(buf.ptr, buf.len);
    }
  }

  public readDiagnostic(): DiagnosticInfo {
    const api = this.wasmExports;
    let raw = '';
    if (typeof api.get_string_ptr === 'function' && typeof api.get_string_len === 'function') {
      const p = Number(api.get_string_ptr());
      const l = Number(api.get_string_len());
      if (p && l > 0) {
        raw = this.dec.decode(new Uint8Array(this.memory.buffer, p, l).slice());
      }
    }
    if (raw.startsWith('{')) {
      try {
        const parsed = JSON.parse(raw);
        return { ...parsed, raw };
      } catch {
        // fall through
      }
    }
    return { message: raw, raw };
  }

  /** Deterministically repair malformed CDML XML or CDML-C source inside the WASM kernel. */
  public autofix(source: string): string {
    const api = this.wasmExports;
    if (typeof api.cdml_autofix !== 'function') {
      throw new Error('OpenCad.autofix: kernel binary does not export cdml_autofix');
    }
    const srcBuf = this.writeBytes(this.enc.encode(source));
    try {
      const outLen = Number(api.cdml_autofix(srcBuf.ptr, srcBuf.len));
      if (!outLen) return source;
      const outPtr = Number(api.get_autofix_ptr());
      if (!outPtr) return source;
      return this.dec.decode(new Uint8Array(this.memory.buffer, outPtr, outLen).slice());
    } finally {
      this.freeBytes(srcBuf);
    }
  }

  /** Query the active clamped runtime kernel configuration JSON. */
  public effectiveConfig(): EffectiveKernelConfig {
    const api = this.wasmExports;
    if (typeof api.cad_kernel_get_effective_config !== 'function') {
      throw new Error('OpenCad.effectiveConfig: kernel binary does not export cad_kernel_get_effective_config');
    }
    const outPtrAddr = 0x3E9000;
    const outLenAddr = 0x3E9004;
    const rc = Number(api.cad_kernel_get_effective_config(outPtrAddr, outLenAddr));
    if (rc !== 0) {
      throw new Error(`cad_kernel_get_effective_config failed (${rc})`);
    }
    const dv = new DataView(this.memory.buffer);
    const ptr = dv.getUint32(outPtrAddr, true);
    const len = dv.getUint32(outLenAddr, true);
    const jsonStr = this.dec.decode(new Uint8Array(this.memory.buffer, ptr, len).slice());
    return JSON.parse(jsonStr) as EffectiveKernelConfig;
  }

  /** Upload an OCFD v1 voxel field directly into 0x1F0000 shared memory. */
  public uploadField(desc: FieldUploadDescriptor): void {
    const [gx, gy, gz] = desc.grid;
    const FIELD_BASE = 0x1F0000;
    const PAYLOAD_OFF = 64;
    const isF64 = desc.data instanceof Float64Array;
    const dv = new DataView(this.memory.buffer, FIELD_BASE, PAYLOAD_OFF);
    dv.setUint32(0x00, 0x4446434F, true); // "OCFD"
    dv.setUint16(0x04, 1, true);
    dv.setUint16(0x06, isF64 ? 1 : 0, true);
    dv.setUint32(0x08, gx, true);
    dv.setUint32(0x0C, gy, true);
    dv.setUint32(0x10, gz, true);
    dv.setUint32(0x14, PAYLOAD_OFF, true);
    const hasBbox = Boolean(desc.bbox);
    dv.setUint32(0x18, hasBbox ? 0x01 : 0x00, true);
    if (desc.bbox) {
      dv.setFloat32(0x20, desc.bbox[0], true);
      dv.setFloat32(0x24, desc.bbox[1], true);
      dv.setFloat32(0x28, desc.bbox[2], true);
      dv.setFloat32(0x2C, desc.bbox[3], true);
      dv.setFloat32(0x30, desc.bbox[4], true);
      dv.setFloat32(0x34, desc.bbox[5], true);
    }
    dv.setUint32(0x38, desc.semantic ?? 0, true);
    dv.setUint32(0x3C, 0, true);

    if (isF64) {
      new Float64Array(this.memory.buffer, FIELD_BASE + PAYLOAD_OFF, desc.data.length).set(desc.data);
    } else {
      new Float32Array(this.memory.buffer, FIELD_BASE + PAYLOAD_OFF, desc.data.length).set(desc.data);
    }
    dv.setUint32(0x18, (hasBbox ? 0x01 : 0x00) | 0x02, true); // READY
    if (typeof SharedArrayBuffer === 'function' && this.memory.buffer instanceof SharedArrayBuffer) {
      Atomics.add(new Int32Array(this.memory.buffer), (FIELD_BASE + 0x1C) >> 2, 1);
    }
  }

  /**
   * Canonical Stage 4: Explicitly free active solid/tessellation/export state in WASM
   * and zero JS model references while keeping the initialized kernel session alive.
   */
  public clear(): void {
    if (this._disposed) return;
    this._clearCount += 1;
    if (this._activeModel) {
      this._activeModel._markCleared();
      this._activeModel = null;
    }
    this.scratchCursor = 0x300000;
    if (typeof this.wasmExports.cad_kernel_clear === 'function') {
      this.wasmExports.cad_kernel_clear();
    } else {
      // Fallback for older WASM binaries without cad_kernel_clear: zero tess control header
      try {
        new Uint8Array(this.memory.buffer, 0x0F0000, 0x80).fill(0);
      } catch {
        // ignore
      }
    }
  }

  /**
   * Canonical Stage 2: Compile/evaluate CDML XML or CDML-C with optional `{ vars, imports, fields }`.
   * Automatically invokes `clear()` first when a prior model is active so no stale geometry/memory leaks.
   * All subsequent exports on the returned `OpenCadModel` reuse the built solid with ZERO re-evaluation.
   */
  public cdml(source: string, opts: BuildOptions = {}): OpenCadModel {
    if (this._disposed) throw new Error('OpenCad session has been disposed');
    if (this._activeModel !== null) {
      this.clear();
    }
    const api = this.wasmExports;
    const effectiveSource = opts.autofix ? this.autofix(source) : source;

    if (opts.imports && typeof api.cdml_register_import === 'function') {
      for (const [relPath, content] of Object.entries(opts.imports)) {
        const pBuf = this.writeBytes(this.enc.encode(relPath));
        const cBytes = typeof content === 'string' ? this.enc.encode(content) : content;
        const cBuf = this.writeBytes(cBytes);
        try {
          api.cdml_register_import(pBuf.ptr, pBuf.len, cBuf.ptr, cBuf.len);
        } finally {
          this.freeBytes(pBuf);
          this.freeBytes(cBuf);
        }
      }
    }

    if (opts.fields) {
      for (const f of opts.fields) {
        this.uploadField(f);
      }
    }

    const docBuf = this.writeBytes(this.enc.encode(effectiveSource));
    let status: number;
    try {
      this._evalCount += 1;
      status = Number(api.cdml_eval_document(docBuf.ptr, docBuf.len));
    } finally {
      this.freeBytes(docBuf);
    }

    if (status === 0 && opts.vars) {
      for (const [k, v] of Object.entries(opts.vars)) {
        const idBuf = this.writeBytes(this.enc.encode(k));
        try {
          status = Number(api.cdml_set_var(idBuf.ptr, idBuf.len, v));
        } finally {
          this.freeBytes(idBuf);
        }
        if (status !== 0) break;
      }
    }

    const activeSolid = status === 0 && typeof api.cdml_get_active_solid === 'function'
      ? BigInt.asUintN(64, BigInt(api.cdml_get_active_solid()))
      : 0n;

    if (status === 0 && activeSolid !== 0n) {
      const posLen = typeof api.get_positions_len === 'function' ? Number(api.get_positions_len()) : 0;
      const packTris = typeof api.get_instance_pack_total_tris === 'function' ? Number(api.get_instance_pack_total_tris()) : 0;
      const dv = new DataView(this.memory.buffer, 0x0F0000, 32);
      const tessSolid = (BigInt(dv.getUint32(0x1C, true)) << 32n) | BigInt(dv.getUint32(0x00, true));
      const needsTess = (posLen === 0 && packTris === 0) || (packTris === 0 && tessSolid !== activeSolid);
      if (needsTess || opts.chordTol !== undefined || opts.angleTol !== undefined) {
        const cfg = this.effectiveConfig();
        const cTol = opts.chordTol ?? cfg.default_chord_tol_mm;
        const aTol = opts.angleTol ?? cfg.default_angle_tol_rad;
        api.solid_tessellate(activeSolid, cTol, aTol);
      }
    }

    const diag = this.readDiagnostic();
    const model = new OpenCadModel(this, status, diag, activeSolid, this.dwgConverter);
    this._activeModel = status === 0 ? model : null;
    return model;
  }

  /** Backward-compatible alias for `cad.cdml(source, opts?)`. */
  public build(source: string, opts: BuildOptions = {}): OpenCadModel {
    return this.cdml(source, opts);
  }

  public dispose(): void {
    if (this._disposed) return;
    if (this._activeModel) {
      this._activeModel._markCleared();
      this._activeModel = null;
    }
    this._disposed = true;
    if (typeof this.wasmExports.cad_kernel_deinit === 'function') {
      try {
        this.wasmExports.cad_kernel_deinit();
      } catch {
        // ignore teardown errors
      }
    }
  }
}

/**
 * Built parametric CAD model handle inside a cached `OpenCad` session.
 * Every export method operates directly on the cached solid & tessellation buffers with ZERO re-evaluation.
 */
export class OpenCadModel {
  public readonly session: OpenCad;
  public status: number;
  public diagnostic: DiagnosticInfo;
  public activeSolid: bigint;
  public readonly exports: OpenCadModelExports;
  private readonly dwgConverter?: DwgConverterHook;
  private readonly enc = new TextEncoder();
  private readonly dec = new TextDecoder();
  private _disposed = false;

  constructor(
    session: OpenCad,
    status: number,
    diagnostic: DiagnosticInfo,
    activeSolid: bigint,
    dwgConverter?: DwgConverterHook
  ) {
    this.session = session;
    this.status = status;
    this.diagnostic = diagnostic;
    this.activeSolid = activeSolid;
    this.dwgConverter = dwgConverter;
    const self = this;
    this.exports = {
      get three(): ThreeMeshData {
        return self.toThreeData();
      },
      toThreeData: () => self.toThreeData(),
      toTessellation: () => self.toTessellation(),
      toStl: (opts) => self.toStl(opts),
      toStep: () => self.toStep(),
      toImage: (opts) => self.toImage(opts),
      toVector: (opts) => self.toVector(opts),
      toSection: (opts) => self.toSection(opts),
      extractPartEdges: (edgeMask, viewDir) => self.extractPartEdges(edgeMask, viewDir),
      sectionViews: () => self.sectionViews(),
      check: () => self.check(),
      materials: () => self.materials(),
      probe: (probeId) => self.probe(probeId),
      probeTriangle: (triIndex) => self.probeTriangle(triIndex),
      evalTelemetry: () => self.evalTelemetry(),
    };
  }

  /** @internal Invoked by `OpenCad.clear()` to invalidate stale model handles. */
  public _markCleared(): void {
    this._disposed = true;
    this.activeSolid = 0n;
  }

  /** Clear this model and reset active kernel geometry while keeping the session alive. */
  public clear(): void {
    if (this.session.activeModel === this) {
      this.session.clear();
    } else {
      this._markCleared();
    }
  }

  private assertOk(op: string): void {
    if (this._disposed) throw new Error(`OpenCadModel.${op}: model has been disposed`);
    if (this.status !== 0) {
      throw new Error(`OpenCadModel.${op}: model build failed (0x${this.status.toString(16)}): ${this.diagnostic.message ?? this.diagnostic.raw}`);
    }
  }

  /** Update a single parametric variable in-place without re-instantiating WASM or re-parsing XML. */
  public setVar(id: string, value: number): number {
    if (this._disposed) throw new Error('OpenCadModel.setVar: model has been disposed');
    const api = this.session.wasmExports;
    const idBuf = this.session.writeBytes(this.enc.encode(id));
    try {
      const st = Number(api.cdml_set_var(idBuf.ptr, idBuf.len, value));
      this.status = st;
      this.diagnostic = this.session.readDiagnostic();
      if (st === 0 && typeof api.cdml_get_active_solid === 'function') {
        this.activeSolid = BigInt.asUintN(64, BigInt(api.cdml_get_active_solid()));
        const posLen = Number(api.get_positions_len());
        const packTris = typeof api.get_instance_pack_total_tris === 'function' ? Number(api.get_instance_pack_total_tris()) : 0;
        const dv = new DataView(this.session.memory.buffer, 0x0F0000, 32);
        const tessSolid = (BigInt(dv.getUint32(0x1C, true)) << 32n) | BigInt(dv.getUint32(0x00, true));
        if (this.activeSolid !== 0n && packTris === 0 && (posLen === 0 || tessSolid !== this.activeSolid)) {
          const cfg = this.session.effectiveConfig();
          api.solid_tessellate(this.activeSolid, cfg.default_chord_tol_mm, cfg.default_angle_tol_rad);
        }
      }
      return st;
    } finally {
      this.session.freeBytes(idBuf);
    }
  }

  /** Query a named `<probe>` value without re-evaluating the model. */
  public probe(probeId: string): number {
    this.assertOk('probe');
    const api = this.session.wasmExports;
    const idBuf = this.session.writeBytes(this.enc.encode(probeId));
    const outAddr = 0x3EA000;
    try {
      const rc = Number(api.cdml_get_probe_value(idBuf.ptr, idBuf.len, outAddr));
      if (rc !== 0) {
        throw new Error(`Probe '${probeId}' not found (status=0x${rc.toString(16)})`);
      }
      return new DataView(this.session.memory.buffer).getFloat64(outAddr, true);
    } finally {
      this.session.freeBytes(idBuf);
    }
  }

  /** Read exact differential curvature, normal, centroid, and 192-bit TopoId for one triangle (zero re-eval). */
  public probeTriangle(triIndex: number): TriangleDifferentialProbe | null {
    this.assertOk('probeTriangle');
    const api = this.session.wasmExports;
    if (typeof api.cdml_probe_triangle !== 'function') return null;
    if (!Number.isInteger(triIndex) || triIndex < 0) return null;
    const len = Number(api.cdml_probe_triangle(triIndex >>> 0));
    if (!len) return null;
    const ptr = Number(api.get_probe_triangle_ptr());
    if (!ptr) return null;
    try {
      const json = this.dec.decode(new Uint8Array(this.session.memory.buffer, ptr, len).slice());
      return JSON.parse(json) as TriangleDifferentialProbe;
    } catch {
      return null;
    }
  }

  /** Read fuel usage, triangle budget, QR solver rank/DOF, and assert status from the last evaluation (zero re-eval). */
  public evalTelemetry(): EvalTelemetryReport {
    this.assertOk('evalTelemetry');
    const api = this.session.wasmExports;
    const fallback: EvalTelemetryReport = {
      fuel_used: 0,
      fuel_limit: 0,
      budget_clamped: false,
      triangle_count: 0,
      max_output_triangles: 0,
      solver: { params: 0, residuals: 0, rank: 0, dof: 0, iterations: 0 },
      asserts: [],
    };
    if (typeof api.cdml_get_eval_telemetry_json_ptr !== 'function') return fallback;
    const ptr = Number(api.cdml_get_eval_telemetry_json_ptr());
    const len = Number(api.cdml_get_eval_telemetry_json_len());
    if (!ptr || !len) return fallback;
    try {
      const json = this.dec.decode(new Uint8Array(this.session.memory.buffer, ptr, len).slice());
      return JSON.parse(json) as EvalTelemetryReport;
    } catch {
      return fallback;
    }
  }

  /** Read parsed `<material>` property bags and kernel-computed `mass_g`. */
  public materials(): MaterialsReport {
    this.assertOk('materials');
    const api = this.session.wasmExports;
    if (typeof api.cdml_get_materials_json_ptr !== 'function') {
      return { active_material: null, volume_mm3: 0, mass_g: null, materials: [] };
    }
    const ptr = Number(api.cdml_get_materials_json_ptr());
    const len = Number(api.cdml_get_materials_json_len());
    if (!ptr || len === 0) {
      return { active_material: null, volume_mm3: 0, mass_g: null, materials: [] };
    }
    const jsonStr = this.dec.decode(new Uint8Array(this.session.memory.buffer, ptr, len).slice());
    return JSON.parse(jsonStr) as MaterialsReport;
  }

  /** Extract 3D HLR part edge polylines for a given edgeMask & viewDir without re-eval. */
  public extractPartEdges(edgeMask = 0x0F, viewDir: [number, number, number] = [1, -1, 0.8]): Float32Array {
    this.assertOk('extractPartEdges');
    const api = this.session.wasmExports;
    if (typeof api.hlr_extract_part_edges !== 'function') return new Float32Array(0);
    const eLen = Number(api.hlr_extract_part_edges(edgeMask >>> 0, viewDir[0], viewDir[1], viewDir[2]));
    const ePtr = Number(api.get_part_edges_ptr());
    return ePtr && eLen > 0 ? new Float32Array(this.session.memory.buffer, ePtr, eLen).slice() : new Float32Array(0);
  }

  /** Read declared `<section-view>` presets from the evaluated CDML document. */
  public sectionViews(): any[] {
    this.assertOk('sectionViews');
    const api = this.session.wasmExports;
    if (typeof api.cdml_get_section_view_json_ptr !== 'function') return [];
    const jPtr = Number(api.cdml_get_section_view_json_ptr());
    const jLen = Number(api.cdml_get_section_view_json_len());
    if (!jPtr || jLen === 0) return [];
    try {
      return JSON.parse(this.dec.decode(new Uint8Array(this.session.memory.buffer, jPtr, jLen).slice()));
    } catch {
      return [];
    }
  }

  /** Extract flat tessellation buffers (`positions`, `normals`, `indices`, `faceIds`, `edgeVertices`, `bbox`) with zero re-eval. */
  public toTessellation(): TessellationData {
    this.assertOk('toTessellation');
    const api = this.session.wasmExports;
    const mem = this.session.memory.buffer;

    const posPtr = Number(api.get_positions_ptr());
    const posLen = Number(api.get_positions_len());
    const nrmPtr = Number(api.get_normals_ptr());
    const nrmLen = Number(api.get_normals_len());
    const idxPtr = Number(api.get_indices_ptr());
    const idxLen = Number(api.get_indices_len());

    const positions = posPtr && posLen > 0 ? new Float32Array(mem, posPtr, posLen).slice() : new Float32Array(0);
    const normals = nrmPtr && nrmLen > 0 ? new Float32Array(mem, nrmPtr, nrmLen).slice() : new Float32Array(0);
    const indices = idxPtr && idxLen > 0 ? new Uint32Array(mem, idxPtr, idxLen).slice() : new Uint32Array(0);

    let faceIds = new BigUint64Array(0);
    if (typeof api.get_face_ids_ptr === 'function' && typeof api.get_face_ids_len === 'function') {
      const fPtr = Number(api.get_face_ids_ptr());
      const fLen = Number(api.get_face_ids_len());
      if (fPtr && fLen > 0) {
        const rawWords = new BigUint64Array(mem, fPtr, fLen * 3);
        faceIds = new BigUint64Array(fLen);
        for (let i = 0; i < fLen; i++) faceIds[i] = rawWords[i * 3];
      }
    }

    let instanceTemplates: InstanceTemplateData[] | undefined;
    let packTotalVerts = 0;
    let packTotalTris = 0;
    let packBbox: [number, number, number, number, number, number] | null = null;
    if (
      typeof api.get_instance_pack_template_count === 'function' &&
      typeof api.get_instance_pack_header_ptr === 'function'
    ) {
      const tplCount = Number(api.get_instance_pack_template_count());
      const hdrPtr = Number(api.get_instance_pack_header_ptr());
      if (tplCount > 0 && hdrPtr > 0) {
        const hdr = new Uint32Array(mem, hdrPtr, tplCount * 8);
        const templates: InstanceTemplateData[] = [];
        for (let i = 0; i < tplCount; i++) {
          const base = i * 8;
          const tPosPtr = hdr[base + 0], tPosLen = hdr[base + 1];
          const tNrmPtr = hdr[base + 2], tNrmLen = hdr[base + 3];
          const tIdxPtr = hdr[base + 4], tIdxLen = hdr[base + 5];
          const tInstPtr = hdr[base + 6], tInstCnt = hdr[base + 7];
          if (!tPosPtr || !tPosLen || !tIdxPtr || !tIdxLen || !tInstPtr || !tInstCnt) continue;
          templates.push({
            positions: new Float32Array(mem, tPosPtr, tPosLen).slice(),
            normals: new Float32Array(mem, tNrmPtr, tNrmLen).slice(),
            indices: new Uint32Array(mem, tIdxPtr, tIdxLen).slice(),
            instances: new Float32Array(mem, tInstPtr, tInstCnt * 4).slice(),
          });
        }
        if (templates.length > 0) {
          instanceTemplates = templates;
          packTotalVerts = Number(api.get_instance_pack_total_verts?.() ?? 0);
          packTotalTris = Number(api.get_instance_pack_total_tris?.() ?? 0);
          const bp = Number(api.get_instance_pack_bbox_ptr?.() ?? 0);
          if (bp > 0) {
            const b64 = new Float64Array(mem, bp, 6);
            packBbox = [b64[0], b64[1], b64[2], b64[3], b64[4], b64[5]];
          }
        }
      }
    }

    let edgeVertices = new Float32Array(0);
    // Extract strictly view-independent geometric edges (BOUNDARY | CREASE | BREP_EXPLICIT = 0x07)
    // so Three.js orbit views & rotating renders never display view-frozen silhouette lines on smooth faces.
    if (!instanceTemplates && typeof api.hlr_extract_part_edges === 'function') {
      const eLen = Number(api.hlr_extract_part_edges(0x07, 1, -1, 0.8));
      const ePtr = Number(api.get_part_edges_ptr());
      if (ePtr && eLen > 0) {
        edgeVertices = new Float32Array(this.session.memory.buffer, ePtr, eLen).slice();
      }
    }

    let minX = Infinity, minY = Infinity, minZ = Infinity;
    let maxX = -Infinity, maxY = -Infinity, maxZ = -Infinity;
    for (let i = 0; i < positions.length; i += 3) {
      const x = positions[i], y = positions[i + 1], z = positions[i + 2];
      if (x < minX) minX = x;
      if (y < minY) minY = y;
      if (z < minZ) minZ = z;
      if (x > maxX) maxX = x;
      if (y > maxY) maxY = y;
      if (z > maxZ) maxZ = z;
    }
    const bbox: [number, number, number, number, number, number] =
      packBbox ?? (positions.length > 0 ? [minX, minY, minZ, maxX, maxY, maxZ] : [0, 0, 0, 0, 0, 0]);

    const solidId = Number(this.activeSolid & 0xFFFFFFFFn);

    return {
      positions,
      normals,
      indices,
      faceIds,
      edgeVertices,
      bbox,
      vertexCount: Math.floor(positions.length / 3) + packTotalVerts,
      triangleCount: Math.floor(indices.length / 3) + packTotalTris,
      solidId,
      instanceTemplates,
    };
  }

  /** Return Three.js-ready TypedArrays + Transferables list for Worker postMessage. */
  public toThreeData(): ThreeMeshData {
    const tess = this.toTessellation();
    const transferables: ArrayBuffer[] = [
      tess.positions.buffer as ArrayBuffer,
      tess.normals.buffer as ArrayBuffer,
      tess.indices.buffer as ArrayBuffer,
      tess.faceIds.buffer as ArrayBuffer,
      tess.edgeVertices.buffer as ArrayBuffer,
    ];
    if (tess.instanceTemplates) {
      for (const tpl of tess.instanceTemplates) {
        transferables.push(
          tpl.positions.buffer as ArrayBuffer,
          tpl.normals.buffer as ArrayBuffer,
          tpl.indices.buffer as ArrayBuffer,
          tpl.instances.buffer as ArrayBuffer
        );
      }
    }
    return {
      ...tess,
      transferables,
    };
  }

  /** Verify watertight manifoldness & Euler-Poincaré invariants on the cached mesh. */
  public check(): MeshCheckReport {
    this.assertOk('check');
    const tess = this.toTessellation();
    return computeMeshCheckFromBuffers(tess.positions, tess.indices);
  }

  /** Export binary or ASCII STL directly from the cached solid handle (zero re-eval). */
  public toStl(opts: { binary?: boolean } = {}): Uint8Array | string {
    this.assertOk('toStl');
    const api = this.session.wasmExports;
    const binary = opts.binary !== false;
    const len = Number(api.solid_export_stl(this.activeSolid, binary ? 1 : 0));
    const ptr = Number(api.get_stl_ptr());
    if (!ptr || len === 0) return binary ? new Uint8Array(0) : '';
    const bytes = new Uint8Array(this.session.memory.buffer, ptr, len).slice();
    return binary ? bytes : this.dec.decode(bytes);
  }

  /** Export analytical ISO-10303-21 AP214 STEP directly from the cached solid handle (zero re-eval). */
  public toStep(): string {
    this.assertOk('toStep');
    const api = this.session.wasmExports;
    const len = Number(api.solid_export_step(this.activeSolid));
    const ptr = Number(api.get_step_ptr());
    if (!ptr || len === 0) return '';
    return this.dec.decode(new Uint8Array(this.session.memory.buffer, ptr, len).slice());
  }

  /** Headless pure-Zig `a3drlib` software render (PNG / PPM / BMP) with preset or custom camera vector. */
  public toImage(opts: ImageExportOptions = {}): Uint8Array {
    this.assertOk('toImage');
    const api = this.session.wasmExports;
    const width = Math.max(64, Math.min(4096, Math.round(opts.width ?? 1024)));
    const height = Math.max(64, Math.min(4096, Math.round(opts.height ?? 768)));
    const fmt = opts.format ?? 'png';
    const fmtId = fmt === 'ppm' ? 0 : fmt === 'bmp' ? 1 : 2;
    const withCenterlines = opts.centerlines !== false;
    const edgeMask = opts.edgeMask ?? (withCenterlines ? 0x1F : 0x0F);
    const flags =
      (opts.hidden ? 0x01 : 0) |
      (opts.shaded !== false ? 0x02 : 0) |
      (withCenterlines ? 0x04 : 0) |
      (opts.highlightOpen ? 0x08 : 0) |
      (opts.highlightBackfaces ? 0x10 : 0);

    let rc: number;
    if (opts.dir) {
      const up = opts.up ?? [0, 0, 1];
      rc = Number(api.hlr_render_active_custom_image(
        opts.dir[0], opts.dir[1], opts.dir[2],
        up[0], up[1], up[2],
        width, height, fmtId, edgeMask, flags
      ));
    } else {
      const presetId = VIEW_PRESET_ID[opts.view ?? 'iso'] ?? 3;
      rc = Number(api.hlr_render_active_image(presetId, width, height, fmtId, edgeMask, flags));
    }
    if (rc !== 0) throw new Error(`toImage failed (code=${rc})`);
    const ptr = Number(api.get_render_ptr());
    const len = Number(api.get_render_len());
    return ptr && len > 0 ? new Uint8Array(this.session.memory.buffer, ptr, len).slice() : new Uint8Array(0);
  }

  /** Headless pure-Zig `a3drlib` vector HLR projection (SVG, 4-layer DXF, or Option-A pluggable DWG). */
  public async toVector(opts: VectorExportOptions = {}): Promise<string | Uint8Array> {
    this.assertOk('toVector');
    const api = this.session.wasmExports;
    const format = opts.format ?? 'svg';
    const asDxf = format === 'dxf' || format === 'dwg';
    const withCenterlines = opts.centerlines !== false;
    const edgeMask = opts.edgeMask ?? (withCenterlines ? 0x1F : 0x0F);
    const incHidden = opts.hidden ? 1 : 0;

    let rc: number;
    if (opts.dir) {
      const up = opts.up ?? [0, 0, 1];
      rc = asDxf
        ? Number(api.hlr_project_active_custom_dxf(opts.dir[0], opts.dir[1], opts.dir[2], up[0], up[1], up[2], edgeMask, incHidden))
        : Number(api.hlr_project_active_custom_svg(opts.dir[0], opts.dir[1], opts.dir[2], up[0], up[1], up[2], edgeMask, incHidden));
    } else {
      const presetId = VIEW_PRESET_ID[opts.view ?? 'iso'] ?? 3;
      rc = asDxf
        ? Number(api.hlr_project_active_dxf(presetId, edgeMask, incHidden))
        : Number(api.hlr_project_active_svg(presetId, edgeMask, incHidden));
    }
    if (rc !== 0) throw new Error(`toVector(${format}) failed (code=${rc})`);
    const ptr = Number(api.get_hlr_ptr());
    const len = Number(api.get_hlr_len());
    const bytes = ptr && len > 0 ? new Uint8Array(this.session.memory.buffer, ptr, len).slice() : new Uint8Array(0);

    if (format === 'dwg') {
      const converter = opts.dwgConverter ?? this.dwgConverter;
      if (!converter) {
        throw new Error('toVector({ format: "dwg" }) requires a `dwgConverter` hook in OpenCad.init({ dwgConverter }) or toVector({ format: "dwg", dwgConverter }) (Option A Apache-2.0 clean interop).');
      }
      return await converter(bytes);
    }
    return this.dec.decode(bytes);
  }

  /** Section export: SVG, DXF, 2D ANSI31 section PNG (`mode: '2d'`), 3D cutaway PNG (`mode: 'cutaway3d'`), or 2D SDF grid (`format: 'sdf'`). */
  public toSection(opts: SectionQueryOptions = {}): string | Uint8Array | SdfSliceGrid {
    this.assertOk('toSection');
    const api = this.session.wasmExports;
    const { origin, normal } = resolveSectionPlane(opts);
    const format = opts.format ?? 'svg';
    const hatchSpacing = opts.hatchSpacing ?? 2.0;
    const hatchAngle = opts.hatchAngle ?? 45.0;
    const incBg = opts.background !== false ? 1 : 0;

    if (format === 'sdf') {
      const halfU = opts.halfU ?? 50.0;
      const halfV = opts.halfV ?? 50.0;
      const res = Math.max(8, Math.min(256, Math.round(opts.res ?? 64)));
      const cnt = Number(api.section_eval_sdf_slice(
        origin[0], origin[1], origin[2],
        normal[0], normal[1], normal[2],
        halfU, halfV, res
      ));
      const ptr = Number(api.get_sdf_slice_ptr());
      if (!ptr || cnt < 4) throw new Error('toSection(sdf) failed');
      const raw = new Float32Array(this.session.memory.buffer, ptr, cnt).slice();
      return {
        res: Math.round(raw[0]),
        halfU: raw[1],
        halfV: raw[2],
        maxAbs: raw[3],
        values: raw.slice(4),
      };
    }

    if (format === 'png' || format === 'ppm' || format === 'bmp') {
      const width = Math.max(64, Math.min(4096, Math.round(opts.width ?? 1024)));
      const height = Math.max(64, Math.min(4096, Math.round(opts.height ?? 768)));
      const fmtId = format === 'ppm' ? 0 : format === 'bmp' ? 1 : 2;
      let rc: number;
      if (opts.mode === 'cutaway3d') {
        const cam = opts.dir
          ? { dir: opts.dir, up: opts.up ?? ([0, 0, 1] as [number, number, number]) }
          : VIEW_PRESET_VECS[opts.view ?? 'iso'];
        const mask = opts.edgeMask ?? 0x0F;
        const flags = opts.shaded !== false ? 0x02 : 0;
        rc = Number(api.hlr_render_active_cutaway_image(
          cam.dir[0], cam.dir[1], cam.dir[2],
          cam.up[0], cam.up[1], cam.up[2],
          origin[0], origin[1], origin[2],
          normal[0], normal[1], normal[2],
          hatchSpacing, hatchAngle,
          width, height, fmtId, mask, flags
        ));
      } else {
        rc = Number(api.section_render_active_image(
          origin[0], origin[1], origin[2],
          normal[0], normal[1], normal[2],
          hatchSpacing, hatchAngle, incBg,
          width, height, fmtId
        ));
      }
      if (rc !== 0) throw new Error(`toSection(${format}, ${opts.mode ?? '2d'}) failed (code=${rc})`);
      const ptr = Number(api.get_render_ptr());
      const len = Number(api.get_render_len());
      return ptr && len > 0 ? new Uint8Array(this.session.memory.buffer, ptr, len).slice() : new Uint8Array(0);
    }

    const rc = format === 'dxf'
      ? Number(api.section_slice_active_dxf(origin[0], origin[1], origin[2], normal[0], normal[1], normal[2], hatchSpacing, hatchAngle, incBg))
      : Number(api.section_slice_active_svg(origin[0], origin[1], origin[2], normal[0], normal[1], normal[2], hatchSpacing, hatchAngle, incBg, 0, 0));
    if (rc !== 0) throw new Error(`toSection(${format}) failed (code=${rc})`);
    const ptr = Number(api.get_hlr_ptr());
    const len = Number(api.get_hlr_len());
    const bytes = ptr && len > 0 ? new Uint8Array(this.session.memory.buffer, ptr, len).slice() : new Uint8Array(0);
    return this.dec.decode(bytes);
  }

  public effectiveConfig(): EffectiveKernelConfig {
    return this.session.effectiveConfig();
  }

  public dispose(): void {
    this._disposed = true;
  }
}
