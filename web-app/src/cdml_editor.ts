/**
 * @file cdml_editor.ts
 * CDML v1.1 CodeMirror 6 Linter, Quick-Fix / Auto-Correct, Formatter, and Autocomplete.
 */

import { linter, lintGutter, type Diagnostic } from '@codemirror/lint';
import { autocompletion, type Completion, type CompletionContext, type CompletionResult } from '@codemirror/autocomplete';
import { keymap, type EditorView } from '@codemirror/view';

const VALID_TAGS = new Set([
  'cdml', 'imports', 'import', 'defs', 'var', 'expr', 'assert', 'material', 'prop',
  'field-slot', 'variant-set', 'variant', 'body', 'chart', 'vars', 'vec3',
  'constraints', 'residual', 'sketch', 'point2d', 'scalar', 'wire', 'curve',
  'param-curve', 'line', 'polyline', 'surface', 'point', 'region', 'and', 'or',
  'ineq', 'eq', 'hint', 'brep', 'sweep', 'trajectory', 'translate', 'rotate',
  'scale', 'twist', 'loft', 'section', 'solid_extrude', 'solid_revolve', 'fillet',
  'implicit', 'domain', 'def', 'field', 'csg', 'boolean', 'repeat', 'compose',
  'layer', 'transform', 'probe', 'exports', 'tessellate', 'step', 'stl',
]);

const BUILTIN_CHARTS = new Set(['XY', 'XZ', 'YZ']);

