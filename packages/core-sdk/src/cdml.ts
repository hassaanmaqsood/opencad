/**
 * @file cdml.ts
 * Declarative CDML v1.0 Engineering Surface API for TypeScript & JavaScript.
 * Complete coverage of CDML v1.0: <imports>, <defs>, <chart>, <sketch>, <wire>,
 * <surface>, <curve>, <point>, <region>, <brep>, <implicit>, <csg>, <repeat>,
 * <compose>, <transform>, <assert>, <probe>, and <exports>.
 */

export interface ExportCdmlOptions {
  format?: 'stl' | 'step';
  ascii?: boolean;
  importsMap?: Record<string, string>;
}

export type RenderFormat = 'png' | 'ppm' | 'bmp' | 'svg' | 'dxf';
export type RenderViewPreset = 'front' | 'top' | 'right' | 'iso';

export interface RenderCdmlOptions {
  format: RenderFormat;
  view?: RenderViewPreset;
  width?: number;
  height?: number;
  hidden?: boolean;
  shaded?: boolean;
  centerlines?: boolean;
  edgeMask?: number;
  highlightOpen?: boolean;
  highlightBackfaces?: boolean;
  importsMap?: Record<string, string>;
}

export interface CdmlRenderResult {
  status: number;
  diagnostic: string;
  format: RenderFormat;
  view: RenderViewPreset;
  bytes: Uint8Array;
  vertexCount: number;
  triangleCount: number;
  boundaryEdgeCount?: number;
}

export class CdmlEvaluationResult {
  public readonly status: number;
  public readonly diagnostic: string;
  public readonly probes: Map<string, number>;
  private readonly stepData: string;
  private readonly stlData: Uint8Array;
  public readonly vertexCount: number;
  public readonly triangleCount: number;
  public readonly bbox: [number, number, number, number, number, number];

  constructor(
    status: number,
    diagnostic: string,
    probes: Map<string, number>,
    stepData: string,
    stlData: Uint8Array,
    vertexCount = 0,
    triangleCount = 0,
    bbox: [number, number, number, number, number, number] = [0, 0, 0, 0, 0, 0]
  ) {
    this.status = status;
    this.diagnostic = diagnostic;
    this.probes = probes;
    this.stepData = stepData;
    this.stlData = stlData;
    this.vertexCount = vertexCount;
    this.triangleCount = triangleCount;
    this.bbox = bbox;
  }

  public probe(probeId: string): number {
    return this.probes.get(probeId) ?? 0.0;
  }

  public toStep(): string {
    return this.stepData;
  }

  public to_step(): string {
    return this.stepData;
  }

  public toStl(): Uint8Array {
    return this.stlData;
  }

  public to_stl(): Uint8Array {
    return this.stlData;
  }
}

export interface VarOptions {
  min?: number | string;
  max?: number | string;
  step?: number | string;
  unit?: string;
  visibility?: string;
  public?: boolean;
  private?: boolean;
}

export interface FieldSlotOptions {
  slot?: number;
  semantic?: string;
  gridX?: number;
  gridY?: number;
  gridZ?: number;
  grid_x?: number;
  grid_y?: number;
  grid_z?: number;
  default?: number;
}

export interface ProbeOptions {
  type?: 'volume' | 'point' | 'face-mean' | 'face-max' | 'face-min' | 'face-sum' | 'edge-mean' | string;
  target?: string;
  facePredicate?: string;
  face_predicate?: string;
  edgePredicate?: string;
  edge_predicate?: string;
  quantity?: string;
  x?: number | string;
  y?: number | string;
  z?: number | string;
}

function fmtBool(v: boolean | string): string {
  return typeof v === 'string' ? v : v ? 'true' : 'false';
}

function fmtAttr(key: string, value: string | number | boolean): string {
  const s = String(value);
  if (s.includes('"') && !s.includes("'")) {
    return `${key}='${s}'`;
  }
  return `${key}="${s.replace(/"/g, "'")}"`;
}

function fmtPointList(pts: (number | string)[][] | string): string {
  if (typeof pts === 'string') return pts;
  return pts.map((p) => (p.length === 2 ? `${p[0]}, ${p[1]}` : `${p[0]}, ${p[1]}, ${p[2]}`)).join('; ');
}

function fmtVec3(v: string | [number | string, number | string, number | string]): string {
  return typeof v === 'string' ? v : `vec3(${v[0]}, ${v[1]}, ${v[2]})`;
}

function isSimpleNumber(val: string): boolean {
  const n = Number(val.trim());
  return val.trim().length > 0 && Number.isFinite(n);
}

/**
 * Shared fluent delegation base so all sub-builders chain cleanly back to CdmlDocument.
 */
abstract class _DocChainBase {
  public abstract readonly doc: CdmlDocument;

  public importDoc(src: string, options?: { prefix?: string; select?: string | string[] }): CdmlDocument {
    return this.doc.importDoc(src, options);
  }
  public import_doc(src: string, options?: { prefix?: string; select?: string | string[] }): CdmlDocument {
    return this.doc.importDoc(src, options);
  }

  public var(varId: string, value: number | string, options?: VarOptions): CdmlDocument {
    return this.doc.var(varId, value, options);
  }

  public expr(exprId: string, exprStr: string): CdmlDocument {
    return this.doc.expr(exprId, exprStr);
  }

  public assertRule(assertId: string, exprStr: string, error?: string): CdmlDocument {
    return this.doc.assertRule(assertId, exprStr, error);
  }
  public assert_rule(assertId: string, exprStr: string, error?: string): CdmlDocument {
    return this.doc.assertRule(assertId, exprStr, error);
  }
  public assertDef(assertId: string, exprStr: string, error?: string): CdmlDocument {
    return this.doc.assertRule(assertId, exprStr, error);
  }
  public assert_def(assertId: string, exprStr: string, error?: string): CdmlDocument {
    return this.doc.assertRule(assertId, exprStr, error);
  }

  public material(
    matId: string,
    props?: Record<string, number | string | { value: number | string; unit?: string } | [number | string, string]>
  ): MaterialBuilder {
    return this.doc.material(matId, props);
  }

  public fieldSlot(slotId: string, options?: FieldSlotOptions): CdmlDocument {
    return this.doc.fieldSlot(slotId, options);
  }
  public field_slot(slotId: string, options?: FieldSlotOptions): CdmlDocument {
    return this.doc.fieldSlot(slotId, options);
  }

  public chart(chartId: string, options?: { maxIter?: number; max_iter?: number }): ChartBuilder {
    return this.doc.chart(chartId, options);
  }

  public chartXY(chartId = 'c_xy'): ChartBuilder {
    return this.doc.chartXY(chartId);
  }
  public chart_xy(chartId = 'c_xy'): ChartBuilder {
    return this.doc.chartXY(chartId);
  }

  public sketch(sketchId: string, options?: { chart?: string; maxIter?: number; max_iter?: number }): SketchBuilder {
    return this.doc.sketch(sketchId, options);
  }

  public surface(
    surfaceId: string,
    options: {
      eq?: string;
      param?: string;
      domain?: string;
      xExpr?: string;
      x_expr?: string;
      yExpr?: string;
      y_expr?: string;
      zExpr?: string;
      z_expr?: string;
    }
  ): CdmlDocument {
    return this.doc.surface(surfaceId, options);
  }

  public curve(
    curveId: string,
    options: {
      param?: string;
      domain?: string;
      domainExpr?: string;
      domain_expr?: string;
      xExpr?: string;
      x_expr?: string;
      yExpr?: string;
      y_expr?: string;
      zExpr?: string;
      z_expr?: string;
      eq?: string | string[];
    }
  ): CdmlDocument {
    return this.doc.curve(curveId, options);
  }
  public curve3d(curveId: string, options: Parameters<CdmlDocument['curve']>[1]): CdmlDocument {
    return this.doc.curve(curveId, options);
  }
  public curve_3d(curveId: string, options: Parameters<CdmlDocument['curve']>[1]): CdmlDocument {
    return this.doc.curve(curveId, options);
  }

  public point(
    pointId: string,
    options: {
      eq?: string | string[];
      hint?: string | [number | string, number | string, number | string];
      x?: number | string;
      y?: number | string;
      z?: number | string;
    }
  ): CdmlDocument {
    return this.doc.point(pointId, options);
  }

  public region(regionId: string): RegionBuilder {
    return this.doc.region(regionId);
  }

  public brep(brepId: string, options?: { material?: string; region?: string }): BrepBuilder {
    return this.doc.brep(brepId, options);
  }

  public implicit(implicitId: string, options?: { region?: string }): ImplicitBuilder {
    return this.doc.implicit(implicitId, options);
  }

  public csg(csgId: string): CsgBuilder {
    return this.doc.csg(csgId);
  }

  public repeat(repeatId: string, options: { count: number | string; ref: string; var?: string }): RepeatBuilder {
    return this.doc.repeat(repeatId, options);
  }

  public compose(composeId: string): ComposeBuilder {
    return this.doc.compose(composeId);
  }

  public transform(
    transformId?: string,
    options?: {
      ref?: string;
      translate?: string | [number | string, number | string, number | string];
      rotate?: string;
      scale?: string | number | [number | string, number | string, number | string];
    }
  ): CdmlDocument {
    return this.doc.transform(transformId, options);
  }

  public bodyAssert(assertId: string, exprStr: string, error?: string): CdmlDocument {
    return this.doc.bodyAssert(assertId, exprStr, error);
  }
  public body_assert(assertId: string, exprStr: string, error?: string): CdmlDocument {
    return this.doc.bodyAssert(assertId, exprStr, error);
  }

  public probe(probeId: string, options?: ProbeOptions): CdmlDocument {
    return this.doc.probe(probeId, options);
  }

  public raw(xmlFragment: string): CdmlDocument {
    return this.doc.raw(xmlFragment);
  }
  public rawBody(xmlFragment: string): CdmlDocument {
    return this.doc.raw(xmlFragment);
  }
  public raw_body(xmlFragment: string): CdmlDocument {
    return this.doc.raw(xmlFragment);
  }

  public exportTessellate(
    target: string,
    options?: { chordTol?: number; angleTol?: number; chord_tol?: number; angle_tol?: number }
  ): CdmlDocument {
    return this.doc.exportTessellate(target, options);
  }
  public export_tessellate(
    target: string,
    options?: { chordTol?: number; angleTol?: number; chord_tol?: number; angle_tol?: number }
  ): CdmlDocument {
    return this.doc.exportTessellate(target, options);
  }

  public exportStep(target: string, schema = 'AP214'): CdmlDocument {
    return this.doc.exportStep(target, schema);
  }
  public export_step(target: string, schema = 'AP214'): CdmlDocument {
    return this.doc.exportStep(target, schema);
  }

  public exportStl(target: string, options?: { binary?: boolean; format?: string }): CdmlDocument {
    return this.doc.exportStl(target, options);
  }
  public export_stl(target: string, options?: { binary?: boolean; format?: string }): CdmlDocument {
    return this.doc.exportStl(target, options);
  }

  public sectionView(
    id: string,
    options?: {
      target?: string;
      plane?: 'XY' | 'XZ' | 'YZ';
      offset?: number | string;
      origin?: [number | string, number | string, number | string] | string;
      normal?: [number | string, number | string, number | string] | string;
      hatchSpacing?: number | string;
      hatchAngle?: number | string;
      background?: boolean;
    }
  ): CdmlDocument {
    return this.doc.sectionView(id, options);
  }
  public section_view(
    id: string,
    options?: {
      target?: string;
      plane?: 'XY' | 'XZ' | 'YZ';
      offset?: number | string;
      origin?: [number | string, number | string, number | string] | string;
      normal?: [number | string, number | string, number | string] | string;
      hatchSpacing?: number | string;
      hatchAngle?: number | string;
      background?: boolean;
    }
  ): CdmlDocument {
    return this.doc.sectionView(id, options);
  }

