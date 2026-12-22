/**
 * @file worker_bridge.ts
 * Typed Promise RPC bridge between Main Thread UI/View and the URL-Loaded SDK Web Worker.
 */

export interface CdmlVarDef {
  id: string;
  value: number;
  min?: number;
  max?: number;
  unit?: string;
  isPublic?: boolean;
}

export interface CdmlEvalResult {
  status: number;
  diagnostic: string;
  mesh: any;
  vars: CdmlVarDef[];
  probes: Record<string, number>;
  exports: string[];
  materials?: any;
  telemetry?: any;
  memoryMode?: 'SAB' | 'Single';
  evalCount?: number;
  elapsedMs?: number;
}

export interface CdmlVarUpdateResult {
  status: number;
  diagnostic: string;
  mesh: any;
  probes: Record<string, number>;
  materials?: any;
  telemetry?: any;
  memoryMode?: 'SAB' | 'Single';
  evalCount?: number;
  elapsedMs?: number;
}

export interface InitSdkOptions {
  sdkUrl: string;
  wasmUrl: string;
  wasmSingleUrl: string;
  canaryUrl?: string;
  kernelConfig?: Record<string, any>;
  forceReinit?: boolean;
}

export class CadWorkerBridge {
  private worker: Worker;
  private nextRequestId = 1;
  private pending = new Map<number, { resolve: (val: any) => void; reject: (err: any) => void }>();

  constructor() {
    this.worker = new Worker(new URL('./cad.worker.ts', import.meta.url), {
      type: 'module',
    });
    this.worker.onmessage = this.handleMessage.bind(this);
    this.worker.onerror = (err) => {
      console.error('Worker error:', err);
      for (const p of this.pending.values()) p.reject(err);
      this.pending.clear();
    };
  }

  private reviveMesh(mesh: any): any {
    if (!mesh) return null;
    mesh.positions = new Float32Array(mesh.positions);
    mesh.normals = new Float32Array(mesh.normals);
    mesh.indices = new Uint32Array(mesh.indices);
    mesh.edgeVertices = new Float32Array(mesh.edgeVertices);
    if (Array.isArray(mesh.instanceTemplates)) {
      mesh.instanceTemplates = mesh.instanceTemplates.map((t: any) => ({
        positions: new Float32Array(t.positions),
        normals: new Float32Array(t.normals),
        indices: new Uint32Array(t.indices),
        instances: new Float32Array(t.instances),
      }));
    }
    if (mesh.bbox) mesh.bbox = new Float64Array(mesh.bbox);
    return mesh;
  }

  private handleMessage(e: MessageEvent): void {
    const data = e.data;
    if (!data || typeof data !== 'object') return;
    const reqId = data.requestId ?? 0;
    const entry = this.pending.get(reqId);
    if (!entry) return;
    this.pending.delete(reqId);

    switch (data.type) {
      case 'ERROR':
        entry.reject(new Error(data.error || 'Worker error'));
        break;
      case 'SDK_INITIALIZED':
        entry.resolve(data);
        break;
      case 'CDML_CLEARED':
        entry.resolve(data);
        break;
      case 'CDML_AUTOFIXED':
        entry.resolve({ fixed: data.fixed ?? '', changed: Boolean(data.changed) });
        break;
      case 'CDML_EVAL_COUNT':
        entry.resolve({ evalCount: data.evalCount ?? 0, memoryMode: data.memoryMode ?? 'Single' });
        break;
      case 'CDML_EVALUATED':
      case 'CDML_VAR_UPDATED':
        if (data.mesh) data.mesh = this.reviveMesh(data.mesh);
        entry.resolve(data);
        break;
      case 'CDML_TRIANGLE_PROBED':
        entry.resolve(data.probe ?? null);
        break;
      case 'CDML_MATERIALS_READY':
        entry.resolve(data.materials ?? null);
        break;
      case 'CDML_STEP_EXPORTED':
        entry.resolve(data.stepStr || '');
        break;
      case 'CDML_STL_EXPORTED':
        entry.resolve(new Uint8Array(data.stlBuf));
        break;
      case 'CDML_PART_EDGES_EXTRACTED':
        entry.resolve(new Float32Array(data.edgeBuf));
        break;
      case 'CDML_SVG_EXPORTED':
      case 'CDML_DXF_EXPORTED':
      case 'CDML_SECTION_VECTOR_EXPORTED':
        entry.resolve(data.text || '');
        break;
      case 'CDML_IMAGE_RENDERED':
      case 'CDML_SECTION_IMAGE_READY':
      case 'CDML_CUTAWAY_IMAGE_READY':
        entry.resolve(new Uint8Array(data.imageBuf));
        break;
      case 'CDML_SECTION_VIEWS_READY':
        entry.resolve(Array.isArray(data.sectionViews) ? data.sectionViews : []);
        break;
      case 'CDML_SDF_SLICE_EVALUATED':
        entry.resolve(new Float32Array(data.gridBuf));
        break;
      default:
        entry.resolve(data);
    }
  }