const TAG_SNIPPETS: Completion[] = [
  { label: 'var', type: 'keyword', detail: 'Parameter slider', apply: 'var id="W" value="40" min="10" max="100" unit="mm"/>' },
  { label: 'expr', type: 'keyword', detail: 'Derived formula', apply: 'expr id="half_w" expr="W / 2"/>' },
  { label: 'assert', type: 'keyword', detail: 'Design invariant', apply: 'assert id="check_ok" expr="W/2 gt R + 2" error="Clearance violated"/>' },
  { label: 'variant-set', type: 'keyword', detail: 'Discrete config', apply: 'variant-set id="size" select="M6">\n    <variant name="M4"><var id="d" value="4.5"/></variant>\n    <variant name="M6"><var id="d" value="6.6"/></variant>\n  </variant-set>' },
  { label: 'import', type: 'keyword', detail: 'External CDML/STL/DXF/STEP', apply: 'import src="asset.dxf" format="dxf" as="profile" units="mm"/>' },
  { label: 'chart', type: 'keyword', detail: 'Offset datum plane', apply: 'chart id="ch_top" base="XY" offset="0 0 H"/>' },
  { label: 'sketch', type: 'keyword', detail: '2D profile on chart', apply: 'sketch id="sk1" chart="XY">\n    <wire id="w_out" closed="true" role="outer">\n      <polyline pts="-W/2 -H/2; W/2 -H/2; W/2 H/2; -W/2 H/2"/>\n    </wire>\n  </sketch>' },
  { label: 'wire', type: 'keyword', detail: 'Closed loop (outer/hole)', apply: 'wire id="w1" closed="true" role="outer">' },
  { label: 'polyline', type: 'keyword', detail: 'Inline fixed polygon', apply: 'polyline pts="-W/2 -H/2; W/2 -H/2; W/2 H/2; -W/2 H/2"/>' },
  { label: 'param-curve', type: 'keyword', detail: 'Parametric 2D curve', apply: 'param-curve id="c1" param="t" domain="0 1" u-expr="R*cos(2*pi*t)" v-expr="R*sin(2*pi*t)"/>' },
  { label: 'point2d', type: 'keyword', detail: 'Sketch 2D point', apply: 'point2d id="p0" u="0" v="0" fixed="true"/>' },
  { label: 'line', type: 'keyword', detail: 'Wire vertex reference', apply: 'line p0="p0"/>' },
  { label: 'brep', type: 'keyword', detail: 'Exact B-Rep solid', apply: 'brep id="solid_1">\n    <sweep id="sw1" sketch="sk1" cap-ends="true">\n      <trajectory><translate x="0" y="0" z-expr="H * v"/></trajectory>\n    </sweep>\n  </brep>' },
  { label: 'sweep', type: 'keyword', detail: 'SE(3) sweep', apply: 'sweep id="sw1" sketch="sk1" cap-ends="true">' },
  { label: 'loft', type: 'keyword', detail: 'Multi-section loft', apply: 'loft id="lf1" continuity="G1" cap-ends="true">\n      <section v="0.0" sketch="sk0"/>\n      <section v="1.0" sketch="sk1"/>\n    </loft>' },
  { label: 'solid_revolve', type: 'keyword', detail: 'Axisymmetric revolve', apply: 'solid_revolve sketch="sk1" axis_origin="vec3(0,0,0)" axis_direction="vec3(0,0,1)" angle="360.0"/>' },
  { label: 'fillet', type: 'keyword', detail: 'Predicate edge fillet', apply: 'fillet id="f1" edge-predicate="abs(tz) gt 0.99" radius-expr="2.0"/>' },
  { label: 'implicit', type: 'keyword', detail: 'Implicit SDF / TPMS', apply: 'implicit id="imp1">\n    <domain xmin="-20" xmax="20" ymin="-20" ymax="20" zmin="0" zmax="20" octree-depth="4" qef-reg="1e-4"/>\n    <def name="r" expr="sqrt(x^2 + y^2 + 1e-6)"/>\n    <field expr="r - 10"/>\n  </implicit>' },
  { label: 'domain', type: 'keyword', detail: 'Implicit bounding box', apply: 'domain xmin="-20" xmax="20" ymin="-20" ymax="20" zmin="0" zmax="20" octree-depth="4" qef-reg="1e-4"/>' },
  { label: 'def', type: 'keyword', detail: 'Local implicit sub-expr', apply: 'def name="r" expr="sqrt(x^2 + y^2 + 1e-6)"/>' },
  { label: 'field', type: 'keyword', detail: 'Signed distance F<=0', apply: 'field expr="r_intersect(a, b)"/>' },
  { label: 'csg', type: 'keyword', detail: 'Hybrid boolean solid', apply: 'csg id="final_part">\n    <boolean id="op1" op="subtract" left="solid_1" right="imp1" preserve-brep-tags="true"/>\n  </csg>' },
  { label: 'boolean', type: 'keyword', detail: 'union/subtract/intersect', apply: 'boolean id="op1" op="subtract" left="solid_a" right="solid_b" preserve-brep-tags="true"/>' },
  { label: 'probe', type: 'keyword', detail: 'Volume/face/point query', apply: 'probe id="vol" type="volume" target="solid_1"/>' },
  { label: 'tessellate', type: 'keyword', detail: 'Export mesh target', apply: 'tessellate target="solid_1" chord-tol="0.02" angle-tol="0.05"/>' },
  { label: 'step', type: 'keyword', detail: 'Export AP214 STEP', apply: 'step target="solid_1" schema="AP214"/>' },
  { label: 'stl', type: 'keyword', detail: 'Export binary STL', apply: 'stl target="solid_1" binary="true"/>' },
];

