/**
 * @file element.ts
 * Zero-Code Web Component (<opencad-viewer> and <opencad-studio>)
 * CDML v1.0 URL Sourcing, Declarative HTML data-* Attributes & lil-gui Controller.
 */
import { OpenCad } from './session.js';
const BaseElement = typeof HTMLElement !== 'undefined' ? HTMLElement : class {
};
export class OpenCadViewerElement extends BaseElement {
    canvas = null;
    animId = null;
    currentXml = '';
    session = null;
    activeModel = null;
    lilController = null;
    static get observedAttributes() {
        return [
            'src',
            'cdml-url',
            'cdml',
            'sdk-url',
            'wasm-url',
            'data-gui',
            'data-gui-vars',
            'data-gui-probes',
            'data-gui-exports',
            'data-canary-ext',
            'width',
            'height',
        ];
    }
    connectedCallback() {
        this.mountViewer();
    }
    disconnectedCallback() {
        if (this.animId)
            cancelAnimationFrame(this.animId);
        if (this.lilController) {
            try {
                this.lilController.destroy();
            }
            catch { }
            this.lilController = null;
        }
        if (this.session) {
            this.session.clear();
            this.session.dispose();
            this.session = null;
            this.activeModel = null;
        }
    }
    attributeChangedCallback(name, oldValue, newValue) {
        if (oldValue !== newValue && this.canvas) {
            if (name === 'src' || name === 'cdml-url' || name === 'cdml') {
                this.loadAndRender();
            }
            else if (name.startsWith('data-gui')) {
                this.updateGui();
            }
        }
    }
    async mountViewer() {
        // Style container
        this.style.display = 'block';
        this.style.position = 'relative';
        this.style.width = this.getAttribute('width') || '100%';
        this.style.height = this.getAttribute('height') || '100%';
        this.style.overflow = 'hidden';
        // Create 3D canvas
        this.canvas = document.createElement('canvas');
        this.canvas.id = 'cad-canvas';
        this.canvas.setAttribute('data-testid', 'cad-canvas');
        this.canvas.style.width = '100%';
        this.canvas.style.height = '100%';
        this.canvas.style.display = 'block';
        this.appendChild(this.canvas);
        await this.loadAndRender();
    }
    getPreattachedMemory() {
        const globalAny = globalThis;
        if (globalAny.__opencadSharedMemory)
            return globalAny.__opencadSharedMemory;
        if (globalAny.__openCadSharedMemory)
            return globalAny.__openCadSharedMemory;
        if (globalAny.sharedWasmMemory)
            return globalAny.sharedWasmMemory;
        return null;
    }
    validateSameOriginUrl(raw, fallback) {
        if (!raw)
            return fallback;
        const trimmed = raw.trim();
        const low = trimmed.toLowerCase();
        if (low.startsWith('javascript:') || low.startsWith('data:') || low.startsWith('blob:') || low.startsWith('file:')) {
            throw new Error(`Blocked unsafe URL protocol in <opencad-viewer>: ${trimmed}`);
        }
        const base = typeof window !== 'undefined' ? window.location.href : 'http://localhost/';
        const resolved = new URL(trimmed, base);
        if (typeof window !== 'undefined' && resolved.origin !== window.location.origin) {
            throw new Error(`Blocked external-origin URL in <opencad-viewer>: ${resolved.origin}`);
        }
        return resolved.href;
    }
    async ensureSession() {
        if (this.session)
            return this.session;
        const preattached = this.getPreattachedMemory();
        const wasmUrl = this.validateSameOriginUrl(this.getAttribute('wasm-url'), '/cad_kernel.wasm');
        const sdkUrlAttr = this.getAttribute('sdk-url');
        if (sdkUrlAttr) {
            const sdkUrl = this.validateSameOriginUrl(sdkUrlAttr, sdkUrlAttr);
            const sdkMod = await import(/* @vite-ignore */ sdkUrl);
            if (typeof sdkMod?.OpenCad?.initialize !== 'function') {
                throw new Error(`Loaded sdk-url does not export OpenCad.initialize: ${sdkUrl}`);
            }
            this.session = await sdkMod.OpenCad.initialize({
                wasm: {
                    source: wasmUrl,
                    singleSource: '/cad_kernel_single.wasm',
                    shared: preattached ? undefined : 'auto',
                    memory: preattached ?? undefined,
                },
            });
            return this.session;
        }
        this.session = await OpenCad.initialize({
            wasm: {
                source: wasmUrl,
                singleSource: '/cad_kernel_single.wasm',
                shared: preattached ? undefined : 'auto',
                memory: preattached ?? undefined,
            },
        });
        return this.session;
    }
    async resolveCdmlContent() {
        const src = this.getAttribute('src') || this.getAttribute('cdml-url');
        let xml = this.getAttribute('cdml') || '';
        // Check inline <script type="application/cdml+xml">
        if (!src && !xml) {
            const scriptTag = this.querySelector('script[type="application/cdml+xml"]');
            if (scriptTag) {
                xml = scriptTag.textContent || '';
            }
        }
        const imports = {};
        if (src) {
            const fullUrl = new URL(src, window.location.href);
            const resp = await fetch(fullUrl.toString());
            xml = await resp.text();
            // Resolve relative <import src="..."/>
            const importMatches = xml.matchAll(/<import\s+[^>]*src="([^"]+)"/g);
            for (const m of importMatches) {
                const importSrc = m[1];
                try {
                    const importUrl = new URL(importSrc, fullUrl).toString();
                    const impResp = await fetch(importUrl);
                    if (impResp.ok) {
                        imports[importSrc] = await impResp.text();
                    }
                }
                catch (e) {
                    console.warn('Failed to load CDML import:', importSrc, e);
                }
            }
        }
        return { xml, imports };
    }
    async loadAndRender() {
        const { xml, imports } = await this.resolveCdmlContent();
        if (!xml)
            return;
        this.currentXml = xml;
        const session = await this.ensureSession();
        // Canonical workflow: clear -> cdml -> exports.toThreeData()
        session.clear();
        let model = session.cdml(xml, { imports });
        if (model.status === 0) {
            const runCanary = this.getAttribute('data-canary-ext') === 'true';
            if (runCanary) {
                try {
                    const cResp = await fetch('/ext_field_canary.wasm');
                    const cBytes = await cResp.arrayBuffer();
                    const { instance: cInst } = await WebAssembly.instantiate(cBytes, {
                        env: { memory: session.memory },
                        opencad: {
                            field_alloc: () => 0,
                            field_eval_scalar: () => 0.0,
                            field_eval_vec3: () => { },
                            cmd_write: () => { },
                        },
                    });
                    cInst.exports.extension_tick(16.0);
                    model = session.cdml(xml, { imports });
                }
                catch (e) {
                    console.warn('Canary run error:', e);
                }
            }
            if (model.status === 0) {
                this.activeModel = model;
                const threeData = model.exports.toThreeData();
                await this.renderThreeData(threeData);
                this.updateGui();
            }
        }
    }
    async renderThreeData(data) {
        if (data.vertexCount === 0 || data.triangleCount === 0)
            return;
        const { positions, normals, indices } = data;
        const globalAny = globalThis;
        const THREE = globalAny.THREE ?? (await Function('return import("three")')().catch(() => null));
        if (!THREE || !this.canvas)
            return;
        if (!this._scene) {
            const scene = new THREE.Scene();
            const camera = new THREE.PerspectiveCamera(45, this.canvas.clientWidth / Math.max(1, this.canvas.clientHeight), 0.1, 1000);
            camera.position.set(60, 60, 80);
            camera.lookAt(0, 0, 0);
            const renderer = new THREE.WebGLRenderer({
                canvas: this.canvas,
                antialias: true,
                alpha: false,
            });
            renderer.setSize(this.canvas.clientWidth, this.canvas.clientHeight, false);
            renderer.setClearColor(0x11141a, 1.0);
            const amb = new THREE.AmbientLight(0xffffff, 0.7);
            const dir1 = new THREE.DirectionalLight(0xffffff, 0.8);
            dir1.position.set(50, 80, 50);
            scene.add(amb);
            scene.add(dir1);
            const geom = new THREE.BufferGeometry();
            geom.setAttribute('position', new THREE.BufferAttribute(positions, 3));
            geom.setAttribute('normal', new THREE.BufferAttribute(normals, 3));
            geom.setIndex(new THREE.BufferAttribute(indices, 1));
            geom.computeBoundingBox();
            const mat = new THREE.MeshStandardMaterial({
                color: 0x768fa5,
                roughness: 0.35,
                metalness: 0.1,
                side: THREE.DoubleSide,
            });
            const mesh = new THREE.Mesh(geom, mat);
            scene.add(mesh);
            this._scene = scene;
            this._camera = camera;
            this._renderer = renderer;
            this._mesh = mesh;
            const renderLoop = () => {
                renderer.render(scene, camera);
                this.animId = requestAnimationFrame(renderLoop);
            };
            this.animId = requestAnimationFrame(renderLoop);
            new ResizeObserver(() => {
                if (!this.canvas)
                    return;
                const w = this.canvas.clientWidth;
                const h = this.canvas.clientHeight;
                if (w > 0 && h > 0) {
                    camera.aspect = w / h;
                    camera.updateProjectionMatrix();
                    renderer.setSize(w, h, false);
                }
            }).observe(this);
        }
        else {
            const geom = new THREE.BufferGeometry();
            geom.setAttribute('position', new THREE.BufferAttribute(positions, 3));
            geom.setAttribute('normal', new THREE.BufferAttribute(normals, 3));
            geom.setIndex(new THREE.BufferAttribute(indices, 1));
            geom.computeBoundingBox();
            this._mesh.geometry.dispose();
            this._mesh.geometry = geom;
        }
    }
    updateGui() {
        const dataGui = this.getAttribute('data-gui');
        const isGuiDisabled = dataGui === 'false';
        if (isGuiDisabled) {
            if (this.lilController) {
                this.lilController.destroy();
                this.lilController = null;
            }
            const existing = this.querySelector('.lil-gui');
            if (existing)
                existing.remove();
            return;
        }
        const varsAttr = this.getAttribute('data-gui-vars');
        const probesAttr = this.getAttribute('data-gui-probes');
        const exportsAttr = this.getAttribute('data-gui-exports');
        const varsFilter = varsAttr ? varsAttr.split(',').map((s) => s.trim()).filter(Boolean) : undefined;
        const probesFilter = probesAttr ? probesAttr.split(',').map((s) => s.trim()).filter(Boolean) : undefined;
        const exportsFilter = exportsAttr ? exportsAttr.split(',').map((s) => s.trim()).filter(Boolean) : undefined;
        // Parse params from CDML
        const params = {};
        const varMatches = this.currentXml.matchAll(/<var\s+([^>]+)\/>/g);
        for (const m of varMatches) {
            const attrs = m[1];
            const idM = attrs.match(/id="([^"]+)"/);
            const valM = attrs.match(/value="([^"]+)"/);
            if (idM && valM) {
                const id = idM[1];
                const val = parseFloat(valM[1]);
                const minM = attrs.match(/min="([^"]+)"/);
                const maxM = attrs.match(/max="([^"]+)"/);
                params[id] = {
                    value: val,
                    min: minM ? parseFloat(minM[1]) : 0,
                    max: maxM ? parseFloat(maxM[1]) : val * 2,
                };
            }
        }
        // Read live probes strictly through the SDK exports accessor
        const probeValues = {};
        if (this.activeModel && this.activeModel.status === 0) {
            const probeMatches = this.currentXml.matchAll(/<probe\s+[^>]*id="([^"]+)"/g);
            for (const m of probeMatches) {
                const pid = m[1];
                try {
                    probeValues[pid] = this.activeModel.exports.probe(pid);
                }
                catch {
                    // probe not evaluated
                }
            }
        }
        const globalAny = globalThis;
        const LilControllerClass = globalAny.LilController;
        if (!LilControllerClass)
            return;
        if (!this.lilController) {
            this.lilController = new LilControllerClass(this, {
                vars: varsFilter,
                probes: probesFilter,
                exports: exportsFilter,
                params,
                probeValues,
                onParamChange: async (key, val) => {
                    if (this.activeModel) {
                        const st = this.activeModel.setVar(key, val);
                        if (st === 0) {
                            await this.renderThreeData(this.activeModel.exports.toThreeData());
                        }
                    }
                },
            });
        }
        else {
            this.lilController.setConfig({
                vars: varsFilter,
                probes: probesFilter,
                exports: exportsFilter,
                params,
                probeValues,
            });
        }
    }
}
export class OpenCadStudioElement extends OpenCadViewerElement {
}
if (typeof customElements !== 'undefined') {
    if (!customElements.get('opencad-viewer')) {
        customElements.define('opencad-viewer', OpenCadViewerElement);
    }
    if (!customElements.get('opencad-studio')) {
        customElements.define('opencad-studio', OpenCadStudioElement);
    }
}
//# sourceMappingURL=element.js.map