  public toCDML(): string {
    return this.doc.toCDML();
  }
  public to_cdml(): string {
    return this.doc.toCDML();
  }

  public evaluate(importsMap?: Record<string, string>): Promise<CdmlEvaluationResult> {
    return this.doc.evaluate(importsMap);
  }
}

export class MaterialBuilder extends _DocChainBase {
  public readonly doc: CdmlDocument;
  public readonly id: string;
  public readonly props: string[] = [];

  constructor(
    doc: CdmlDocument,
    matId: string,
    props?: Record<string, number | string | { value: number | string; unit?: string } | [number | string, string]>
  ) {
    super();
    this.doc = doc;
    this.id = matId;
    if (props) {
      for (const [name, val] of Object.entries(props)) {
        if (Array.isArray(val) && val.length >= 2) {
          this.prop(name, val[0], val[1]);
        } else if (typeof val === 'object' && val !== null && 'value' in val) {
          this.prop(name, val.value, val.unit);
        } else {
          this.prop(name, val as number | string);
        }
      }
    }
  }

  public prop(name: string, value: number | string, unit?: string): this {
    const attrs = [fmtAttr('name', name), fmtAttr('value', value)];
    if (unit !== undefined) attrs.push(fmtAttr('unit', unit));
    this.props.push(`<prop ${attrs.join(' ')}/>`);
    return this;
  }

  public toXml(): string {
    if (this.props.length === 0) {
      return `    <material ${fmtAttr('id', this.id)}/>`;
    }
    return [`    <material ${fmtAttr('id', this.id)}>`, ...this.props.map((p) => `      ${p}`), `    </material>`].join('\n');
  }
}

export class ChartBuilder extends _DocChainBase {
  public readonly doc: CdmlDocument;
  public readonly id: string;
  public readonly maxIter?: number;
  public readonly vars: string[] = [];
  public readonly constraints: string[] = [];

  constructor(doc: CdmlDocument, chartId: string, maxIter?: number) {
    super();
    this.doc = doc;
    this.id = chartId;
    this.maxIter = maxIter;
  }

  public vec3(
    varId: string,
    x: number | string = 0,
    y: number | string = 0,
    z: number | string = 0,
    options?: { fixed?: boolean }
  ): this {
    const attrs = [fmtAttr('id', varId), fmtAttr('x', x), fmtAttr('y', y), fmtAttr('z', z)];
    if (options?.fixed !== undefined) attrs.push(fmtAttr('fixed', fmtBool(options.fixed)));
    this.vars.push(`<vec3 ${attrs.join(' ')}/>`);
    return this;
  }

  public residual(resId: string, exprStr: string): this {
    this.constraints.push(`<residual ${fmtAttr('id', resId)} ${fmtAttr('expr', exprStr)}/>`);
    return this;
  }

  public plane(options?: {
    origin?: [number | string, number | string, number | string];
    xAxis?: [number | string, number | string, number | string];
    yAxis?: [number | string, number | string, number | string];
    zAxis?: [number | string, number | string, number | string] | null;
    fixed?: boolean;
  }): this {
    const origin = options?.origin ?? [0, 0, 0];
    const xAxis = options?.xAxis ?? [1, 0, 0];
    const yAxis = options?.yAxis ?? [0, 1, 0];
    const zAxis = options?.zAxis === undefined ? [0, 0, 1] : options.zAxis;
    const fixed = options?.fixed ?? true;
    this.vec3('p0', origin[0], origin[1], origin[2], { fixed });
    this.vec3('e1', xAxis[0], xAxis[1], xAxis[2], { fixed });
    this.vec3('e2', yAxis[0], yAxis[1], yAxis[2], { fixed });
    if (zAxis !== null) {
      this.vec3('n', zAxis[0], zAxis[1], zAxis[2], { fixed });
    }
    return this;
  }

  public toXml(): string {
    const attrs = [fmtAttr('id', this.id)];
    if (this.maxIter !== undefined) attrs.push(fmtAttr('max-iter', this.maxIter));
    const lines = [`    <chart ${attrs.join(' ')}>`];
    if (this.vars.length > 0) {
      lines.push('      <vars>');
      for (const v of this.vars) lines.push(`        ${v}`);
      lines.push('      </vars>');
    }
    if (this.constraints.length > 0) {
      lines.push('      <constraints>');
      for (const c of this.constraints) lines.push(`        ${c}`);
      lines.push('      </constraints>');
    }
    lines.push('    </chart>');
    return lines.join('\n');
  }
}

export class WireBuilder extends _DocChainBase {
  public readonly sketchBuilder: SketchBuilder;
  public readonly doc: CdmlDocument;
  public readonly id: string;
  public readonly role?: string;
  public readonly closed: boolean;
  public readonly segments: string[] = [];

  constructor(sketchBuilder: SketchBuilder, wireId: string, role?: string, closed = true) {
    super();
    this.sketchBuilder = sketchBuilder;
    this.doc = sketchBuilder.doc;
    this.id = wireId;
    this.role = role;
    this.closed = closed;
  }

  public curve(
    curveId: string,
    options:
      | {
          degree?: number;
          ctrl: (number | string)[][] | string;
          weights?: (number | string)[] | string;
          knots: (number | string)[] | string;
        }
      | Parameters<CdmlDocument['curve']>[1]
  ): any {
    if ('ctrl' in options || 'knots' in options) {
      const opts = options as {
        degree?: number;
        ctrl: (number | string)[][] | string;
        weights?: (number | string)[] | string;
        knots: (number | string)[] | string;
      };
      const ctrlStr = fmtPointList(opts.ctrl);
      const knotsStr = Array.isArray(opts.knots) ? opts.knots.join(' ') : opts.knots;
      const attrs = [
        fmtAttr('id', curveId),
        fmtAttr('degree', opts.degree ?? 3),
        fmtAttr('ctrl', ctrlStr),
      ];
      if (opts.weights !== undefined) {
        const wStr = Array.isArray(opts.weights) ? opts.weights.join(' ') : opts.weights;
        attrs.push(fmtAttr('weights', wStr));
      }
      attrs.push(fmtAttr('knots', knotsStr));
      this.segments.push(`<curve ${attrs.join(' ')}/>`);
      return this;
    }
    return this.doc.curve(curveId, options as Parameters<CdmlDocument['curve']>[1]);
  }

  public nurbsCurve(
    curveId: string,
    options: {
      degree?: number;
      ctrl: (number | string)[][] | string;
      weights?: (number | string)[] | string;
      knots: (number | string)[] | string;
    }
  ): this {
    return this.curve(curveId, options);
  }
  public nurbs_curve(
    curveId: string,
    options: {
      degree?: number;
      ctrl: (number | string)[][] | string;
      weights?: (number | string)[] | string;
      knots: (number | string)[] | string;
    }
  ): this {
    return this.curve(curveId, options);
  }

  public paramCurve(
    curveId: string,
    options: { param?: string; domain?: string; uExpr?: string; u_expr?: string; vExpr?: string; v_expr?: string }
  ): this {
    const uE = options.uExpr ?? options.u_expr ?? '0';
    const vE = options.vExpr ?? options.v_expr ?? '0';
    const attrs = [
      fmtAttr('id', curveId),
      fmtAttr('param', options.param ?? 't'),
      fmtAttr('domain', options.domain ?? '0 1'),
      fmtAttr('u-expr', uE),
      fmtAttr('v-expr', vE),
    ];
    this.segments.push(`<param-curve ${attrs.join(' ')}/>`);
    return this;
  }
  public param_curve(curveId: string, options: Parameters<WireBuilder['paramCurve']>[1]): this {
    return this.paramCurve(curveId, options);
  }

  public line(p0: string | [number | string, number | string], p1?: string | [number | string, number | string], id?: string): this {
    const p0Str = Array.isArray(p0) ? `${p0[0]}, ${p0[1]}` : p0;
    const attrs: string[] = [];
    if (id !== undefined) attrs.push(fmtAttr('id', id));
    attrs.push(fmtAttr('p0', p0Str));
    if (p1 !== undefined) {
      const p1Str = Array.isArray(p1) ? `${p1[0]}, ${p1[1]}` : p1;
      attrs.push(fmtAttr('p1', p1Str));
    }
    this.segments.push(`<line ${attrs.join(' ')}/>`);
    return this;
  }

  // Forward SketchBuilder methods so multi-wire chaining stays inside the sketch
  public point2d(varId: string, u: number | string = 0, v: number | string = 0, options?: { fixed?: boolean }): SketchBuilder {
    return this.sketchBuilder.point2d(varId, u, v, options);
  }
  public scalar(varId: string, value: number | string = 0, options?: { fixed?: boolean }): SketchBuilder {
    return this.sketchBuilder.scalar(varId, value, options);
  }
  public wire(wireId: string, options?: { role?: string; closed?: boolean }): WireBuilder {
    return this.sketchBuilder.wire(wireId, options);
  }
  public rectWire(wireId: string, options: Parameters<SketchBuilder['rectWire']>[1]): SketchBuilder {
    return this.sketchBuilder.rectWire(wireId, options);
  }
  public rect_wire(wireId: string, options: Parameters<SketchBuilder['rectWire']>[1]): SketchBuilder {
    return this.sketchBuilder.rectWire(wireId, options);
  }
  public circleWire(wireId: string, options: Parameters<SketchBuilder['circleWire']>[1]): SketchBuilder {
    return this.sketchBuilder.circleWire(wireId, options);
  }
  public circle_wire(wireId: string, options: Parameters<SketchBuilder['circleWire']>[1]): SketchBuilder {
    return this.sketchBuilder.circleWire(wireId, options);
  }
  public residual(resId: string, exprStr: string): SketchBuilder {
    return this.sketchBuilder.residual(resId, exprStr);
  }

  public toXml(): string {
    const attrs = [fmtAttr('id', this.id), fmtAttr('closed', fmtBool(this.closed))];
    if (this.role !== undefined) attrs.push(fmtAttr('role', this.role));
    if (this.segments.length === 0) return `<wire ${attrs.join(' ')}/>`;
    return [`<wire ${attrs.join(' ')}>`, ...this.segments.map((s) => `  ${s}`), `</wire>`].join('\n');
  }
}

export class SketchBuilder extends _DocChainBase {
  public readonly doc: CdmlDocument;
  public readonly id: string;
  public readonly chartId: string;
  public readonly maxIter: number;
  public readonly vars: string[] = [];
  public readonly wires: (string | WireBuilder)[] = [];
  public readonly constraints: string[] = [];
  public activeWire: WireBuilder | null = null;

  constructor(doc: CdmlDocument, sketchId: string, chartId = 'c_xy', maxIter = 100) {
    super();
    this.doc = doc;
    this.id = sketchId;
    this.chartId = chartId;
    this.maxIter = maxIter;
  }

  public point2d(
    varId: string,
    u: number | string = 0,
    v: number | string = 0,
    options?: { fixed?: boolean }
  ): this {
    const attrs = [fmtAttr('id', varId), fmtAttr('u', u), fmtAttr('v', v)];
    if (options?.fixed !== undefined) attrs.push(fmtAttr('fixed', fmtBool(options.fixed)));
    this.vars.push(`<point2d ${attrs.join(' ')}/>`);
    return this;
  }

  public scalar(varId: string, value: number | string = 0, options?: { fixed?: boolean }): this {
    const attrs = [fmtAttr('id', varId), fmtAttr('value', value)];
    if (options?.fixed !== undefined) attrs.push(fmtAttr('fixed', fmtBool(options.fixed)));
    this.vars.push(`<scalar ${attrs.join(' ')}/>`);
    return this;
  }

