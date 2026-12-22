import {
  BoxParams,
  CadMeshRawBuffers,
  CadMeshTransferPayload,
  CadSolverStatus,
  CylinderParams,
  SolidGenerationRequest,
  SolveSketchTransferPayload,
  SolveSketchWorkerRequest,
  CadFeatureNode,
  CadTessellatedSolidSlice,
  CadTessellatedSolidSlicePayload,
  EvaluateDagWorkerRequest,
  SetRollbackIndexWorkerRequest,
  ImportStepWorkerRequest,
  ExportStepWorkerRequest,
  ExportStlWorkerRequest,
  SolveAssemblyWorkerRequest,
  AssemblySolvedTransferPayload,
  CadAssemblySolveStatus,
  CadLodLevel,
  TessellateLodWorkerRequest,
  ApplyDressUpWorkerRequest,
} from '../types/cad';
import { getAssetUrl } from '../utils/assets';

export class CadWorkerBridge {
  private worker: Worker;
  private pendingRequests = new Map<
    number,
    {
      resolve: (value: CadMeshRawBuffers) => void;
      reject: (reason?: any) => void;
    }
  >();
  private pendingSketchRequests = new Map<
    number,
    {
      resolve: (value: CadSolverStatus) => void;
      reject: (reason?: any) => void;
    }
  >();
  private pendingDagRequests = new Map<
    number,
    {
      resolve: (value: CadTessellatedSolidSlice) => void;
      reject: (reason?: any) => void;
    }
  >();
  private pendingExportStepRequests = new Map<
    number,
    {
      resolve: (value: string) => void;
      reject: (reason?: any) => void;
    }
  >();
  private pendingExportStlRequests = new Map<
    number,
    {
      resolve: (value: Uint8Array | string) => void;
      reject: (reason?: any) => void;
    }
  >();
  private pendingAssemblyRequests = new Map<
    number,
    {
      resolve: (value: {
        transforms: Float32Array;
        instanceCount: number;
        status: CadAssemblySolveStatus;
      }) => void;
      reject: (reason?: any) => void;
    }
  >();
  private pendingCdmlEvalRequests = new Map<number, { resolve: (val: any) => void; reject: (err: any) => void }>();
  private pendingCdmlVarRequests = new Map<number, { resolve: (val: any) => void; reject: (err: any) => void }>();
  private pendingCdmlStepRequests = new Map<number, { resolve: (val: string) => void; reject: (err: any) => void }>();
  private pendingCdmlStlRequests = new Map<number, { resolve: (val: Uint8Array) => void; reject: (err: any) => void }>();
  private pendingCdmlEdgesRequests = new Map<number, { resolve: (val: Float32Array) => void; reject: (err: any) => void }>();
  private pendingCdmlSvgRequests = new Map<number, { resolve: (val: string) => void; reject: (err: any) => void }>();
  private pendingCdmlDxfRequests = new Map<number, { resolve: (val: string) => void; reject: (err: any) => void }>();
  private pendingCdmlImageRequests = new Map<number, { resolve: (val: Uint8Array) => void; reject: (err: any) => void }>();
  private pendingCdmlSectionViewsRequests = new Map<number, { resolve: (val: any[]) => void; reject: (err: any) => void }>();
  private pendingCdmlSectionVecRequests = new Map<number, { resolve: (val: string) => void; reject: (err: any) => void }>();
  private pendingCdmlSdfSliceRequests = new Map<number, { resolve: (val: Float32Array) => void; reject: (err: any) => void }>();
  private pendingCdmlClearRequests = new Map<number, { resolve: (val: number) => void; reject: (err: any) => void }>();
  private nextRequestId = 1;

  constructor() {
    this.worker = new Worker(new URL('./cad.worker.ts', import.meta.url), {
      type: 'module',
    });

    this.worker.onmessage = this.handleMessage.bind(this);
    this.worker.onerror = this.handleError.bind(this);

    // Eagerly prime worker with asset URLs so WASM kernel initializes immediately
    try {
      this.worker.postMessage({
        type: 'INIT_CONFIG',
        wasmUrl: getAssetUrl('cad_kernel.wasm'),
        canaryUrl: getAssetUrl('ext_field_canary.wasm'),
      });
    } catch (err) {
      console.warn('Failed to post INIT_CONFIG to worker:', err);
    }
  }

