/**
 * @file session.ts
 * Unified Stateful OpenCAD SDK Workflow (`OpenCad.init(cfg)` -> `cad.build(source, opts)` -> zero-re-eval exports).
 * Works identically across Browser Main Thread, Web Workers, Node.js, and Bun.
 */
import { type LoadKernelWasmOptions, type WasmBinarySource } from './loader.js';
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
    toStl(opts?: {
        binary?: boolean;
    }): Uint8Array | string;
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
/**
 * Pure Three.js BufferGeometry adapter (zero primitive geometry synthesis — consumes kernel buffers directly).
 */
export declare function buildThreeGroup(THREE: any, data: TessellationData, opts?: {
    color?: number;
    edgeColor?: number;
    metalness?: number;
    roughness?: number;
}): any;
/**
 * Stateful OpenCAD session holding a single cached WebAssembly instance.
 * Canonical 4-stage lifecycle (View strictly separated from Data):
 *   `OpenCad.initialize(cfg?)` -> `cad.cdml(source, opts?)` -> `exports(...)` -> `cad.clear()`
 * Backward-compatible aliases `init` / `build` / `dispose` remain supported.
 */
export declare class OpenCad {
    readonly memory: WebAssembly.Memory;
    readonly wasmExports: any;
    readonly shared: boolean;
    private readonly dwgConverter?;
    private _evalCount;
    private _clearCount;
    private _disposed;
    private _activeModel;
    private readonly enc;
    private readonly dec;
    private scratchCursor;
    private constructor();
    /** Memory mode indicator derived from the backing WebAssembly.Memory buffer. */
    get memoryMode(): 'SAB' | 'Single';
    /** Number of times `cdml_eval_document` has been invoked on this WASM instance. */
    get evalCount(): number;
    /** Number of times `clear()` has been invoked on this session. */
    get clearCount(): number;
    /** Active evaluated model handle, or null after `clear()` / before first `cdml()`. */
    get activeModel(): OpenCadModel | null;
    /** Zero-re-eval export accessors for the currently active model. */
    get exports(): OpenCadModelExports;
    /** Canonical Stage 1: Boot WASM once with optional runtime config (`shared: 'auto'`). */
    static initialize(cfg?: OpenCadInitConfig): Promise<OpenCad>;
    /** Backward-compatible alias for `OpenCad.initialize(cfg?)`. */
    static init(cfg?: OpenCadInitConfig): Promise<OpenCad>;
    /** Allocate/write temporary bytes inside WASM linear memory (prefers cad_shared_alloc, falls back to scratch). */
    writeBytes(bytes: Uint8Array): {
        ptr: number;
        len: number;
        heapAllocated: boolean;
    };
    freeBytes(buf: {
        ptr: number;
        len: number;
        heapAllocated: boolean;
    }): void;
    readDiagnostic(): DiagnosticInfo;
    /** Deterministically repair malformed CDML XML or CDML-C source inside the WASM kernel. */
    autofix(source: string): string;
    /** Query the active clamped runtime kernel configuration JSON. */
    effectiveConfig(): EffectiveKernelConfig;
    /** Upload an OCFD v1 voxel field directly into 0x1F0000 shared memory. */
    uploadField(desc: FieldUploadDescriptor): void;
    /**
     * Canonical Stage 4: Explicitly free active solid/tessellation/export state in WASM
     * and zero JS model references while keeping the initialized kernel session alive.
     */
    clear(): void;
    /**
     * Canonical Stage 2: Compile/evaluate CDML XML or CDML-C with optional `{ vars, imports, fields }`.
     * Automatically invokes `clear()` first when a prior model is active so no stale geometry/memory leaks.
     * All subsequent exports on the returned `OpenCadModel` reuse the built solid with ZERO re-evaluation.
     */
    cdml(source: string, opts?: BuildOptions): OpenCadModel;
    /** Backward-compatible alias for `cad.cdml(source, opts?)`. */
    build(source: string, opts?: BuildOptions): OpenCadModel;
    dispose(): void;
}
/**
 * Built parametric CAD model handle inside a cached `OpenCad` session.
 * Every export method operates directly on the cached solid & tessellation buffers with ZERO re-evaluation.
 */
export declare class OpenCadModel {
    readonly session: OpenCad;
    status: number;
    diagnostic: DiagnosticInfo;
    activeSolid: bigint;
    readonly exports: OpenCadModelExports;
    private readonly dwgConverter?;
    private readonly enc;
    private readonly dec;
    private _disposed;
    constructor(session: OpenCad, status: number, diagnostic: DiagnosticInfo, activeSolid: bigint, dwgConverter?: DwgConverterHook);
    /** @internal Invoked by `OpenCad.clear()` to invalidate stale model handles. */
    _markCleared(): void;
    /** Clear this model and reset active kernel geometry while keeping the session alive. */
    clear(): void;
    private assertOk;
    /** Update a single parametric variable in-place without re-instantiating WASM or re-parsing XML. */
    setVar(id: string, value: number): number;
    /** Query a named `<probe>` value without re-evaluating the model. */
    probe(probeId: string): number;
    /** Read exact differential curvature, normal, centroid, and 192-bit TopoId for one triangle (zero re-eval). */
    probeTriangle(triIndex: number): TriangleDifferentialProbe | null;
    /** Read fuel usage, triangle budget, QR solver rank/DOF, and assert status from the last evaluation (zero re-eval). */
    evalTelemetry(): EvalTelemetryReport;
    /** Read parsed `<material>` property bags and kernel-computed `mass_g`. */
    materials(): MaterialsReport;
    /** Extract 3D HLR part edge polylines for a given edgeMask & viewDir without re-eval. */
    extractPartEdges(edgeMask?: number, viewDir?: [number, number, number]): Float32Array;
    /** Read declared `<section-view>` presets from the evaluated CDML document. */
    sectionViews(): any[];
    /** Extract flat tessellation buffers (`positions`, `normals`, `indices`, `faceIds`, `edgeVertices`, `bbox`) with zero re-eval. */
    toTessellation(): TessellationData;
    /** Return Three.js-ready TypedArrays + Transferables list for Worker postMessage. */
    toThreeData(): ThreeMeshData;
    /** Verify watertight manifoldness & Euler-Poincaré invariants on the cached mesh. */
    check(): MeshCheckReport;
    /** Export binary or ASCII STL directly from the cached solid handle (zero re-eval). */
    toStl(opts?: {
        binary?: boolean;
    }): Uint8Array | string;
    /** Export analytical ISO-10303-21 AP214 STEP directly from the cached solid handle (zero re-eval). */
    toStep(): string;
    /** Headless pure-Zig `a3drlib` software render (PNG / PPM / BMP) with preset or custom camera vector. */
    toImage(opts?: ImageExportOptions): Uint8Array;
    /** Headless pure-Zig `a3drlib` vector HLR projection (SVG, 4-layer DXF, or Option-A pluggable DWG). */
    toVector(opts?: VectorExportOptions): Promise<string | Uint8Array>;
    /** Section export: SVG, DXF, 2D ANSI31 section PNG (`mode: '2d'`), 3D cutaway PNG (`mode: 'cutaway3d'`), or 2D SDF grid (`format: 'sdf'`). */
    toSection(opts?: SectionQueryOptions): string | Uint8Array | SdfSliceGrid;
    effectiveConfig(): EffectiveKernelConfig;
    dispose(): void;
}
//# sourceMappingURL=session.d.ts.map