  public wire(wireId: string, options?: { role?: string; closed?: boolean }): WireBuilder {
    const wb = new WireBuilder(this, wireId, options?.role ?? 'outer', options?.closed ?? true);
    this.wires.push(wb);
    this.activeWire = wb;
    return wb;
  }

  public rectWire(
    wireId: string,
    options: { width: number | string; height: number | string; role?: string; cx?: number | string; cy?: number | string }
  ): this {
    const w = `(${options.width})`;
    const h = `(${options.height})`;
    const cx = `(${options.cx ?? 0.0})`;
    const cy = `(${options.cy ?? 0.0})`;
    const role = options.role ?? 'outer';

    const x0 = `${cx} - ${w}*0.5`;
    const x1 = `${cx} + ${w}*0.5`;
    const y0 = `${cy} - ${h}*0.5`;
    const y1 = `${cy} + ${h}*0.5`;

    const p0 = `_${wireId}_p0`;
    const p1 = `_${wireId}_p1`;
    const p2 = `_${wireId}_p2`;
    const p3 = `_${wireId}_p3`;
    this.point2d(p0, x0, y0, { fixed: true });
    this.point2d(p1, x1, y0, { fixed: true });
    this.point2d(p2, x1, y1, { fixed: true });
    this.point2d(p3, x0, y1, { fixed: true });

    this.wires.push(
      `<wire ${fmtAttr('id', wireId)} closed="true" ${fmtAttr('role', role)}>` +
      `<line p0="${p0}"/><line p0="${p1}"/><line p0="${p2}"/><line p0="${p3}"/>` +
      `</wire>`
    );
    return this;
  }

  public rect_wire(wireId: string, options: Parameters<SketchBuilder['rectWire']>[1]): this {
    return this.rectWire(wireId, options);
  }

  public circleWire(
    wireId: string,
    options: { radius: number | string; role?: string; cx?: number | string; cy?: number | string }
  ): this {
    const r = `(${options.radius})`;
    const cx = `(${options.cx ?? 0.0})`;
    const cy = `(${options.cy ?? 0.0})`;
    const role = options.role ?? 'outer';

    const uExpr = `${cx} + ${r} * cos(2 * PI * t)`;
    const vExpr = `${cy} + ${r} * sin(2 * PI * t)`;
    this.wires.push(
      `<wire ${fmtAttr('id', wireId)} closed="true" ${fmtAttr('role', role)}>` +
      `<param-curve id="c_${wireId}" param="t" domain="0 1" ${fmtAttr('u-expr', uExpr)} ${fmtAttr('v-expr', vExpr)}/>` +
      `</wire>`
    );
    return this;
  }

  public circle_wire(wireId: string, options: Parameters<SketchBuilder['circleWire']>[1]): this {
    return this.circleWire(wireId, options);
  }

  public nurbsCurve(
    curveId: string,
    options: {
      degree?: number;
      ctrl: (number | string)[][] | string;
      weights?: (number | string)[] | string;
      knots: (number | string)[] | string;
      wireId?: string;
      wire_id?: string;
      role?: string;
      closed?: boolean;
    }
  ): this {
    const wb = new WireBuilder(
      this,
      options.wireId ?? options.wire_id ?? `w_${curveId}`,
      options.role ?? 'outer',
      options.closed ?? true
    );
    wb.curve(curveId, options);
    this.wires.push(wb);
    this.activeWire = wb;
    return this;
  }

  public nurbs_curve(curveId: string, options: Parameters<SketchBuilder['nurbsCurve']>[1]): this {
    return this.nurbsCurve(curveId, options);
  }

  public paramCurve(
    curveId: string,
    options: {
      param?: string;
      domain?: string;
      uExpr?: string;
      u_expr?: string;
      vExpr?: string;
      v_expr?: string;
      wireId?: string;
      wire_id?: string;
      role?: string;
      closed?: boolean;
    }
  ): this {
    const wb = new WireBuilder(
      this,
      options.wireId ?? options.wire_id ?? `w_${curveId}`,
      options.role ?? 'outer',
      options.closed ?? true
    );
    wb.paramCurve(curveId, options);
    this.wires.push(wb);
    this.activeWire = wb;
    return this;
  }

  public param_curve(curveId: string, options: Parameters<SketchBuilder['paramCurve']>[1]): this {
    return this.paramCurve(curveId, options);
  }

  public line(
    p0: string | [number | string, number | string],
    p1?: string | [number | string, number | string],
    options?: { id?: string; wireId?: string; wire_id?: string; role?: string; closed?: boolean }
  ): this {
    const wb = this.wire(options?.wireId ?? options?.wire_id ?? `w_line_${this.wires.length + 1}`, {
      role: options?.role ?? 'outer',
      closed: options?.closed ?? true,
    });
    wb.line(p0, p1, options?.id);
    return this;
  }

  public residual(resId: string, exprStr: string): this {
    this.constraints.push(`<residual ${fmtAttr('id', resId)} ${fmtAttr('expr', exprStr)}/>`);
    return this;
  }

  public toXml(): string {
    const lines = [`    <sketch ${fmtAttr('id', this.id)} ${fmtAttr('chart', this.chartId)} ${fmtAttr('max-iter', this.maxIter)}>`];
    if (this.vars.length > 0) {
      lines.push('      <vars>');
      for (const v of this.vars) lines.push(`        ${v}`);
      lines.push('      </vars>');
    }
    for (const w of this.wires) {
      const wXml = typeof w === 'string' ? w : w.toXml();
      for (const wl of wXml.split('\n')) lines.push(`      ${wl}`);
    }
    if (this.constraints.length > 0) {
      lines.push('      <constraints>');
      for (const c of this.constraints) lines.push(`        ${c}`);
      lines.push('      </constraints>');
    }
    lines.push('    </sketch>');
    return lines.join('\n');
  }
}

export class RegionBuilder extends _DocChainBase {
  public readonly doc: CdmlDocument;
  public readonly id: string;
  private readonly groups: { tag: 'and' | 'or'; items: string[] }[] = [];

  constructor(doc: CdmlDocument, regionId: string) {
    super();
    this.doc = doc;
    this.id = regionId;
  }

  public andGroup(): this {
    this.groups.push({ tag: 'and', items: [] });
    return this;
  }
  public and_group(): this {
    return this.andGroup();
  }

  public orGroup(): this {
    this.groups.push({ tag: 'or', items: [] });
    return this;
  }
  public or_group(): this {
    return this.orGroup();
  }

  public ineq(ineqId: string, exprStr: string, options?: { surface?: string; sense?: '+' | '-' | string }): this {
    if (this.groups.length === 0) this.groups.push({ tag: 'and', items: [] });
    const attrs = [fmtAttr('id', ineqId)];
    if (options?.surface !== undefined) attrs.push(fmtAttr('surface', options.surface));
    attrs.push(fmtAttr('sense', options?.sense ?? '-'));
    this.groups[this.groups.length - 1].items.push(`<ineq ${attrs.join(' ')}>${exprStr}</ineq>`);
    return this;
  }

  public toXml(): string {
    const lines = [`    <region ${fmtAttr('id', this.id)}>`];
    for (const grp of this.groups) {
      lines.push(`      <${grp.tag}>`);
      for (const it of grp.items) lines.push(`        ${it}`);
      lines.push(`      </${grp.tag}>`);
    }
    lines.push('    </region>');
    return lines.join('\n');
  }
}

abstract class _BrepOpBase extends _DocChainBase {
  public abstract readonly brepBuilder: BrepBuilder;

  public sweep(opId: string, options?: Parameters<BrepBuilder['sweep']>[1]): SweepBuilder {
    return this.brepBuilder.sweep(opId, options);
  }
  public sweepExtrude(opId: string, options: Parameters<BrepBuilder['sweepExtrude']>[1]): BrepBuilder {
    return this.brepBuilder.sweepExtrude(opId, options);
  }
  public sweep_extrude(opId: string, options: Parameters<BrepBuilder['sweepExtrude']>[1]): BrepBuilder {
    return this.brepBuilder.sweepExtrude(opId, options);
  }
  public loft(opId: string, options?: Parameters<BrepBuilder['loft']>[1]): LoftBuilder {
    return this.brepBuilder.loft(opId, options);
  }
  public solidExtrude(opId: string | undefined, options: Parameters<BrepBuilder['solidExtrude']>[1]): BrepBuilder {
    return this.brepBuilder.solidExtrude(opId, options);
  }
  public solid_extrude(opId: string | undefined, options: Parameters<BrepBuilder['solidExtrude']>[1]): BrepBuilder {
    return this.brepBuilder.solidExtrude(opId, options);
  }
  public extrude(opId: string | undefined, options: Parameters<BrepBuilder['solidExtrude']>[1]): BrepBuilder {
    return this.brepBuilder.solidExtrude(opId, options);
  }
  public solidRevolve(opId: string | undefined, options: Parameters<BrepBuilder['solidRevolve']>[1]): BrepBuilder {
    return this.brepBuilder.solidRevolve(opId, options);
  }
  public solid_revolve(opId: string | undefined, options: Parameters<BrepBuilder['solidRevolve']>[1]): BrepBuilder {
    return this.brepBuilder.solidRevolve(opId, options);
  }
  public revolve(opId: string | undefined, options: Parameters<BrepBuilder['solidRevolve']>[1]): BrepBuilder {
    return this.brepBuilder.solidRevolve(opId, options);
  }
  public fillet(opId: string, options: Parameters<BrepBuilder['fillet']>[1]): BrepBuilder {
    return this.brepBuilder.fillet(opId, options);
  }
}

export class SweepBuilder extends _BrepOpBase {
  public readonly brepBuilder: BrepBuilder;
  public readonly doc: CdmlDocument;
  public readonly id: string;
  public readonly sketchId?: string;
  public readonly wireId?: string;
  public readonly wires?: string;
  public readonly path?: string;
  public readonly frame?: string;
  public readonly up?: string;
  public readonly continuity?: string;
  public readonly capEnds: boolean;
  public readonly stations?: number | string;
  public readonly trajectorySteps: string[] = [];
  public readonly sections: string[] = [];
  private twistNode?: string;

  constructor(
    brepBuilder: BrepBuilder,
    opId: string,
    options?: {
      sketch?: string;
      wire?: string;
      wires?: string | string[];
      path?: string;
      frame?: string;
      up?: string | [number | string, number | string, number | string];
      continuity?: string;
      capEnds?: boolean;
      cap_ends?: boolean;
      stations?: number | string;
    }
  ) {
    super();
    this.brepBuilder = brepBuilder;
    this.doc = brepBuilder.doc;
    this.id = opId;
    this.sketchId = options?.sketch;
    this.wireId = options?.wire;
    this.wires = Array.isArray(options?.wires) ? options.wires.join(',') : options?.wires;
    this.path = options?.path;
    this.frame = options?.frame;
    this.up = options?.up !== undefined ? fmtVec3(options.up) : undefined;
    this.continuity = options?.continuity;
    this.capEnds = options?.capEnds ?? options?.cap_ends ?? true;
    this.stations = options?.stations;
  }

  public translate(options: {
    x?: number | string;
    y?: number | string;
    z?: number | string;
    xExpr?: string;
    x_expr?: string;
    yExpr?: string;
    y_expr?: string;
    zExpr?: string;
    z_expr?: string;
  }): this {
    const attrs: string[] = [];
    const xe = options.xExpr ?? options.x_expr;
    const ye = options.yExpr ?? options.y_expr;
    const ze = options.zExpr ?? options.z_expr;
    if (xe !== undefined) attrs.push(fmtAttr('x-expr', xe));
    else if (options.x !== undefined) attrs.push(fmtAttr('x', options.x));
    if (ye !== undefined) attrs.push(fmtAttr('y-expr', ye));
    else if (options.y !== undefined) attrs.push(fmtAttr('y', options.y));
    if (ze !== undefined) attrs.push(fmtAttr('z-expr', ze));
    else if (options.z !== undefined) attrs.push(fmtAttr('z', options.z));
    this.trajectorySteps.push(`<translate ${attrs.join(' ')}/>`);
    return this;
  }