  private handleMessage(e: MessageEvent) {
    const data = e.data;
    if (!data || typeof data !== 'object') return;

    if (data.type === 'CDML_CLEARED') {
      const pending = this.pendingCdmlClearRequests.get(data.requestId);
      if (pending) {
        this.pendingCdmlClearRequests.delete(data.requestId);
        pending.resolve(data.status ?? 0);
      }
      return;
    }

    if (data.type === 'CDML_EVALUATED') {
      const pending = this.pendingCdmlEvalRequests.get(data.requestId);
      if (pending) {
        this.pendingCdmlEvalRequests.delete(data.requestId);
        if (data.mesh) {
          data.mesh.positions = new Float32Array(data.mesh.positions);
          data.mesh.normals = new Float32Array(data.mesh.normals);
          data.mesh.indices = new Uint32Array(data.mesh.indices);
          data.mesh.edgeVertices = new Float32Array(data.mesh.edgeVertices);
          if (Array.isArray(data.mesh.instanceTemplates)) {
            data.mesh.instanceTemplates = data.mesh.instanceTemplates.map((t: any) => ({
              positions: new Float32Array(t.positions),
              normals: new Float32Array(t.normals),
              indices: new Uint32Array(t.indices),
              instances: new Float32Array(t.instances),
            }));
          }
          if (data.mesh.bbox) {
            data.mesh.bbox = new Float64Array(data.mesh.bbox);
          }
        }
        pending.resolve(data);
      }
      return;
    }

    if (data.type === 'CDML_VAR_UPDATED') {
      const pending = this.pendingCdmlVarRequests.get(data.requestId);
      if (pending) {
        this.pendingCdmlVarRequests.delete(data.requestId);
        if (data.mesh) {
          data.mesh.positions = new Float32Array(data.mesh.positions);
          data.mesh.normals = new Float32Array(data.mesh.normals);
          data.mesh.indices = new Uint32Array(data.mesh.indices);
          data.mesh.edgeVertices = new Float32Array(data.mesh.edgeVertices);
          if (Array.isArray(data.mesh.instanceTemplates)) {
            data.mesh.instanceTemplates = data.mesh.instanceTemplates.map((t: any) => ({
              positions: new Float32Array(t.positions),
              normals: new Float32Array(t.normals),
              indices: new Uint32Array(t.indices),
              instances: new Float32Array(t.instances),
            }));
          }
          if (data.mesh.bbox) {
            data.mesh.bbox = new Float64Array(data.mesh.bbox);
          }
        }
        pending.resolve(data);
      }
      return;
    }

    if (data.type === 'CDML_STEP_EXPORTED') {
      const pending = this.pendingCdmlStepRequests.get(data.requestId);
      if (pending) {
        this.pendingCdmlStepRequests.delete(data.requestId);
        pending.resolve(data.stepStr || '');
      }
      return;
    }

    if (data.type === 'CDML_STL_EXPORTED') {
      const pending = this.pendingCdmlStlRequests.get(data.requestId);
      if (pending) {
        this.pendingCdmlStlRequests.delete(data.requestId);
        pending.resolve(new Uint8Array(data.stlBuf));
      }
      return;
    }

    if (data.type === 'CDML_PART_EDGES_EXTRACTED') {
      const pending = this.pendingCdmlEdgesRequests.get(data.requestId);
      if (pending) {
        this.pendingCdmlEdgesRequests.delete(data.requestId);
        pending.resolve(new Float32Array(data.edgeBuf));
      }
      return;
    }

    if (data.type === 'CDML_SVG_EXPORTED') {
      const pending = this.pendingCdmlSvgRequests.get(data.requestId);
      if (pending) {
        this.pendingCdmlSvgRequests.delete(data.requestId);
        pending.resolve(data.text || '');
      }
      return;
    }

    if (data.type === 'CDML_DXF_EXPORTED') {
      const pending = this.pendingCdmlDxfRequests.get(data.requestId);
      if (pending) {
        this.pendingCdmlDxfRequests.delete(data.requestId);
        pending.resolve(data.text || '');
      }
      return;
    }

    if (data.type === 'CDML_IMAGE_RENDERED') {
      const pending = this.pendingCdmlImageRequests.get(data.requestId);
      if (pending) {
        this.pendingCdmlImageRequests.delete(data.requestId);
        pending.resolve(new Uint8Array(data.imageBuf));
      }
      return;
    }

    if (data.type === 'CDML_SECTION_VIEWS_READY') {
      const pending = this.pendingCdmlSectionViewsRequests.get(data.requestId);
      if (pending) {
        this.pendingCdmlSectionViewsRequests.delete(data.requestId);
        pending.resolve(Array.isArray(data.sectionViews) ? data.sectionViews : []);
      }
      return;
    }

    if (data.type === 'CDML_SECTION_VECTOR_EXPORTED') {
      const pending = this.pendingCdmlSectionVecRequests.get(data.requestId);
      if (pending) {
        this.pendingCdmlSectionVecRequests.delete(data.requestId);
        pending.resolve(data.text || '');
      }
      return;
    }

    if (data.type === 'CDML_SDF_SLICE_EVALUATED') {
      const pending = this.pendingCdmlSdfSliceRequests.get(data.requestId);
      if (pending) {
        this.pendingCdmlSdfSliceRequests.delete(data.requestId);
        pending.resolve(new Float32Array(data.gridBuf));
      }
      return;
    }

    if (data.type === 'GEOMETRY_READY') {
      const payload = data as CadMeshTransferPayload;
      const requestId = payload.requestId ?? 0;
      const pending = this.pendingRequests.get(requestId);

      if (pending) {
        this.pendingRequests.delete(requestId);

        // Convert transferred raw ArrayBuffers back into TypedArray views in O(1)
        const rawBuffers: CadMeshRawBuffers = {
          positions: new Float32Array(payload.positions),
          normals: new Float32Array(payload.normals),
          indices: new Uint32Array(payload.indices),
          triangleToFaceId: new Uint32Array(payload.triangleToFaceId),
          edgeVertices: new Float32Array(payload.edgeVertices),
          edgeIds: new Uint32Array(payload.edgeIds),
          metadata: payload.metadata,
        };

        pending.resolve(rawBuffers);
      }
    } else if (data.type === 'DAG_EVALUATED') {
      const payload = data as CadTessellatedSolidSlicePayload;
      const requestId = payload.requestId ?? 0;
      const pending = this.pendingDagRequests.get(requestId);

      if (pending) {
        this.pendingDagRequests.delete(requestId);

        // Convert transferred ArrayBuffers directly to 64-bit TypedArray views in O(1)
        const slice: CadTessellatedSolidSlice = {
          positions: new Float32Array(payload.positions),
          normals: new Float32Array(payload.normals),
          indices: new Uint32Array(payload.indices),
          triangleToFaceId: new BigUint64Array(payload.triangleToFaceId),
          edgePolylines: new Float32Array(payload.edgePolylines),
          edgeToTopoId: new BigUint64Array(payload.edgeToTopoId),
          bbox: payload.bbox,
          metadata: payload.metadata,
        };

        pending.resolve(slice);
      }
    } else if (data.type === 'SKETCH_SOLVED') {
      const payload = data as SolveSketchTransferPayload;
      const requestId = payload.requestId ?? 0;
      const pending = this.pendingSketchRequests.get(requestId);

      if (pending) {
        this.pendingSketchRequests.delete(requestId);

        // Convert transferred ArrayBuffers directly to TypedArrays with zero copying
        const status: CadSolverStatus = {
          solve_state: payload.solve_state,
          degrees_of_freedom: payload.degrees_of_freedom,
          iterations: payload.iterations,
          max_residual: payload.max_residual,
          updated_coords: new Float64Array(payload.coordsBuffer),
          coord_count: payload.coord_count,
          conflicting_constraint_ids: new Uint32Array(payload.conflictingIdsBuffer),
          conflicting_count: payload.conflicting_count,
        };

        pending.resolve(status);
      }
    } else if (data.type === 'STEP_EXPORTED') {
      const payload = data as { requestId?: number; stepText: string };
      const requestId = payload.requestId ?? 0;
      const pending = this.pendingExportStepRequests.get(requestId);
      if (pending) {
        this.pendingExportStepRequests.delete(requestId);
        pending.resolve(payload.stepText);
      }
    } else if (data.type === 'STL_EXPORTED') {
      const payload = data as { requestId?: number; stlData: Uint8Array | string; isBinary: boolean };
      const requestId = payload.requestId ?? 0;
      const pending = this.pendingExportStlRequests.get(requestId);
      if (pending) {
        this.pendingExportStlRequests.delete(requestId);
        pending.resolve(payload.stlData);
      }
    } else if (data.type === 'ASSEMBLY_SOLVED') {
      const payload = data as AssemblySolvedTransferPayload;
      const requestId = payload.requestId ?? 0;
      const pending = this.pendingAssemblyRequests.get(requestId);
      if (pending) {
        this.pendingAssemblyRequests.delete(requestId);
        pending.resolve({
          transforms: new Float32Array(payload.transforms),
          instanceCount: payload.instanceCount,
          status: payload.status,
        });
      }
    } else if (data.type === 'ERROR') {
      const requestId = data.requestId ?? 0;
      const pending = this.pendingRequests.get(requestId);
      if (pending) {
        this.pendingRequests.delete(requestId);
        pending.reject(new Error(data.error || 'Worker generation error'));
      }
      const pendingSketch = this.pendingSketchRequests.get(requestId);
      if (pendingSketch) {
        this.pendingSketchRequests.delete(requestId);
        pendingSketch.reject(new Error(data.error || 'Worker sketch error'));
      }
      const pendingDag = this.pendingDagRequests.get(requestId);
      if (pendingDag) {
        this.pendingDagRequests.delete(requestId);
        pendingDag.reject(new Error(data.error || 'Worker DAG error'));
      }
      const pendingExport = this.pendingExportStepRequests.get(requestId);
      if (pendingExport) {
        this.pendingExportStepRequests.delete(requestId);
        pendingExport.reject(new Error(data.error || 'Worker STEP export error'));
      }
      const pendingExportStl = this.pendingExportStlRequests.get(requestId);
      if (pendingExportStl) {
        this.pendingExportStlRequests.delete(requestId);
        pendingExportStl.reject(new Error(data.error || 'Worker STL export error'));
      }
      const pendingAssembly = this.pendingAssemblyRequests.get(requestId);
      if (pendingAssembly) {
        this.pendingAssemblyRequests.delete(requestId);
        pendingAssembly.reject(new Error(data.error || 'Worker assembly error'));
      }
      const pendingCdmlEval = this.pendingCdmlEvalRequests.get(requestId);
      if (pendingCdmlEval) {
        this.pendingCdmlEvalRequests.delete(requestId);
        pendingCdmlEval.reject(new Error(data.error || 'Worker CDML eval error'));
      }
      const pendingCdmlVar = this.pendingCdmlVarRequests.get(requestId);
      if (pendingCdmlVar) {
        this.pendingCdmlVarRequests.delete(requestId);
        pendingCdmlVar.reject(new Error(data.error || 'Worker CDML var error'));
      }
      const pendingCdmlStep = this.pendingCdmlStepRequests.get(requestId);
      if (pendingCdmlStep) {
        this.pendingCdmlStepRequests.delete(requestId);
        pendingCdmlStep.reject(new Error(data.error || 'Worker CDML step export error'));
      }
      const pendingCdmlStl = this.pendingCdmlStlRequests.get(requestId);
      if (pendingCdmlStl) {
        this.pendingCdmlStlRequests.delete(requestId);
        pendingCdmlStl.reject(new Error(data.error || 'Worker CDML stl export error'));
      }
    }

    if (data.type === 'WORKER_INTERNAL_ERROR') {
      const requestId = data.requestId;
      const errorMsg = data.error || 'Worker internal error';
      console.error(`[WorkerBridge] Internal worker error for request ${requestId} (${data.originalType}):`, errorMsg);
      const err = new Error(errorMsg);

      const pendingCdmlEval = this.pendingCdmlEvalRequests.get(requestId);
      if (pendingCdmlEval) {
        this.pendingCdmlEvalRequests.delete(requestId);
        pendingCdmlEval.reject(err);
      }
      const pendingCdmlVar = this.pendingCdmlVarRequests.get(requestId);
      if (pendingCdmlVar) {
        this.pendingCdmlVarRequests.delete(requestId);
        pendingCdmlVar.reject(err);
      }
      const pendingCdmlStep = this.pendingCdmlStepRequests.get(requestId);
      if (pendingCdmlStep) {
        this.pendingCdmlStepRequests.delete(requestId);
        pendingCdmlStep.reject(err);
      }
      const pendingCdmlStl = this.pendingCdmlStlRequests.get(requestId);
      if (pendingCdmlStl) {
        this.pendingCdmlStlRequests.delete(requestId);
        pendingCdmlStl.reject(err);
      }
      const pendingReq = this.pendingRequests.get(requestId);
      if (pendingReq) {
        this.pendingRequests.delete(requestId);
        pendingReq.reject(err);
      }
    }
  }