  private request<T>(payload: Record<string, any>): Promise<T> {
    const requestId = this.nextRequestId++;
    return new Promise<T>((resolve, reject) => {
      this.pending.set(requestId, { resolve, reject });
      this.worker.postMessage({ ...payload, requestId });
    });
  }

  public initSdk(opts: InitSdkOptions): Promise<{
    ok: boolean;
    memoryMode: 'SAB' | 'Single';
    effectiveConfig: Record<string, any> | null;
    evalCount: number;
    elapsedMs: number;
  }> {
    return this.request({
      type: 'INIT_SDK',
      sdkUrl: opts.sdkUrl,
      wasmUrl: opts.wasmUrl,
      wasmSingleUrl: opts.wasmSingleUrl,
      canaryUrl: opts.canaryUrl,
      kernelConfig: opts.kernelConfig,
      forceReinit: opts.forceReinit,
    });
  }

  public clearModel(): Promise<{ status: number; evalCount: number; memoryMode: 'SAB' | 'Single' }> {
    return this.request({ type: 'CDML_CLEAR' });
  }

  public autofix(source: string): Promise<{ fixed: string; changed: boolean }> {
    return this.request({ type: 'CDML_AUTOFIX', source });
  }

  public getEvalCount(): Promise<{ evalCount: number; memoryMode: 'SAB' | 'Single' }> {
    return this.request({ type: 'CDML_GET_EVAL_COUNT' });
  }

  public reconfigureKernel(kernelConfig: Record<string, any>): Promise<CdmlEvalResult> {
    return this.request({ type: 'CDML_RECONFIGURE', kernelConfig });
  }

  public evalCDML(
    xml: string,
    imports?: Record<string, string>,
    runCanary?: boolean,
    fields?: Array<{ slot: number; data: Float32Array; grid: [number, number, number]; bbox?: [number, number, number, number, number, number] }>
  ): Promise<CdmlEvalResult> {
    return this.request({ type: 'CDML_EVAL', xml, imports, runCanary, fields });
  }

  public setCDMLVar(varId: string, value: number, probeIds?: string[]): Promise<CdmlVarUpdateResult> {
    return this.request({ type: 'CDML_SET_VAR', varId, value, probeIds });
  }

  public probeTriangle(triIndex: number): Promise<any | null> {
    return this.request({ type: 'CDML_PROBE_TRIANGLE', triIndex });
  }

  public getMaterials(): Promise<any | null> {
    return this.request({ type: 'CDML_GET_MATERIALS' });
  }

  public exportCDMLStep(): Promise<string> {
    return this.request({ type: 'CDML_EXPORT_STEP' });
  }

  public exportCDMLStl(): Promise<Uint8Array> {
    return this.request({ type: 'CDML_EXPORT_STL' });
  }

  public extractCDMLPartEdges(edgeMask = 0x0F, viewDir: [number, number, number] = [1, 1, 1]): Promise<Float32Array> {
    return this.request({ type: 'CDML_EXTRACT_PART_EDGES', edgeMask, viewDir });
  }