const MATH_COMPLETIONS: Completion[] = [
  { label: 'r_union', type: 'function', detail: '(a, b, ...) Variadic exact R-union', apply: 'r_union(' },
  { label: 'r_intersect', type: 'function', detail: '(a, b, ...) Variadic exact R-intersect', apply: 'r_intersect(' },
  { label: 'r_subtract', type: 'function', detail: '(a, b) Exact R-subtraction (A \\ B)', apply: 'r_subtract(' },
  { label: 'r_smooth_union', type: 'function', detail: '(a, b, k) Associative C∞ smooth union', apply: 'r_smooth_union(' },
  { label: 'r_smooth_intersect', type: 'function', detail: '(a, b, k) Associative C∞ smooth intersect', apply: 'r_smooth_intersect(' },
  { label: 'abs_smooth', type: 'function', detail: '(x[, eps=1e-4]) Smooth |x|', apply: 'abs_smooth(' },
  { label: 'fold_tri', type: 'function', detail: '(x, period) Continuous periodic fold', apply: 'fold_tri(' },
  { label: 'clamp', type: 'function', detail: '(x, lo, hi)', apply: 'clamp(' },
  { label: 'mix', type: 'function', detail: '(a, b, t) Linear interpolation', apply: 'mix(' },
  { label: 'smoothstep', type: 'function', detail: '(e0, e1, x) Smooth Hermite ramp', apply: 'smoothstep(' },
  { label: 'min', type: 'function', detail: '(a, b, ...)', apply: 'min(' },
  { label: 'max', type: 'function', detail: '(a, b, ...)', apply: 'max(' },
  { label: 'sqrt', type: 'function', detail: '(x) Guard near zero with + 1e-6', apply: 'sqrt(' },
  { label: 'sin', type: 'function', detail: '(x)', apply: 'sin(' },
  { label: 'cos', type: 'function', detail: '(x)', apply: 'cos(' },
  { label: 'tan', type: 'function', detail: '(x)', apply: 'tan(' },
  { label: 'atan2', type: 'function', detail: '(y, x)', apply: 'atan2(' },
  { label: 'abs', type: 'function', detail: '(x)', apply: 'abs(' },
  { label: 'exp', type: 'function', detail: '(x)', apply: 'exp(' },
  { label: 'log', type: 'function', detail: '(x)', apply: 'log(' },
  { label: 'pi', type: 'constant', detail: '3.14159265...' },
  { label: 'tau', type: 'constant', detail: '6.28318530... (2π)' },
  { label: 'ref', type: 'function', detail: '(id) Reference variable/import', apply: 'ref(' },
  { label: 'probe', type: 'function', detail: "('id') Read upstream probe value", apply: "probe('" },
  { label: 'field_scalar', type: 'function', detail: '(slot, x, y, z, default)', apply: 'field_scalar(0, x, y, z, 0.0)' },
  { label: 'from_id', type: 'function', detail: "('id') Match TopoId provenance", apply: "from_id('" },
  { label: 'lt', type: 'operator', detail: 'XML-safe <' },
  { label: 'le', type: 'operator', detail: 'XML-safe <=' },
  { label: 'gt', type: 'operator', detail: 'XML-safe >' },
  { label: 'ge', type: 'operator', detail: 'XML-safe >=' },
];

const TAG_ATTRS: Record<string, string[]> = {
  cdml: ['version', 'units', 'linear_tol', 'angular_tol'],
  import: ['src', 'prefix', 'select', 'format', 'as', 'units', 'dpi', 'layer'],
  var: ['id', 'value', 'min', 'max', 'step', 'unit', 'visibility'],
  expr: ['id', 'expr'],
  assert: ['id', 'expr', 'error'],
  'variant-set': ['id', 'select'],
  variant: ['name'],
  chart: ['id', 'base', 'offset', 'max-iter'],
  sketch: ['id', 'chart', 'max-iter'],
  wire: ['id', 'closed', 'role'],
  polyline: ['id', 'pts', 'closed'],
  'param-curve': ['id', 'param', 'domain', 'u-expr', 'v-expr'],
  brep: ['id', 'material', 'region'],
  sweep: ['id', 'sketch', 'wire', 'wires', 'path', 'frame', 'up', 'continuity', 'cap-ends', 'stations'],
  loft: ['id', 'continuity', 'cap-ends', 'stations'],
  fillet: ['id', 'edge-predicate', 'radius', 'radius-expr'],
  implicit: ['id', 'region'],
  domain: ['xmin', 'xmax', 'ymin', 'ymax', 'zmin', 'zmax', 'quality', 'octree-depth', 'max-depth', 'adapt-tol', 'qef-reg', 'fold-repair', 'fold-repair-iters'],
  def: ['name', 'expr'],
  field: ['expr'],
  csg: ['id'],
  boolean: ['id', 'op', 'left', 'right', 'preserve-brep-tags', 'collar-tol'],
  probe: ['id', 'type', 'target', 'face-predicate', 'edge-predicate', 'quantity', 'x', 'y', 'z'],
  tessellate: ['target', 'chord-tol', 'angle-tol'],
  step: ['target', 'schema'],
  stl: ['target', 'binary', 'format'],
};