  private handleError(e: ErrorEvent) {
    let errorDetails =
      e.message ||
      (e.error ? (e.error.stack || e.error.message || String(e.error)) : '');
    if (!errorDetails) {
      if (typeof window !== 'undefined' && !window.crossOriginIsolated) {
        errorDetails = 'Cross-origin isolation required for WebAssembly shared memory';
      } else {
        errorDetails = typeof e === 'object' && e ? `${e.type || 'ErrorEvent'} at ${e.filename || 'cad.worker'}:${e.lineno || 0}:${e.colno || 0}` : String(e);
      }
    }
    console.error(`CAD Worker error: ${errorDetails} [at ${e.filename || 'cad.worker'}:${e.lineno || 0}:${e.colno || 0}]`, e.error || e);
    const errObj = new Error(`Worker encountered error: ${errorDetails}`);

    for (const [id, req] of this.pendingRequests.entries()) {
      req.reject(errObj);
      this.pendingRequests.delete(id);
    }
    for (const [id, req] of this.pendingSketchRequests.entries()) {
      req.reject(errObj);
      this.pendingSketchRequests.delete(id);
    }
    for (const [id, req] of this.pendingDagRequests.entries()) {
      req.reject(errObj);
      this.pendingDagRequests.delete(id);
    }
    for (const [id, req] of this.pendingExportStepRequests.entries()) {
      req.reject(errObj);
      this.pendingExportStepRequests.delete(id);
    }
    for (const [id, req] of this.pendingExportStlRequests.entries()) {
      req.reject(errObj);
      this.pendingExportStlRequests.delete(id);
    }
    for (const [id, req] of this.pendingAssemblyRequests.entries()) {
      req.reject(errObj);
      this.pendingAssemblyRequests.delete(id);
    }
    for (const [id, req] of this.pendingCdmlEvalRequests.entries()) {
      req.reject(errObj);
      this.pendingCdmlEvalRequests.delete(id);
    }
    for (const [id, req] of this.pendingCdmlVarRequests.entries()) {
      req.reject(errObj);
      this.pendingCdmlVarRequests.delete(id);
    }
    for (const [id, req] of this.pendingCdmlStepRequests.entries()) {
      req.reject(errObj);
      this.pendingCdmlStepRequests.delete(id);
    }
    for (const [id, req] of this.pendingCdmlStlRequests.entries()) {
      req.reject(errObj);
      this.pendingCdmlStlRequests.delete(id);
    }
  }

