/**
 * @file cdml.ts
 * Declarative CDML v1.0 Engineering Surface API for TypeScript & JavaScript.
 * Complete coverage of CDML v1.0: <imports>, <defs>, <chart>, <sketch>, <wire>,
 * <surface>, <curve>, <point>, <region>, <brep>, <implicit>, <csg>, <repeat>,
 * <compose>, <transform>, <assert>, <probe>, and <exports>.
 */
export class CdmlEvaluationResult {
    status;
    diagnostic;
    probes;
    stepData;
    stlData;
    vertexCount;
    triangleCount;
    bbox;
    constructor(status, diagnostic, probes, stepData, stlData, vertexCount = 0, triangleCount = 0, bbox = [0, 0, 0, 0, 0, 0]) {
        this.status = status;
        this.diagnostic = diagnostic;
        this.probes = probes;
        this.stepData = stepData;
        this.stlData = stlData;
        this.vertexCount = vertexCount;
        this.triangleCount = triangleCount;
        this.bbox = bbox;
    }
    probe(probeId) {
        return this.probes.get(probeId) ?? 0.0;
    }
    toStep() {
        return this.stepData;
    }
    to_step() {
        return this.stepData;
    }
    toStl() {
        return this.stlData;
    }
    to_stl() {
        return this.stlData;
    }
}
function fmtBool(v) {
    return typeof v === 'string' ? v : v ? 'true' : 'false';
}
function fmtAttr(key, value) {
    const s = String(value);
    if (s.includes('"') && !s.includes("'")) {
        return `${key}='${s}'`;
    }
    return `${key}="${s.replace(/"/g, "'")}"`;
}
function fmtPointList(pts) {
    if (typeof pts === 'string')
        return pts;
    return pts.map((p) => (p.length === 2 ? `${p[0]}, ${p[1]}` : `${p[0]}, ${p[1]}, ${p[2]}`)).join('; ');
}
function fmtVec3(v) {
    return typeof v === 'string' ? v : `vec3(${v[0]}, ${v[1]}, ${v[2]})`;
}
function isSimpleNumber(val) {
    const n = Number(val.trim());
    return val.trim().length > 0 && Number.isFinite(n);
}
/**
 * Shared fluent delegation base so all sub-builders chain cleanly back to CdmlDocument.
 */
