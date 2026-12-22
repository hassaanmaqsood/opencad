#!/usr/bin/env node
/**
 * @file mcp.ts
 * Zero-dependency OpenCAD stdio Model Context Protocol (MCP) server
 * designed for 1B–3B+ local & cloud LLMs with strict <120-token responses.
 */
import { OpenCad } from './session.js';
const loadNodeBuiltin = (specifier) => import(specifier);
const getNodeProcess = () => globalThis.process;
export const MCP_TEMPLATES = {
    bracket: `cdml(version="1.1", units="mm") {
  defs { var(id="w", value="60"); var(id="d", value="40"); var(id="h", value="12"); var(id="r", value="6"); }
  body {
    sketch(id="sk", chart="XY") {
      wire(id="wo", closed="true", role="outer") { polyline(pts="-w/2 -d/2; w/2 -d/2; w/2 d/2; -w/2 d/2"); }
      wire(id="wh", closed="true", role="hole") { param-curve(id="c1", param="t", domain="0 1", u-expr="r*cos(2*PI*t)", v-expr="r*sin(2*PI*t)"); }
    }
    brep(id="part") { sweep(id="sw", sketch="sk", cap-ends="true") { trajectory { translate(x="0", y="0", z-expr="h * v"); } } }
    probe(id="vol", type="volume", target="part");
  }
  exports { tessellate(target="part"); }
}`,
    enclosure: `cdml(version="1.1", units="mm") {
  defs { var(id="w", value="80"); var(id="d", value="50"); var(id="h", value="24"); var(id="wall", value="3"); }
  body {
    sketch(id="sk", chart="XY") {
      wire(id="wo", closed="true", role="outer") { polyline(pts="-w/2 -d/2; w/2 -d/2; w/2 d/2; -w/2 d/2"); }
      wire(id="wi", closed="true", role="hole") { polyline(pts="-w/2+wall -d/2+wall; w/2-wall -d/2+wall; w/2-wall d/2-wall; -w/2+wall d/2-wall"); }
    }
    brep(id="part") { sweep(id="sw", sketch="sk", cap-ends="true") { trajectory { translate(x="0", y="0", z-expr="h * v"); } } }
    probe(id="vol", type="volume", target="part");
  }
  exports { tessellate(target="part"); }
}`,
    flange: `cdml(version="1.1", units="mm") {
  defs { var(id="od", value="36"); var(id="id_r", value="12"); var(id="thk", value="10"); }
  body {
    sketch(id="sk", chart="XY") {
      wire(id="wo", closed="true", role="outer") { param-curve(id="co", param="t", domain="0 1", u-expr="od*cos(2*PI*t)", v-expr="od*sin(2*PI*t)"); }
      wire(id="wi", closed="true", role="hole") { param-curve(id="ci", param="t", domain="0 1", u-expr="id_r*cos(2*PI*t)", v-expr="id_r*sin(2*PI*t)"); }
    }
    brep(id="part") { sweep(id="sw", sketch="sk", cap-ends="true") { trajectory { translate(x="0", y="0", z-expr="thk * v"); } } }
    probe(id="vol", type="volume", target="part");
  }
  exports { tessellate(target="part"); }
}`,
    gyroid: `cdml(version="1.1", units="mm") {
  defs { var(id="cell", value="16"); var(id="wall", value="1.6"); }
  body {
    implicit(id="part") {
      domain(xmin="-16", xmax="16", ymin="-16", ymax="16", zmin="-16", zmax="16", octree-depth="5");
      field(expr="abs_smooth(sin(2*PI*x/cell)*cos(2*PI*y/cell)+sin(2*PI*y/cell)*cos(2*PI*z/cell)+sin(2*PI*z/cell)*cos(2*PI*x/cell),0.05)-wall*0.25");
    }
    probe(id="vol", type="volume", target="part");
  }
  exports { tessellate(target="part"); }
}`,
    heatsink: `cdml(version="1.1", units="mm") {
  defs { var(id="w", value="50"); var(id="d", value="40"); var(id="base", value="8"); }
  body {
    sketch(id="sk", chart="XY") {
      wire(id="wo", closed="true", role="outer") { polyline(pts="-w/2 -d/2; w/2 -d/2; w/2 d/2; -w/2 d/2"); }
    }
    brep(id="part") { sweep(id="sw", sketch="sk", cap-ends="true") { trajectory { translate(x="0", y="0", z-expr="base * v"); } } }
    probe(id="vol", type="volume", target="part");
  }
  exports { tessellate(target="part"); }
}`,
};
export const MCP_TOOLS = [
    {
        name: 'cad_template',
        description: 'Return a compact CDML-C starter template (bracket, enclosure, flange, gyroid, heatsink).',
        inputSchema: {
            type: 'object',
            properties: {
                name: { type: 'string', enum: ['bracket', 'enclosure', 'flange', 'gyroid', 'heatsink'] },
            },
        },
    },
    {
        name: 'cad_build',
        description: 'Autofix, compile, and manifold-check a CDML or CDML-C model in the cached WASM session.',
        inputSchema: {
            type: 'object',
            required: ['source'],
            properties: {
                source: { type: 'string' },
                vars: { type: 'object' },
                autofix: { type: 'boolean' },
            },
        },
    },
    {
        name: 'cad_tweak',
        description: 'Update one or more numeric variables on the active built model without re-instantiating WASM.',
        inputSchema: {
            type: 'object',
            properties: {
                var_id: { type: 'string' },
                value: { type: 'number' },
                vars: { type: 'object' },
            },
        },
    },
    {
        name: 'cad_export',
        description: 'Export the active built model to disk as step, stl, svg, dxf, png, section_png, or cutaway_png.',
        inputSchema: {
            type: 'object',
            required: ['format', 'path'],
            properties: {
                format: { type: 'string', enum: ['step', 'stl', 'svg', 'dxf', 'png', 'section_png', 'cutaway_png'] },
                path: { type: 'string' },
                view: { type: 'string', enum: ['iso', 'front', 'top', 'right'] },
                plane: { type: 'string', enum: ['XY', 'XZ', 'YZ'] },
                offset: { type: 'number' },
                width: { type: 'number' },
                height: { type: 'number' },
            },
        },
    },
];
function capText(s, maxLen) {
    return s.length <= maxLen ? s : `${s.slice(0, maxLen - 3)}...`;
}
function round2(n) {
    return Math.round(n * 100) / 100;
}
function compactJson(obj, maxChars = 440) {
    let txt = JSON.stringify(obj);
    if (txt.length <= maxChars)
        return txt;
    for (const strCap of [96, 48, 24]) {
        const slim = {};
        for (const [k, v] of Object.entries(obj)) {
            slim[k] = typeof v === 'string' ? capText(v, strCap) : v;
        }
        txt = JSON.stringify(slim);
        if (txt.length <= maxChars)
            return txt;
    }
    const minimal = { ok: Boolean(obj.ok) };
    if (obj.code !== undefined)
        minimal.code = obj.code;
    if (obj.msg !== undefined)
        minimal.msg = capText(String(obj.msg), 96);
    return JSON.stringify(minimal);
}
export class OpenCadMcpSession {
    cad = null;
    model = null;
    async ensureCad() {
        if (!this.cad) {
            this.cad = await OpenCad.initialize({
                kernel: { evalFuelLimit: 50_000_000 },
            });
        }
        return this.cad;
    }
    async callTool(name, args = {}) {
        if (name === 'cad_template') {
            const tplName = typeof args.name === 'string' ? args.name.toLowerCase() : '';
            if (!tplName || !MCP_TEMPLATES[tplName]) {
                return {
                    text: compactJson({
                        ok: true,
                        templates: Object.keys(MCP_TEMPLATES),
                    }),
                };
            }
            return { text: MCP_TEMPLATES[tplName] };
        }
        if (name === 'cad_build') {
            const rawSource = typeof args.source === 'string' ? args.source : '';
            if (!rawSource.trim()) {
                return { isError: true, text: compactJson({ ok: false, code: '0x0101', msg: 'empty source' }) };
            }
            const cad = await this.ensureCad();
            const doFix = args.autofix !== false;
            const fixed = doFix ? cad.autofix(rawSource) : rawSource;
            const repaired = fixed !== rawSource;
            const vars = args.vars && typeof args.vars === 'object' ? args.vars : undefined;
            if (this.model) {
                cad.clear();
                this.model = null;
            }
            const m = cad.cdml(fixed, { vars });
            if (m.status !== 0) {
                const d = m.diagnostic;
                return {
                    isError: true,
                    text: compactJson({
                        ok: false,
                        code: d.code ?? `0x${m.status.toString(16)}`,
                        el: d.element_id ?? d.id ?? '',
                        line: d.line ?? 0,
                        msg: capText(d.message ?? 'eval failed', 100),
                        hint: capText(d.fix_hint ?? 'check syntax', 110),
                    }),
                };
            }
            this.model = m;
            const chk = m.exports.check();
            return {
                text: compactJson({
                    ok: chk.pass,
                    V: chk.V,
                    F: chk.F,
                    openE: chk.openE,
                    nmE: chk.nmE,
                    vol: round2(chk.signedVolume),
                    bbox: chk.bbox.map(round2),
                    fixed: repaired,
                }),
            };
        }
        if (name === 'cad_tweak') {
            if (!this.model) {
                return { isError: true, text: compactJson({ ok: false, msg: 'no active model; call cad_build first' }) };
            }
            const updates = {};
            if (typeof args.var_id === 'string' && typeof args.value === 'number') {
                updates[args.var_id] = args.value;
            }
            if (args.vars && typeof args.vars === 'object') {
                for (const [k, v] of Object.entries(args.vars)) {
                    if (typeof v === 'number')
                        updates[k] = v;
                }
            }
            const keys = Object.keys(updates);
            if (keys.length === 0) {
                return { isError: true, text: compactJson({ ok: false, msg: 'provide var_id+value or vars map' }) };
            }
            for (const [k, v] of Object.entries(updates)) {
                const st = this.model.setVar(k, v);
                if (st !== 0) {
                    const d = this.model.diagnostic;
                    return {
                        isError: true,
                        text: compactJson({
                            ok: false,
                            code: d.code ?? `0x${st.toString(16)}`,
                            el: d.element_id ?? k,
                            msg: capText(d.message ?? 'setVar failed', 100),
                            hint: capText(d.fix_hint ?? 'adjust parameter', 110),
                        }),
                    };
                }
            }
            const chk = this.model.exports.check();
            return {
                text: compactJson({
                    ok: chk.pass,
                    V: chk.V,
                    F: chk.F,
                    openE: chk.openE,
                    nmE: chk.nmE,
                    vol: round2(chk.signedVolume),
                    tweaked: keys,
                }),
            };
        }
        if (name === 'cad_export') {
            if (!this.model) {
                return { isError: true, text: compactJson({ ok: false, msg: 'no active model; call cad_build first' }) };
            }
            const format = typeof args.format === 'string' ? args.format.toLowerCase() : 'step';
            const outPath = typeof args.path === 'string' ? args.path : '';
            if (!outPath) {
                return { isError: true, text: compactJson({ ok: false, msg: 'missing output path' }) };
            }
            const fs = await loadNodeBuiltin('node:fs');
            const pathMod = await loadNodeBuiltin('node:path');
            fs.mkdirSync(pathMod.dirname(pathMod.resolve(outPath)), { recursive: true });
            const view = (typeof args.view === 'string' ? args.view : 'iso');
            const plane = (typeof args.plane === 'string' ? args.plane.toUpperCase() : 'XZ');
            const offset = typeof args.offset === 'number' ? args.offset : 0;
            const width = typeof args.width === 'number' ? args.width : 640;
            const height = typeof args.height === 'number' ? args.height : 480;
            let bytesWritten = 0;
            if (format === 'step') {
                const step = this.model.exports.toStep();
                fs.writeFileSync(outPath, step, 'utf8');
                bytesWritten = step.length;
            }
            else if (format === 'stl') {
                const stl = this.model.exports.toStl({ binary: true });
                fs.writeFileSync(outPath, stl);
                bytesWritten = stl.length;
            }
            else if (format === 'svg' || format === 'dxf') {
                const vec = (await this.model.exports.toVector({ format, view }));
                fs.writeFileSync(outPath, vec, 'utf8');
                bytesWritten = vec.length;
            }
            else if (format === 'png') {
                const png = this.model.exports.toImage({ format: 'png', view, width, height });
                fs.writeFileSync(outPath, png);
                bytesWritten = png.length;
            }
            else if (format === 'section_png') {
                const png = this.model.exports.toSection({ format: 'png', mode: '2d', plane, offset, width, height });
                fs.writeFileSync(outPath, png);
                bytesWritten = png.length;
            }
            else if (format === 'cutaway_png') {
                const png = this.model.exports.toSection({ format: 'png', mode: 'cutaway3d', plane, offset, view, width, height });
                fs.writeFileSync(outPath, png);
                bytesWritten = png.length;
            }
            else {
                return { isError: true, text: compactJson({ ok: false, msg: `unsupported format ${format}` }) };
            }
            return {
                text: compactJson({
                    ok: bytesWritten > 0,
                    format,
                    bytes: bytesWritten,
                    path: capText(outPath, 160),
                }),
            };
        }
        return { isError: true, text: compactJson({ ok: false, msg: `unknown tool ${name}` }) };
    }
    dispose() {
        if (this.cad) {
            this.cad.clear();
            this.cad.dispose();
        }
        this.model = null;
        this.cad = null;
    }
}
export async function startStdioMcpServer() {
    const proc = getNodeProcess();
    if (!proc?.stdin || !proc?.stdout) {
        throw new Error('OpenCAD MCP server requires Node.js stdio');
    }
    const session = new OpenCadMcpSession();
    const enc = new TextEncoder();
    let useContentLength = false;
    const sendResponse = (obj) => {
        const body = JSON.stringify(obj);
        if (useContentLength) {
            const byteLen = enc.encode(body).length;
            proc.stdout.write(`Content-Length: ${byteLen}\r\n\r\n${body}`);
        }
        else {
            proc.stdout.write(`${body}\n`);
        }
    };
    const handleMessage = async (msg) => {
        if (!msg || typeof msg !== 'object')
            return;
        const id = msg.id;
        const method = msg.method;
        if (method === 'initialize') {
            sendResponse({
                jsonrpc: '2.0',
                id,
                result: {
                    protocolVersion: '2024-11-05',
                    capabilities: { tools: {} },
                    serverInfo: { name: 'opencad-mcp', version: '0.1.0' },
                },
            });
            return;
        }
        if (method === 'notifications/initialized')
            return;
        if (method === 'ping') {
            sendResponse({ jsonrpc: '2.0', id, result: {} });
            return;
        }
        if (method === 'tools/list') {
            sendResponse({ jsonrpc: '2.0', id, result: { tools: MCP_TOOLS } });
            return;
        }
        if (method === 'tools/call') {
            const toolName = msg.params?.name;
            const toolArgs = msg.params?.arguments ?? {};
            try {
                const res = await session.callTool(toolName, toolArgs);
                sendResponse({
                    jsonrpc: '2.0',
                    id,
                    result: {
                        content: [{ type: 'text', text: res.text }],
                        isError: Boolean(res.isError),
                    },
                });
            }
            catch (err) {
                sendResponse({
                    jsonrpc: '2.0',
                    id,
                    result: {
                        content: [{ type: 'text', text: compactJson({ ok: false, msg: String(err?.message ?? err) }) }],
                        isError: true,
                    },
                });
            }
            return;
        }
        if (id !== undefined) {
            sendResponse({
                jsonrpc: '2.0',
                id,
                error: { code: -32601, message: `Method not found: ${method}` },
            });
        }
    };
    const dec = new TextDecoder();
    let byteBuf = new Uint8Array(0);
    let queue = Promise.resolve();
    const appendBytes = (a, b) => {
        if (a.length === 0)
            return b;
        const merged = new Uint8Array(a.length + b.length);
        merged.set(a, 0);
        merged.set(b, a.length);
        return merged;
    };
    const findSubarray = (haystack, needle) => {
        outer: for (let i = 0; i <= haystack.length - needle.length; i++) {
            for (let j = 0; j < needle.length; j++) {
                if (haystack[i + j] !== needle[j])
                    continue outer;
            }
            return i;
        }
        return -1;
    };
    const CRLF2 = enc.encode('\r\n\r\n');
    const CONTENT_LENGTH_PREFIX = enc.encode('Content-Length:');
    const enqueueParsed = (jsonText) => {
        try {
            const parsed = JSON.parse(jsonText);
            queue = queue.then(() => handleMessage(parsed)).catch(() => { });
        }
        catch {
            // ignore malformed JSON-RPC frame
        }
    };
    proc.stdin.on('data', (chunk) => {
        const incoming = typeof chunk === 'string' ? enc.encode(chunk) : new Uint8Array(chunk);
        byteBuf = appendBytes(byteBuf, incoming);
        while (byteBuf.length > 0) {
            // Skip leading blank CR/LF between framed messages
            let start = 0;
            while (start < byteBuf.length && (byteBuf[start] === 0x0D || byteBuf[start] === 0x0A)) {
                start++;
            }
            if (start > 0)
                byteBuf = byteBuf.slice(start);
            if (byteBuf.length === 0)
                break;
            const isContentLength = byteBuf.length >= CONTENT_LENGTH_PREFIX.length &&
                CONTENT_LENGTH_PREFIX.every((b, idx) => byteBuf[idx] === b);
            if (isContentLength) {
                useContentLength = true;
                const sep = findSubarray(byteBuf, CRLF2);
                if (sep === -1)
                    break;
                const header = dec.decode(byteBuf.slice(0, sep));
                const match = header.match(/Content-Length:\s*(\d+)/i);
                const len = match ? parseInt(match[1], 10) : 0;
                const bodyStart = sep + 4;
                if (byteBuf.length < bodyStart + len)
                    break;
                const bodyBytes = byteBuf.slice(bodyStart, bodyStart + len);
                byteBuf = byteBuf.slice(bodyStart + len);
                enqueueParsed(dec.decode(bodyBytes));
            }
            else {
                const nl = byteBuf.indexOf(0x0A);
                if (nl === -1)
                    break;
                const line = dec.decode(byteBuf.slice(0, nl)).trim();
                byteBuf = byteBuf.slice(nl + 1);
                if (!line)
                    continue;
                enqueueParsed(line);
            }
        }
    });
    proc.stdin.on('end', () => {
        queue = queue.finally(() => {
            session.dispose();
        });
    });
}
const mcpProc = getNodeProcess();
const mcpArgv1 = mcpProc?.argv?.[1] ?? '';
if (import.meta.url === `file://${mcpArgv1}` ||
    mcpArgv1.endsWith('/mcp.js') ||
    mcpArgv1.endsWith('\\mcp.js') ||
    mcpArgv1.endsWith('/opencad-mcp') ||
    mcpArgv1.endsWith('\\opencad-mcp') ||
    mcpArgv1.endsWith('/opencad-mcp.mjs') ||
    mcpArgv1.endsWith('\\opencad-mcp.mjs')) {
    startStdioMcpServer().catch((err) => {
        console.error(err);
        mcpProc?.exit?.(1);
    });
}
//# sourceMappingURL=mcp.js.map