  public async evaluateDag(
    nodes: CadFeatureNode[],
    rollbackIndex: number
  ): Promise<CadTessellatedSolidSlice> {
    const requestId = this.nextRequestId++;

    return new Promise<CadTessellatedSolidSlice>((resolve, reject) => {
      this.pendingDagRequests.set(requestId, { resolve, reject });
      const req: EvaluateDagWorkerRequest = {
        type: 'EVALUATE_DAG',
        requestId,
        nodes,
        rollbackIndex,
      };
      this.worker.postMessage(req);
    });
  }

  public async setRollbackIndex(rollbackIndex: number): Promise<CadTessellatedSolidSlice> {
    const requestId = this.nextRequestId++;

    return new Promise<CadTessellatedSolidSlice>((resolve, reject) => {
      this.pendingDagRequests.set(requestId, { resolve, reject });
      const req: SetRollbackIndexWorkerRequest = {
        type: 'SET_ROLLBACK_INDEX',
        requestId,
        rollbackIndex,
      };
      this.worker.postMessage(req);
    });
  }

  public async importStep(stepText: string): Promise<CadTessellatedSolidSlice> {
    const requestId = this.nextRequestId++;

    return new Promise<CadTessellatedSolidSlice>((resolve, reject) => {
      this.pendingDagRequests.set(requestId, { resolve, reject });
      const req: ImportStepWorkerRequest = {
        type: 'IMPORT_STEP',
        requestId,
        stepText,
      };
      this.worker.postMessage(req);
    });
  }

