// OpenCAD TypeScript Definitions Bundle
/**
 * @file types.ts
 * Type definitions for @open-cad/core matching abi/cad_kernel.h
 */
export type CadSolidHandle = bigint | number;
export type CadFaceHandle = bigint | number;
export type CadEdgeHandle = bigint | number;
export declare const CAD_INVALID_HANDLE = 0;
export declare enum CadStatus {
    Ok = 0,
    InvalidArgument = 1,
    OutOfMemory = 2,
    TopologyInvalid = 3,
    GeometryIntersection = 4,
    OpFailed = 5,
    NotImplemented = 6,
    Timeout = 7,
    NonManifold = 8,
    LimitExceeded = 9
}
export declare enum CadBackend {
    Auto = 0,
    COracle = 1,
    NativeZig = 2
}
export declare enum CadOpType {
    PrimitiveBox = 0,
    PrimitiveCylinder = 1,
    PrimitiveSphere = 2,
    SketchExtrude = 3,
    BooleanUnion = 4,
    BooleanDifference = 5,
    BooleanIntersection = 6,
    Fillet = 7,
    Chamfer = 8,
    Count = 9
}
export declare enum CadLodLevel {
    Coarse = 0,
    Medium = 1,
    Fine = 2
}
export declare enum CadSolveState {
    Solved = 0,
    UnderConstrained = 1,
    OverConstrained = 2,
    Conflicting = 3
}
export interface CadVec3 {
    x: number;
    y: number;
    z: number;
}
export interface CadMesh {
    positions: Float32Array;
    normals: Float32Array;
    indices: Uint32Array;
    vertexCount: number;
    triangleCount: number;
}
export interface CadBrepStats {
    numVertices: number;
    numEdges: number;
    numFaces: number;
    eulerCharacteristic: number;
    surfaceArea: number;
    volume: number;
}
export interface CadKernelLimits {
    maxWasmMemoryBytes: number;
    maxSolverIterations: number;
    maxBooleanFaces: number;
    evalTimeoutMs: number;
}
export interface CadTopoId {
    originFeatureId: number;
    sourceSketchEntityId: number;
    opType: number;
    subshapeType: number;
    subshapeIndex: number;
    disambiguationIndex: number;
}
export declare enum CadSketchConstraintType {
    Coincident = 0,
    Parallel = 1,
    Perpendicular = 2,
    Tangent = 3,
    Horizontal = 4,
    Vertical = 5,
    Equal = 6,
    Symmetric = 7,
    Distance = 8,
    Angle = 9,
    Radius = 10
}
export interface CadSketchPoint2D {
    id: number;
    x: number;
    y: number;
    isFixed: boolean;
}
export interface CadSketchLine2D {
    id: number;
    startPointId: number;
    endPointId: number;
}
export interface CadSketchArc2D {
    id: number;
    centerPointId: number;
    startPointId: number;
    endPointId: number;
    radius: number;
}
export interface CadSketchCircle2D {
    id: number;
    centerPointId: number;
    radius: number;
}
export interface CadSketchConstraint {
    id: number;
    type: CadSketchConstraintType;
    entity1Id: number;
    entity2Id: number;
    entity3Id?: number;
    parameterValue: number;
}
export interface CadSolverStatus {
    solveState: CadSolveState;
    degreesOfFreedom: number;
    iterations: number;
    maxResidual: number;
    conflictingCount: number;
    conflictingConstraintIds: number[];
}
export declare enum CadFeatureType {
    Sketch = 0,
    Extrude = 1,
    Revolve = 2,
    BooleanUnion = 3,
    BooleanCut = 4,
    BooleanIntersect = 5,
    Fillet = 6,
    Chamfer = 7,
    Shell = 8,
    Draft = 9,
    CustomPlugin = 1000
}
export interface CadFeatureNode {
    featureId: number;
    type: CadFeatureType | number;
    isSuppressed: boolean;
    parentIds: number[];
    targetTopoIds: CadTopoId[];
    params: Record<string, any>;
}
export interface CadTessellatedSolidSlice {
    positions: Float32Array;
    normals: Float32Array;
    indices: Uint32Array;
    vertexCount: number;
    triangleCount: number;
    triangleToFaceId: BigUint64Array | Uint32Array;
    edgePolylines: Float32Array;
    edgeSegmentCount: number;
    edgeToTopoId: BigUint64Array | Uint32Array;
    bboxMin: CadVec3;
    bboxMax: CadVec3;
}
export interface CadAssemblyInstance {
    instanceId: number;
    solidHandle: CadSolidHandle;
    isGrounded: boolean;
    initialTransform: Float32Array;
    name: string;
}
export declare enum CadAssemblyMateType {
    Coincident = 0,
    Concentric = 1,
    Parallel = 2,
    Distance = 3,
    Angle = 4,
    Gear = 5
}
export interface CadAssemblyMate {
    mateId: number;
    type: CadAssemblyMateType;
    instance1Id: number;
    entity1TopoId: CadTopoId;
    instance2Id: number;
    entity2TopoId: CadTopoId;
    isAntiAligned: boolean;
    parameterValue: number;
    limitsMin?: number;
    limitsMax?: number;
}
export interface CadAssemblySolveResult {
    solveState: CadSolveState;
    totalDof: number;
    iterations: number;
    maxResidual: number;
    transforms: Float32Array;
}
export interface CadPluginOpVTable {
    opTypeId: number;
    opName: string;
    evaluateFn?: (opTypeId: number, nodePtr: number, inputSolidsPtr: number, inputCount: number, outSolidPtr: number) => CadStatus;
    tessellateFn?: (solid: number, chordalTol: number, angularTol: number, outSlicePtr: number) => CadStatus;
    serializeAstFn?: (nodePtr: number, outBufPtr: number, bufSize: number, outWrittenPtr: number) => CadStatus;
    freeFn?: (solid: number) => void;
}
export interface CadCoreWasmExports {
    memory: WebAssembly.Memory;
    cad_kernel_init?: () => number;
    cad_kernel_deinit?: () => number;
    cad_primitive_box?: (dx: number, dy: number, dz: number, outHandle: number) => number;
    cad_primitive_cylinder?: (radius: number, height: number, outHandle: number) => number;
    cad_primitive_sphere?: (radius: number, outHandle: number) => number;
    cad_solid_release?: (handle: number | bigint) => number;
    cad_solid_tessellate?: (handle: number | bigint, chordalTol: number, angularTol: number, outMesh: number) => number;
    cad_mesh_free?: (meshPtr: number) => number;
    cad_solid_tessellate_slice?: (handle: number | bigint, chordalTol: number, angularTol: number, outSlice: number) => number;
    cad_solid_tessellate_lod?: (handle: number | bigint, lodLevel: number, outSlice: number) => number;
    cad_slice_free?: (slicePtr: number) => number;
    cad_dag_evaluate?: (nodesPtr: number, nodeCount: number, rollbackIndex: number, outSolid: number) => number;
    cad_wasm_step_export?: (handle: number | bigint) => number;
    cad_wasm_step_export_len?: () => number;
    cad_wasm_step_import?: (ptr: number, len: number) => number;
    cad_wasm_stl_export?: (handle: number | bigint, chordal: number, angular: number, binary: boolean) => number;
    cad_wasm_stl_export_len?: () => number;
    cad_assembly_solve_transforms?: (instancesPtr: number, instanceCount: number, matesPtr: number, mateCount: number, maxIter: number, tol: number, outTransforms: number, outStatus: number) => number;
    cad_set_kernel_limits?: (limitsPtr: number) => number;
    cad_get_kernel_limits?: (outLimitsPtr: number) => number;
    cad_register_plugin_op?: (vtablePtr: number) => number;
    cad_unregister_plugin_op?: (opTypeId: number) => number;
    cad_execute_plugin_op?: (opTypeId: number, nodePtr: number, inputSolidsPtr: number, inputCount: number, outSolidPtr: number) => number;
    cad_shared_alloc?: (size: number) => number;
    cad_shared_free?: (ptr: number, size: number) => void;
    hlr_get_last_boundary_edge_count?: () => number;
    cdml_probe_triangle?: (triIndex: number) => number;
    get_probe_triangle_ptr?: () => number;
    get_probe_triangle_len?: () => number;
    cdml_get_eval_telemetry_json?: (outPtr: number, outLen: number) => number;
    cdml_get_eval_telemetry_json_ptr?: () => number;
    cdml_get_eval_telemetry_json_len?: () => number;
}
export interface TriangleDifferentialProbe {
    tri_index: number;
    point: [number, number, number];
    normal: [number, number, number];
    k_min: number;
    k_max: number;
    k_gauss: number;
    k_mean: number;
    word0: string;
    word1: string;
    word2: string;
    hex192: string;
    feature_id?: string | null;
    branch_id?: string | null;
    from_id: string;
}
export interface SolverDofReport {
    params: number;
    residuals: number;
    rank: number;
    dof: number;
    iterations: number;
}
export interface AssertTelemetryItem {
    id: string;
    ok: boolean;
    value: number;
}
export interface EvalTelemetryReport {
    fuel_used: number;
    fuel_limit: number;
    budget_clamped: boolean;
    triangle_count: number;
    max_output_triangles: number;
    solver: SolverDofReport;
    asserts: AssertTelemetryItem[];
}
//# sourceMappingURL=types.d.ts.map
/**
 * @file loader.ts
 * Isomorphic WebAssembly Loader supporting Browser, Web Workers, Node.js, and Bun.
 * Supports `shared: 'auto' | true | false` with automatic non-COOP/COEP fallback
 * to `cad_kernel_single.wasm` (`shared: false`).
 */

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
/**
 * @file session.ts
 * Unified Stateful OpenCAD SDK Workflow (`OpenCad.init(cfg)` -> `cad.build(source, opts)` -> zero-re-eval exports).
 * Works identically across Browser Main Thread, Web Workers, Node.js, and Bun.
 */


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
export interface BomPartReport {
    id: string;
    ref: string;
    material: string | null;
    color: string | null;
    qty: number;
    grounded: boolean;
    unit_volume_mm3: number;
    volume_mm3: number;
    mass_g: number | null;
    bbox_min: [number, number, number];
    bbox_max: [number, number, number];
}
export interface BomReport {
    assembly_id: string;
    solve_state: string;
    total_dof: number;
    iterations: number;
    max_residual: number;
    total_parts: number;
    total_instances: number;
    total_volume_mm3: number;
    total_mass_g: number | null;
    parts: BomPartReport[];
}
export interface AssemblyInstanceInfo {
    index: number;
    instance_id: number;
    part_index: number;
    proto_index: number;
    id: string;
    group_id: string;
    ref: string;
    material: string | null;
    color: string | null;
    grounded: boolean;
    volume_mm3: number;
    mass_g: number | null;
    transform: number[];
    bbox_min: [number, number, number];
    bbox_max: [number, number, number];
}
export interface AssemblyMateInfo {
    id: string;
    type: string;
    a: string;
    b: string;
    value: number;
    anti_aligned: boolean;
}
export interface ExplodeTrailInfo {
    instance_id: number;
    start: [number, number, number];
    end: [number, number, number];
}
export interface AssemblyReport {
    assembly_id: string;
    solve_state: string;
    total_dof: number;
    iterations: number;
    max_residual: number;
    explode_factor: number;
    instances: AssemblyInstanceInfo[];
    mates: AssemblyMateInfo[];
    trails: ExplodeTrailInfo[];
}
export interface TessellationData {
    positions: Float32Array;
    normals: Float32Array;
    indices: Uint32Array;
    faceIds: BigUint64Array;
    partIds?: Uint16Array;
    edgeVertices: Float32Array;
    bbox: [number, number, number, number, number, number];
    vertexCount: number;
    triangleCount: number;
    solidId?: number;
    instanceTemplates?: InstanceTemplateData[];
    assembly?: AssemblyReport | null;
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
    toPartStl(instanceIndex: number, opts?: {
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
    bom(): BomReport | null;
    assembly(): AssemblyReport | null;
    setExplode(factor: number): AssemblyReport | null;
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
    /** Read structured Bill of Materials (BOM) for multi-part assemblies (null for single-part models). */
    bom(): BomReport | null;
    /** Read solved multi-part assembly instances, 4x4 transforms, mates, and explode trails (null for single-part models). */
    assembly(): AssemblyReport | null;
    /** Apply an assembly explode factor (`0.0..4.0`) in-place without re-evaluating CDML. */
    setExplode(factor: number): AssemblyReport | null;
    /** Export a single world-transformed assembly part instance to binary or ASCII STL (zero re-eval). */
    toPartStl(instanceIndex: number, opts?: {
        binary?: boolean;
    }): Uint8Array | string;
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
/**
 * @file kernel.ts
 * Standalone OpenCAD Core Kernel Client for Web, Node.js, Bun, and CLI.
 */



export declare class OpenCadKernel {
    private exports;
    private isInitialized;
    constructor(exports: CadCoreWasmExports);
    static create(source?: WasmBinarySource): Promise<OpenCadKernel>;
    init(): void;
    deinit(): void;
    createBox(dx: number, dy: number, dz: number): CadSolidHandle;
    createCylinder(radius: number, height: number): CadSolidHandle;
    createSphere(radius: number): CadSolidHandle;
    releaseSolid(handle: CadSolidHandle): void;
    tessellate(handle: CadSolidHandle, chordalTol?: number, angularTol?: number): CadMesh;
    exportStep(handle: CadSolidHandle): string;
    exportStl(handle: CadSolidHandle, options?: {
        binary?: boolean;
        deflection?: number;
    }): Uint8Array | string;
    importStep(stepText: string): CadSolidHandle;
    setLimits(limits: Partial<CadKernelLimits>): void;
    getLimits(): CadKernelLimits;
    sharedAlloc(size: number): number;
    sharedFree(ptr: number, size: number): void;
    private alloc;
    private free;
    private allocU64;
    private readU64;
    part(name?: string): FluentPart;
    private assertInitialized;
}
export { OpenCadKernel as OpenCadCore };
export declare function createKernel(source?: WasmBinarySource): Promise<OpenCadKernel>;
//# sourceMappingURL=kernel.d.ts.map
/**
 * @file fluent.ts
 * Unified Fluent Auto-Disposing Parametric CAD API for OpenCAD.
 * Backed by WebAssembly.Memory, Parametric DAG, FinalizationRegistry, and Symbol.dispose.
 */


declare const symDispose: symbol;
export declare class FluentSketch {
    private part;
    private plane;
    private elements;
    private isConstructionMode;
    constructor(part: FluentPart, plane?: string);
    construction(enabled?: boolean): this;
    rect(width: number, height: number): this;
    circle(cx: number, cy: number, radius: number, options?: {
        cut?: boolean;
    }): this;
    spline(points: [number, number][], degree?: number): this;
    slot(center1: [number, number], center2: [number, number], radius: number): this;
    ellipse(cx: number, cy: number, majorRadius: number, minorRadius: number, rotation?: number): this;
    polygon(cx: number, cy: number, radius: number, sideCount?: number, rotation?: number): this;
    text(text: string, fontSize?: number, origin?: [number, number]): this;
    fillet2D(radius: number, cornerIndex?: number): this;
    chamfer2D(distance: number, cornerIndex?: number): this;
    offset(distance: number): this;
    boolean(op: 'union' | 'subtract' | 'intersect', otherSketch: FluentSketch | any[]): this;
    extrude(depth: number): FluentPart;
    revolve(angleDeg?: number, axis?: string): FluentPart;
    sweep(path: any): FluentPart;
}
export declare class FluentFlexureWorkbench {
    private part;
    constructor(part: FluentPart);
    analyze(options: {
        fixed: string;
        stage: string;
    }): FluentPart;
}
export declare class FluentImplicitWorkbench {
    private part;
    constructor(part: FluentPart);
    gyroidInfill(options: {
        preserve: string[];
        cellSize: number;
        wallThickness?: number;
    }): FluentPart;
}
export declare class FluentPart {
    [symDispose]: () => void;
    readonly name: string;
    handle: CadSolidHandle;
    readonly metadata: Record<string, any>;
    readonly flexure: FluentFlexureWorkbench;
    readonly implicit: FluentImplicitWorkbench;
    private kernel;
    private isDisposed;
    constructor(name?: string, kernel?: OpenCadKernel, initialHandle?: CadSolidHandle);
    dispose(): void;
    sketch(plane?: string): FluentSketch;
    box(dx: number, dy: number, dz: number): this;
    cylinder(radius: number, height: number): this;
    fillet(options: {
        select: string;
        radius: number;
    } | number, edges?: number[]): this;
    chamfer(distance: number, edges?: number[]): this;
    shell(thickness: number): this;
    add(tool: FluentPart | {
        shape: string;
        [key: string]: any;
    }): this;
    cut(tool: FluentPart | {
        shape: string;
        [key: string]: any;
    }): this;
    intersect(tool: FluentPart | {
        shape: string;
        [key: string]: any;
    }): this;
    union(other: FluentPart): this;
    subtract(other: FluentPart): this;
    holeWizard(params: {
        type?: 'simple' | 'cbore' | 'csink' | 'tapped';
        diameter: number;
        depth: number;
        cboreDiameter?: number;
        cboreDepth?: number;
        csinkDiameter?: number;
        csinkAngle?: number;
        pitch?: number;
        position?: [number, number, number];
        normal?: [number, number, number];
    }): this;
    thread(params: {
        standard?: 'metric_coarse' | 'metric_fine' | 'unc' | 'unf' | 'trapezoidal';
        nominalDiameter: number;
        pitch: number;
        length: number;
        isModeled?: boolean;
        isInternal?: boolean;
        origin?: [number, number, number];
        direction?: [number, number, number];
    }): this;
    datumPlane(params: {
        type?: 'offset' | 'angle' | 'threepoint' | 'midplane' | 'tangent';
        origin?: [number, number, number];
        normal?: [number, number, number];
        offset?: number;
        angle?: number;
    }): this;
    datumAxis(params: {
        type?: 'cylinder' | 'twoplanes' | 'twopoints';
        point?: [number, number, number];
        direction?: [number, number, number];
    }): this;
    splitBody(params: {
        origin: [number, number, number];
        normal: [number, number, number];
    }): {
        positive: FluentPart;
        negative: FluentPart;
    };
    _applyExtrude(depth: number, elements: any[], plane: string): this;
    _applyRevolve(angleDeg: number, axis: string, elements: any[], plane: string): this;
    _applySweep(path: any, elements: any[], plane: string): this;
    tessellate(chordalTol?: number, angularTol?: number): CadMesh | null;
    exportStep(): string;
    exportStl(options?: {
        binary?: boolean;
        deflection?: number;
    }): Uint8Array | string;
}
export { FluentPart as Part };
//# sourceMappingURL=fluent.d.ts.map
/**
 * @file element.ts
 * Zero-Code Web Component (<opencad-viewer> and <opencad-studio>)
 * CDML v1.0 URL Sourcing, Declarative HTML data-* Attributes & lil-gui Controller.
 */
declare const BaseElement: {
    new (): HTMLElement;
    prototype: HTMLElement;
};
export interface ViewerConfig {
    gui?: boolean;
    vars?: string[];
    probes?: string[];
    exports?: string[];
    canaryExt?: boolean;
}
export declare class OpenCadViewerElement extends BaseElement {
    private canvas;
    private animId;
    private currentXml;
    private session;
    private activeModel;
    private lilController;
    static get observedAttributes(): string[];
    connectedCallback(): void;
    disconnectedCallback(): void;
    attributeChangedCallback(name: string, oldValue: string | null, newValue: string | null): void;
    mountViewer(): Promise<void>;
    private getPreattachedMemory;
    private validateSameOriginUrl;
    private ensureSession;
    private resolveCdmlContent;
    loadAndRender(): Promise<void>;
    private renderThreeData;
    private updateGui;
}
export declare class OpenCadStudioElement extends OpenCadViewerElement {
}
export {};
//# sourceMappingURL=element.d.ts.map