function levenshtein(a: string, b: string): number {
  const m = a.length;
  const n = b.length;
  const dp: number[][] = Array.from({ length: m + 1 }, () => new Array<number>(n + 1).fill(0));
  for (let i = 0; i <= m; i++) dp[i][0] = i;
  for (let j = 0; j <= n; j++) dp[0][j] = j;
  for (let i = 1; i <= m; i++) {
    for (let j = 1; j <= n; j++) {
      const cost = a[i - 1] === b[j - 1] ? 0 : 1;
      let val = Math.min(dp[i - 1][j] + 1, dp[i][j - 1] + 1, dp[i - 1][j - 1] + cost);
      if (i > 1 && j > 1 && a[i - 1] === b[j - 2] && a[i - 2] === b[j - 1]) {
        val = Math.min(val, dp[i - 2][j - 2] + 1);
      }
      dp[i][j] = val;
    }
  }
  return dp[m][n];
}

function closestValidTag(tag: string, valid: Iterable<string>, maxDist = 2): string | null {
  let best: string | null = null;
  let bestD = maxDist + 1;
  for (const cand of valid) {
    const d = levenshtein(tag, cand);
    if (d < bestD) {
      bestD = d;
      best = cand;
    }
  }
  return best;
}

function isBalancedParens(expr: string): boolean {
  let depth = 0;
  for (const ch of expr) {
    if (ch === '(') depth++;
    else if (ch === ')') {
      depth--;
      if (depth < 0) return false;
    }
  }
  return depth === 0;
}

/**
 * Real-time CDML v1.1 Linter with inline one-click quick-fix actions.
 */