  public async exportStep(): Promise<string> {
    const requestId = this.nextRequestId++;

    return new Promise<string>((resolve, reject) => {
      this.pendingExportStepRequests.set(requestId, { resolve, reject });
      const req: ExportStepWorkerRequest = {
        type: 'EXPORT_STEP',
        requestId,
      };
      this.worker.postMessage(req);
    });
  }

  public async exportStl(options?: {
    binary?: boolean;
    deflection?: number;
    solidName?: string;
  }): Promise<Uint8Array | string> {
    const requestId = this.nextRequestId++;

    return new Promise<Uint8Array | string>((resolve, reject) => {
      this.pendingExportStlRequests.set(requestId, { resolve, reject });
      const req: ExportStlWorkerRequest = {
        type: 'EXPORT_STL',
        requestId,
        options,
      };
      this.worker.postMessage(req);
    });
  }

  public async generateSolid(request: SolidGenerationRequest): Promise<CadMeshRawBuffers> {
    const requestId = this.nextRequestId++;

    return new Promise<CadMeshRawBuffers>((resolve, reject) => {
      this.pendingRequests.set(requestId, { resolve, reject });
      this.worker.postMessage({
        ...request,
        requestId,
        type: 'GENERATE',
      });
    });
  }

  public async generateBox(params: BoxParams): Promise<CadMeshRawBuffers> {
    return this.generateSolid({ solidType: 'box', params });
  }