  public rotate(options: {
    axis: string | [number | string, number | string, number | string];
    angle?: number | string;
    angleExpr?: string;
    angle_expr?: string;
  }): this {
    const attrs = [fmtAttr('axis', fmtVec3(options.axis))];
    const ae = options.angleExpr ?? options.angle_expr;
    if (ae !== undefined) attrs.push(fmtAttr('angle-expr', ae));
    else if (options.angle !== undefined) attrs.push(fmtAttr('angle', options.angle));
    this.trajectorySteps.push(`<rotate ${attrs.join(' ')}/>`);
    return this;
  }

  public scale(options: {
    x?: number | string;
    y?: number | string;
    z?: number | string;
    s?: number | string;
    xExpr?: string;
    x_expr?: string;
    yExpr?: string;
    y_expr?: string;
    zExpr?: string;
    z_expr?: string;
    sExpr?: string;
    s_expr?: string;
  }): this {
    const attrs: string[] = [];
    const se = options.sExpr ?? options.s_expr;
    const xe = options.xExpr ?? options.x_expr;
    const ye = options.yExpr ?? options.y_expr;
    const ze = options.zExpr ?? options.z_expr;
    if (se !== undefined) attrs.push(fmtAttr('s-expr', se));
    else if (options.s !== undefined) attrs.push(fmtAttr('s', options.s));
    if (xe !== undefined) attrs.push(fmtAttr('x-expr', xe));
    else if (options.x !== undefined) attrs.push(fmtAttr('x', options.x));
    if (ye !== undefined) attrs.push(fmtAttr('y-expr', ye));
    else if (options.y !== undefined) attrs.push(fmtAttr('y', options.y));
    if (ze !== undefined) attrs.push(fmtAttr('z-expr', ze));
    else if (options.z !== undefined) attrs.push(fmtAttr('z', options.z));
    this.trajectorySteps.push(`<scale ${attrs.join(' ')}/>`);
    return this;
  }

  public twist(options: { angle?: number | string; angleExpr?: string; angle_expr?: string }): this {
    const ae = options.angleExpr ?? options.angle_expr;
    const attrs: string[] = [];
    if (ae !== undefined) attrs.push(fmtAttr('angle-expr', ae));
    else if (options.angle !== undefined) attrs.push(fmtAttr('angle', options.angle));
    this.twistNode = `<twist ${attrs.join(' ')}/>`;
    return this;
  }

  public section(v: number | string, options: { wire?: string; sketch?: string }): this {
    const attrs = [fmtAttr('v', v)];
    if (options.wire !== undefined) attrs.push(fmtAttr('wire', options.wire));
    if (options.sketch !== undefined) attrs.push(fmtAttr('sketch', options.sketch));
    this.sections.push(`<section ${attrs.join(' ')}/>`);
    return this;
  }

  public toXml(): string {
    const attrs = [fmtAttr('id', this.id)];
    if (this.sketchId !== undefined) attrs.push(fmtAttr('sketch', this.sketchId));
    if (this.wireId !== undefined) attrs.push(fmtAttr('wire', this.wireId));
    if (this.wires !== undefined) attrs.push(fmtAttr('wires', this.wires));
    if (this.path !== undefined) attrs.push(fmtAttr('path', this.path));
    if (this.frame !== undefined) attrs.push(fmtAttr('frame', this.frame));
    if (this.up !== undefined) attrs.push(fmtAttr('up', this.up));
    if (this.continuity !== undefined) attrs.push(fmtAttr('continuity', this.continuity));
    attrs.push(fmtAttr('cap-ends', fmtBool(this.capEnds)));
    if (this.stations !== undefined && this.trajectorySteps.length === 0) {
      attrs.push(fmtAttr('stations', this.stations));
    }

    const lines = [`<sweep ${attrs.join(' ')}>`];
    if (this.trajectorySteps.length > 0) {
      const tAttr = this.stations !== undefined ? ` ${fmtAttr('stations', this.stations)}` : '';
      lines.push(`  <trajectory${tAttr}>`);
      for (const s of this.trajectorySteps) lines.push(`    ${s}`);
      lines.push('  </trajectory>');
    }
    if (this.twistNode) lines.push(`  ${this.twistNode}`);
    for (const sec of this.sections) lines.push(`  ${sec}`);
    lines.push('</sweep>');
    return lines.join('\n');
  }
}

export class LoftBuilder extends _BrepOpBase {
  public readonly brepBuilder: BrepBuilder;
  public readonly doc: CdmlDocument;
  public readonly id: string;
  public readonly continuity: string;
  public readonly capEnds: boolean;
  public readonly stations?: number | string;
  public readonly sections: string[] = [];

  constructor(
    brepBuilder: BrepBuilder,
    opId: string,
    options?: { continuity?: string; capEnds?: boolean; cap_ends?: boolean; stations?: number | string }
  ) {
    super();
    this.brepBuilder = brepBuilder;
    this.doc = brepBuilder.doc;
    this.id = opId;
    this.continuity = options?.continuity ?? 'G1';
    this.capEnds = options?.capEnds ?? options?.cap_ends ?? true;
    this.stations = options?.stations;
  }

  public section(v: number | string, options: { wire?: string; sketch?: string }): this {
    const attrs = [fmtAttr('v', v)];
    if (options.wire !== undefined) attrs.push(fmtAttr('wire', options.wire));
    if (options.sketch !== undefined) attrs.push(fmtAttr('sketch', options.sketch));
    this.sections.push(`<section ${attrs.join(' ')}/>`);
    return this;
  }

  public toXml(): string {
    const attrs = [
      fmtAttr('id', this.id),
      fmtAttr('continuity', this.continuity),
      fmtAttr('cap-ends', fmtBool(this.capEnds)),
    ];
    if (this.stations !== undefined) attrs.push(fmtAttr('stations', this.stations));
    return [`<loft ${attrs.join(' ')}>`, ...this.sections.map((s) => `  ${s}`), `</loft>`].join('\n');
  }
}

export class BrepBuilder extends _DocChainBase {
  public readonly doc: CdmlDocument;
  public readonly id: string;
  public readonly materialName?: string;
  public readonly regionName?: string;
  public readonly operations: (string | SweepBuilder | LoftBuilder)[] = [];

  constructor(doc: CdmlDocument, brepId: string, material?: string, region?: string) {
    super();
    this.doc = doc;
    this.id = brepId;
    this.materialName = material;
    this.regionName = region;
  }

  public sweep(opId: string, options?: Parameters<typeof SweepBuilder.prototype.translate>[0] extends never ? never : {
    sketch?: string;
    wire?: string;
    wires?: string | string[];
    path?: string;
    frame?: string;
    up?: string | [number | string, number | string, number | string];
    continuity?: string;
    capEnds?: boolean;
    cap_ends?: boolean;
    stations?: number | string;
  }): SweepBuilder {
    const sb = new SweepBuilder(this, opId, options);
    this.operations.push(sb);
    return sb;
  }

  public sweepExtrude(
    opId: string,
    options: {
      sketch?: string;
      wire?: string;
      wires?: string | string[];
      zExpr?: string;
      z_expr?: string;
      xExpr?: string;
      x_expr?: string;
      yExpr?: string;
      y_expr?: string;
      capEnds?: boolean;
      cap_ends?: boolean;
      stations?: number | string;
      scale?: number | string;
      twist?: number | string;
      frame?: string;
      up?: string | [number | string, number | string, number | string];
      continuity?: string;
    }
  ): this {
    const sb = new SweepBuilder(this, opId, options);
    const xe = options.xExpr ?? options.x_expr;
    const ye = options.yExpr ?? options.y_expr;
    const ze = options.zExpr ?? options.z_expr;
    sb.translate({
      x: xe === undefined ? 0 : undefined,
      y: ye === undefined ? 0 : undefined,
      xExpr: xe,
      yExpr: ye,
      zExpr: ze,
    });
    if (options.scale !== undefined) {
      if (typeof options.scale === 'string') sb.scale({ sExpr: options.scale });
      else sb.scale({ s: options.scale });
    }
    if (options.twist !== undefined) {
      if (typeof options.twist === 'string') sb.twist({ angleExpr: options.twist });
      else sb.twist({ angle: options.twist });
    }
    this.operations.push(sb);
    return this;
  }

  public sweep_extrude(opId: string, options: Parameters<BrepBuilder['sweepExtrude']>[1]): this {
    return this.sweepExtrude(opId, options);
  }

  public loft(
    opId: string,
    options?: { continuity?: string; capEnds?: boolean; cap_ends?: boolean; stations?: number | string }
  ): LoftBuilder {
    const lb = new LoftBuilder(this, opId, options);
    this.operations.push(lb);
    return lb;
  }

  public solidExtrude(
    opId: string | undefined,
    options: {
      sketch: string;
      distance: number | string;
      direction?: string | [number | string, number | string, number | string];
    }
  ): this {
    const attrs: string[] = [];
    if (opId !== undefined) attrs.push(fmtAttr('id', opId));
    attrs.push(
      fmtAttr('sketch', options.sketch),
      fmtAttr('distance', options.distance),
      fmtAttr('direction', fmtVec3(options.direction ?? 'vec3(0, 0, 1)'))
    );
    this.operations.push(`<solid_extrude ${attrs.join(' ')}/>`);
    return this;
  }
  public solid_extrude(opId: string | undefined, options: Parameters<BrepBuilder['solidExtrude']>[1]): this {
    return this.solidExtrude(opId, options);
  }
  public extrude(opId: string | undefined, options: Parameters<BrepBuilder['solidExtrude']>[1]): this {
    return this.solidExtrude(opId, options);
  }

  public solidRevolve(
    opId: string | undefined,
    options: {
      sketch: string;
      angle?: number | string;
      axisOrigin?: string | [number | string, number | string, number | string];
      axis_origin?: string | [number | string, number | string, number | string];
      axisDirection?: string | [number | string, number | string, number | string];
      axis_direction?: string | [number | string, number | string, number | string];
    }
  ): this {
    const orig = options.axisOrigin ?? options.axis_origin ?? 'vec3(0, 0, 0)';
    const dir = options.axisDirection ?? options.axis_direction ?? 'vec3(0, 1, 0)';
    const attrs: string[] = [];
    if (opId !== undefined) attrs.push(fmtAttr('id', opId));
    attrs.push(
      fmtAttr('sketch', options.sketch),
      fmtAttr('axis_origin', fmtVec3(orig)),
      fmtAttr('axis_direction', fmtVec3(dir)),
      fmtAttr('angle', options.angle ?? 360.0)
    );
    this.operations.push(`<solid_revolve ${attrs.join(' ')}/>`);
    return this;
  }
  public solid_revolve(opId: string | undefined, options: Parameters<BrepBuilder['solidRevolve']>[1]): this {
    return this.solidRevolve(opId, options);
  }
  public revolve(opId: string | undefined, options: Parameters<BrepBuilder['solidRevolve']>[1]): this {
    return this.solidRevolve(opId, options);
  }