export function lintCdmlSource(src: string): Diagnostic[] {
  const trimmed = src.trim();
  if (!trimmed) return [];
  // Compact CDML-C starts without '<' — skip XML-specific lint rules
  if (!trimmed.startsWith('<')) return [];

  const diags: Diagnostic[] = [];

  // Collect declared IDs for reference checking
  const declaredCharts = new Set<string>(BUILTIN_CHARTS);
  const declaredSketches = new Set<string>();
  const declaredSolids = new Set<string>();
  const declaredVars = new Set<string>();

  for (const m of src.matchAll(/<(chart|sketch|brep|implicit|csg|repeat|compose|var|expr|import)\b((?:"[^"]*"|'[^']*'|[^>"'])*)>/g)) {
    const tag = m[1];
    const attrs = m[2];
    const idM = attrs.match(/\bid\s*=\s*"([^"]+)"/);
    const asM = attrs.match(/\bas\s*=\s*"([^"]+)"/);
    const id = idM?.[1] ?? asM?.[1];
    if (!id) continue;
    if (tag === 'chart') declaredCharts.add(id);
    else if (tag === 'sketch') declaredSketches.add(id);
    else if (tag === 'brep' || tag === 'implicit' || tag === 'csg' || tag === 'repeat' || tag === 'compose') declaredSolids.add(id);
    else if (tag === 'var' || tag === 'expr') declaredVars.add(id);
    else if (tag === 'import') {
      const fmtM = attrs.match(/\bformat\s*=\s*"([^"]+)"/);
      const fmt = fmtM?.[1];
      if (fmt === 'svg' || fmt === 'dxf') declaredSketches.add(id);
      else if (fmt === 'stl' || fmt === 'obj' || fmt === 'step' || fmt === 'stp') declaredSolids.add(id);
    }
  }

  // Strip comments while preserving character offsets
  const masked = src.replace(/<!--[\s\S]*?-->/g, (m) => ' '.repeat(m.length));

  // 1. Tag stack + unknown tag typo detection
  const stack: { tag: string; from: number; to: number }[] = [];
  const tagRe = /<(\/?)([a-zA-Z_][a-zA-Z0-9_:-]*)((?:"[^"]*"|'[^']*'|[^>"'])*?)(\/?)>/g;
  let m: RegExpExecArray | null;
  while ((m = tagRe.exec(masked)) !== null) {
    const isClose = m[1] === '/';
    const tag = m[2];
    const rawAttrs = m[3];
    const isSelfClose = m[4] === '/';
    const tagStart = m.index + 1 + (isClose ? 1 : 0);
    const tagEnd = tagStart + tag.length;

    if (!VALID_TAGS.has(tag)) {
      const suggestion = closestValidTag(tag, VALID_TAGS, 2);
      diags.push({
        from: tagStart,
        to: tagEnd,
        severity: 'error',
        message: suggestion
          ? `Unknown CDML element <${tag}>. Did you mean <${suggestion}>?`
          : `Unknown CDML element <${tag}>.`,
        actions: suggestion
          ? [
              {
                name: `Change to <${suggestion}>`,
                apply(view, from, to) {
                  view.dispatch({ changes: { from, to, insert: suggestion } });
                },
              },
            ]
          : undefined,
      });
    }

    if (isClose) {
      if (stack.length === 0) {
        diags.push({
          from: m.index,
          to: m.index + m[0].length,
          severity: 'error',
          message: `Unexpected closing tag </${tag}> with no matching open tag.`,
        });
      } else {
        const top = stack[stack.length - 1];
        if (top.tag === tag) {
          stack.pop();
        } else {
          diags.push({
            from: tagStart,
            to: tagEnd,
            severity: 'error',
            message: `Mismatched closing tag </${tag}>; expected </${top.tag}>.`,
            actions: [
              {
                name: `Fix to </${top.tag}>`,
                apply(view, from, to) {
                  view.dispatch({ changes: { from, to, insert: top.tag } });
                },
              },
            ],
          });
          stack.pop();
        }
      }
      continue;
    }

    if (!isSelfClose) {
      stack.push({ tag, from: m.index, to: m.index + m[0].length });
    }

    // Check <cdml> root attributes
    if (tag === 'cdml' && !/\bversion\s*=/.test(rawAttrs)) {
      diags.push({
        from: m.index,
        to: m.index + m[0].length,
        severity: 'error',
        message: 'Root <cdml> is missing required version="1.1" attribute.',
        actions: [
          {
            name: 'Add version="1.1"',
            apply(view) {
              view.dispatch({ changes: { from: tagEnd, to: tagEnd, insert: ' version="1.1"' } });
            },
          },
        ],
      });
    }

    // Inspect attributes inside this tag
    const attrsOffset = m.index + 1 + tag.length;
    const attrRe = /\b([a-zA-Z_][a-zA-Z0-9_:-]*)\s*=\s*"([^"]*)"/g;
    let am: RegExpExecArray | null;
    while ((am = attrRe.exec(rawAttrs)) !== null) {
      const aKey = am[1];
      const aVal = am[2];
      const valStart = attrsOffset + am.index + am[0].indexOf('"') + 1;
      const valEnd = valStart + aVal.length;

      // Hazard 1: Raw '<' inside XML attribute value
      if (aVal.includes('<')) {
        diags.push({
          from: valStart,
          to: valEnd,
          severity: 'warning',
          message: `Raw '<' inside XML attribute ${aKey}="..." violates XML 1.0 well-formedness. Use 'lt'/'le' or '&lt;'.`,
          actions: [
            {
              name: "Replace '<' with 'lt'",
              apply(view, from, to) {
                const fixed = aVal.replace(/<=/g, ' le ').replace(/</g, ' lt ').replace(/\s+/g, ' ').trim();
                view.dispatch({ changes: { from, to, insert: fixed } });
              },
            },
            {
              name: "Escape as '&lt;'",
              apply(view, from, to) {
                view.dispatch({ changes: { from, to, insert: aVal.replace(/</g, '&lt;') } });
              },
            },
          ],
        });
      }

      // Bracketed domain="[0, 1]" -> "0 1"
      if (aKey === 'domain' && /^\[.*\]$/.test(aVal.trim())) {
        const cleaned = aVal.trim().slice(1, -1).replace(/,/g, ' ').replace(/\s+/g, ' ').trim();
        diags.push({
          from: valStart,
          to: valEnd,
          severity: 'error',
          message: `CDML <param-curve> domain must be space-separated ("${cleaned}"), not bracketed "${aVal}".`,
          actions: [
            {
              name: `Fix to "${cleaned}"`,
              apply(view, from, to) {
                view.dispatch({ changes: { from, to, insert: cleaned } });
              },
            },
          ],
        });
      }

      // Expression parenthesis balance & unregularized sqrt(x^2 + y^2) check
      if (
        aKey === 'expr' ||
        aKey.endsWith('-expr') ||
        aKey === 'edge-predicate' ||
        aKey === 'face-predicate'
      ) {
        if (!isBalancedParens(aVal)) {
          diags.push({
            from: valStart,
            to: valEnd,
            severity: 'error',
            message: `Unbalanced parentheses in ${aKey}="${aVal}".`,
          });
        }
        const bareSqrt = aVal.match(/sqrt\(\s*x\^2\s*\+\s*y\^2(\s*\+\s*z\^2)?\s*\)/);
        if (bareSqrt) {
          const guarded = bareSqrt[0].replace(/\)$/, ' + 1e-6)');
          const fixed = aVal.replace(bareSqrt[0], guarded);
          diags.push({
            from: valStart,
            to: valEnd,
            severity: 'warning',
            message: 'Unregularized sqrt(x^2 + y^2) has a singular Dual3 gradient at origin. Add + 1e-6.',
            actions: [
              {
                name: 'Add + 1e-6 guard',
                apply(view, from, to) {
                  view.dispatch({ changes: { from, to, insert: fixed } });
                },
              },
            ],
          });
        }
      }

      // Reference resolution checks
      if (tag === 'sketch' && aKey === 'chart' && !declaredCharts.has(aVal)) {
        const sug = closestValidTag(aVal, declaredCharts, 3);
        diags.push({
          from: valStart,
          to: valEnd,
          severity: 'error',
          message: sug ? `Undefined chart "${aVal}". Did you mean "${sug}"?` : `Undefined chart "${aVal}" (tip: XY, XZ, YZ are built-in).`,
          actions: sug
            ? [{ name: `Use "${sug}"`, apply(view, from, to) { view.dispatch({ changes: { from, to, insert: sug } }); } }]
            : undefined,
        });
      }
      if ((tag === 'sweep' || tag === 'section' || tag === 'solid_extrude' || tag === 'solid_revolve') && aKey === 'sketch' && !declaredSketches.has(aVal)) {
        const sug = closestValidTag(aVal, declaredSketches, 3);
        diags.push({
          from: valStart,
          to: valEnd,
          severity: 'error',
          message: sug ? `Undefined sketch "${aVal}". Did you mean "${sug}"?` : `Undefined sketch "${aVal}".`,
          actions: sug
            ? [{ name: `Use "${sug}"`, apply(view, from, to) { view.dispatch({ changes: { from, to, insert: sug } }); } }]
            : undefined,
        });
      }
      if ((tag === 'probe' || tag === 'tessellate' || tag === 'step' || tag === 'stl') && aKey === 'target' && !declaredSolids.has(aVal)) {
        const sug = closestValidTag(aVal, declaredSolids, 3);
        diags.push({
          from: valStart,
          to: valEnd,
          severity: 'error',
          message: sug ? `Undefined solid target "${aVal}". Did you mean "${sug}"?` : `Undefined solid target "${aVal}".`,
          actions: sug
            ? [{ name: `Use "${sug}"`, apply(view, from, to) { view.dispatch({ changes: { from, to, insert: sug } }); } }]
            : undefined,
        });
      }
    }
  }

  for (const unclosed of stack) {
    diags.push({
      from: unclosed.from,
      to: unclosed.to,
      severity: 'error',
      message: `Unclosed element <${unclosed.tag}>.`,
    });
  }

  return diags;
}