  public async generateCylinder(params: CylinderParams): Promise<CadMeshRawBuffers> {
    return this.generateSolid({ solidType: 'cylinder', params });
  }

  public async solveSketch(
    request: Omit<SolveSketchWorkerRequest, 'type' | 'requestId'>
  ): Promise<CadSolverStatus> {
    const requestId = this.nextRequestId++;

    return new Promise<CadSolverStatus>((resolve, reject) => {
      this.pendingSketchRequests.set(requestId, { resolve, reject });
      this.worker.postMessage({
        ...request,
        requestId,
        type: 'SOLVE_SKETCH',
      });
    });
  }

  public async loadWasmBinary(wasmBinary: ArrayBuffer): Promise<boolean> {
    return new Promise<boolean>((resolve) => {
      const handler = (e: MessageEvent) => {
        if (e.data?.type === 'WASM_LOADED') {
          this.worker.removeEventListener('message', handler);
          resolve(!!e.data.success);
        }
      };
      this.worker.addEventListener('message', handler);
      this.worker.postMessage({ type: 'LOAD_WASM', wasmBinary }, [wasmBinary]);
    });
  }

  public async solveAssembly(
    request: Omit<SolveAssemblyWorkerRequest, 'type' | 'requestId'>
  ): Promise<{
    transforms: Float32Array;
    instanceCount: number;
    status: CadAssemblySolveStatus;
  }> {
    const requestId = this.nextRequestId++;

    return new Promise((resolve, reject) => {
      this.pendingAssemblyRequests.set(requestId, { resolve, reject });
      const req: SolveAssemblyWorkerRequest = {
        type: 'SOLVE_ASSEMBLY',
        requestId,
        ...request,
      };
      this.worker.postMessage(req);
    });
  }

  public async tessellateLod(
    lodLevel: CadLodLevel,
    solidHandle?: number
  ): Promise<CadTessellatedSolidSlice> {
    const requestId = this.nextRequestId++;

    return new Promise<CadTessellatedSolidSlice>((resolve, reject) => {
      this.pendingDagRequests.set(requestId, { resolve, reject });
      const req: TessellateLodWorkerRequest = {
        type: 'TESSELLATE_LOD',
        requestId,
        lodLevel,
        solidHandle,
      };
      this.worker.postMessage(req);
    });
  }

  public async applyDressUp(
    request: Omit<ApplyDressUpWorkerRequest, 'type' | 'requestId'>
  ): Promise<CadTessellatedSolidSlice> {
    const requestId = this.nextRequestId++;

    return new Promise<CadTessellatedSolidSlice>((resolve, reject) => {
      this.pendingDagRequests.set(requestId, { resolve, reject });
      const req: ApplyDressUpWorkerRequest = {
        type: 'APPLY_DRESSUP',
        requestId,
        ...request,
      };
      this.worker.postMessage(req);
    });
  }