  public fillet(
    opId: string,
    options: {
      edgePredicate?: string;
      edge_predicate?: string;
      radius?: number | string;
      radiusExpr?: string;
      radius_expr?: string;
    }
  ): this {
    const ep = options.edgePredicate ?? options.edge_predicate ?? '';
    const rExpr = options.radiusExpr ?? options.radius_expr;
    const attrs = [fmtAttr('id', opId), fmtAttr('edge-predicate', ep)];
    if (rExpr !== undefined) {
      attrs.push(fmtAttr('radius-expr', rExpr));
    } else if (options.radius !== undefined) {
      if (typeof options.radius === 'string' && !isSimpleNumber(options.radius)) {
        attrs.push(fmtAttr('radius-expr', options.radius));
      } else {
        attrs.push(fmtAttr('radius', options.radius));
      }
    }
    this.operations.push(`<fillet ${attrs.join(' ')}/>`);
    return this;
  }

  public toXml(): string {
    const attrs = [fmtAttr('id', this.id)];
    if (this.materialName) attrs.push(fmtAttr('material', this.materialName));
    if (this.regionName) attrs.push(fmtAttr('region', this.regionName));
    const lines = [`    <brep ${attrs.join(' ')}>`];
    for (const op of this.operations) {
      const opXml = typeof op === 'string' ? op : op.toXml();
      for (const ln of opXml.split('\n')) lines.push(`      ${ln}`);
    }
    lines.push('    </brep>');
    return lines.join('\n');
  }
}

export class ImplicitBuilder extends _DocChainBase {
  public readonly doc: CdmlDocument;
  public readonly id: string;
  public readonly regionName?: string;
  private domainNode?: string;
  public readonly defs: string[] = [];
  private fieldNode?: string;

  constructor(doc: CdmlDocument, implicitId: string, region?: string) {
    super();
    this.doc = doc;
    this.id = implicitId;
    this.regionName = region;
  }

  public domain(
    xmin: number | string,
    xmax: number | string,
    ymin: number | string,
    ymax: number | string,
    zmin: number | string,
    zmax: number | string,
    options?: { octreeDepth?: number; octree_depth?: number; qefReg?: number | string; qef_reg?: number | string }
  ): this {
    const attrs = [
      fmtAttr('xmin', xmin),
      fmtAttr('xmax', xmax),
      fmtAttr('ymin', ymin),
      fmtAttr('ymax', ymax),
      fmtAttr('zmin', zmin),
      fmtAttr('zmax', zmax),
    ];
    const depth = options?.octreeDepth ?? options?.octree_depth;
    const qef = options?.qefReg ?? options?.qef_reg;
    if (depth !== undefined) attrs.push(fmtAttr('octree-depth', depth));
    if (qef !== undefined) attrs.push(fmtAttr('qef-reg', qef));
    this.domainNode = `<domain ${attrs.join(' ')}/>`;
    return this;
  }

  public define(name: string, exprStr: string): this {
    this.defs.push(`<def ${fmtAttr('name', name)} ${fmtAttr('expr', exprStr)}/>`);
    return this;
  }
  public defVar(name: string, exprStr: string): this {
    return this.define(name, exprStr);
  }
  public def_var(name: string, exprStr: string): this {
    return this.define(name, exprStr);
  }

  public field(exprStr: string): this {
    this.fieldNode = `<field ${fmtAttr('expr', exprStr)}/>`;
    return this;
  }

  public toXml(): string {
    const attrs = [fmtAttr('id', this.id)];
    if (this.regionName) attrs.push(fmtAttr('region', this.regionName));
    const lines = [`    <implicit ${attrs.join(' ')}>`];
    if (this.domainNode) lines.push(`      ${this.domainNode}`);
    for (const d of this.defs) lines.push(`      ${d}`);
    if (this.fieldNode) lines.push(`      ${this.fieldNode}`);
    lines.push('    </implicit>');
    return lines.join('\n');
  }
}

export class CsgBuilder extends _DocChainBase {
  public readonly doc: CdmlDocument;
  public readonly id: string;
  public readonly operations: string[] = [];

  constructor(doc: CdmlDocument, csgId: string) {
    super();
    this.doc = doc;
    this.id = csgId;
  }

  public boolean(
    opId: string | undefined,
    options: {
      op: 'union' | 'subtract' | 'intersect' | string;
      left: string;
      right: string;
      preserveBrepTags?: boolean;
      preserve_brep_tags?: boolean;
      collarTol?: number | string;
      collar_tol?: number | string;
    }
  ): this {
    const preserve = options.preserveBrepTags ?? options.preserve_brep_tags;
    const collar = options.collarTol ?? options.collar_tol;
    const attrs: string[] = [];
    if (opId !== undefined) attrs.push(fmtAttr('id', opId));
    attrs.push(fmtAttr('op', options.op), fmtAttr('left', options.left), fmtAttr('right', options.right));
    if (preserve !== undefined) attrs.push(fmtAttr('preserve-brep-tags', fmtBool(preserve)));
    if (collar !== undefined) attrs.push(fmtAttr('collar-tol', collar));
    this.operations.push(`<boolean ${attrs.join(' ')}/>`);
    return this;
  }

  public union(
    opId: string | undefined,
    left: string,
    right: string,
    options?: { preserveBrepTags?: boolean; preserve_brep_tags?: boolean; collarTol?: number | string; collar_tol?: number | string }
  ): this {
    return this.boolean(opId, { op: 'union', left, right, ...options });
  }

  public subtract(
    opId: string | undefined,
    left: string,
    right: string,
    options?: { preserveBrepTags?: boolean; preserve_brep_tags?: boolean; collarTol?: number | string; collar_tol?: number | string }
  ): this {
    return this.boolean(opId, { op: 'subtract', left, right, ...options });
  }

  public intersect(
    opId: string | undefined,
    left: string,
    right: string,
    options?: { preserveBrepTags?: boolean; preserve_brep_tags?: boolean; collarTol?: number | string; collar_tol?: number | string }
  ): this {
    return this.boolean(opId, { op: 'intersect', left, right, ...options });
  }

  public toXml(): string {
    const lines = [`    <csg ${fmtAttr('id', this.id)}>`];
    for (const op of this.operations) lines.push(`      ${op}`);
    lines.push('    </csg>');
    return lines.join('\n');
  }
}

export class RepeatBuilder extends _DocChainBase {
  public readonly doc: CdmlDocument;
  public readonly id: string;
  public readonly count: number | string;
  public readonly ref: string;
  public readonly varName?: string;
  public readonly transforms: string[] = [];

  constructor(doc: CdmlDocument, repeatId: string, count: number | string, ref: string, varName?: string) {
    super();
    this.doc = doc;
    this.id = repeatId;
    this.count = count;
    this.ref = ref;
    this.varName = varName;
  }

  public transform(
    optionsOrId?:
      | string
      | {
          translate?: string | [number | string, number | string, number | string];
          rotate?: string;
          scale?: string | number | [number | string, number | string, number | string];
        },
    bodyOptions?: {
      ref?: string;
      translate?: string | [number | string, number | string, number | string];
      rotate?: string;
      scale?: string | number | [number | string, number | string, number | string];
    }
  ): any {
    if (typeof optionsOrId === 'string' || optionsOrId === undefined) {
      return this.doc.transform(optionsOrId, bodyOptions);
    }
    const attrs: string[] = [];
    if (optionsOrId.translate !== undefined) {
      const tStr = Array.isArray(optionsOrId.translate) ? optionsOrId.translate.join(' ') : optionsOrId.translate;
      attrs.push(fmtAttr('translate', tStr));
    }
    if (optionsOrId.rotate !== undefined) attrs.push(fmtAttr('rotate', optionsOrId.rotate));
    if (optionsOrId.scale !== undefined) {
      const sStr = Array.isArray(optionsOrId.scale) ? optionsOrId.scale.join(' ') : String(optionsOrId.scale);
      attrs.push(fmtAttr('scale', sStr));
    }
    this.transforms.push(`<transform ${attrs.join(' ')}/>`);
    return this;
  }

  public translate(x: number | string = 0, y: number | string = 0, z: number | string = 0): this {
    return this.transform({ translate: `${x} ${y} ${z}` });
  }

  public rotate(axis: string | [number | string, number | string, number | string], angle: number | string): this {
    return this.transform({ rotate: `${fmtVec3(axis)} ${angle}` });
  }

  public scale(
    options: number | string | { s?: number | string; x?: number | string; y?: number | string; z?: number | string }
  ): this {
    if (typeof options === 'number' || typeof options === 'string') {
      return this.transform({ scale: options });
    }
    if (options.x !== undefined || options.y !== undefined || options.z !== undefined) {
      return this.transform({ scale: `${options.x ?? 1} ${options.y ?? 1} ${options.z ?? 1}` });
    }
    return this.transform({ scale: options.s ?? 1 });
  }

  public toXml(): string {
    const attrs = [fmtAttr('id', this.id), fmtAttr('count', this.count), fmtAttr('ref', this.ref)];
    if (this.varName !== undefined) attrs.push(fmtAttr('var', this.varName));
    const lines = [`    <repeat ${attrs.join(' ')}>`];
    for (const t of this.transforms) lines.push(`      ${t}`);
    lines.push('    </repeat>');
    return lines.join('\n');
  }
}

export class ComposeBuilder extends _DocChainBase {
  public readonly doc: CdmlDocument;
  public readonly id: string;
  public readonly layers: string[] = [];

  constructor(doc: CdmlDocument, composeId: string) {
    super();
    this.doc = doc;
    this.id = composeId;
  }

  public layer(options: {
    ref: string;
    role?: 'shell' | 'void' | 'fill' | 'feature' | string;
    inside?: string;
    outside?: string;
  }): this {
    const attrs = [fmtAttr('ref', options.ref), fmtAttr('role', options.role ?? 'feature')];
    if (options.inside !== undefined) attrs.push(fmtAttr('inside', options.inside));
    if (options.outside !== undefined) attrs.push(fmtAttr('outside', options.outside));
    this.layers.push(`<layer ${attrs.join(' ')}/>`);
    return this;
  }

  public toXml(): string {
    const lines = [`    <compose ${fmtAttr('id', this.id)}>`];
    for (const l of this.layers) lines.push(`      ${l}`);
    lines.push('    </compose>');
    return lines.join('\n');
  }
}

type BodyItem =
  | string
  | ChartBuilder
  | SketchBuilder
  | RegionBuilder
  | BrepBuilder
  | ImplicitBuilder
  | CsgBuilder
  | RepeatBuilder
  | ComposeBuilder;

export class CdmlDocument extends _DocChainBase {
  public readonly doc: CdmlDocument = this;
  public readonly units: string;
  public readonly linearTol: string;
  public readonly linear_tol: string;
  public readonly angularTol: string;
  public readonly angular_tol: string;

  public readonly imports: string[] = [];
  public readonly varDefs: string[] = [];
  public readonly exprDefs: string[] = [];
  public readonly fieldSlotDefs: string[] = [];
  public readonly defs: (string | MaterialBuilder)[] = [];
  public readonly charts: ChartBuilder[] = [];
  public readonly sketches: SketchBuilder[] = [];
  public readonly surfaces: string[] = [];
  public readonly curves: string[] = [];
  public readonly points: string[] = [];
  public readonly regions: RegionBuilder[] = [];
  public readonly breps: BrepBuilder[] = [];
  public readonly implicits: ImplicitBuilder[] = [];
  public readonly csgs: CsgBuilder[] = [];
  public readonly repeats: RepeatBuilder[] = [];
  public readonly composes: ComposeBuilder[] = [];
  public readonly transforms: string[] = [];
  public readonly assertions: string[] = [];
  public readonly probes: string[] = [];
  public readonly exports: string[] = [];
  public readonly rawElements: string[] = [];
  public readonly raw_elements: string[] = this.rawElements;
  public readonly bodyItems: BodyItem[] = [];
  public readonly body_items: BodyItem[] = this.bodyItems;