/**
 * Deterministic one-click auto-correct & 2-space XML formatter for CDML.
 */
export function autoFixCdml(src: string): { fixed: string; fixCount: number } {
  const trimmed = src.trim();
  if (!trimmed || !trimmed.startsWith('<')) return { fixed: src, fixCount: 0 };

  let out = src;
  let fixCount = 0;

  // 1. Replace raw '<=' and '<' inside XML attribute values with 'le' / 'lt'
  out = out.replace(/(\b(?:expr|[a-z-]+-expr|edge-predicate|face-predicate)\s*=\s*")([^"]*)(")/g, (_m, pre, val, post) => {
    if (!val.includes('<')) return `${pre}${val}${post}`;
    fixCount++;
    const fixedVal = val.replace(/<=/g, ' le ').replace(/</g, ' lt ').replace(/\s+/g, ' ').trim();
    return `${pre}${fixedVal}${post}`;
  });

  // 2. Fix bracketed domain="[0, 1]" -> domain="0 1"
  out = out.replace(/(\bdomain\s*=\s*")\[([^\]]+)\](")/g, (_m, pre, inner, post) => {
    fixCount++;
    const cleaned = inner.replace(/,/g, ' ').replace(/\s+/g, ' ').trim();
    return `${pre}${cleaned}${post}`;
  });

  // 3. Regularize bare sqrt(x^2 + y^2) -> sqrt(x^2 + y^2 + 1e-6)
  out = out.replace(/sqrt\(\s*x\^2\s*\+\s*y\^2(\s*\+\s*z\^2)?\s*\)/g, (m) => {
    fixCount++;
    return m.replace(/\)$/, ' + 1e-6)');
  });

  // 4. Auto-correct 1-character typos on known CDML tags
  out = out.replace(/<(\/?)([a-zA-Z_][a-zA-Z0-9_:-]*)/g, (m, slash, tag) => {
    if (VALID_TAGS.has(tag)) return m;
    const sug = closestValidTag(tag, VALID_TAGS, 1);
    if (!sug) return m;
    fixCount++;
    return `<${slash}${sug}`;
  });

  // 5. Clean 2-space XML indentation (preserving blank lines and comments)
  const lines = out.split(/\r?\n/);
  const formatted: string[] = [];
  let indent = 0;
  for (const raw of lines) {
    const line = raw.trim();
    if (!line) {
      formatted.push('');
      continue;
    }
    const isCloseLine = /^<\/[a-zA-Z]/.test(line);
    if (isCloseLine && indent > 0) indent--;
    formatted.push('  '.repeat(indent) + line);
    const isOpenOnly =
      /^<[a-zA-Z][^>]*>$/.test(line) &&
      !line.endsWith('/>') &&
      !line.startsWith('<?') &&
      !line.startsWith('<!') &&
      !/<\/[a-zA-Z0-9_:-]+>\s*$/.test(line);
    if (isOpenOnly) indent++;
  }

  return { fixed: formatted.join('\n'), fixCount };
}