  public clearModel(): Promise<number> {
    const requestId = this.nextRequestId++;
    return new Promise((resolve, reject) => {
      this.pendingCdmlClearRequests.set(requestId, { resolve, reject });
      this.worker.postMessage({ type: 'CDML_CLEAR', requestId });
    });
  }

  public reconfigureKernel(kernelConfig: Record<string, any>): Promise<{
    status: number;
    diagnostic: string;
    mesh: any;
    vars: Array<{ id: string; value: number; min?: number; max?: number; unit?: string; isPublic?: boolean }>;
    probes: Record<string, number>;
    exports: string[];
  }> {
    const requestId = this.nextRequestId++;
    return new Promise((resolve, reject) => {
      this.pendingCdmlEvalRequests.set(requestId, { resolve, reject });
      this.worker.postMessage({
        type: 'CDML_RECONFIGURE',
        requestId,
        kernelConfig,
      });
    });
  }

  public evalCDML(
    xml: string,
    imports?: Record<string, string>,
    runCanary?: boolean
  ): Promise<{
    status: number;
    diagnostic: string;
    mesh: any;
    vars: Array<{ id: string; value: number; min?: number; max?: number; unit?: string; isPublic?: boolean }>;
    probes: Record<string, number>;
    exports: string[];
  }> {
    const requestId = this.nextRequestId++;
    return new Promise((resolve, reject) => {
      this.pendingCdmlEvalRequests.set(requestId, { resolve, reject });
      this.worker.postMessage({
        type: 'CDML_EVAL',
        requestId,
        xml,
        imports,
        runCanary,
      });
    });
  }

  public setCDMLVar(
    varId: string,
    value: number,
    probeIds?: string[]
  ): Promise<{
    status: number;
    diagnostic: string;
    mesh: any;
    probes: Record<string, number>;
  }> {
    const requestId = this.nextRequestId++;
    return new Promise((resolve, reject) => {
      this.pendingCdmlVarRequests.set(requestId, { resolve, reject });
      this.worker.postMessage({
        type: 'CDML_SET_VAR',
        requestId,
        varId,
        value,
        probeIds,
      });
    });
  }

  public exportCDMLStep(): Promise<string> {
    const requestId = this.nextRequestId++;
    return new Promise((resolve, reject) => {
      this.pendingCdmlStepRequests.set(requestId, { resolve, reject });
      this.worker.postMessage({
        type: 'CDML_EXPORT_STEP',
        requestId,
      });
    });
  }

  public exportCDMLStl(): Promise<Uint8Array> {
    const requestId = this.nextRequestId++;
    return new Promise((resolve, reject) => {
      this.pendingCdmlStlRequests.set(requestId, { resolve, reject });
      this.worker.postMessage({
        type: 'CDML_EXPORT_STL',
        requestId,
      });
    });
  }

  public extractCDMLPartEdges(edgeMask = 0x0F, viewDir: [number, number, number] = [1, 1, 1]): Promise<Float32Array> {
    const requestId = this.nextRequestId++;
    return new Promise((resolve, reject) => {
      this.pendingCdmlEdgesRequests.set(requestId, { resolve, reject });
      this.worker.postMessage({
        type: 'CDML_EXTRACT_PART_EDGES',
        requestId,
        edgeMask,
        viewDir,
      });
    });
  }

  public exportCDMLSvg(
    viewPreset: 'front' | 'top' | 'right' | 'iso' = 'iso',
    edgeMask = 0,
    includeHidden = true,
    cameraBasis?: { dir: [number, number, number]; up: [number, number, number] }
  ): Promise<string> {
    const requestId = this.nextRequestId++;
    return new Promise((resolve, reject) => {
      this.pendingCdmlSvgRequests.set(requestId, { resolve, reject });
      this.worker.postMessage({
        type: 'CDML_EXPORT_SVG',
        requestId,
        viewPreset,
        edgeMask,
        includeHidden,
        cameraDir: cameraBasis?.dir,
        cameraUp: cameraBasis?.up,
      });
    });
  }