  public activeChart: ChartBuilder | null = null;
  public active_chart: ChartBuilder | null = null;
  public activeSketch: SketchBuilder | null = null;
  public active_sketch: SketchBuilder | null = null;
  public activeRegion: RegionBuilder | null = null;
  public active_region: RegionBuilder | null = null;
  public activeBrep: BrepBuilder | null = null;
  public active_brep: BrepBuilder | null = null;
  public activeImplicit: ImplicitBuilder | null = null;
  public active_implicit: ImplicitBuilder | null = null;
  public activeCsg: CsgBuilder | null = null;
  public active_csg: CsgBuilder | null = null;
  public activeRepeat: RepeatBuilder | null = null;
  public active_repeat: RepeatBuilder | null = null;
  public activeCompose: ComposeBuilder | null = null;
  public active_compose: ComposeBuilder | null = null;

  constructor(units = 'mm', linearTol = '1e-7', angularTol = '1e-11') {
    super();
    this.units = units;
    this.linearTol = linearTol;
    this.linear_tol = linearTol;
    this.angularTol = angularTol;
    this.angular_tol = angularTol;
  }

  public override importDoc(src: string, options?: string | { prefix?: string; select?: string | string[] }): this {
    const prefix = typeof options === 'string' ? options : options?.prefix;
    const select = typeof options === 'object' ? options.select : undefined;
    const attrs = [fmtAttr('src', src)];
    if (prefix) attrs.push(fmtAttr('prefix', prefix));
    if (select) {
      const selStr = Array.isArray(select) ? select.join(',') : select;
      attrs.push(fmtAttr('select', selStr));
    }
    this.imports.push(`    <import ${attrs.join(' ')}/>`);
    return this;
  }

  public override var(varId: string, value: number | string, options?: VarOptions): this {
    const attrs = [fmtAttr('id', varId), fmtAttr('value', value)];
    if (options?.min !== undefined) attrs.push(fmtAttr('min', options.min));
    if (options?.max !== undefined) attrs.push(fmtAttr('max', options.max));
    if (options?.step !== undefined) attrs.push(fmtAttr('step', options.step));
    const unit = options?.unit ?? 'mm';
    if (unit !== undefined) attrs.push(fmtAttr('unit', unit));
    if (options?.visibility !== undefined) attrs.push(fmtAttr('visibility', options.visibility));
    if (options?.public !== undefined) attrs.push(fmtAttr('public', fmtBool(options.public)));
    if (options?.private !== undefined) attrs.push(fmtAttr('private', fmtBool(options.private)));
    const node = `    <var ${attrs.join(' ')}/>`;
    this.varDefs.push(node);
    this.defs.push(node);
    return this;
  }

  public override expr(exprId: string, exprStr: string): this {
    const node = `    <expr ${fmtAttr('id', exprId)} ${fmtAttr('expr', exprStr)}/>`;
    this.exprDefs.push(node);
    this.defs.push(node);
    return this;
  }

  public override assertRule(assertId: string, exprStr: string, error?: string): this {
    const attrs = [fmtAttr('id', assertId), fmtAttr('expr', exprStr)];
    if (error !== undefined) attrs.push(fmtAttr('error', error));
    const node = `    <assert ${attrs.join(' ')}/>`;
    this.defs.push(node);
    this.assertions.push(node);
    return this;
  }

  public override material(
    matId: string,
    props?: Record<string, number | string | { value: number | string; unit?: string } | [number | string, string]>
  ): MaterialBuilder {
    const mb = new MaterialBuilder(this, matId, props);
    this.defs.push(mb);
    return mb;
  }

  public override fieldSlot(slotId: string, options?: FieldSlotOptions): this {
    const slot = options?.slot ?? 0;
    const semantic = options?.semantic ?? 'scalar';
    const gx = options?.gridX ?? options?.grid_x ?? 16;
    const gy = options?.gridY ?? options?.grid_y ?? 16;
    const gz = options?.gridZ ?? options?.grid_z ?? 16;
    const def = options?.default ?? 0.0;
    const node = `    <field-slot ${fmtAttr('id', slotId)} slot="${slot}" ${fmtAttr('semantic', semantic)} grid-x="${gx}" grid-y="${gy}" grid-z="${gz}" default="${def}"/>`;
    this.fieldSlotDefs.push(node);
    this.defs.push(node);
    return this;
  }

  public override chart(chartId: string, options?: { maxIter?: number; max_iter?: number }): ChartBuilder {
    const cb = new ChartBuilder(this, chartId, options?.maxIter ?? options?.max_iter);
    this.charts.push(cb);
    this.bodyItems.push(cb);
    this.activeChart = cb;
    this.active_chart = cb;
    return cb;
  }

  public override chartXY(chartId = 'c_xy'): ChartBuilder {
    const cb = this.chart(chartId);
    cb.plane({ fixed: true });
    return cb;
  }

  public override sketch(
    sketchId: string,
    options?: { chart?: string; maxIter?: number; max_iter?: number }
  ): SketchBuilder {
    const sb = new SketchBuilder(
      this,
      sketchId,
      options?.chart ?? 'c_xy',
      options?.maxIter ?? options?.max_iter ?? 100
    );
    this.sketches.push(sb);
    this.bodyItems.push(sb);
    this.activeSketch = sb;
    this.active_sketch = sb;
    return sb;
  }

  public override surface(
    surfaceId: string,
    options: {
      eq?: string;
      param?: string;
      domain?: string;
      xExpr?: string;
      x_expr?: string;
      yExpr?: string;
      y_expr?: string;
      zExpr?: string;
      z_expr?: string;
    }
  ): this {
    const attrs = [fmtAttr('id', surfaceId)];
    if (options.param !== undefined) attrs.push(fmtAttr('param', options.param));
    if (options.domain !== undefined) attrs.push(fmtAttr('domain', options.domain));
    const children: string[] = [];
    if (options.eq !== undefined) children.push(`      <eq>${options.eq}</eq>`);
    const xe = options.xExpr ?? options.x_expr;
    const ye = options.yExpr ?? options.y_expr;
    const ze = options.zExpr ?? options.z_expr;
    if (xe !== undefined) children.push(`      <x>${xe}</x>`);
    if (ye !== undefined) children.push(`      <y>${ye}</y>`);
    if (ze !== undefined) children.push(`      <z>${ze}</z>`);
    const node =
      children.length === 0
        ? `    <surface ${attrs.join(' ')}/>`
        : [`    <surface ${attrs.join(' ')}>`, ...children, `    </surface>`].join('\n');
    this.surfaces.push(node);
    this.bodyItems.push(node);
    return this;
  }

  public override curve(
    curveId: string,
    options: {
      param?: string;
      domain?: string;
      domainExpr?: string;
      domain_expr?: string;
      xExpr?: string;
      x_expr?: string;
      yExpr?: string;
      y_expr?: string;
      zExpr?: string;
      z_expr?: string;
      eq?: string | string[];
    }
  ): this {
    const attrs = [fmtAttr('id', curveId), fmtAttr('param', options.param ?? 't')];
    const de = options.domainExpr ?? options.domain_expr;
    if (de !== undefined) attrs.push(fmtAttr('domain-expr', de));
    else if (options.domain !== undefined) attrs.push(fmtAttr('domain', options.domain));
    const xe = options.xExpr ?? options.x_expr;
    const ye = options.yExpr ?? options.y_expr;
    const ze = options.zExpr ?? options.z_expr;
    if (xe !== undefined) attrs.push(fmtAttr('x-expr', xe));
    if (ye !== undefined) attrs.push(fmtAttr('y-expr', ye));
    if (ze !== undefined) attrs.push(fmtAttr('z-expr', ze));
    let node: string;
    if (options.eq !== undefined) {
      const eqList = Array.isArray(options.eq) ? options.eq : [options.eq];
      node = [`    <curve ${attrs.join(' ')}>`, ...eqList.map((e) => `      <eq>${e}</eq>`), `    </curve>`].join('\n');
    } else {
      node = `    <curve ${attrs.join(' ')}/>`;
    }
    this.curves.push(node);
    this.bodyItems.push(node);
    return this;
  }

  public override point(
    pointId: string,
    options: {
      eq?: string | string[];
      hint?: string | [number | string, number | string, number | string];
      x?: number | string;
      y?: number | string;
      z?: number | string;
    }
  ): this {
    const attrs = [fmtAttr('id', pointId)];
    if (options.x !== undefined) attrs.push(fmtAttr('x', options.x));
    if (options.y !== undefined) attrs.push(fmtAttr('y', options.y));
    if (options.z !== undefined) attrs.push(fmtAttr('z', options.z));
    const children: string[] = [];
    if (options.eq !== undefined) {
      const eqList = Array.isArray(options.eq) ? options.eq : [options.eq];
      for (const e of eqList) children.push(`      <eq>${e}</eq>`);
    }
    if (options.hint !== undefined) {
      const hStr = Array.isArray(options.hint) ? options.hint.join(' ') : options.hint;
      children.push(`      <hint>${hStr}</hint>`);
    }
    const node =
      children.length === 0
        ? `    <point ${attrs.join(' ')}/>`
        : [`    <point ${attrs.join(' ')}>`, ...children, `    </point>`].join('\n');
    this.points.push(node);
    this.bodyItems.push(node);
    return this;
  }

  public override region(regionId: string): RegionBuilder {
    const rb = new RegionBuilder(this, regionId);
    this.regions.push(rb);
    this.bodyItems.push(rb);
    this.activeRegion = rb;
    this.active_region = rb;
    return rb;
  }

  public override brep(brepId: string, options?: { material?: string; region?: string }): BrepBuilder {
    const bb = new BrepBuilder(this, brepId, options?.material, options?.region);
    this.breps.push(bb);
    this.bodyItems.push(bb);
    this.activeBrep = bb;
    this.active_brep = bb;
    return bb;
  }

  public override implicit(implicitId: string, options?: { region?: string }): ImplicitBuilder {
    const ib = new ImplicitBuilder(this, implicitId, options?.region);
    this.implicits.push(ib);
    this.bodyItems.push(ib);
    this.activeImplicit = ib;
    this.active_implicit = ib;
    return ib;
  }

  public override csg(csgId: string): CsgBuilder {
    const cb = new CsgBuilder(this, csgId);
    this.csgs.push(cb);
    this.bodyItems.push(cb);
    this.activeCsg = cb;
    this.active_csg = cb;
    return cb;
  }

  public override repeat(repeatId: string, options: { count: number | string; ref: string; var?: string }): RepeatBuilder {
    const rb = new RepeatBuilder(this, repeatId, options.count, options.ref, options.var);
    this.repeats.push(rb);
    this.bodyItems.push(rb);
    this.activeRepeat = rb;
    this.active_repeat = rb;
    return rb;
  }

  public override compose(composeId: string): ComposeBuilder {
    const cb = new ComposeBuilder(this, composeId);
    this.composes.push(cb);
    this.bodyItems.push(cb);
    this.activeCompose = cb;
    this.active_compose = cb;
    return cb;
  }

  public override transform(
    transformId?: string,
    options?: {
      ref?: string;
      translate?: string | [number | string, number | string, number | string];
      rotate?: string;
      scale?: string | number | [number | string, number | string, number | string];
    }
  ): this {
    const attrs: string[] = [];
    if (transformId !== undefined) attrs.push(fmtAttr('id', transformId));
    if (options?.ref !== undefined) attrs.push(fmtAttr('ref', options.ref));
    if (options?.translate !== undefined) {
      const tStr = Array.isArray(options.translate) ? options.translate.join(' ') : options.translate;
      attrs.push(fmtAttr('translate', tStr));
    }
    if (options?.rotate !== undefined) attrs.push(fmtAttr('rotate', options.rotate));
    if (options?.scale !== undefined) {
      const sStr = Array.isArray(options.scale) ? options.scale.join(' ') : String(options.scale);
      attrs.push(fmtAttr('scale', sStr));
    }
    const node = `    <transform ${attrs.join(' ')}/>`;
    this.transforms.push(node);
    this.bodyItems.push(node);
    return this;
  }

