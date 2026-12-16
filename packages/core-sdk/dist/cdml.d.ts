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
export declare class CdmlEvaluationResult {
    readonly status: number;
    readonly diagnostic: string;
    readonly probes: Map<string, number>;
    private readonly stepData;
    private readonly stlData;
    readonly vertexCount: number;
    readonly triangleCount: number;
    readonly bbox: [number, number, number, number, number, number];
    constructor(status: number, diagnostic: string, probes: Map<string, number>, stepData: string, stlData: Uint8Array, vertexCount?: number, triangleCount?: number, bbox?: [number, number, number, number, number, number]);
    probe(probeId: string): number;
    toStep(): string;
    to_step(): string;
    toStl(): Uint8Array;
    to_stl(): Uint8Array;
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
/**
 * Shared fluent delegation base so all sub-builders chain cleanly back to CdmlDocument.
 */
declare abstract class _DocChainBase {
    abstract readonly doc: CdmlDocument;
    importDoc(src: string, options?: {
        prefix?: string;
        select?: string | string[];
    }): CdmlDocument;
    import_doc(src: string, options?: {
        prefix?: string;
        select?: string | string[];
    }): CdmlDocument;
    var(varId: string, value: number | string, options?: VarOptions): CdmlDocument;
    expr(exprId: string, exprStr: string): CdmlDocument;
    assertRule(assertId: string, exprStr: string, error?: string): CdmlDocument;
    assert_rule(assertId: string, exprStr: string, error?: string): CdmlDocument;
    assertDef(assertId: string, exprStr: string, error?: string): CdmlDocument;
    assert_def(assertId: string, exprStr: string, error?: string): CdmlDocument;
    material(matId: string, props?: Record<string, number | string | {
        value: number | string;
        unit?: string;
    } | [number | string, string]>): MaterialBuilder;
    fieldSlot(slotId: string, options?: FieldSlotOptions): CdmlDocument;
    field_slot(slotId: string, options?: FieldSlotOptions): CdmlDocument;
    chart(chartId: string, options?: {
        maxIter?: number;
        max_iter?: number;
    }): ChartBuilder;
    chartXY(chartId?: string): ChartBuilder;
    chart_xy(chartId?: string): ChartBuilder;
    sketch(sketchId: string, options?: {
        chart?: string;
        maxIter?: number;
        max_iter?: number;
    }): SketchBuilder;
    surface(surfaceId: string, options: {
        eq?: string;
        param?: string;
        domain?: string;
        xExpr?: string;
        x_expr?: string;
        yExpr?: string;
        y_expr?: string;
        zExpr?: string;
        z_expr?: string;
    }): CdmlDocument;
    curve(curveId: string, options: {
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
    }): CdmlDocument;
    curve3d(curveId: string, options: Parameters<CdmlDocument['curve']>[1]): CdmlDocument;
    curve_3d(curveId: string, options: Parameters<CdmlDocument['curve']>[1]): CdmlDocument;
    point(pointId: string, options: {
        eq?: string | string[];
        hint?: string | [number | string, number | string, number | string];
        x?: number | string;
        y?: number | string;
        z?: number | string;
    }): CdmlDocument;
    region(regionId: string): RegionBuilder;
    brep(brepId: string, options?: {
        material?: string;
        region?: string;
    }): BrepBuilder;
    implicit(implicitId: string, options?: {
        region?: string;
    }): ImplicitBuilder;
    csg(csgId: string): CsgBuilder;
    repeat(repeatId: string, options: {
        count: number | string;
        ref: string;
        var?: string;
    }): RepeatBuilder;
    compose(composeId: string): ComposeBuilder;
    transform(transformId?: string, options?: {
        ref?: string;
        translate?: string | [number | string, number | string, number | string];
        rotate?: string;
        scale?: string | number | [number | string, number | string, number | string];
    }): CdmlDocument;
    bodyAssert(assertId: string, exprStr: string, error?: string): CdmlDocument;
    body_assert(assertId: string, exprStr: string, error?: string): CdmlDocument;
    probe(probeId: string, options?: ProbeOptions): CdmlDocument;
    raw(xmlFragment: string): CdmlDocument;
    rawBody(xmlFragment: string): CdmlDocument;
    raw_body(xmlFragment: string): CdmlDocument;
    exportTessellate(target: string, options?: {
        chordTol?: number;
        angleTol?: number;
        chord_tol?: number;
        angle_tol?: number;
    }): CdmlDocument;
    export_tessellate(target: string, options?: {
        chordTol?: number;
        angleTol?: number;
        chord_tol?: number;
        angle_tol?: number;
    }): CdmlDocument;
    exportStep(target: string, schema?: string): CdmlDocument;
    export_step(target: string, schema?: string): CdmlDocument;
    exportStl(target: string, options?: {
        binary?: boolean;
        format?: string;
    }): CdmlDocument;
    export_stl(target: string, options?: {
        binary?: boolean;
        format?: string;
    }): CdmlDocument;
    sectionView(id: string, options?: {
        target?: string;
        plane?: 'XY' | 'XZ' | 'YZ';
        offset?: number | string;
        origin?: [number | string, number | string, number | string] | string;
        normal?: [number | string, number | string, number | string] | string;
        hatchSpacing?: number | string;
        hatchAngle?: number | string;
        background?: boolean;
    }): CdmlDocument;
    section_view(id: string, options?: {
        target?: string;
        plane?: 'XY' | 'XZ' | 'YZ';
        offset?: number | string;
        origin?: [number | string, number | string, number | string] | string;
        normal?: [number | string, number | string, number | string] | string;
        hatchSpacing?: number | string;
        hatchAngle?: number | string;
        background?: boolean;
    }): CdmlDocument;
    toCDML(): string;
    to_cdml(): string;
    evaluate(importsMap?: Record<string, string>): Promise<CdmlEvaluationResult>;
}
export declare class MaterialBuilder extends _DocChainBase {
    readonly doc: CdmlDocument;
    readonly id: string;
    readonly props: string[];
    constructor(doc: CdmlDocument, matId: string, props?: Record<string, number | string | {
        value: number | string;
        unit?: string;
    } | [number | string, string]>);
    prop(name: string, value: number | string, unit?: string): this;
    toXml(): string;
}
export declare class ChartBuilder extends _DocChainBase {
    readonly doc: CdmlDocument;
    readonly id: string;
    readonly maxIter?: number;
    readonly vars: string[];
    readonly constraints: string[];
    constructor(doc: CdmlDocument, chartId: string, maxIter?: number);
    vec3(varId: string, x?: number | string, y?: number | string, z?: number | string, options?: {
        fixed?: boolean;
    }): this;
    residual(resId: string, exprStr: string): this;
    plane(options?: {
        origin?: [number | string, number | string, number | string];
        xAxis?: [number | string, number | string, number | string];
        yAxis?: [number | string, number | string, number | string];
        zAxis?: [number | string, number | string, number | string] | null;
        fixed?: boolean;
    }): this;
    toXml(): string;
}
export declare class WireBuilder extends _DocChainBase {
    readonly sketchBuilder: SketchBuilder;
    readonly doc: CdmlDocument;
    readonly id: string;
    readonly role?: string;
    readonly closed: boolean;
    readonly segments: string[];
    constructor(sketchBuilder: SketchBuilder, wireId: string, role?: string, closed?: boolean);
    curve(curveId: string, options: {
        degree?: number;
        ctrl: (number | string)[][] | string;
        weights?: (number | string)[] | string;
        knots: (number | string)[] | string;
    } | Parameters<CdmlDocument['curve']>[1]): any;
    nurbsCurve(curveId: string, options: {
        degree?: number;
        ctrl: (number | string)[][] | string;
        weights?: (number | string)[] | string;
        knots: (number | string)[] | string;
    }): this;
    nurbs_curve(curveId: string, options: {
        degree?: number;
        ctrl: (number | string)[][] | string;
        weights?: (number | string)[] | string;
        knots: (number | string)[] | string;
    }): this;
    paramCurve(curveId: string, options: {
        param?: string;
        domain?: string;
        uExpr?: string;
        u_expr?: string;
        vExpr?: string;
        v_expr?: string;
    }): this;
    param_curve(curveId: string, options: Parameters<WireBuilder['paramCurve']>[1]): this;
    line(p0: string | [number | string, number | string], p1?: string | [number | string, number | string], id?: string): this;
    point2d(varId: string, u?: number | string, v?: number | string, options?: {
        fixed?: boolean;
    }): SketchBuilder;
    scalar(varId: string, value?: number | string, options?: {
        fixed?: boolean;
    }): SketchBuilder;
    wire(wireId: string, options?: {
        role?: string;
        closed?: boolean;
    }): WireBuilder;
    rectWire(wireId: string, options: Parameters<SketchBuilder['rectWire']>[1]): SketchBuilder;
    rect_wire(wireId: string, options: Parameters<SketchBuilder['rectWire']>[1]): SketchBuilder;
    circleWire(wireId: string, options: Parameters<SketchBuilder['circleWire']>[1]): SketchBuilder;
    circle_wire(wireId: string, options: Parameters<SketchBuilder['circleWire']>[1]): SketchBuilder;
    residual(resId: string, exprStr: string): SketchBuilder;
    toXml(): string;
}
export declare class SketchBuilder extends _DocChainBase {
    readonly doc: CdmlDocument;
    readonly id: string;
    readonly chartId: string;
    readonly maxIter: number;
    readonly vars: string[];
    readonly wires: (string | WireBuilder)[];
    readonly constraints: string[];
    activeWire: WireBuilder | null;
    constructor(doc: CdmlDocument, sketchId: string, chartId?: string, maxIter?: number);
    point2d(varId: string, u?: number | string, v?: number | string, options?: {
        fixed?: boolean;
    }): this;
    scalar(varId: string, value?: number | string, options?: {
        fixed?: boolean;
    }): this;
    wire(wireId: string, options?: {
        role?: string;
        closed?: boolean;
    }): WireBuilder;
    rectWire(wireId: string, options: {
        width: number | string;
        height: number | string;
        role?: string;
        cx?: number | string;
        cy?: number | string;
    }): this;
    rect_wire(wireId: string, options: Parameters<SketchBuilder['rectWire']>[1]): this;
    circleWire(wireId: string, options: {
        radius: number | string;
        role?: string;
        cx?: number | string;
        cy?: number | string;
    }): this;
    circle_wire(wireId: string, options: Parameters<SketchBuilder['circleWire']>[1]): this;
    nurbsCurve(curveId: string, options: {
        degree?: number;
        ctrl: (number | string)[][] | string;
        weights?: (number | string)[] | string;
        knots: (number | string)[] | string;
        wireId?: string;
        wire_id?: string;
        role?: string;
        closed?: boolean;
    }): this;
    nurbs_curve(curveId: string, options: Parameters<SketchBuilder['nurbsCurve']>[1]): this;
    paramCurve(curveId: string, options: {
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
    }): this;
    param_curve(curveId: string, options: Parameters<SketchBuilder['paramCurve']>[1]): this;
    line(p0: string | [number | string, number | string], p1?: string | [number | string, number | string], options?: {
        id?: string;
        wireId?: string;
        wire_id?: string;
        role?: string;
        closed?: boolean;
    }): this;
    residual(resId: string, exprStr: string): this;
    toXml(): string;
}
export declare class RegionBuilder extends _DocChainBase {
    readonly doc: CdmlDocument;
    readonly id: string;
    private readonly groups;
    constructor(doc: CdmlDocument, regionId: string);
    andGroup(): this;
    and_group(): this;
    orGroup(): this;
    or_group(): this;
    ineq(ineqId: string, exprStr: string, options?: {
        surface?: string;
        sense?: '+' | '-' | string;
    }): this;
    toXml(): string;
}
declare abstract class _BrepOpBase extends _DocChainBase {
    abstract readonly brepBuilder: BrepBuilder;
    sweep(opId: string, options?: Parameters<BrepBuilder['sweep']>[1]): SweepBuilder;
    sweepExtrude(opId: string, options: Parameters<BrepBuilder['sweepExtrude']>[1]): BrepBuilder;
    sweep_extrude(opId: string, options: Parameters<BrepBuilder['sweepExtrude']>[1]): BrepBuilder;
    loft(opId: string, options?: Parameters<BrepBuilder['loft']>[1]): LoftBuilder;
    solidExtrude(opId: string | undefined, options: Parameters<BrepBuilder['solidExtrude']>[1]): BrepBuilder;
    solid_extrude(opId: string | undefined, options: Parameters<BrepBuilder['solidExtrude']>[1]): BrepBuilder;
    extrude(opId: string | undefined, options: Parameters<BrepBuilder['solidExtrude']>[1]): BrepBuilder;
    solidRevolve(opId: string | undefined, options: Parameters<BrepBuilder['solidRevolve']>[1]): BrepBuilder;
    solid_revolve(opId: string | undefined, options: Parameters<BrepBuilder['solidRevolve']>[1]): BrepBuilder;
    revolve(opId: string | undefined, options: Parameters<BrepBuilder['solidRevolve']>[1]): BrepBuilder;
    fillet(opId: string, options: Parameters<BrepBuilder['fillet']>[1]): BrepBuilder;
}
export declare class SweepBuilder extends _BrepOpBase {
    readonly brepBuilder: BrepBuilder;
    readonly doc: CdmlDocument;
    readonly id: string;
    readonly sketchId?: string;
    readonly wireId?: string;
    readonly wires?: string;
    readonly path?: string;
    readonly frame?: string;
    readonly up?: string;
    readonly continuity?: string;
    readonly capEnds: boolean;
    readonly stations?: number | string;
    readonly trajectorySteps: string[];
    readonly sections: string[];
    private twistNode?;
    constructor(brepBuilder: BrepBuilder, opId: string, options?: {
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
    });
    translate(options: {
        x?: number | string;
        y?: number | string;
        z?: number | string;
        xExpr?: string;
        x_expr?: string;
        yExpr?: string;
        y_expr?: string;
        zExpr?: string;
        z_expr?: string;
    }): this;
    rotate(options: {
        axis: string | [number | string, number | string, number | string];
        angle?: number | string;
        angleExpr?: string;
        angle_expr?: string;
    }): this;
    scale(options: {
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
    }): this;
    twist(options: {
        angle?: number | string;
        angleExpr?: string;
        angle_expr?: string;
    }): this;
    section(v: number | string, options: {
        wire?: string;
        sketch?: string;
    }): this;
    toXml(): string;
}
export declare class LoftBuilder extends _BrepOpBase {
    readonly brepBuilder: BrepBuilder;
    readonly doc: CdmlDocument;
    readonly id: string;
    readonly continuity: string;
    readonly capEnds: boolean;
    readonly stations?: number | string;
    readonly sections: string[];
    constructor(brepBuilder: BrepBuilder, opId: string, options?: {
        continuity?: string;
        capEnds?: boolean;
        cap_ends?: boolean;
        stations?: number | string;
    });
    section(v: number | string, options: {
        wire?: string;
        sketch?: string;
    }): this;
    toXml(): string;
}
export declare class BrepBuilder extends _DocChainBase {
    readonly doc: CdmlDocument;
    readonly id: string;
    readonly materialName?: string;
    readonly regionName?: string;
    readonly operations: (string | SweepBuilder | LoftBuilder)[];
    constructor(doc: CdmlDocument, brepId: string, material?: string, region?: string);
    sweep(opId: string, options?: Parameters<typeof SweepBuilder.prototype.translate>[0] extends never ? never : {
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
    }): SweepBuilder;
    sweepExtrude(opId: string, options: {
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
    }): this;
    sweep_extrude(opId: string, options: Parameters<BrepBuilder['sweepExtrude']>[1]): this;
    loft(opId: string, options?: {
        continuity?: string;
        capEnds?: boolean;
        cap_ends?: boolean;
        stations?: number | string;
    }): LoftBuilder;
    solidExtrude(opId: string | undefined, options: {
        sketch: string;
        distance: number | string;
        direction?: string | [number | string, number | string, number | string];
    }): this;
    solid_extrude(opId: string | undefined, options: Parameters<BrepBuilder['solidExtrude']>[1]): this;
    extrude(opId: string | undefined, options: Parameters<BrepBuilder['solidExtrude']>[1]): this;
    solidRevolve(opId: string | undefined, options: {
        sketch: string;
        angle?: number | string;
        axisOrigin?: string | [number | string, number | string, number | string];
        axis_origin?: string | [number | string, number | string, number | string];
        axisDirection?: string | [number | string, number | string, number | string];
        axis_direction?: string | [number | string, number | string, number | string];
    }): this;
    solid_revolve(opId: string | undefined, options: Parameters<BrepBuilder['solidRevolve']>[1]): this;
    revolve(opId: string | undefined, options: Parameters<BrepBuilder['solidRevolve']>[1]): this;
    fillet(opId: string, options: {
        edgePredicate?: string;
        edge_predicate?: string;
        radius?: number | string;
        radiusExpr?: string;
        radius_expr?: string;
    }): this;
    toXml(): string;
}
export declare class ImplicitBuilder extends _DocChainBase {
    readonly doc: CdmlDocument;
    readonly id: string;
    readonly regionName?: string;
    private domainNode?;
    readonly defs: string[];
    private fieldNode?;
    constructor(doc: CdmlDocument, implicitId: string, region?: string);
    domain(xmin: number | string, xmax: number | string, ymin: number | string, ymax: number | string, zmin: number | string, zmax: number | string, options?: {
        octreeDepth?: number;
        octree_depth?: number;
        qefReg?: number | string;
        qef_reg?: number | string;
    }): this;
    define(name: string, exprStr: string): this;
    defVar(name: string, exprStr: string): this;
    def_var(name: string, exprStr: string): this;
    field(exprStr: string): this;
    toXml(): string;
}
export declare class CsgBuilder extends _DocChainBase {
    readonly doc: CdmlDocument;
    readonly id: string;
    readonly operations: string[];
    constructor(doc: CdmlDocument, csgId: string);
    boolean(opId: string | undefined, options: {
        op: 'union' | 'subtract' | 'intersect' | string;
        left: string;
        right: string;
        preserveBrepTags?: boolean;
        preserve_brep_tags?: boolean;
        collarTol?: number | string;
        collar_tol?: number | string;
    }): this;
    union(opId: string | undefined, left: string, right: string, options?: {
        preserveBrepTags?: boolean;
        preserve_brep_tags?: boolean;
        collarTol?: number | string;
        collar_tol?: number | string;
    }): this;
    subtract(opId: string | undefined, left: string, right: string, options?: {
        preserveBrepTags?: boolean;
        preserve_brep_tags?: boolean;
        collarTol?: number | string;
        collar_tol?: number | string;
    }): this;
    intersect(opId: string | undefined, left: string, right: string, options?: {
        preserveBrepTags?: boolean;
        preserve_brep_tags?: boolean;
        collarTol?: number | string;
        collar_tol?: number | string;
    }): this;
    toXml(): string;
}
export declare class RepeatBuilder extends _DocChainBase {
    readonly doc: CdmlDocument;
    readonly id: string;
    readonly count: number | string;
    readonly ref: string;
    readonly varName?: string;
    readonly transforms: string[];
    constructor(doc: CdmlDocument, repeatId: string, count: number | string, ref: string, varName?: string);
    transform(optionsOrId?: string | {
        translate?: string | [number | string, number | string, number | string];
        rotate?: string;
        scale?: string | number | [number | string, number | string, number | string];
    }, bodyOptions?: {
        ref?: string;
        translate?: string | [number | string, number | string, number | string];
        rotate?: string;
        scale?: string | number | [number | string, number | string, number | string];
    }): any;
    translate(x?: number | string, y?: number | string, z?: number | string): this;
    rotate(axis: string | [number | string, number | string, number | string], angle: number | string): this;
    scale(options: number | string | {
        s?: number | string;
        x?: number | string;
        y?: number | string;
        z?: number | string;
    }): this;
    toXml(): string;
}
export declare class ComposeBuilder extends _DocChainBase {
    readonly doc: CdmlDocument;
    readonly id: string;
    readonly layers: string[];
    constructor(doc: CdmlDocument, composeId: string);
    layer(options: {
        ref: string;
        role?: 'shell' | 'void' | 'fill' | 'feature' | string;
        inside?: string;
        outside?: string;
    }): this;
    toXml(): string;
}
type BodyItem = string | ChartBuilder | SketchBuilder | RegionBuilder | BrepBuilder | ImplicitBuilder | CsgBuilder | RepeatBuilder | ComposeBuilder;
export declare class CdmlDocument extends _DocChainBase {
    readonly doc: CdmlDocument;
    readonly units: string;
    readonly linearTol: string;
    readonly linear_tol: string;
    readonly angularTol: string;
    readonly angular_tol: string;
    readonly imports: string[];
    readonly varDefs: string[];
    readonly exprDefs: string[];
    readonly fieldSlotDefs: string[];
    readonly defs: (string | MaterialBuilder)[];
    readonly charts: ChartBuilder[];
    readonly sketches: SketchBuilder[];
    readonly surfaces: string[];
    readonly curves: string[];
    readonly points: string[];
    readonly regions: RegionBuilder[];
    readonly breps: BrepBuilder[];
    readonly implicits: ImplicitBuilder[];
    readonly csgs: CsgBuilder[];
    readonly repeats: RepeatBuilder[];
    readonly composes: ComposeBuilder[];
    readonly transforms: string[];
    readonly assertions: string[];
    readonly probes: string[];
    readonly exports: string[];
    readonly rawElements: string[];
    readonly raw_elements: string[];
    readonly bodyItems: BodyItem[];
    readonly body_items: BodyItem[];
    activeChart: ChartBuilder | null;
    active_chart: ChartBuilder | null;
    activeSketch: SketchBuilder | null;
    active_sketch: SketchBuilder | null;
    activeRegion: RegionBuilder | null;
    active_region: RegionBuilder | null;
    activeBrep: BrepBuilder | null;
    active_brep: BrepBuilder | null;
    activeImplicit: ImplicitBuilder | null;
    active_implicit: ImplicitBuilder | null;
    activeCsg: CsgBuilder | null;
    active_csg: CsgBuilder | null;
    activeRepeat: RepeatBuilder | null;
    active_repeat: RepeatBuilder | null;
    activeCompose: ComposeBuilder | null;
    active_compose: ComposeBuilder | null;
    constructor(units?: string, linearTol?: string, angularTol?: string);
    importDoc(src: string, options?: string | {
        prefix?: string;
        select?: string | string[];
    }): this;
    var(varId: string, value: number | string, options?: VarOptions): this;
    expr(exprId: string, exprStr: string): this;
    assertRule(assertId: string, exprStr: string, error?: string): this;
    material(matId: string, props?: Record<string, number | string | {
        value: number | string;
        unit?: string;
    } | [number | string, string]>): MaterialBuilder;
    fieldSlot(slotId: string, options?: FieldSlotOptions): this;
    chart(chartId: string, options?: {
        maxIter?: number;
        max_iter?: number;
    }): ChartBuilder;
    chartXY(chartId?: string): ChartBuilder;
    sketch(sketchId: string, options?: {
        chart?: string;
        maxIter?: number;
        max_iter?: number;
    }): SketchBuilder;
    surface(surfaceId: string, options: {
        eq?: string;
        param?: string;
        domain?: string;
        xExpr?: string;
        x_expr?: string;
        yExpr?: string;
        y_expr?: string;
        zExpr?: string;
        z_expr?: string;
    }): this;
    curve(curveId: string, options: {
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
    }): this;
    point(pointId: string, options: {
        eq?: string | string[];
        hint?: string | [number | string, number | string, number | string];
        x?: number | string;
        y?: number | string;
        z?: number | string;
    }): this;
    region(regionId: string): RegionBuilder;
    brep(brepId: string, options?: {
        material?: string;
        region?: string;
    }): BrepBuilder;
    implicit(implicitId: string, options?: {
        region?: string;
    }): ImplicitBuilder;
    csg(csgId: string): CsgBuilder;
    repeat(repeatId: string, options: {
        count: number | string;
        ref: string;
        var?: string;
    }): RepeatBuilder;
    compose(composeId: string): ComposeBuilder;
    transform(transformId?: string, options?: {
        ref?: string;
        translate?: string | [number | string, number | string, number | string];
        rotate?: string;
        scale?: string | number | [number | string, number | string, number | string];
    }): this;
    bodyAssert(assertId: string, exprStr: string, error?: string): this;
    probe(probeId: string, options?: ProbeOptions): this;
    raw(xmlFragment: string): this;
    exportTessellate(target: string, options?: {
        chordTol?: number;
        angleTol?: number;
        chord_tol?: number;
        angle_tol?: number;
    }): this;
    exportStep(target: string, schema?: string): this;
    exportStl(target: string, options?: {
        binary?: boolean;
        format?: string;
    }): this;
    sectionView(id: string, options?: {
        target?: string;
        plane?: 'XY' | 'XZ' | 'YZ';
        offset?: number | string;
        origin?: [number | string, number | string, number | string] | string;
        normal?: [number | string, number | string, number | string] | string;
        hatchSpacing?: number | string;
        hatchAngle?: number | string;
        background?: boolean;
    }): this;
    toCDML(): string;
    evaluate(importsMap?: Record<string, string>): Promise<CdmlEvaluationResult>;
}
export declare function cdml(units?: string, linearTol?: string, angularTol?: string): CdmlDocument;
/**
 * Universal CDML Evaluator.
 * Evaluates CDML v1.0 XML strings natively in Node.js via WebAssembly.
 */
export declare function evalCDML(xmlString: string, importsMap?: Record<string, string>, exportOpts?: ExportCdmlOptions): Promise<CdmlEvaluationResult>;
export declare function exportCDML(xmlString: string, options: ExportCdmlOptions): Promise<CdmlEvaluationResult>;
/**
 * Headlessly evaluate a CDML document and render an orthographic/isometric view via `a3drlib`
 * purely inside Zig/WASM (PNG, PPM, BMP raster or layered SVG, DXF vector) with zero browser dependency.
 */
export declare function renderCDML(xmlString: string, options: RenderCdmlOptions): Promise<CdmlRenderResult>;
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
export declare function exportSectionCDML(xmlString: string, options?: SectionExportOptions): Promise<CdmlSectionResult>;
export declare const eval_cdml: typeof evalCDML;
export {};
//# sourceMappingURL=cdml.d.ts.map