class _DocChainBase {
    importDoc(src, options) {
        return this.doc.importDoc(src, options);
    }
    import_doc(src, options) {
        return this.doc.importDoc(src, options);
    }
    var(varId, value, options) {
        return this.doc.var(varId, value, options);
    }
    expr(exprId, exprStr) {
        return this.doc.expr(exprId, exprStr);
    }
    assertRule(assertId, exprStr, error) {
        return this.doc.assertRule(assertId, exprStr, error);
    }
    assert_rule(assertId, exprStr, error) {
        return this.doc.assertRule(assertId, exprStr, error);
    }
    assertDef(assertId, exprStr, error) {
        return this.doc.assertRule(assertId, exprStr, error);
    }
    assert_def(assertId, exprStr, error) {
        return this.doc.assertRule(assertId, exprStr, error);
    }
    material(matId, props) {
        return this.doc.material(matId, props);
    }
    fieldSlot(slotId, options) {
        return this.doc.fieldSlot(slotId, options);
    }
    field_slot(slotId, options) {
        return this.doc.fieldSlot(slotId, options);
    }
    chart(chartId, options) {
        return this.doc.chart(chartId, options);
    }
    chartXY(chartId = 'c_xy') {
        return this.doc.chartXY(chartId);
    }
    chart_xy(chartId = 'c_xy') {
        return this.doc.chartXY(chartId);
    }
    sketch(sketchId, options) {
        return this.doc.sketch(sketchId, options);
    }
    surface(surfaceId, options) {
        return this.doc.surface(surfaceId, options);
    }
    curve(curveId, options) {
        return this.doc.curve(curveId, options);
    }
    curve3d(curveId, options) {
        return this.doc.curve(curveId, options);
    }
    curve_3d(curveId, options) {
        return this.doc.curve(curveId, options);
    }
    point(pointId, options) {
        return this.doc.point(pointId, options);
    }
    region(regionId) {
        return this.doc.region(regionId);
    }
    brep(brepId, options) {
        return this.doc.brep(brepId, options);
    }
    implicit(implicitId, options) {
        return this.doc.implicit(implicitId, options);
    }
    csg(csgId) {
        return this.doc.csg(csgId);
    }
    repeat(repeatId, options) {
        return this.doc.repeat(repeatId, options);
    }
    compose(composeId) {
        return this.doc.compose(composeId);
    }
    transform(transformId, options) {
        return this.doc.transform(transformId, options);
    }
    bodyAssert(assertId, exprStr, error) {
        return this.doc.bodyAssert(assertId, exprStr, error);
    }
    body_assert(assertId, exprStr, error) {
        return this.doc.bodyAssert(assertId, exprStr, error);
    }
    probe(probeId, options) {
        return this.doc.probe(probeId, options);
    }
    raw(xmlFragment) {
        return this.doc.raw(xmlFragment);
    }
    rawBody(xmlFragment) {
        return this.doc.raw(xmlFragment);
    }
    raw_body(xmlFragment) {
        return this.doc.raw(xmlFragment);
    }
    exportTessellate(target, options) {
        return this.doc.exportTessellate(target, options);
    }
    export_tessellate(target, options) {
        return this.doc.exportTessellate(target, options);
    }
    exportStep(target, schema = 'AP214') {
        return this.doc.exportStep(target, schema);
    }
    export_step(target, schema = 'AP214') {
        return this.doc.exportStep(target, schema);
    }
    exportStl(target, options) {
        return this.doc.exportStl(target, options);
    }
    export_stl(target, options) {
        return this.doc.exportStl(target, options);
    }
    sectionView(id, options) {
        return this.doc.sectionView(id, options);
    }
    section_view(id, options) {
        return this.doc.sectionView(id, options);
    }
    toCDML() {
        return this.doc.toCDML();
    }
    to_cdml() {
        return this.doc.toCDML();
    }
    evaluate(importsMap) {
        return this.doc.evaluate(importsMap);
    }
}
export class MaterialBuilder extends _DocChainBase {
    doc;
    id;
    props = [];
    constructor(doc, matId, props) {
        super();
        this.doc = doc;
        this.id = matId;
        if (props) {
            for (const [name, val] of Object.entries(props)) {
                if (Array.isArray(val) && val.length >= 2) {
                    this.prop(name, val[0], val[1]);
                }
                else if (typeof val === 'object' && val !== null && 'value' in val) {
                    this.prop(name, val.value, val.unit);
                }
                else {
                    this.prop(name, val);
                }
            }
        }
    }
    prop(name, value, unit) {
        const attrs = [fmtAttr('name', name), fmtAttr('value', value)];
        if (unit !== undefined)
            attrs.push(fmtAttr('unit', unit));
        this.props.push(`<prop ${attrs.join(' ')}/>`);
        return this;
    }
    toXml() {
        if (this.props.length === 0) {
            return `    <material ${fmtAttr('id', this.id)}/>`;
        }
        return [`    <material ${fmtAttr('id', this.id)}>`, ...this.props.map((p) => `      ${p}`), `    </material>`].join('\n');
    }
}
export class ChartBuilder extends _DocChainBase {
    doc;
    id;
    maxIter;
    vars = [];
    constraints = [];
    constructor(doc, chartId, maxIter) {
        super();
        this.doc = doc;
        this.id = chartId;
        this.maxIter = maxIter;
    }
    vec3(varId, x = 0, y = 0, z = 0, options) {
        const attrs = [fmtAttr('id', varId), fmtAttr('x', x), fmtAttr('y', y), fmtAttr('z', z)];
        if (options?.fixed !== undefined)
            attrs.push(fmtAttr('fixed', fmtBool(options.fixed)));
        this.vars.push(`<vec3 ${attrs.join(' ')}/>`);
        return this;
    }
    residual(resId, exprStr) {
        this.constraints.push(`<residual ${fmtAttr('id', resId)} ${fmtAttr('expr', exprStr)}/>`);
        return this;
    }
    plane(options) {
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
    toXml() {
        const attrs = [fmtAttr('id', this.id)];
        if (this.maxIter !== undefined)
            attrs.push(fmtAttr('max-iter', this.maxIter));
        const lines = [`    <chart ${attrs.join(' ')}>`];
        if (this.vars.length > 0) {
            lines.push('      <vars>');
            for (const v of this.vars)
                lines.push(`        ${v}`);
            lines.push('      </vars>');
        }
        if (this.constraints.length > 0) {
            lines.push('      <constraints>');
            for (const c of this.constraints)
                lines.push(`        ${c}`);
            lines.push('      </constraints>');
        }
        lines.push('    </chart>');
        return lines.join('\n');
    }
}
export class WireBuilder extends _DocChainBase {
    sketchBuilder;
    doc;
    id;
    role;
    closed;
    segments = [];
    constructor(sketchBuilder, wireId, role, closed = true) {
        super();
        this.sketchBuilder = sketchBuilder;
        this.doc = sketchBuilder.doc;
        this.id = wireId;
        this.role = role;
        this.closed = closed;
    }
    curve(curveId, options) {
        if ('ctrl' in options || 'knots' in options) {
            const opts = options;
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
        return this.doc.curve(curveId, options);
    }
    nurbsCurve(curveId, options) {
        return this.curve(curveId, options);
    }
    nurbs_curve(curveId, options) {
        return this.curve(curveId, options);
    }
    paramCurve(curveId, options) {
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
    param_curve(curveId, options) {
        return this.paramCurve(curveId, options);
    }
    line(p0, p1, id) {
        const p0Str = Array.isArray(p0) ? `${p0[0]}, ${p0[1]}` : p0;
        const attrs = [];
        if (id !== undefined)
            attrs.push(fmtAttr('id', id));
        attrs.push(fmtAttr('p0', p0Str));
        if (p1 !== undefined) {
            const p1Str = Array.isArray(p1) ? `${p1[0]}, ${p1[1]}` : p1;
            attrs.push(fmtAttr('p1', p1Str));
        }
        this.segments.push(`<line ${attrs.join(' ')}/>`);
        return this;
    }
    // Forward SketchBuilder methods so multi-wire chaining stays inside the sketch
    point2d(varId, u = 0, v = 0, options) {
        return this.sketchBuilder.point2d(varId, u, v, options);
    }
    scalar(varId, value = 0, options) {
        return this.sketchBuilder.scalar(varId, value, options);
    }
    wire(wireId, options) {
        return this.sketchBuilder.wire(wireId, options);
    }
    rectWire(wireId, options) {
        return this.sketchBuilder.rectWire(wireId, options);
    }
    rect_wire(wireId, options) {
        return this.sketchBuilder.rectWire(wireId, options);
    }
    circleWire(wireId, options) {
        return this.sketchBuilder.circleWire(wireId, options);
    }
    circle_wire(wireId, options) {
        return this.sketchBuilder.circleWire(wireId, options);
    }
    residual(resId, exprStr) {
        return this.sketchBuilder.residual(resId, exprStr);
    }
    toXml() {
        const attrs = [fmtAttr('id', this.id), fmtAttr('closed', fmtBool(this.closed))];
        if (this.role !== undefined)
            attrs.push(fmtAttr('role', this.role));
        if (this.segments.length === 0)
            return `<wire ${attrs.join(' ')}/>`;
        return [`<wire ${attrs.join(' ')}>`, ...this.segments.map((s) => `  ${s}`), `</wire>`].join('\n');
    }
}
export class SketchBuilder extends _DocChainBase {
    doc;
    id;
    chartId;
    maxIter;
    vars = [];
    wires = [];
    constraints = [];
    activeWire = null;
    constructor(doc, sketchId, chartId = 'c_xy', maxIter = 100) {
        super();
        this.doc = doc;
        this.id = sketchId;
        this.chartId = chartId;
        this.maxIter = maxIter;
    }
    point2d(varId, u = 0, v = 0, options) {
        const attrs = [fmtAttr('id', varId), fmtAttr('u', u), fmtAttr('v', v)];
        if (options?.fixed !== undefined)
            attrs.push(fmtAttr('fixed', fmtBool(options.fixed)));
        this.vars.push(`<point2d ${attrs.join(' ')}/>`);
        return this;
    }
    scalar(varId, value = 0, options) {
        const attrs = [fmtAttr('id', varId), fmtAttr('value', value)];
        if (options?.fixed !== undefined)
            attrs.push(fmtAttr('fixed', fmtBool(options.fixed)));
        this.vars.push(`<scalar ${attrs.join(' ')}/>`);
        return this;
    }
    wire(wireId, options) {
        const wb = new WireBuilder(this, wireId, options?.role ?? 'outer', options?.closed ?? true);
        this.wires.push(wb);
        this.activeWire = wb;
        return wb;
    }
    rectWire(wireId, options) {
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
        this.wires.push(`<wire ${fmtAttr('id', wireId)} closed="true" ${fmtAttr('role', role)}>` +
            `<line p0="${p0}"/><line p0="${p1}"/><line p0="${p2}"/><line p0="${p3}"/>` +
            `</wire>`);
        return this;
    }
    rect_wire(wireId, options) {
        return this.rectWire(wireId, options);
    }
    circleWire(wireId, options) {
        const r = `(${options.radius})`;
        const cx = `(${options.cx ?? 0.0})`;
        const cy = `(${options.cy ?? 0.0})`;
        const role = options.role ?? 'outer';
        const uExpr = `${cx} + ${r} * cos(2 * PI * t)`;
        const vExpr = `${cy} + ${r} * sin(2 * PI * t)`;
        this.wires.push(`<wire ${fmtAttr('id', wireId)} closed="true" ${fmtAttr('role', role)}>` +
            `<param-curve id="c_${wireId}" param="t" domain="0 1" ${fmtAttr('u-expr', uExpr)} ${fmtAttr('v-expr', vExpr)}/>` +
            `</wire>`);
        return this;
    }
    circle_wire(wireId, options) {
        return this.circleWire(wireId, options);
    }
    nurbsCurve(curveId, options) {
        const wb = new WireBuilder(this, options.wireId ?? options.wire_id ?? `w_${curveId}`, options.role ?? 'outer', options.closed ?? true);
        wb.curve(curveId, options);
        this.wires.push(wb);
        this.activeWire = wb;
        return this;
    }
    nurbs_curve(curveId, options) {
        return this.nurbsCurve(curveId, options);
    }
    paramCurve(curveId, options) {
        const wb = new WireBuilder(this, options.wireId ?? options.wire_id ?? `w_${curveId}`, options.role ?? 'outer', options.closed ?? true);
        wb.paramCurve(curveId, options);
        this.wires.push(wb);
        this.activeWire = wb;
        return this;
    }
    param_curve(curveId, options) {
        return this.paramCurve(curveId, options);
    }
    line(p0, p1, options) {
        const wb = this.wire(options?.wireId ?? options?.wire_id ?? `w_line_${this.wires.length + 1}`, {
            role: options?.role ?? 'outer',
            closed: options?.closed ?? true,
        });
        wb.line(p0, p1, options?.id);
        return this;
    }
    residual(resId, exprStr) {
        this.constraints.push(`<residual ${fmtAttr('id', resId)} ${fmtAttr('expr', exprStr)}/>`);
        return this;
    }
    toXml() {
        const lines = [`    <sketch ${fmtAttr('id', this.id)} ${fmtAttr('chart', this.chartId)} ${fmtAttr('max-iter', this.maxIter)}>`];
        if (this.vars.length > 0) {
            lines.push('      <vars>');
            for (const v of this.vars)
                lines.push(`        ${v}`);
            lines.push('      </vars>');
        }
        for (const w of this.wires) {
            const wXml = typeof w === 'string' ? w : w.toXml();
            for (const wl of wXml.split('\n'))
                lines.push(`      ${wl}`);
        }
        if (this.constraints.length > 0) {
            lines.push('      <constraints>');
            for (const c of this.constraints)
                lines.push(`        ${c}`);
            lines.push('      </constraints>');
        }
        lines.push('    </sketch>');
        return lines.join('\n');
    }
}
export class RegionBuilder extends _DocChainBase {
    doc;
    id;
    groups = [];
    constructor(doc, regionId) {
        super();
        this.doc = doc;
        this.id = regionId;
    }
    andGroup() {
        this.groups.push({ tag: 'and', items: [] });
        return this;
    }
    and_group() {
        return this.andGroup();
    }
    orGroup() {
        this.groups.push({ tag: 'or', items: [] });
        return this;
    }
    or_group() {
        return this.orGroup();
    }
    ineq(ineqId, exprStr, options) {
        if (this.groups.length === 0)
            this.groups.push({ tag: 'and', items: [] });
        const attrs = [fmtAttr('id', ineqId)];
        if (options?.surface !== undefined)
            attrs.push(fmtAttr('surface', options.surface));
        attrs.push(fmtAttr('sense', options?.sense ?? '-'));
        this.groups[this.groups.length - 1].items.push(`<ineq ${attrs.join(' ')}>${exprStr}</ineq>`);
        return this;
    }
    toXml() {
        const lines = [`    <region ${fmtAttr('id', this.id)}>`];
        for (const grp of this.groups) {
            lines.push(`      <${grp.tag}>`);
            for (const it of grp.items)
                lines.push(`        ${it}`);
            lines.push(`      </${grp.tag}>`);
        }
        lines.push('    </region>');
        return lines.join('\n');
    }
}
class _BrepOpBase extends _DocChainBase {
    sweep(opId, options) {
        return this.brepBuilder.sweep(opId, options);
    }
    sweepExtrude(opId, options) {
        return this.brepBuilder.sweepExtrude(opId, options);
    }
    sweep_extrude(opId, options) {
        return this.brepBuilder.sweepExtrude(opId, options);
    }
    loft(opId, options) {
        return this.brepBuilder.loft(opId, options);
    }
    solidExtrude(opId, options) {
        return this.brepBuilder.solidExtrude(opId, options);
    }
    solid_extrude(opId, options) {
        return this.brepBuilder.solidExtrude(opId, options);
    }
    extrude(opId, options) {
        return this.brepBuilder.solidExtrude(opId, options);
    }
    solidRevolve(opId, options) {
        return this.brepBuilder.solidRevolve(opId, options);
    }
    solid_revolve(opId, options) {
        return this.brepBuilder.solidRevolve(opId, options);
    }
    revolve(opId, options) {
        return this.brepBuilder.solidRevolve(opId, options);
    }
    fillet(opId, options) {
        return this.brepBuilder.fillet(opId, options);
    }
}
export class SweepBuilder extends _BrepOpBase {
    brepBuilder;
    doc;
    id;
    sketchId;
    wireId;
    wires;
    path;
    frame;
    up;
    continuity;
    capEnds;
    stations;
    trajectorySteps = [];
    sections = [];
    twistNode;
    constructor(brepBuilder, opId, options) {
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
    translate(options) {
        const attrs = [];
        const xe = options.xExpr ?? options.x_expr;
        const ye = options.yExpr ?? options.y_expr;
        const ze = options.zExpr ?? options.z_expr;
        if (xe !== undefined)
            attrs.push(fmtAttr('x-expr', xe));
        else if (options.x !== undefined)
            attrs.push(fmtAttr('x', options.x));
        if (ye !== undefined)
            attrs.push(fmtAttr('y-expr', ye));
        else if (options.y !== undefined)
            attrs.push(fmtAttr('y', options.y));
        if (ze !== undefined)
            attrs.push(fmtAttr('z-expr', ze));
        else if (options.z !== undefined)
            attrs.push(fmtAttr('z', options.z));
        this.trajectorySteps.push(`<translate ${attrs.join(' ')}/>`);
        return this;
    }
    rotate(options) {
        const attrs = [fmtAttr('axis', fmtVec3(options.axis))];
        const ae = options.angleExpr ?? options.angle_expr;
        if (ae !== undefined)
            attrs.push(fmtAttr('angle-expr', ae));
        else if (options.angle !== undefined)
            attrs.push(fmtAttr('angle', options.angle));
        this.trajectorySteps.push(`<rotate ${attrs.join(' ')}/>`);
        return this;
    }
    scale(options) {
        const attrs = [];
        const se = options.sExpr ?? options.s_expr;
        const xe = options.xExpr ?? options.x_expr;
        const ye = options.yExpr ?? options.y_expr;
        const ze = options.zExpr ?? options.z_expr;
        if (se !== undefined)
            attrs.push(fmtAttr('s-expr', se));
        else if (options.s !== undefined)
            attrs.push(fmtAttr('s', options.s));
        if (xe !== undefined)
            attrs.push(fmtAttr('x-expr', xe));
        else if (options.x !== undefined)
            attrs.push(fmtAttr('x', options.x));
        if (ye !== undefined)
            attrs.push(fmtAttr('y-expr', ye));
        else if (options.y !== undefined)
            attrs.push(fmtAttr('y', options.y));
        if (ze !== undefined)
            attrs.push(fmtAttr('z-expr', ze));
        else if (options.z !== undefined)
            attrs.push(fmtAttr('z', options.z));
        this.trajectorySteps.push(`<scale ${attrs.join(' ')}/>`);
        return this;
    }
    twist(options) {
        const ae = options.angleExpr ?? options.angle_expr;
        const attrs = [];
        if (ae !== undefined)
            attrs.push(fmtAttr('angle-expr', ae));
        else if (options.angle !== undefined)
            attrs.push(fmtAttr('angle', options.angle));
        this.twistNode = `<twist ${attrs.join(' ')}/>`;
        return this;
    }
    section(v, options) {
        const attrs = [fmtAttr('v', v)];
        if (options.wire !== undefined)
            attrs.push(fmtAttr('wire', options.wire));
        if (options.sketch !== undefined)
            attrs.push(fmtAttr('sketch', options.sketch));
        this.sections.push(`<section ${attrs.join(' ')}/>`);
        return this;
    }
    toXml() {
        const attrs = [fmtAttr('id', this.id)];
        if (this.sketchId !== undefined)
            attrs.push(fmtAttr('sketch', this.sketchId));
        if (this.wireId !== undefined)
            attrs.push(fmtAttr('wire', this.wireId));
        if (this.wires !== undefined)
            attrs.push(fmtAttr('wires', this.wires));
        if (this.path !== undefined)
            attrs.push(fmtAttr('path', this.path));
        if (this.frame !== undefined)
            attrs.push(fmtAttr('frame', this.frame));
        if (this.up !== undefined)
            attrs.push(fmtAttr('up', this.up));
        if (this.continuity !== undefined)
            attrs.push(fmtAttr('continuity', this.continuity));
        attrs.push(fmtAttr('cap-ends', fmtBool(this.capEnds)));
        if (this.stations !== undefined && this.trajectorySteps.length === 0) {
            attrs.push(fmtAttr('stations', this.stations));
        }
        const lines = [`<sweep ${attrs.join(' ')}>`];
        if (this.trajectorySteps.length > 0) {
            const tAttr = this.stations !== undefined ? ` ${fmtAttr('stations', this.stations)}` : '';
            lines.push(`  <trajectory${tAttr}>`);
            for (const s of this.trajectorySteps)
                lines.push(`    ${s}`);
            lines.push('  </trajectory>');
        }
        if (this.twistNode)
            lines.push(`  ${this.twistNode}`);
        for (const sec of this.sections)
            lines.push(`  ${sec}`);
        lines.push('</sweep>');
        return lines.join('\n');
    }
}
export class LoftBuilder extends _BrepOpBase {
    brepBuilder;
    doc;
    id;
    continuity;
    capEnds;
    stations;
    sections = [];
    constructor(brepBuilder, opId, options) {
        super();
        this.brepBuilder = brepBuilder;
        this.doc = brepBuilder.doc;
        this.id = opId;
        this.continuity = options?.continuity ?? 'G1';
        this.capEnds = options?.capEnds ?? options?.cap_ends ?? true;
        this.stations = options?.stations;
    }
    section(v, options) {
        const attrs = [fmtAttr('v', v)];
        if (options.wire !== undefined)
            attrs.push(fmtAttr('wire', options.wire));
        if (options.sketch !== undefined)
            attrs.push(fmtAttr('sketch', options.sketch));
        this.sections.push(`<section ${attrs.join(' ')}/>`);
        return this;
    }
    toXml() {
        const attrs = [
            fmtAttr('id', this.id),
            fmtAttr('continuity', this.continuity),
            fmtAttr('cap-ends', fmtBool(this.capEnds)),
        ];
        if (this.stations !== undefined)
            attrs.push(fmtAttr('stations', this.stations));
        return [`<loft ${attrs.join(' ')}>`, ...this.sections.map((s) => `  ${s}`), `</loft>`].join('\n');
    }
}
export class BrepBuilder extends _DocChainBase {
    doc;
    id;
    materialName;
    regionName;
    operations = [];
    constructor(doc, brepId, material, region) {
        super();
        this.doc = doc;
        this.id = brepId;
        this.materialName = material;
        this.regionName = region;
    }
    sweep(opId, options) {
        const sb = new SweepBuilder(this, opId, options);
        this.operations.push(sb);
        return sb;
    }
    sweepExtrude(opId, options) {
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
            if (typeof options.scale === 'string')
                sb.scale({ sExpr: options.scale });
            else
                sb.scale({ s: options.scale });
        }
        if (options.twist !== undefined) {
            if (typeof options.twist === 'string')
                sb.twist({ angleExpr: options.twist });
            else
                sb.twist({ angle: options.twist });
        }
        this.operations.push(sb);
        return this;
    }
    sweep_extrude(opId, options) {
        return this.sweepExtrude(opId, options);
    }
    loft(opId, options) {
        const lb = new LoftBuilder(this, opId, options);
        this.operations.push(lb);
        return lb;
    }
    solidExtrude(opId, options) {
        const attrs = [];
        if (opId !== undefined)
            attrs.push(fmtAttr('id', opId));
        attrs.push(fmtAttr('sketch', options.sketch), fmtAttr('distance', options.distance), fmtAttr('direction', fmtVec3(options.direction ?? 'vec3(0, 0, 1)')));
        this.operations.push(`<solid_extrude ${attrs.join(' ')}/>`);
        return this;
    }
    solid_extrude(opId, options) {
        return this.solidExtrude(opId, options);
    }
    extrude(opId, options) {
        return this.solidExtrude(opId, options);
    }
    solidRevolve(opId, options) {
        const orig = options.axisOrigin ?? options.axis_origin ?? 'vec3(0, 0, 0)';
        const dir = options.axisDirection ?? options.axis_direction ?? 'vec3(0, 1, 0)';
        const attrs = [];
        if (opId !== undefined)
            attrs.push(fmtAttr('id', opId));
        attrs.push(fmtAttr('sketch', options.sketch), fmtAttr('axis_origin', fmtVec3(orig)), fmtAttr('axis_direction', fmtVec3(dir)), fmtAttr('angle', options.angle ?? 360.0));
        this.operations.push(`<solid_revolve ${attrs.join(' ')}/>`);
        return this;
    }
    solid_revolve(opId, options) {
        return this.solidRevolve(opId, options);
    }
    revolve(opId, options) {
        return this.solidRevolve(opId, options);
    }
    fillet(opId, options) {
        const ep = options.edgePredicate ?? options.edge_predicate ?? '';
        const rExpr = options.radiusExpr ?? options.radius_expr;
        const attrs = [fmtAttr('id', opId), fmtAttr('edge-predicate', ep)];
        if (rExpr !== undefined) {
            attrs.push(fmtAttr('radius-expr', rExpr));
        }
        else if (options.radius !== undefined) {
            if (typeof options.radius === 'string' && !isSimpleNumber(options.radius)) {
                attrs.push(fmtAttr('radius-expr', options.radius));
            }
            else {
                attrs.push(fmtAttr('radius', options.radius));
            }
        }
        this.operations.push(`<fillet ${attrs.join(' ')}/>`);
        return this;
    }
    toXml() {
        const attrs = [fmtAttr('id', this.id)];
        if (this.materialName)
            attrs.push(fmtAttr('material', this.materialName));
        if (this.regionName)
            attrs.push(fmtAttr('region', this.regionName));
        const lines = [`    <brep ${attrs.join(' ')}>`];
        for (const op of this.operations) {
            const opXml = typeof op === 'string' ? op : op.toXml();
            for (const ln of opXml.split('\n'))
                lines.push(`      ${ln}`);
        }
        lines.push('    </brep>');
        return lines.join('\n');
    }
}
export class ImplicitBuilder extends _DocChainBase {
    doc;
    id;
    regionName;
    domainNode;
    defs = [];
    fieldNode;
    constructor(doc, implicitId, region) {
        super();
        this.doc = doc;
        this.id = implicitId;
        this.regionName = region;
    }
    domain(xmin, xmax, ymin, ymax, zmin, zmax, options) {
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
        if (depth !== undefined)
            attrs.push(fmtAttr('octree-depth', depth));
        if (qef !== undefined)
            attrs.push(fmtAttr('qef-reg', qef));
        this.domainNode = `<domain ${attrs.join(' ')}/>`;
        return this;
    }
    define(name, exprStr) {
        this.defs.push(`<def ${fmtAttr('name', name)} ${fmtAttr('expr', exprStr)}/>`);
        return this;
    }
    defVar(name, exprStr) {
        return this.define(name, exprStr);
    }
    def_var(name, exprStr) {
        return this.define(name, exprStr);
    }
    field(exprStr) {
        this.fieldNode = `<field ${fmtAttr('expr', exprStr)}/>`;
        return this;
    }
    toXml() {
        const attrs = [fmtAttr('id', this.id)];
        if (this.regionName)
            attrs.push(fmtAttr('region', this.regionName));
        const lines = [`    <implicit ${attrs.join(' ')}>`];
        if (this.domainNode)
            lines.push(`      ${this.domainNode}`);
        for (const d of this.defs)
            lines.push(`      ${d}`);
        if (this.fieldNode)
            lines.push(`      ${this.fieldNode}`);
        lines.push('    </implicit>');
        return lines.join('\n');
    }
}
export class CsgBuilder extends _DocChainBase {
    doc;
    id;
    operations = [];
    constructor(doc, csgId) {
        super();
        this.doc = doc;
        this.id = csgId;
    }
    boolean(opId, options) {
        const preserve = options.preserveBrepTags ?? options.preserve_brep_tags;
        const collar = options.collarTol ?? options.collar_tol;
        const attrs = [];
        if (opId !== undefined)
            attrs.push(fmtAttr('id', opId));
        attrs.push(fmtAttr('op', options.op), fmtAttr('left', options.left), fmtAttr('right', options.right));
        if (preserve !== undefined)
            attrs.push(fmtAttr('preserve-brep-tags', fmtBool(preserve)));
        if (collar !== undefined)
            attrs.push(fmtAttr('collar-tol', collar));
        this.operations.push(`<boolean ${attrs.join(' ')}/>`);
        return this;
    }
    union(opId, left, right, options) {
        return this.boolean(opId, { op: 'union', left, right, ...options });
    }
    subtract(opId, left, right, options) {
        return this.boolean(opId, { op: 'subtract', left, right, ...options });
    }
    intersect(opId, left, right, options) {
        return this.boolean(opId, { op: 'intersect', left, right, ...options });
    }
    toXml() {
        const lines = [`    <csg ${fmtAttr('id', this.id)}>`];
        for (const op of this.operations)
            lines.push(`      ${op}`);
        lines.push('    </csg>');
        return lines.join('\n');
    }
}
export class RepeatBuilder extends _DocChainBase {
    doc;
    id;
    count;
    ref;
    varName;
    transforms = [];
    constructor(doc, repeatId, count, ref, varName) {
        super();
        this.doc = doc;
        this.id = repeatId;
        this.count = count;
        this.ref = ref;
        this.varName = varName;
    }
    transform(optionsOrId, bodyOptions) {
        if (typeof optionsOrId === 'string' || optionsOrId === undefined) {
            return this.doc.transform(optionsOrId, bodyOptions);
        }
        const attrs = [];
        if (optionsOrId.translate !== undefined) {
            const tStr = Array.isArray(optionsOrId.translate) ? optionsOrId.translate.join(' ') : optionsOrId.translate;
            attrs.push(fmtAttr('translate', tStr));
        }
        if (optionsOrId.rotate !== undefined)
            attrs.push(fmtAttr('rotate', optionsOrId.rotate));
        if (optionsOrId.scale !== undefined) {
            const sStr = Array.isArray(optionsOrId.scale) ? optionsOrId.scale.join(' ') : String(optionsOrId.scale);
            attrs.push(fmtAttr('scale', sStr));
        }
        this.transforms.push(`<transform ${attrs.join(' ')}/>`);
        return this;
    }
    translate(x = 0, y = 0, z = 0) {
        return this.transform({ translate: `${x} ${y} ${z}` });
    }
    rotate(axis, angle) {
        return this.transform({ rotate: `${fmtVec3(axis)} ${angle}` });
    }
    scale(options) {
        if (typeof options === 'number' || typeof options === 'string') {
            return this.transform({ scale: options });
        }
        if (options.x !== undefined || options.y !== undefined || options.z !== undefined) {
            return this.transform({ scale: `${options.x ?? 1} ${options.y ?? 1} ${options.z ?? 1}` });
        }
        return this.transform({ scale: options.s ?? 1 });
    }
    toXml() {
        const attrs = [fmtAttr('id', this.id), fmtAttr('count', this.count), fmtAttr('ref', this.ref)];
        if (this.varName !== undefined)
            attrs.push(fmtAttr('var', this.varName));
        const lines = [`    <repeat ${attrs.join(' ')}>`];
        for (const t of this.transforms)
            lines.push(`      ${t}`);
        lines.push('    </repeat>');
        return lines.join('\n');
    }
}
export class ComposeBuilder extends _DocChainBase {
    doc;
    id;
    layers = [];
    constructor(doc, composeId) {
        super();
        this.doc = doc;
        this.id = composeId;
    }
    layer(options) {
        const attrs = [fmtAttr('ref', options.ref), fmtAttr('role', options.role ?? 'feature')];
        if (options.inside !== undefined)
            attrs.push(fmtAttr('inside', options.inside));
        if (options.outside !== undefined)
            attrs.push(fmtAttr('outside', options.outside));
        this.layers.push(`<layer ${attrs.join(' ')}/>`);
        return this;
    }
    toXml() {
        const lines = [`    <compose ${fmtAttr('id', this.id)}>`];
        for (const l of this.layers)
            lines.push(`      ${l}`);
        lines.push('    </compose>');
        return lines.join('\n');
    }
}
export class CdmlDocument extends _DocChainBase {
    doc = this;
    units;
    linearTol;
    linear_tol;
    angularTol;
    angular_tol;
    imports = [];
    varDefs = [];
    exprDefs = [];
    fieldSlotDefs = [];
    defs = [];
    charts = [];
    sketches = [];
    surfaces = [];
    curves = [];
    points = [];
    regions = [];
    breps = [];
    implicits = [];
    csgs = [];
    repeats = [];
    composes = [];
    transforms = [];
    assertions = [];
    probes = [];
    exports = [];
    rawElements = [];
    raw_elements = this.rawElements;
    bodyItems = [];
    body_items = this.bodyItems;
    activeChart = null;
    active_chart = null;
    activeSketch = null;
    active_sketch = null;
    activeRegion = null;
    active_region = null;
    activeBrep = null;
    active_brep = null;
    activeImplicit = null;
    active_implicit = null;
    activeCsg = null;
    active_csg = null;
    activeRepeat = null;
    active_repeat = null;
    activeCompose = null;
    active_compose = null;
    constructor(units = 'mm', linearTol = '1e-7', angularTol = '1e-11') {
        super();
        this.units = units;
        this.linearTol = linearTol;
        this.linear_tol = linearTol;
        this.angularTol = angularTol;
        this.angular_tol = angularTol;
    }
    importDoc(src, options) {
        const prefix = typeof options === 'string' ? options : options?.prefix;
        const select = typeof options === 'object' ? options.select : undefined;
        const attrs = [fmtAttr('src', src)];
        if (prefix)
            attrs.push(fmtAttr('prefix', prefix));
        if (select) {
            const selStr = Array.isArray(select) ? select.join(',') : select;
            attrs.push(fmtAttr('select', selStr));
        }
        this.imports.push(`    <import ${attrs.join(' ')}/>`);
        return this;
    }
    var(varId, value, options) {
        const attrs = [fmtAttr('id', varId), fmtAttr('value', value)];
        if (options?.min !== undefined)
            attrs.push(fmtAttr('min', options.min));
        if (options?.max !== undefined)
            attrs.push(fmtAttr('max', options.max));
        if (options?.step !== undefined)
            attrs.push(fmtAttr('step', options.step));
        const unit = options?.unit ?? 'mm';
        if (unit !== undefined)
            attrs.push(fmtAttr('unit', unit));
        if (options?.visibility !== undefined)
            attrs.push(fmtAttr('visibility', options.visibility));
        if (options?.public !== undefined)
            attrs.push(fmtAttr('public', fmtBool(options.public)));
        if (options?.private !== undefined)
            attrs.push(fmtAttr('private', fmtBool(options.private)));
        const node = `    <var ${attrs.join(' ')}/>`;
        this.varDefs.push(node);
        this.defs.push(node);
        return this;
    }
    expr(exprId, exprStr) {
        const node = `    <expr ${fmtAttr('id', exprId)} ${fmtAttr('expr', exprStr)}/>`;
        this.exprDefs.push(node);
        this.defs.push(node);
        return this;
    }
    assertRule(assertId, exprStr, error) {
        const attrs = [fmtAttr('id', assertId), fmtAttr('expr', exprStr)];
        if (error !== undefined)
            attrs.push(fmtAttr('error', error));
        const node = `    <assert ${attrs.join(' ')}/>`;
        this.defs.push(node);
        this.assertions.push(node);
        return this;
    }
    material(matId, props) {
        const mb = new MaterialBuilder(this, matId, props);
        this.defs.push(mb);
        return mb;
    }
    fieldSlot(slotId, options) {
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
    chart(chartId, options) {
        const cb = new ChartBuilder(this, chartId, options?.maxIter ?? options?.max_iter);
        this.charts.push(cb);
        this.bodyItems.push(cb);
        this.activeChart = cb;
        this.active_chart = cb;
        return cb;
    }
    chartXY(chartId = 'c_xy') {
        const cb = this.chart(chartId);
        cb.plane({ fixed: true });
        return cb;
    }
    sketch(sketchId, options) {
        const sb = new SketchBuilder(this, sketchId, options?.chart ?? 'c_xy', options?.maxIter ?? options?.max_iter ?? 100);
        this.sketches.push(sb);
        this.bodyItems.push(sb);
        this.activeSketch = sb;
        this.active_sketch = sb;
        return sb;
    }
    surface(surfaceId, options) {
        const attrs = [fmtAttr('id', surfaceId)];
        if (options.param !== undefined)
            attrs.push(fmtAttr('param', options.param));
        if (options.domain !== undefined)
            attrs.push(fmtAttr('domain', options.domain));
        const children = [];
        if (options.eq !== undefined)
            children.push(`      <eq>${options.eq}</eq>`);
        const xe = options.xExpr ?? options.x_expr;
        const ye = options.yExpr ?? options.y_expr;
        const ze = options.zExpr ?? options.z_expr;
        if (xe !== undefined)
            children.push(`      <x>${xe}</x>`);
        if (ye !== undefined)
            children.push(`      <y>${ye}</y>`);
        if (ze !== undefined)
            children.push(`      <z>${ze}</z>`);
        const node = children.length === 0
            ? `    <surface ${attrs.join(' ')}/>`
            : [`    <surface ${attrs.join(' ')}>`, ...children, `    </surface>`].join('\n');
        this.surfaces.push(node);
        this.bodyItems.push(node);
        return this;
    }
    curve(curveId, options) {
        const attrs = [fmtAttr('id', curveId), fmtAttr('param', options.param ?? 't')];
        const de = options.domainExpr ?? options.domain_expr;
        if (de !== undefined)
            attrs.push(fmtAttr('domain-expr', de));
        else if (options.domain !== undefined)
            attrs.push(fmtAttr('domain', options.domain));
        const xe = options.xExpr ?? options.x_expr;
        const ye = options.yExpr ?? options.y_expr;
        const ze = options.zExpr ?? options.z_expr;
        if (xe !== undefined)
            attrs.push(fmtAttr('x-expr', xe));
        if (ye !== undefined)
            attrs.push(fmtAttr('y-expr', ye));
        if (ze !== undefined)
            attrs.push(fmtAttr('z-expr', ze));
        let node;
        if (options.eq !== undefined) {
            const eqList = Array.isArray(options.eq) ? options.eq : [options.eq];
            node = [`    <curve ${attrs.join(' ')}>`, ...eqList.map((e) => `      <eq>${e}</eq>`), `    </curve>`].join('\n');
        }
        else {
            node = `    <curve ${attrs.join(' ')}/>`;
        }
        this.curves.push(node);
        this.bodyItems.push(node);
        return this;
    }
    point(pointId, options) {
        const attrs = [fmtAttr('id', pointId)];
        if (options.x !== undefined)
            attrs.push(fmtAttr('x', options.x));
        if (options.y !== undefined)
            attrs.push(fmtAttr('y', options.y));
        if (options.z !== undefined)
            attrs.push(fmtAttr('z', options.z));
        const children = [];
        if (options.eq !== undefined) {
            const eqList = Array.isArray(options.eq) ? options.eq : [options.eq];
            for (const e of eqList)
                children.push(`      <eq>${e}</eq>`);
        }
        if (options.hint !== undefined) {
            const hStr = Array.isArray(options.hint) ? options.hint.join(' ') : options.hint;
            children.push(`      <hint>${hStr}</hint>`);
        }
        const node = children.length === 0
            ? `    <point ${attrs.join(' ')}/>`
            : [`    <point ${attrs.join(' ')}>`, ...children, `    </point>`].join('\n');
        this.points.push(node);
        this.bodyItems.push(node);
        return this;
    }
    region(regionId) {
        const rb = new RegionBuilder(this, regionId);
        this.regions.push(rb);
        this.bodyItems.push(rb);
        this.activeRegion = rb;
        this.active_region = rb;
        return rb;
    }
    brep(brepId, options) {
        const bb = new BrepBuilder(this, brepId, options?.material, options?.region);
        this.breps.push(bb);
        this.bodyItems.push(bb);
        this.activeBrep = bb;
        this.active_brep = bb;
        return bb;
    }
    implicit(implicitId, options) {
        const ib = new ImplicitBuilder(this, implicitId, options?.region);
        this.implicits.push(ib);
        this.bodyItems.push(ib);
        this.activeImplicit = ib;
        this.active_implicit = ib;
        return ib;
    }
    csg(csgId) {
        const cb = new CsgBuilder(this, csgId);
        this.csgs.push(cb);
        this.bodyItems.push(cb);
        this.activeCsg = cb;
        this.active_csg = cb;
        return cb;
    }
    repeat(repeatId, options) {
        const rb = new RepeatBuilder(this, repeatId, options.count, options.ref, options.var);
        this.repeats.push(rb);
        this.bodyItems.push(rb);
        this.activeRepeat = rb;
        this.active_repeat = rb;
        return rb;
    }
    compose(composeId) {
        const cb = new ComposeBuilder(this, composeId);
        this.composes.push(cb);
        this.bodyItems.push(cb);
        this.activeCompose = cb;
        this.active_compose = cb;
        return cb;
    }
    transform(transformId, options) {
        const attrs = [];
        if (transformId !== undefined)
            attrs.push(fmtAttr('id', transformId));
        if (options?.ref !== undefined)
            attrs.push(fmtAttr('ref', options.ref));
        if (options?.translate !== undefined) {
            const tStr = Array.isArray(options.translate) ? options.translate.join(' ') : options.translate;
            attrs.push(fmtAttr('translate', tStr));
        }
        if (options?.rotate !== undefined)
            attrs.push(fmtAttr('rotate', options.rotate));
        if (options?.scale !== undefined) {
            const sStr = Array.isArray(options.scale) ? options.scale.join(' ') : String(options.scale);
            attrs.push(fmtAttr('scale', sStr));
        }
        const node = `    <transform ${attrs.join(' ')}/>`;
        this.transforms.push(node);
        this.bodyItems.push(node);
        return this;
    }
    bodyAssert(assertId, exprStr, error) {
        const attrs = [fmtAttr('id', assertId), fmtAttr('expr', exprStr)];
        if (error !== undefined)
            attrs.push(fmtAttr('error', error));
        const node = `    <assert ${attrs.join(' ')}/>`;
        this.assertions.push(node);
        this.bodyItems.push(node);
        return this;
    }
    probe(probeId, options) {
        const attrs = [fmtAttr('id', probeId), fmtAttr('type', options?.type ?? 'volume')];
        if (options?.target !== undefined)
            attrs.push(fmtAttr('target', options.target));
        const fp = options?.facePredicate ?? options?.face_predicate;
        const ep = options?.edgePredicate ?? options?.edge_predicate;
        if (fp !== undefined)
            attrs.push(fmtAttr('face-predicate', fp));
        if (ep !== undefined)
            attrs.push(fmtAttr('edge-predicate', ep));
        if (options?.quantity !== undefined)
            attrs.push(fmtAttr('quantity', options.quantity));
        if (options?.x !== undefined)
            attrs.push(fmtAttr('x', options.x));
        if (options?.y !== undefined)
            attrs.push(fmtAttr('y', options.y));
        if (options?.z !== undefined)
            attrs.push(fmtAttr('z', options.z));
        const node = `    <probe ${attrs.join(' ')}/>`;
        this.probes.push(node);
        this.bodyItems.push(node);
        return this;
    }
    raw(xmlFragment) {
        this.rawElements.push(xmlFragment);
        this.bodyItems.push(xmlFragment);
        return this;
    }
    exportTessellate(target, options) {
        const ct = options?.chordTol ?? options?.chord_tol ?? 0.02;
        const at = options?.angleTol ?? options?.angle_tol ?? 0.05;
        this.exports.push(`    <tessellate ${fmtAttr('target', target)} chord-tol="${ct}" angle-tol="${at}"/>`);
        return this;
    }
    exportStep(target, schema = 'AP214') {
        this.exports.push(`    <step ${fmtAttr('target', target)} ${fmtAttr('schema', schema)}/>`);
        return this;
    }
    exportStl(target, options) {
        const attrs = [fmtAttr('target', target)];
        if (options?.format !== undefined)
            attrs.push(fmtAttr('format', options.format));
        if (options?.binary !== undefined || options?.format === undefined) {
            attrs.push(fmtAttr('binary', fmtBool(options?.binary ?? true)));
        }
        this.exports.push(`    <stl ${attrs.join(' ')}/>`);
        return this;
    }
    sectionView(id, options) {
        const attrs = [fmtAttr('id', id)];
        if (options?.target)
            attrs.push(fmtAttr('target', options.target));
        if (options?.plane)
            attrs.push(fmtAttr('plane', options.plane));
        if (options?.offset !== undefined)
            attrs.push(fmtAttr('offset', String(options.offset)));
        if (options?.origin !== undefined) {
            const oStr = Array.isArray(options.origin) ? options.origin.join(' ') : options.origin;
            attrs.push(fmtAttr('origin', oStr));
        }
        if (options?.normal !== undefined) {
            const nStr = Array.isArray(options.normal) ? options.normal.join(' ') : options.normal;
            attrs.push(fmtAttr('normal', nStr));
        }
        if (options?.hatchSpacing !== undefined)
            attrs.push(fmtAttr('hatch-spacing', String(options.hatchSpacing)));
        if (options?.hatchAngle !== undefined)
            attrs.push(fmtAttr('hatch-angle', String(options.hatchAngle)));
        if (options?.background !== undefined)
            attrs.push(fmtAttr('background', fmtBool(options.background)));
        this.exports.push(`    <section-view ${attrs.join(' ')}/>`);
        return this;
    }
    toCDML() {
        const lines = [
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
        const emittedRaw = new Set();
        for (const item of this.bodyItems) {
            if (typeof item === 'string') {
                if (this.rawElements.includes(item))
                    emittedRaw.add(item);
                for (const ln of item.split('\n')) {
                    lines.push(ln.startsWith('  ') ? ln : `    ${ln}`);
                }
            }
            else {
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
    async evaluate(importsMap) {
        return evalCDML(this.toCDML(), importsMap);
    }
}
export function cdml(units = 'mm', linearTol = '1e-7', angularTol = '1e-11') {
    return new CdmlDocument(units, linearTol, angularTol);
}
/**
 * Universal CDML Evaluator.
 * Evaluates CDML v1.0 XML strings natively in Node.js via WebAssembly.
 */
export async function evalCDML(xmlString, importsMap, exportOpts) {
    const effectiveImports = exportOpts?.importsMap ?? importsMap;
    const globalAny = globalThis;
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
async function instantiateNodeCdmlWasm() {
    const urlMod = await Function('return import("node:url")')();
    const pathMod = await Function('return import("node:path")')();
    const fsMod = await Function('return import("node:fs")')();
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
    const wasmPath = candidates.find((p) => fsMod.existsSync(p));
    if (!wasmPath)
        return { instance: null, memory: null };
    const wasmBytes = fsMod.readFileSync(wasmPath);
    const wasmModule = await WebAssembly.compile(wasmBytes);
    const mem = new WebAssembly.Memory({ initial: 128, maximum: 4096, shared: true });
    const importObj = {
        env: { memory: mem },
        opencad: {
            field_alloc: () => 0,
            field_eval_scalar: () => 0.0,
            field_eval_vec3: () => { },
            cmd_write: () => { },
        },
    };
    try {
        const instance = await WebAssembly.instantiate(wasmModule, importObj);
        return { instance, memory: mem };
    }
    catch {
        const unsharedMem = new WebAssembly.Memory({ initial: 128, maximum: 4096, shared: false });
        const instance = await WebAssembly.instantiate(wasmModule, {
            ...importObj,
            env: { memory: unsharedMem },
        });
        return { instance, memory: unsharedMem };
    }
}
export async function exportCDML(xmlString, options) {
    return evalCDML(xmlString, options.importsMap, options);
}
/**
 * Headlessly evaluate a CDML document and render an orthographic/isometric view via `a3drlib`
 * purely inside Zig/WASM (PNG, PPM, BMP raster or layered SVG, DXF vector) with zero browser dependency.
 */
export async function renderCDML(xmlString, options) {
    const view = options.view ?? 'iso';
    const viewPresetMap = { front: 0, top: 1, right: 2, iso: 3 };
    const presetId = viewPresetMap[view] ?? 3;
    const globalAny = globalThis;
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
    const api = instance.exports;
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
        if (ptr && len > 0)
            outBytes = new Uint8Array(memory.buffer, ptr, len).slice();
    }
    else {
        const width = Math.max(64, Math.min(4096, Math.round(options.width ?? 1024)));
        const height = Math.max(64, Math.min(4096, Math.round(options.height ?? 768)));
        const fmtId = options.format === 'ppm' ? 0 : options.format === 'bmp' ? 1 : 2;
        const flags = (includeHidden ? 0x01 : 0) |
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
        if (ptr && len > 0)
            outBytes = new Uint8Array(memory.buffer, ptr, len).slice();
    }
    const boundaryEdgeCount = typeof api.hlr_get_last_boundary_edge_count === 'function'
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
export async function exportSectionCDML(xmlString, options = {}) {
    const format = options.format ?? 'svg';
    const emptyRes = (status, diagnostic) => ({
        status,
        diagnostic,
        format,
        svg: '',
        dxf: '',
        sectionViews: [],
        vertexCount: 0,
        triangleCount: 0,
    });
    const globalAny = globalThis;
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
    const api = instance.exports;
    const dec = new TextDecoder();
    let sectionViews = [];
    if (typeof api.cdml_get_section_view_json_ptr === 'function' && typeof api.cdml_get_section_view_json_len === 'function') {
        const jPtr = Number(api.cdml_get_section_view_json_ptr());
        const jLen = Number(api.cdml_get_section_view_json_len());
        if (jPtr && jLen > 0) {
            try {
                sectionViews = JSON.parse(dec.decode(new Uint8Array(memory.buffer, jPtr, jLen).slice()));
            }
            catch {
                sectionViews = [];
            }
        }
    }
    let origin = [0, 0, 0];
    let normal = [0, 0, 1];
    let hatchSpacing = options.hatchSpacing ?? 2.0;
    let hatchAngle = options.hatchAngle ?? 45.0;
    let includeBg = options.background ?? true;
    if (!options.plane && !options.origin && !options.normal && sectionViews.length > 0) {
        const first = sectionViews[0];
        origin = first.origin;
        normal = first.normal;
        if (options.hatchSpacing === undefined)
            hatchSpacing = first.hatch_spacing;
        if (options.hatchAngle === undefined)
            hatchAngle = first.hatch_angle;
        if (options.background === undefined)
            includeBg = first.include_background;
    }
    else {
        if (options.plane === 'XZ')
            normal = [0, 1, 0];
        else if (options.plane === 'YZ')
            normal = [1, 0, 0];
        if (options.normal)
            normal = options.normal;
        if (options.origin) {
            origin = options.origin;
        }
        else if (options.offset !== undefined) {
            const len = Math.hypot(normal[0], normal[1], normal[2]) || 1;
            origin = [
                (normal[0] / len) * options.offset,
                (normal[1] / len) * options.offset,
                (normal[2] / len) * options.offset,
            ];
        }
    }
    const st = format === 'dxf'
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
function runWasmInstance(instance, mem, xmlString, importsMap, exportOpts) {
    const api = instance.exports;
    api.kernel_init();
    const enc = new TextEncoder();
    const dec = new TextDecoder();
    let scratchCursor = 0x300000;
    const writeStr = (s) => {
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
    const bbox = [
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
        }
        else if (exportOpts.format === 'step') {
            if (Number(api.get_step_len()) === 0) {
                api.solid_export_step(fullHandle);
            }
        }
    }
    const probes = new Map();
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
//# sourceMappingURL=cdml.js.map