  public exportCDMLDxf(
    viewPreset: 'front' | 'top' | 'right' | 'iso' = 'iso',
    edgeMask = 0,
    includeHidden = true,
    cameraBasis?: { dir: [number, number, number]; up: [number, number, number] }
  ): Promise<string> {
    const requestId = this.nextRequestId++;
    return new Promise((resolve, reject) => {
      this.pendingCdmlDxfRequests.set(requestId, { resolve, reject });
      this.worker.postMessage({
        type: 'CDML_EXPORT_DXF',
        requestId,
        viewPreset,
        edgeMask,
        includeHidden,
        cameraDir: cameraBasis?.dir,
        cameraUp: cameraBasis?.up,
      });
    });
  }

  public renderCDMLImage(options?: {
    viewPreset?: 'front' | 'top' | 'right' | 'iso';
    cameraBasis?: { dir: [number, number, number]; up: [number, number, number] };
    width?: number;
    height?: number;
    format?: 'ppm' | 'bmp' | 'png';
    edgeMask?: number;
    hidden?: boolean;
    shaded?: boolean;
    centerlines?: boolean;
  }): Promise<Uint8Array> {
    const requestId = this.nextRequestId++;
    const fmt = options?.format ?? 'png';
    const formatId = fmt === 'ppm' ? 0 : fmt === 'bmp' ? 1 : 2;
    const hidden = Boolean(options?.hidden ?? true);
    const shaded = options?.shaded !== false;
    const centerlines = options?.centerlines !== false;
    const flags = (hidden ? 0x01 : 0) | (shaded ? 0x02 : 0) | (centerlines ? 0x04 : 0);
    return new Promise((resolve, reject) => {
      this.pendingCdmlImageRequests.set(requestId, { resolve, reject });
      this.worker.postMessage({
        type: 'CDML_RENDER_IMAGE',
        requestId,
        viewPreset: options?.viewPreset ?? 'iso',
        cameraDir: options?.cameraBasis?.dir,
        cameraUp: options?.cameraBasis?.up,
        width: options?.width ?? 1024,
        height: options?.height ?? 768,
        formatId,
        edgeMask: options?.edgeMask ?? 0,
        flags,
      });
    });
  }

  public getCDMLSectionViews(): Promise<
    Array<{
      id: string;
      target: string;
      origin: [number, number, number];
      normal: [number, number, number];
      hatch_spacing: number;
      hatch_angle: number;
      include_background: boolean;
    }>
  > {
    const requestId = this.nextRequestId++;
    return new Promise((resolve, reject) => {
      this.pendingCdmlSectionViewsRequests.set(requestId, { resolve, reject });
      this.worker.postMessage({ type: 'CDML_SECTION_VIEWS', requestId });
    });
  }

  public exportCDMLSectionVector(options: {
    format: 'svg' | 'dxf';
    origin: [number, number, number];
    normal: [number, number, number];
    hatchSpacing?: number;
    hatchAngle?: number;
    background?: boolean;
  }): Promise<string> {
    const requestId = this.nextRequestId++;
    return new Promise((resolve, reject) => {
      this.pendingCdmlSectionVecRequests.set(requestId, { resolve, reject });
      this.worker.postMessage({
        type: 'CDML_SECTION_SLICE_VECTOR',
        requestId,
        format: options.format,
        origin: options.origin,
        normal: options.normal,
        hatchSpacing: options.hatchSpacing ?? 2.0,
        hatchAngle: options.hatchAngle ?? 45.0,
        background: options.background !== false,
      });
    });
  }

  public evalCDMLSdfSlice(options: {
    origin: [number, number, number];
    normal: [number, number, number];
    halfU: number;
    halfV: number;
    gridRes?: number;
  }): Promise<Float32Array> {
    const requestId = this.nextRequestId++;
    return new Promise((resolve, reject) => {
      this.pendingCdmlSdfSliceRequests.set(requestId, { resolve, reject });
      this.worker.postMessage({
        type: 'CDML_EVAL_SDF_SLICE',
        requestId,
        origin: options.origin,
        normal: options.normal,
        halfU: options.halfU,
        halfV: options.halfV,
        gridRes: options.gridRes ?? 64,
      });
    });
  }

  public terminate(): void {
    this.worker.terminate();
    this.pendingRequests.clear();
    this.pendingSketchRequests.clear();
    this.pendingDagRequests.clear();
    this.pendingExportStepRequests.clear();
    this.pendingExportStlRequests.clear();
    this.pendingAssemblyRequests.clear();
  }
}