  public override bodyAssert(assertId: string, exprStr: string, error?: string): this {
    const attrs = [fmtAttr('id', assertId), fmtAttr('expr', exprStr)];
    if (error !== undefined) attrs.push(fmtAttr('error', error));
    const node = `    <assert ${attrs.join(' ')}/>`;
    this.assertions.push(node);
    this.bodyItems.push(node);
    return this;
  }

  public override probe(probeId: string, options?: ProbeOptions): this {
    const attrs = [fmtAttr('id', probeId), fmtAttr('type', options?.type ?? 'volume')];
    if (options?.target !== undefined) attrs.push(fmtAttr('target', options.target));
    const fp = options?.facePredicate ?? options?.face_predicate;
    const ep = options?.edgePredicate ?? options?.edge_predicate;
    if (fp !== undefined) attrs.push(fmtAttr('face-predicate', fp));
    if (ep !== undefined) attrs.push(fmtAttr('edge-predicate', ep));
    if (options?.quantity !== undefined) attrs.push(fmtAttr('quantity', options.quantity));
    if (options?.x !== undefined) attrs.push(fmtAttr('x', options.x));
    if (options?.y !== undefined) attrs.push(fmtAttr('y', options.y));
    if (options?.z !== undefined) attrs.push(fmtAttr('z', options.z));
    const node = `    <probe ${attrs.join(' ')}/>`;
    this.probes.push(node);
    this.bodyItems.push(node);
    return this;
  }

  public override raw(xmlFragment: string): this {
    this.rawElements.push(xmlFragment);
    this.bodyItems.push(xmlFragment);
    return this;
  }

  public override exportTessellate(
    target: string,
    options?: { chordTol?: number; angleTol?: number; chord_tol?: number; angle_tol?: number }
  ): this {
    const ct = options?.chordTol ?? options?.chord_tol ?? 0.02;
    const at = options?.angleTol ?? options?.angle_tol ?? 0.05;
    this.exports.push(`    <tessellate ${fmtAttr('target', target)} chord-tol="${ct}" angle-tol="${at}"/>`);
    return this;
  }

  public override exportStep(target: string, schema = 'AP214'): this {
    this.exports.push(`    <step ${fmtAttr('target', target)} ${fmtAttr('schema', schema)}/>`);
    return this;
  }

  public override exportStl(target: string, options?: { binary?: boolean; format?: string }): this {
    const attrs = [fmtAttr('target', target)];
    if (options?.format !== undefined) attrs.push(fmtAttr('format', options.format));
    if (options?.binary !== undefined || options?.format === undefined) {
      attrs.push(fmtAttr('binary', fmtBool(options?.binary ?? true)));
    }
    this.exports.push(`    <stl ${attrs.join(' ')}/>`);
    return this;
  }

  public override sectionView(
    id: string,
    options?: {
      target?: string;
      plane?: 'XY' | 'XZ' | 'YZ';
      offset?: number | string;
      origin?: [number | string, number | string, number | string] | string;
      normal?: [number | string, number | string, number | string] | string;
      hatchSpacing?: number | string;
      hatchAngle?: number | string;
      background?: boolean;
    }
  ): this {
    const attrs = [fmtAttr('id', id)];
    if (options?.target) attrs.push(fmtAttr('target', options.target));
    if (options?.plane) attrs.push(fmtAttr('plane', options.plane));
    if (options?.offset !== undefined) attrs.push(fmtAttr('offset', String(options.offset)));
    if (options?.origin !== undefined) {
      const oStr = Array.isArray(options.origin) ? options.origin.join(' ') : options.origin;
      attrs.push(fmtAttr('origin', oStr));
    }
    if (options?.normal !== undefined) {
      const nStr = Array.isArray(options.normal) ? options.normal.join(' ') : options.normal;
      attrs.push(fmtAttr('normal', nStr));
    }
    if (options?.hatchSpacing !== undefined) attrs.push(fmtAttr('hatch-spacing', String(options.hatchSpacing)));
    if (options?.hatchAngle !== undefined) attrs.push(fmtAttr('hatch-angle', String(options.hatchAngle)));
    if (options?.background !== undefined) attrs.push(fmtAttr('background', fmtBool(options.background)));
    this.exports.push(`    <section-view ${attrs.join(' ')}/>`);
    return this;
  }

  public override toCDML(): string {
    const lines: string[] = [
      '<?xml version="1.0" encoding="UTF-8"?>',
      `<cdml version="1.0" ${fmtAttr('units', this.units)} ${fmtAttr('linear_tol', this.linearTol)} ${fmtAttr('angular_tol', this.angularTol)}>`,
    ];

    if (this.imports.length > 0) {
      lines.push('  <imports>');
      lines.push(...this.imports);
      lines.push('  </imports>');
    }

    if (this.defs.length > 0) {
      lines.push('  <defs>');
      for (const d of this.defs) {
        lines.push(typeof d === 'string' ? d : d.toXml());
      }
      lines.push('  </defs>');
    }

    lines.push('  <body>');
    const emittedRaw = new Set<string>();
    for (const item of this.bodyItems) {
      if (typeof item === 'string') {
        if (this.rawElements.includes(item)) emittedRaw.add(item);
        for (const ln of item.split('\n')) {
          lines.push(ln.startsWith('  ') ? ln : `    ${ln}`);
        }
      } else {
        lines.push(item.toXml());
      }
    }
    for (const r of this.rawElements) {
      if (!emittedRaw.has(r)) {
        for (const ln of r.split('\n')) {
          lines.push(ln.startsWith('  ') ? ln : `    ${ln}`);
        }
      }
    }
    lines.push('  </body>');

    if (this.exports.length > 0) {
      lines.push('  <exports>');
      lines.push(...this.exports);
      lines.push('  </exports>');
    }

    lines.push('</cdml>');
    return lines.join('\n');
  }

  public override async evaluate(importsMap?: Record<string, string>): Promise<CdmlEvaluationResult> {
    return evalCDML(this.toCDML(), importsMap);
  }
}

export function cdml(units = 'mm', linearTol = '1e-7', angularTol = '1e-11'): CdmlDocument {
  return new CdmlDocument(units, linearTol, angularTol);
}

/**
 * Universal CDML Evaluator.
 * Evaluates CDML v1.0 XML strings natively in Node.js via WebAssembly.
 */
export async function evalCDML(
  xmlString: string,
  importsMap?: Record<string, string>,
  exportOpts?: ExportCdmlOptions
): Promise<CdmlEvaluationResult> {
  const effectiveImports = exportOpts?.importsMap ?? importsMap;
  const globalAny = globalThis as any;
  const proc = globalAny.process;
  const isNode = typeof proc !== 'undefined' && proc.versions?.node;
  if (isNode) {
    const { instance, memory } = await instantiateNodeCdmlWasm();
    if (!instance || !memory) {
      return new CdmlEvaluationResult(-1, 'OpenCAD WebAssembly kernel (cad_core.wasm) not found', new Map(), '', new Uint8Array(0));
    }
    return runWasmInstance(instance, memory, xmlString, effectiveImports, exportOpts);
  }

  return new CdmlEvaluationResult(0, '', new Map(), '', new Uint8Array(0));
}

async function instantiateNodeCdmlWasm(): Promise<{ instance: WebAssembly.Instance | null; memory: WebAssembly.Memory | null }> {
  const urlMod = await (Function('return import("node:url")')() as Promise<any>);
  const pathMod = await (Function('return import("node:path")')() as Promise<any>);
  const fsMod = await (Function('return import("node:fs")')() as Promise<any>);

  const scriptDir = pathMod.dirname(urlMod.fileURLToPath(import.meta.url));
  const repoRoot = pathMod.resolve(scriptDir, '..', '..', '..');
  const candidates = [
    pathMod.resolve(repoRoot, 'kernel-zig', 'zig-out', 'bin', 'cad_core.wasm'),
    pathMod.resolve(repoRoot, 'kernel-zig', 'zig-out', 'bin', 'cad_kernel.wasm'),
    pathMod.resolve(scriptDir, '..', 'cad_core.wasm'),
    pathMod.resolve(scriptDir, 'cad_core.wasm'),
    pathMod.resolve(repoRoot, 'web-app', 'public', 'cad_core.wasm'),
    pathMod.resolve(repoRoot, 'web-app', 'public', 'cad_kernel.wasm'),
  ];
  const wasmPath = candidates.find((p: string) => fsMod.existsSync(p));
  if (!wasmPath) return { instance: null, memory: null };

  const wasmBytes = fsMod.readFileSync(wasmPath);
  const wasmModule = await WebAssembly.compile(wasmBytes);
  const mem = new WebAssembly.Memory({ initial: 128, maximum: 4096, shared: true });
  const importObj: WebAssembly.Imports = {
    env: { memory: mem },
    opencad: {
      field_alloc: () => 0,
      field_eval_scalar: () => 0.0,
      field_eval_vec3: () => {},
      cmd_write: () => {},
    },
  };
  try {
    const instance = await WebAssembly.instantiate(wasmModule, importObj);
    return { instance, memory: mem };
  } catch {
    const unsharedMem = new WebAssembly.Memory({ initial: 128, maximum: 4096, shared: false });
    const instance = await WebAssembly.instantiate(wasmModule, {
      ...importObj,
      env: { memory: unsharedMem },
    });
    return { instance, memory: unsharedMem };
  }
}

export async function exportCDML(
  xmlString: string,
  options: ExportCdmlOptions
): Promise<CdmlEvaluationResult> {
  return evalCDML(xmlString, options.importsMap, options);
}

/**
 * Headlessly evaluate a CDML document and render an orthographic/isometric view via `a3drlib`
 * purely inside Zig/WASM (PNG, PPM, BMP raster or layered SVG, DXF vector) with zero browser dependency.
 */