/**
 * Context-aware CDML autocomplete for tags, attributes, math functions, and local var/def IDs.
 */
function cdmlCompletionSource(context: CompletionContext): CompletionResult | null {
  const doc = context.state.doc.toString();
  const pos = context.pos;
  const lineStart = context.state.doc.lineAt(pos).from;
  const before = doc.slice(lineStart, pos);

  // 1. Inside an attribute value: complete math functions + declared vars/defs
  const inAttrVal = before.match(/\b([a-zA-Z_-]+)\s*=\s*"([^"]*)$/);
  if (inAttrVal) {
    const attrName = inAttrVal[1];
    const word = context.matchBefore(/[a-zA-Z_][a-zA-Z0-9_]*/);
    if (!word && !context.explicit) return null;
    const from = word ? word.from : pos;

    if (attrName === 'chart') {
      const charts = new Set<string>(BUILTIN_CHARTS);
      for (const m of doc.matchAll(/<chart\b[^>]*\bid="([^"]+)"/g)) charts.add(m[1]);
      return { from, options: Array.from(charts).map((c) => ({ label: c, type: 'variable', detail: 'Chart2D' })) };
    }
    if (attrName === 'op') {
      return { from, options: ['union', 'subtract', 'intersect'].map((o) => ({ label: o, type: 'enum' })) };
    }
    if (attrName === 'role') {
      return { from, options: ['outer', 'hole', 'shell', 'void', 'fill', 'feature'].map((r) => ({ label: r, type: 'enum' })) };
    }
    if (attrName === 'type') {
      return { from, options: ['volume', 'point', 'face-mean', 'face-max', 'face-min', 'face-sum', 'edge-mean'].map((t) => ({ label: t, type: 'enum' })) };
    }

    // Collect local <var>, <expr>, <def> identifiers
    const localIds = new Set<string>();
    for (const m of doc.matchAll(/<(?:var|expr)\b[^>]*\bid="([^"]+)"/g)) localIds.add(m[1]);
    for (const m of doc.matchAll(/<def\b[^>]*\bname="([^"]+)"/g)) localIds.add(m[1]);
    const localCompletions: Completion[] = Array.from(localIds).map((id) => ({
      label: id,
      type: 'variable',
      detail: 'CDML symbol',
    }));
    return { from, options: [...localCompletions, ...MATH_COMPLETIONS] };
  }

  // 2. Tag name completion right after '<'
  const tagWord = context.matchBefore(/<[a-zA-Z_-]*$/);
  if (tagWord) {
    return {
      from: tagWord.from + 1,
      options: TAG_SNIPPETS,
    };
  }

  // 3. Attribute name completion inside an open tag
  const openTagM = before.match(/<([a-zA-Z_-]+)\s+[^>]*$/);
  if (openTagM) {
    const tagName = openTagM[1];
    const attrs = TAG_ATTRS[tagName];
    if (attrs) {
      const word = context.matchBefore(/[a-zA-Z_-]*$/);
      if (word && (word.text.length > 0 || context.explicit)) {
        return {
          from: word.from,
          options: attrs.map((a) => ({ label: a, type: 'property', apply: `${a}=""` })),
        };
      }
    }
  }

  return null;
}

export function createCdmlEditorExtensions(onAutoFix?: (view: EditorView) => void) {
  return [
    linter((view) => lintCdmlSource(view.state.doc.toString()), { delay: 300 }),
    lintGutter(),
    autocompletion({
      override: [cdmlCompletionSource],
      activateOnTyping: true,
    }),
    keymap.of([
      {
        key: 'Mod-Shift-f',
        run(view) {
          if (onAutoFix) {
            onAutoFix(view);
            return true;
          }
          const { fixed } = autoFixCdml(view.state.doc.toString());
          if (fixed !== view.state.doc.toString()) {
            view.dispatch({ changes: { from: 0, to: view.state.doc.length, insert: fixed } });
          }
          return true;
        },
      },
    ]),
  ];
}