  public exportCDMLSvg(
    viewPreset: 'front' | 'top' | 'right' | 'iso' = 'iso',
    edgeMask = 0,
    includeHidden = true,
    cameraBasis?: { dir: [number, number, number]; up: [number, number, number] }
  ): Promise<string> {
    return this.request({
      type: 'CDML_EXPORT_SVG',
      viewPreset,
      edgeMask,
      includeHidden,
      cameraDir: cameraBasis?.dir,
      cameraUp: cameraBasis?.up,
    });
  }

  public exportCDMLDxf(
    viewPreset: 'front' | 'top' | 'right' | 'iso' = 'iso',
    edgeMask = 0,
    includeHidden = true,
    cameraBasis?: { dir: [number, number, number]; up: [number, number, number] }
  ): Promise<string> {
    return this.request({
      type: 'CDML_EXPORT_DXF',
      viewPreset,
      edgeMask,
      includeHidden,
      cameraDir: cameraBasis?.dir,
      cameraUp: cameraBasis?.up,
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
    const fmt = options?.format ?? 'png';
    const formatId = fmt === 'ppm' ? 0 : fmt === 'bmp' ? 1 : 2;
    const hidden = Boolean(options?.hidden ?? true);
    const shaded = options?.shaded !== false;
    const centerlines = options?.centerlines !== false;
    const flags = (hidden ? 0x01 : 0) | (shaded ? 0x02 : 0) | (centerlines ? 0x04 : 0);
    return this.request({
      type: 'CDML_RENDER_IMAGE',
      viewPreset: options?.viewPreset ?? 'iso',
      cameraDir: options?.cameraBasis?.dir,
      cameraUp: options?.cameraBasis?.up,
      width: options?.width ?? 1024,
      height: options?.height ?? 768,
      formatId,
      edgeMask: options?.edgeMask ?? 0,
      flags,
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
    return this.request({ type: 'CDML_SECTION_VIEWS' });
  }

  public exportCDMLSectionVector(options: {
    format: 'svg' | 'dxf';
    origin: [number, number, number];
    normal: [number, number, number];
    hatchSpacing?: number;
    hatchAngle?: number;
    background?: boolean;
  }): Promise<string> {
    return this.request({
      type: 'CDML_SECTION_SLICE_VECTOR',
      format: options.format,
      origin: options.origin,
      normal: options.normal,
      hatchSpacing: options.hatchSpacing ?? 2.0,
      hatchAngle: options.hatchAngle ?? 45.0,
      background: options.background !== false,
    });
  }

  public renderCDMLSectionImage(options: {
    mode: '2d' | 'cutaway3d';
    origin: [number, number, number];
    normal: [number, number, number];
    hatchSpacing?: number;
    hatchAngle?: number;
    background?: boolean;
    width?: number;
    height?: number;
    viewPreset?: 'front' | 'top' | 'right' | 'iso';
    cameraBasis?: { dir: [number, number, number]; up: [number, number, number] };
  }): Promise<Uint8Array> {
    return this.request({
      type: options.mode === 'cutaway3d' ? 'CDML_CUTAWAY_IMAGE' : 'CDML_SECTION_IMAGE',
      origin: options.origin,
      normal: options.normal,
      hatchSpacing: options.hatchSpacing ?? 2.0,
      hatchAngle: options.hatchAngle ?? 45.0,
      background: options.background !== false,
      width: options.width ?? 640,
      height: options.height ?? 480,
      viewPreset: options.viewPreset ?? 'iso',
      cameraDir: options.cameraBasis?.dir,
      cameraUp: options.cameraBasis?.up,
    });
  }

  public evalCDMLSdfSlice(options: {
    origin: [number, number, number];
    normal: [number, number, number];
    halfU: number;
    halfV: number;
    gridRes?: number;
  }): Promise<Float32Array> {
    return this.request({
      type: 'CDML_EVAL_SDF_SLICE',
      origin: options.origin,
      normal: options.normal,
      halfU: options.halfU,
      halfV: options.halfV,
      gridRes: options.gridRes ?? 64,
    });
  }

  public terminate(): void {
    this.worker.terminate();
    this.pending.clear();
  }
}