export async function renderCDML(
  xmlString: string,
  options: RenderCdmlOptions
): Promise<CdmlRenderResult> {
  const view: RenderViewPreset = options.view ?? 'iso';
  const viewPresetMap: Record<RenderViewPreset, number> = { front: 0, top: 1, right: 2, iso: 3 };
  const presetId = viewPresetMap[view] ?? 3;
  const globalAny = globalThis as any;
  const proc = globalAny.process;
  if (!(typeof proc !== 'undefined' && proc.versions?.node)) {
    return { status: -1, diagnostic: 'renderCDML requires Node.js WASM host', format: options.format, view, bytes: new Uint8Array(0), vertexCount: 0, triangleCount: 0 };
  }
  const { instance, memory } = await instantiateNodeCdmlWasm();
  if (!instance || !memory) {
    return { status: -1, diagnostic: 'OpenCAD WebAssembly kernel (cad_kernel.wasm) not found', format: options.format, view, bytes: new Uint8Array(0), vertexCount: 0, triangleCount: 0 };
  }

  const evalRes = runWasmInstance(instance, memory, xmlString, options.importsMap);
  if (evalRes.status !== 0) {
    return {
      status: evalRes.status,
      diagnostic: evalRes.diagnostic,
      format: options.format,
      view,
      bytes: new Uint8Array(0),
      vertexCount: evalRes.vertexCount,
      triangleCount: evalRes.triangleCount,
    };
  }

  const api = instance.exports as any;
  const includeHidden = options.hidden ? 1 : 0;
  const withCenterlines = options.centerlines !== false;
  let edgeMask = options.edgeMask;
  if (edgeMask === undefined) {
    edgeMask = withCenterlines ? 0x1F : 0x0F; // BOUNDARY | CREASE | BREP | SILHOUETTE (+ CENTERLINE)
  }

  let outBytes = new Uint8Array(0);
  if (options.format === 'svg' || options.format === 'dxf') {
    const rSt = options.format === 'svg'
      ? Number(api.hlr_project_active_svg(presetId, edgeMask, includeHidden))
      : Number(api.hlr_project_active_dxf(presetId, edgeMask, includeHidden));
    if (rSt !== 0) {
      return { status: rSt, diagnostic: `HLR ${options.format.toUpperCase()} projection failed (${rSt})`, format: options.format, view, bytes: new Uint8Array(0), vertexCount: evalRes.vertexCount, triangleCount: evalRes.triangleCount };
    }
    const ptr = Number(api.get_hlr_ptr());
    const len = Number(api.get_hlr_len());
    if (ptr && len > 0) outBytes = new Uint8Array(memory.buffer, ptr, len).slice();
  } else {
    const width = Math.max(64, Math.min(4096, Math.round(options.width ?? 1024)));
    const height = Math.max(64, Math.min(4096, Math.round(options.height ?? 768)));
    const fmtId = options.format === 'ppm' ? 0 : options.format === 'bmp' ? 1 : 2;
    const flags =
      (includeHidden ? 0x01 : 0) |
      (options.shaded !== false ? 0x02 : 0) |
      (withCenterlines ? 0x04 : 0) |
      (options.highlightOpen ? 0x08 : 0) |
      (options.highlightBackfaces ? 0x10 : 0);
    const rSt = Number(api.hlr_render_active_image(presetId, width, height, fmtId, edgeMask, flags));
    if (rSt !== 0) {
      return { status: rSt, diagnostic: `CPU software raster render failed (${rSt})`, format: options.format, view, bytes: new Uint8Array(0), vertexCount: evalRes.vertexCount, triangleCount: evalRes.triangleCount, boundaryEdgeCount: 0 };
    }
    const ptr = Number(api.get_render_ptr());
    const len = Number(api.get_render_len());
    if (ptr && len > 0) outBytes = new Uint8Array(memory.buffer, ptr, len).slice();
  }

  const boundaryEdgeCount =
    typeof api.hlr_get_last_boundary_edge_count === 'function'
      ? Number(api.hlr_get_last_boundary_edge_count())
      : 0;

  return {
    status: 0,
    diagnostic: evalRes.diagnostic,
    format: options.format,
    view,
    bytes: outBytes,
    vertexCount: evalRes.vertexCount,
    triangleCount: evalRes.triangleCount,
    boundaryEdgeCount,
  };
}

export interface SectionViewDefMeta {
  id: string;
  target: string;
  origin: [number, number, number];
  normal: [number, number, number];
  hatch_spacing: number;
  hatch_angle: number;
  include_background: boolean;
}

export interface SectionExportOptions {
  format?: 'svg' | 'dxf';
  plane?: 'XY' | 'XZ' | 'YZ';
  offset?: number;
  origin?: [number, number, number];
  normal?: [number, number, number];
  hatchSpacing?: number;
  hatchAngle?: number;
  background?: boolean;
  importsMap?: Record<string, string>;
}

export interface CdmlSectionResult {
  status: number;
  diagnostic: string;
  format: 'svg' | 'dxf';
  svg: string;
  dxf: string;
  sectionViews: SectionViewDefMeta[];
  vertexCount: number;
  triangleCount: number;
}

export async function exportSectionCDML(
  xmlString: string,
  options: SectionExportOptions = {}
): Promise<CdmlSectionResult> {
  const format = options.format ?? 'svg';
  const emptyRes = (status: number, diagnostic: string): CdmlSectionResult => ({
    status,
    diagnostic,
    format,
    svg: '',
    dxf: '',
    sectionViews: [],
    vertexCount: 0,
    triangleCount: 0,
  });

  const globalAny = globalThis as any;
  const proc = globalAny.process;
  if (!(typeof proc !== 'undefined' && proc.versions?.node)) {
    return emptyRes(-1, 'exportSectionCDML requires Node.js WASM host');
  }
  const { instance, memory } = await instantiateNodeCdmlWasm();
  if (!instance || !memory) {
    return emptyRes(-1, 'OpenCAD WebAssembly kernel (cad_kernel.wasm) not found');
  }

  const evalRes = runWasmInstance(instance, memory, xmlString, options.importsMap);
  if (evalRes.status !== 0) {
    return { ...emptyRes(evalRes.status, evalRes.diagnostic), vertexCount: evalRes.vertexCount, triangleCount: evalRes.triangleCount };
  }

  const api = instance.exports as any;
  const dec = new TextDecoder();
  let sectionViews: SectionViewDefMeta[] = [];
  if (typeof api.cdml_get_section_view_json_ptr === 'function' && typeof api.cdml_get_section_view_json_len === 'function') {
    const jPtr = Number(api.cdml_get_section_view_json_ptr());
    const jLen = Number(api.cdml_get_section_view_json_len());
    if (jPtr && jLen > 0) {
      try {
        sectionViews = JSON.parse(dec.decode(new Uint8Array(memory.buffer, jPtr, jLen).slice()));
      } catch {
        sectionViews = [];
      }
    }
  }

  let origin: [number, number, number] = [0, 0, 0];
  let normal: [number, number, number] = [0, 0, 1];
  let hatchSpacing = options.hatchSpacing ?? 2.0;
  let hatchAngle = options.hatchAngle ?? 45.0;
  let includeBg = options.background ?? true;

  if (!options.plane && !options.origin && !options.normal && sectionViews.length > 0) {
    const first = sectionViews[0];
    origin = first.origin;
    normal = first.normal;
    if (options.hatchSpacing === undefined) hatchSpacing = first.hatch_spacing;
    if (options.hatchAngle === undefined) hatchAngle = first.hatch_angle;
    if (options.background === undefined) includeBg = first.include_background;
  } else {
    if (options.plane === 'XZ') normal = [0, 1, 0];
    else if (options.plane === 'YZ') normal = [1, 0, 0];
    if (options.normal) normal = options.normal;
    if (options.origin) {
      origin = options.origin;
    } else if (options.offset !== undefined) {
      const len = Math.hypot(normal[0], normal[1], normal[2]) || 1;
      origin = [
        (normal[0] / len) * options.offset,
        (normal[1] / len) * options.offset,
        (normal[2] / len) * options.offset,
      ];
    }
  }

  const st =
    format === 'dxf'
      ? Number(api.section_slice_active_dxf(origin[0], origin[1], origin[2], normal[0], normal[1], normal[2], hatchSpacing, hatchAngle, includeBg ? 1 : 0))
      : Number(api.section_slice_active_svg(origin[0], origin[1], origin[2], normal[0], normal[1], normal[2], hatchSpacing, hatchAngle, includeBg ? 1 : 0, 0, 0));

  if (st !== 0) {
    return {
      ...emptyRes(st, `Section ${format.toUpperCase()} slice failed (${st})`),
      sectionViews,
      vertexCount: evalRes.vertexCount,
      triangleCount: evalRes.triangleCount,
    };
  }

  const ptr = Number(api.get_hlr_ptr());
  const len = Number(api.get_hlr_len());
  const text = ptr && len > 0 ? dec.decode(new Uint8Array(memory.buffer, ptr, len).slice()) : '';
  return {
    status: 0,
    diagnostic: evalRes.diagnostic,
    format,
    svg: format === 'svg' ? text : '',
    dxf: format === 'dxf' ? text : '',
    sectionViews,
    vertexCount: evalRes.vertexCount,
    triangleCount: evalRes.triangleCount,
  };
}

export const eval_cdml = evalCDML;

function runWasmInstance(
  instance: WebAssembly.Instance,
  mem: WebAssembly.Memory,
  xmlString: string,
  importsMap?: Record<string, string>,
  exportOpts?: ExportCdmlOptions
): CdmlEvaluationResult {
  const api = instance.exports as any;
  api.kernel_init();

  const enc = new TextEncoder();
  const dec = new TextDecoder();
  let scratchCursor = 0x300000;

  const writeStr = (s: string): [number, number] => {
    const raw = enc.encode(s);
    const ptr = scratchCursor;
    new Uint8Array(mem.buffer, ptr, raw.length).set(raw);
    scratchCursor = (scratchCursor + raw.length + 16) & ~15;
    return [ptr, raw.length];
  };

  if (importsMap && typeof api.cdml_register_import === 'function') {
    for (const [p, content] of Object.entries(importsMap)) {
      const [pPtr, pLen] = writeStr(p);
      const [cPtr, cLen] = writeStr(content);
      api.cdml_register_import(pPtr, pLen, cPtr, cLen);
    }
  }

  const [docPtr, docLen] = writeStr(xmlString);
  const status = Number(api.cdml_eval_document(docPtr, docLen));

  let diagnostic = '';
  const diagPtr = Number(api.get_string_ptr());
  const diagLen = Number(api.get_string_len());
  if (diagPtr && diagLen > 0) {
    diagnostic = dec.decode(new Uint8Array(mem.buffer, diagPtr, diagLen).slice());
  }

  const ctrlView = new DataView(mem.buffer, 0x0F0000, 128);
  const solidId = ctrlView.getUint32(0x00, true);
  const vertexCount = ctrlView.getUint32(0x04, true);
  const triangleCount = ctrlView.getUint32(0x08, true);
  const upperBits = ctrlView.getUint32(0x1C, true);
  const fullHandle = (BigInt(upperBits) << 32n) | BigInt(solidId);
  const bbox: [number, number, number, number, number, number] = [
    ctrlView.getFloat64(0x20, true),
    ctrlView.getFloat64(0x28, true),
    ctrlView.getFloat64(0x30, true),
    ctrlView.getFloat64(0x38, true),
    ctrlView.getFloat64(0x40, true),
    ctrlView.getFloat64(0x48, true),
  ];

  if (status === 0 && solidId !== 0 && exportOpts?.format) {
    if (exportOpts.format === 'stl') {
      if (exportOpts.ascii || Number(api.get_stl_len()) === 0) {
        api.solid_export_stl(fullHandle, exportOpts.ascii ? 0 : 1);
      }
    } else if (exportOpts.format === 'step') {
      if (Number(api.get_step_len()) === 0) {
        api.solid_export_step(fullHandle);
      }
    }
  }

  const probes = new Map<string, number>();
  if (typeof api.cdml_get_probe_value === 'function') {
    for (const m of xmlString.matchAll(/<probe\s+[^>]*id=["']([^"']+)["']/g)) {
      const pid = m[1];
      if (!probes.has(pid)) {
        const [pPtr, pLen] = writeStr(pid);
        const outPtr = scratchCursor;
        scratchCursor += 16;
        const pRes = Number(api.cdml_get_probe_value(pPtr, pLen, outPtr));
        if (pRes === 0) {
          const val = new DataView(mem.buffer).getFloat64(outPtr, true);
          probes.set(pid, val);
        }
      }
    }
  }

  let stepData = '';
  const stepPtr = Number(api.get_step_ptr());
  const stepLen = Number(api.get_step_len());
  if (stepPtr && stepLen > 0) {
    stepData = dec.decode(new Uint8Array(mem.buffer, stepPtr, stepLen).slice());
  }

  let stlData = new Uint8Array(0);
  const stlPtr = Number(api.get_stl_ptr());
  const stlLen = Number(api.get_stl_len());
  if (stlPtr && stlLen > 0) {
    stlData = new Uint8Array(mem.buffer, stlPtr, stlLen).slice();
  }

  return new CdmlEvaluationResult(status, diagnostic, probes, stepData, stlData, vertexCount, triangleCount, bbox);
}
