import * as THREE from 'three';
import { CadViewer } from '../renderer/viewer';
import { CadWorkerBridge } from '../worker/worker_bridge';

export interface SectionViewPreset {
  id: string;
  label: string;
  axisTag: string;
  origin: [number, number, number];
  normal: [number, number, number];
  hatchSpacing: number;
  hatchAngle: number;
  includeBackground: boolean;
}

export class SectionInspector {
  private container: HTMLElement;
  private viewer: CadViewer;
  private bridge: CadWorkerBridge;
  private onTriggerDownload: (filename: string, content: string | Uint8Array, mime: string) => void;
  private onToggleStateChange?: (open: boolean) => void;
  private onCanaryToggle?: (enabled: boolean) => void;
  private onUploadFieldGrid?: (desc: { slot: number; data: Float32Array; grid: [number, number, number]; bbox?: [number, number, number, number, number, number] }) => void;
  private onClearField?: () => void;

  private rootEl: HTMLDivElement;
  private chipGroupEl: HTMLDivElement;
  private clipCheckbox: HTMLInputElement;
  private offsetSlider: HTMLInputElement;
  private offsetLabel: HTMLSpanElement;
  private canvas: HTMLCanvasElement;
  private ansiImgEl: HTMLImageElement;
  private readoutEl: HTMLDivElement;
  private canaryBtn: HTMLButtonElement;
  private canaryHintEl: HTMLDivElement;
  private probesListEl: HTMLDivElement;

  private previewMode: 'sdf' | 'ansi31' = 'sdf';
  private memoryMode: 'SAB' | 'Single' = 'Single';
  private canaryEnabled = false;
  private isOpen = false;
  private normalSign = 1;
  private activePresetId = '__XY';
  private baseNormal = new THREE.Vector3(0, 0, 1);
  private activeNormal = new THREE.Vector3(0, 0, 1);
  private activeOrigin = new THREE.Vector3(0, 0, 0);
  private minOffset = -50;
  private maxOffset = 50;
  private halfU = 30;
  private halfV = 30;
  private hatchSpacing = 2.0;
  private hatchAngle = 45.0;
  private includeBg = true;
  private presets: SectionViewPreset[] = [];

  private lastGrid: Float32Array | null = null;
  private sliceTimer: number | null = null;

  constructor(options: {
    container: HTMLElement;
    viewer: CadViewer;
    bridge: CadWorkerBridge;
    onDownload: (filename: string, content: string | Uint8Array, mime: string) => void;
    onToggleStateChange?: (open: boolean) => void;
    onCanaryToggle?: (enabled: boolean) => void;
    onUploadFieldGrid?: (desc: { slot: number; data: Float32Array; grid: [number, number, number]; bbox?: [number, number, number, number, number, number] }) => void;
    onClearField?: () => void;
  }) {
    this.container = options.container;
    this.viewer = options.viewer;
    this.bridge = options.bridge;
    this.onTriggerDownload = options.onDownload;
    this.onToggleStateChange = options.onToggleStateChange;
    this.onCanaryToggle = options.onCanaryToggle;
    this.onUploadFieldGrid = options.onUploadFieldGrid;
    this.onClearField = options.onClearField;

    this.rootEl = document.createElement('div');
    this.rootEl.id = 'section-inspector-panel';
    this.rootEl.className = 'section-inspector-panel';
    this.rootEl.setAttribute('data-testid', 'section-inspector-panel');

    this.rootEl.innerHTML = `
      <div class="section-panel-header">
        <span class="section-panel-title">Section &amp; Field</span>
        <button id="sec-close-btn" class="panel-close-btn" type="button" aria-label="Close Section Inspector">&#x2715;</button>
      </div>
      <div id="sec-chip-group" class="section-chip-group" role="radiogroup" aria-label="Section Plane"></div>
      <div class="section-chip-hint">Click active plane chip again to flip cut normal</div>
      <div class="section-controls-row">
        <label class="studio-checkbox-label">
          <input id="sec-clip-toggle" type="checkbox" checked />
          <span>3D Clip</span>
        </label>
        <span>Offset: <strong id="sec-offset-val">0.0 mm</strong></span>
      </div>
      <input id="sec-offset-slider" class="lil-slider" type="range" min="-50" max="50" step="0.1" value="0" />
      <div class="section-chip-group" role="group" aria-label="2D Preview Mode">
        <button id="sec-mode-sdf" class="studio-chip active" type="button">2D SDF</button>
        <button id="sec-mode-ansi" class="studio-chip" type="button">2D ANSI31</button>
      </div>
      <div class="section-canvas-frame">
        <canvas id="sec-sdf-canvas" class="section-sdf-canvas" width="244" height="224"></canvas>
        <img id="sec-ansi-img" class="section-ansi-img" alt="2D ANSI31 section preview" style="display:none;" />
      </div>
      <div id="sec-sdf-readout" class="section-sdf-readout">
        F(x,y,z): hover slice for signed field
      </div>
      <div class="section-download-row">
        <button id="sec-dl-svg" class="lil-action-btn" type="button">SVG</button>
        <button id="sec-dl-dxf" class="lil-action-btn" type="button">DXF</button>
        <button id="sec-dl-cutaway" class="lil-action-btn" type="button">Cutaway PNG</button>
      </div>
      <div class="section-field-box">
        <div class="section-panel-title" style="margin-bottom:4px;">Field Overlay (plasma)</div>
        <button id="btn-canary-field" class="lil-action-btn" type="button" data-testid="btn-canary-field">Run Canary Field (0x1F0000)</button>
        <div id="canary-field-hint" class="section-chip-hint" data-testid="canary-field-hint"></div>
        <div class="section-download-row" style="margin-top:4px;">
          <label class="lil-action-btn" style="cursor:pointer;">
            Load Field Grid
            <input id="input-field-grid" type="file" accept=".json,.bin" data-testid="input-field-grid" style="display:none;" />
          </label>
          <button id="btn-clear-field" class="lil-action-btn" type="button" data-testid="btn-clear-field">Clear Field</button>
        </div>
        <div id="sec-probes-list" class="section-probes-list"></div>
      </div>
    `;

    this.container.appendChild(this.rootEl);

    this.chipGroupEl = this.rootEl.querySelector('#sec-chip-group') as HTMLDivElement;
    this.clipCheckbox = this.rootEl.querySelector('#sec-clip-toggle') as HTMLInputElement;
    this.offsetSlider = this.rootEl.querySelector('#sec-offset-slider') as HTMLInputElement;
    this.offsetLabel = this.rootEl.querySelector('#sec-offset-val') as HTMLSpanElement;
    this.canvas = this.rootEl.querySelector('#sec-sdf-canvas') as HTMLCanvasElement;
    this.ansiImgEl = this.rootEl.querySelector('#sec-ansi-img') as HTMLImageElement;
    this.readoutEl = this.rootEl.querySelector('#sec-sdf-readout') as HTMLDivElement;
    this.canaryBtn = this.rootEl.querySelector('#btn-canary-field') as HTMLButtonElement;
    this.canaryHintEl = this.rootEl.querySelector('#canary-field-hint') as HTMLDivElement;
    this.probesListEl = this.rootEl.querySelector('#sec-probes-list') as HTMLDivElement;

    this.rootEl.querySelector('#sec-close-btn')?.addEventListener('click', () => this.setOpen(false));
    this.clipCheckbox.addEventListener('change', () => this.applyClipAndScheduleSlice(96));

    this.offsetSlider.addEventListener('input', () => {
      const off = Number(this.offsetSlider.value);
      this.activeOrigin.copy(this.baseNormal).multiplyScalar(off);
      this.offsetLabel.textContent = `${off.toFixed(1)} mm`;
      this.applyClipAndScheduleSlice(64);
    });
    this.offsetSlider.addEventListener('change', () => {
      this.applyClipAndScheduleSlice(96);
    });

    this.rootEl.querySelector('#sec-mode-sdf')?.addEventListener('click', () => this.setPreviewMode('sdf'));
    this.rootEl.querySelector('#sec-mode-ansi')?.addEventListener('click', () => this.setPreviewMode('ansi31'));
    this.rootEl.querySelector('#sec-dl-svg')?.addEventListener('click', () => this.downloadSection('svg'));
    this.rootEl.querySelector('#sec-dl-dxf')?.addEventListener('click', () => this.downloadSection('dxf'));
    this.rootEl.querySelector('#sec-dl-cutaway')?.addEventListener('click', () => this.downloadCutawayPng());

    this.canaryBtn.addEventListener('click', () => {
      if (this.memoryMode !== 'SAB') return;
      this.canaryEnabled = !this.canaryEnabled;
      this.canaryBtn.textContent = this.canaryEnabled ? 'Disable Canary Field' : 'Run Canary Field (0x1F0000)';
      this.onCanaryToggle?.(this.canaryEnabled);
    });

    this.rootEl.querySelector('#btn-clear-field')?.addEventListener('click', () => {
      this.canaryEnabled = false;
      this.canaryBtn.textContent = 'Run Canary Field (0x1F0000)';
      this.onClearField?.();
    });

    this.rootEl.querySelector('#input-field-grid')?.addEventListener('change', async (e) => {
      const file = (e.target as HTMLInputElement).files?.[0];
      if (!file) return;
      try {
        if (file.name.toLowerCase().endsWith('.json')) {
          const parsed = JSON.parse(await file.text());
          if (Array.isArray(parsed.values) && Array.isArray(parsed.grid) && parsed.grid.length === 3) {
            this.onUploadFieldGrid?.({
              slot: Number(parsed.slot ?? 0),
              grid: [Number(parsed.grid[0]), Number(parsed.grid[1]), Number(parsed.grid[2])],
              bbox: Array.isArray(parsed.bbox) && parsed.bbox.length === 6 ? parsed.bbox as [number, number, number, number, number, number] : undefined,
              data: new Float32Array(parsed.values),
            });
          }
        } else {
          const raw = new Float32Array(await file.arrayBuffer());
          const side = Math.max(1, Math.round(Math.cbrt(raw.length)));
          if (side * side * side === raw.length) {
            this.onUploadFieldGrid?.({ slot: 0, grid: [side, side, side], data: raw });
          } else {
            this.readoutEl.textContent = 'Binary grid must be cubic N^3 float32.';
          }
        }
      } catch (err: any) {
        this.readoutEl.textContent = `Field load failed: ${err?.message || err}`;
      }
      (e.target as HTMLInputElement).value = '';
    });

    this.canvas.addEventListener('mousemove', (e) => this.handleCanvasHover(e));
    this.canvas.addEventListener('mouseleave', () => {
      this.readoutEl.textContent = 'F(x,y,z): hover slice for signed field';
    });

    this.setMemoryMode('Single');
    this.setSectionPresets([]);
  }

  public setMemoryMode(mode: 'SAB' | 'Single'): void {
    this.memoryMode = mode;
    if (mode === 'Single') {
      this.canaryBtn.disabled = true;
      this.canaryBtn.textContent = 'Needs SharedArrayBuffer';
      this.canaryHintEl.textContent = 'Local field grids still work via Load Field Grid.';
    } else {
      this.canaryBtn.disabled = false;
      this.canaryBtn.textContent = this.canaryEnabled ? 'Disable Canary Field' : 'Run Canary Field (0x1F0000)';
      this.canaryHintEl.textContent = 'SharedArrayBuffer active (0x1F0000).';
    }
  }

  public setProbes(probes: Record<string, number>): void {
    const entries = Object.entries(probes);
    if (entries.length === 0) {
      this.probesListEl.textContent = '';
      return;
    }
    this.probesListEl.innerHTML = entries
      .map(([k, v]) => `<div class="sec-probe-row"><span>${k}</span><strong>${Number.isFinite(v) ? v.toFixed(2) : String(v)}</strong></div>`)
      .join('');
  }

  private setPreviewMode(mode: 'sdf' | 'ansi31'): void {
    this.previewMode = mode;
    this.rootEl.querySelector('#sec-mode-sdf')?.classList.toggle('active', mode === 'sdf');
    this.rootEl.querySelector('#sec-mode-ansi')?.classList.toggle('active', mode === 'ansi31');
    this.canvas.style.display = mode === 'sdf' ? 'block' : 'none';
    this.ansiImgEl.style.display = mode === 'ansi31' ? 'block' : 'none';
    if (mode === 'ansi31') {
      void this.refreshAnsi31Preview();
    }
  }

  private async refreshAnsi31Preview(): Promise<void> {
    const png = await this.bridge.renderCDMLSectionImage({
      mode: '2d',
      origin: [this.activeOrigin.x, this.activeOrigin.y, this.activeOrigin.z],
      normal: [this.activeNormal.x, this.activeNormal.y, this.activeNormal.z],
      hatchSpacing: this.hatchSpacing,
      hatchAngle: this.hatchAngle,
      background: this.includeBg,
      width: 488,
      height: 448,
    });
    if (png && png.length > 8) {
      const prev = this.ansiImgEl.dataset.blobUrl;
      const url = URL.createObjectURL(new Blob([png.slice()], { type: 'image/png' }));
      this.ansiImgEl.src = url;
      this.ansiImgEl.dataset.blobUrl = url;
      if (prev) URL.revokeObjectURL(prev);
      this.readoutEl.textContent = `2D ANSI31 PNG (${png.length} B)`;
    }
  }

  public getActivePlane(): { origin: [number, number, number]; normal: [number, number, number]; hatchSpacing: number; hatchAngle: number; background: boolean } {
    return {
      origin: [this.activeOrigin.x, this.activeOrigin.y, this.activeOrigin.z],
      normal: [this.activeNormal.x, this.activeNormal.y, this.activeNormal.z],
      hatchSpacing: this.hatchSpacing,
      hatchAngle: this.hatchAngle,
      background: this.includeBg,
    };
  }

  private async downloadCutawayPng(): Promise<void> {
    const png = await this.bridge.renderCDMLSectionImage({
      mode: 'cutaway3d',
      origin: [this.activeOrigin.x, this.activeOrigin.y, this.activeOrigin.z],
      normal: [this.activeNormal.x, this.activeNormal.y, this.activeNormal.z],
      hatchSpacing: this.hatchSpacing,
      hatchAngle: this.hatchAngle,
      background: this.includeBg,
      width: 1024,
      height: 768,
    });
    if (!png || png.length === 0) return;
    this.onTriggerDownload('opencad-cutaway.png', png, 'image/png');
  }

  public isOpened(): boolean {
    return this.isOpen;
  }

  public setOpen(open: boolean): void {
    this.isOpen = open;
    if (this.previewMode === 'ansi31') {
      void this.refreshAnsi31Preview();
    }
    this.rootEl.classList.toggle('open', open);
    if (open) {
      this.recomputeBoundsForActivePlane();
      this.applyClipAndScheduleSlice(96);
    } else {
      this.viewer.setSectionPlane(false, this.activeOrigin, this.activeNormal, false);
    }
    this.onToggleStateChange?.(open);
  }

  public refreshTheme(): void {
    if (this.lastGrid && this.isOpen) {
      this.drawContourGrid(this.lastGrid);
    }
  }

  public setSectionPresets(
    cdmlViews: Array<{
      id: string;
      origin: [number, number, number];
      normal: [number, number, number];
      hatch_spacing: number;
      hatch_angle: number;
      include_background: boolean;
    }>
  ): void {
    const builtins: SectionViewPreset[] = [
      { id: '__XY', label: 'XY', axisTag: 'Z', origin: [0, 0, 0], normal: [0, 0, 1], hatchSpacing: 2.0, hatchAngle: 45, includeBackground: true },
      { id: '__XZ', label: 'XZ', axisTag: 'Y', origin: [0, 0, 0], normal: [0, 1, 0], hatchSpacing: 2.0, hatchAngle: 45, includeBackground: true },
      { id: '__YZ', label: 'YZ', axisTag: 'X', origin: [0, 0, 0], normal: [1, 0, 0], hatchSpacing: 2.0, hatchAngle: 45, includeBackground: true },
    ];
    const custom: SectionViewPreset[] = cdmlViews.map((v) => ({
      id: v.id,
      label: v.id,
      axisTag: 'N',
      origin: v.origin,
      normal: v.normal,
      hatchSpacing: v.hatch_spacing,
      hatchAngle: v.hatch_angle,
      includeBackground: v.include_background,
    }));

    this.presets = [...custom, ...builtins];
    if (!this.presets.some((p) => p.id === this.activePresetId)) {
      this.activePresetId = custom.length > 0 ? custom[0].id : '__XY';
    }
    this.renderChips();
    this.selectPresetById(this.activePresetId, false);
  }

  public refreshForUpdatedModel(): void {
    if (!this.isOpen) return;
    this.recomputeBoundsForActivePlane();
    this.applyClipAndScheduleSlice(96);
  }

  private handleChipClick(id: string): void {
    if (this.activePresetId === id) {
      // Click twice on active chip -> flip cutting normal
      this.normalSign *= -1;
      this.activeNormal.copy(this.baseNormal).multiplyScalar(this.normalSign);
      this.renderChips();
      this.applyClipAndScheduleSlice(96);
      return;
    }
    this.selectPresetById(id, true);
  }

  private renderChips(): void {
    this.chipGroupEl.innerHTML = '';
    for (const p of this.presets) {
      const isActive = p.id === this.activePresetId;
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.className = isActive ? 'studio-chip active' : 'studio-chip';
      btn.setAttribute('role', 'radio');
      btn.setAttribute('aria-checked', isActive ? 'true' : 'false');
      btn.setAttribute('data-sec-chip', p.id);
      const signStr = isActive ? ` ${this.normalSign >= 0 ? '+' : '−'}${p.axisTag}` : '';
      btn.textContent = `${p.label}${signStr}`;
      btn.title = isActive ? `Click again to flip ${p.label} normal` : `Select ${p.label} section plane`;
      btn.addEventListener('click', () => this.handleChipClick(p.id));
      this.chipGroupEl.appendChild(btn);
    }
  }

  private selectPresetById(id: string, triggerSlice: boolean): void {
    const preset = this.presets.find((p) => p.id === id) ?? this.presets[0];
    if (!preset) return;
    this.activePresetId = preset.id;
    this.normalSign = 1;
    this.baseNormal.set(preset.normal[0], preset.normal[1], preset.normal[2]).normalize();
    this.activeNormal.copy(this.baseNormal);
    this.activeOrigin.set(preset.origin[0], preset.origin[1], preset.origin[2]);
    this.hatchSpacing = preset.hatchSpacing;
    this.hatchAngle = preset.hatchAngle;
    this.includeBg = preset.includeBackground;
    this.renderChips();
    this.recomputeBoundsForActivePlane();
    if (triggerSlice && this.isOpen) {
      this.applyClipAndScheduleSlice(96);
    }
  }

  private recomputeBoundsForActivePlane(): void {
    const bbox = this.viewer.getActiveMeshBBox();
    if (!bbox) {
      this.minOffset = -50;
      this.maxOffset = 50;
      this.halfU = 30;
      this.halfV = 30;
    } else {
      const corners = [
        new THREE.Vector3(bbox.min.x, bbox.min.y, bbox.min.z),
        new THREE.Vector3(bbox.max.x, bbox.min.y, bbox.min.z),
        new THREE.Vector3(bbox.min.x, bbox.max.y, bbox.min.z),
        new THREE.Vector3(bbox.max.x, bbox.max.y, bbox.min.z),
        new THREE.Vector3(bbox.min.x, bbox.min.y, bbox.max.z),
        new THREE.Vector3(bbox.max.x, bbox.min.y, bbox.max.z),
        new THREE.Vector3(bbox.min.x, bbox.max.y, bbox.max.z),
        new THREE.Vector3(bbox.max.x, bbox.max.y, bbox.max.z),
      ];
      let mn = Infinity;
      let mx = -Infinity;
      for (const c of corners) {
        const d = c.dot(this.baseNormal);
        if (d < mn) mn = d;
        if (d > mx) mx = d;
      }
      const pad = Math.max(1.0, (mx - mn) * 0.08);
      this.minOffset = mn - pad;
      this.maxOffset = mx + pad;

      const size = new THREE.Vector3();
      bbox.getSize(size);
      const maxSpan = Math.max(8, size.length() * 0.65);
      this.halfU = maxSpan;
      this.halfV = maxSpan;

      const currentOff = this.activeOrigin.dot(this.baseNormal);
      if (currentOff < this.minOffset || currentOff > this.maxOffset) {
        const mid = 0.5 * (mn + mx);
        this.activeOrigin.copy(this.baseNormal).multiplyScalar(mid);
      }
    }

    const currOff = this.activeOrigin.dot(this.baseNormal);
    this.offsetSlider.min = this.minOffset.toFixed(2);
    this.offsetSlider.max = this.maxOffset.toFixed(2);
    this.offsetSlider.step = Math.max(0.05, (this.maxOffset - this.minOffset) / 160).toFixed(3);
    this.offsetSlider.value = currOff.toFixed(2);
    this.offsetLabel.textContent = `${currOff.toFixed(1)} mm`;
  }

  private applyClipAndScheduleSlice(gridRes: number): void {
    if (this.isOpen) {
      this.viewer.setSectionPlane(this.clipCheckbox.checked, this.activeOrigin, this.activeNormal, true);
    }
    if (this.sliceTimer !== null) window.clearTimeout(this.sliceTimer);
    this.sliceTimer = window.setTimeout(() => {
      this.evaluateAndDrawSlice(gridRes);
    }, gridRes < 96 ? 16 : 30);
  }

  private async evaluateAndDrawSlice(gridRes: number): Promise<void> {
    if (!this.isOpen) return;
    const grid = await this.bridge.evalCDMLSdfSlice({
      origin: [this.activeOrigin.x, this.activeOrigin.y, this.activeOrigin.z],
      normal: [this.activeNormal.x, this.activeNormal.y, this.activeNormal.z],
      halfU: this.halfU,
      halfV: this.halfV,
      gridRes,
    });
    if (!this.isOpen || grid.length < 20) return;
    this.lastGrid = grid;
    this.drawContourGrid(grid);
  }

  private parseCssRgb(val: string, fallback: [number, number, number]): [number, number, number] {
    const clean = val.trim();
    if (clean.startsWith('#') && (clean.length === 7 || clean.length === 4)) {
      if (clean.length === 4) {
        return [
          parseInt(clean[1] + clean[1], 16),
          parseInt(clean[2] + clean[2], 16),
          parseInt(clean[3] + clean[3], 16),
        ];
      }
      return [
        parseInt(clean.slice(1, 3), 16),
        parseInt(clean.slice(3, 5), 16),
        parseInt(clean.slice(5, 7), 16),
      ];
    }
    const parts = clean.match(/\d+/g);
    if (parts && parts.length >= 3) {
      return [Number(parts[0]), Number(parts[1]), Number(parts[2])];
    }
    return fallback;
  }

  private drawContourGrid(grid: Float32Array): void {
    const res = Math.round(grid[0]);
    const maxAbs = Math.max(1e-4, grid[3]);
    const w = this.canvas.width;
    const h = this.canvas.height;
    const ctx = this.canvas.getContext('2d');
    if (!ctx || res < 4) return;

    const cs = getComputedStyle(document.documentElement);
    const paperRgb = this.parseCssRgb(cs.getPropertyValue('--paper'), [255, 255, 255]);
    const surfaceRgb = this.parseCssRgb(cs.getPropertyValue('--surface-2'), [239, 239, 241]);
    const accentRgb = this.parseCssRgb(cs.getPropertyValue('--accent'), [12, 113, 228]);
    const accentDeepRgb = this.parseCssRgb(cs.getPropertyValue('--accent-deep'), [10, 80, 168]);
    const inkColor = cs.getPropertyValue('--ink').trim() || '#18181b';
    const isDark = document.documentElement.getAttribute('data-theme') === 'dark';

    const lerp = (a: [number, number, number], b: [number, number, number], t: number) => [
      Math.round(a[0] + (b[0] - a[0]) * t),
      Math.round(a[1] + (b[1] - a[1]) * t),
      Math.round(a[2] + (b[2] - a[2]) * t),
    ];

    const img = ctx.createImageData(res, res);
    for (let iy = 0; iy < res; iy++) {
      const dstY = res - 1 - iy;
      for (let ix = 0; ix < res; ix++) {
        const val = grid[4 + iy * res + ix];
        const off = (dstY * res + ix) * 4;
        if (val <= 0) {
          // Inside solid: cobalt azure tint from --accent to --accent-deep
          const t = Math.min(1, Math.abs(val) / (maxAbs * 0.5 + 1e-6));
          const c = lerp(accentRgb, accentDeepRgb, t);
          img.data[off + 0] = c[0];
          img.data[off + 1] = c[1];
          img.data[off + 2] = c[2];
          img.data[off + 3] = 255;
        } else {
          // Exterior field: theme-aligned --surface-2 fading into --paper
          const t = Math.min(1, val / (maxAbs * 0.65 + 1e-6));
          const c = lerp(surfaceRgb, paperRgb, t);
          img.data[off + 0] = c[0];
          img.data[off + 1] = c[1];
          img.data[off + 2] = c[2];
          img.data[off + 3] = 255;
        }
      }
    }

    const offscreen = document.createElement('canvas');
    offscreen.width = res;
    offscreen.height = res;
    const octx = offscreen.getContext('2d');
    if (octx) {
      octx.putImageData(img, 0, 0);
      ctx.imageSmoothingEnabled = true;
      ctx.drawImage(offscreen, 0, 0, w, h);
    }

    const stepLevel = Math.max(0.5, maxAbs * 0.16);
    const levels: Array<{ iso: number; color: string; lineWidth: number }> = [
      { iso: -stepLevel * 2, color: 'rgba(255,255,255,0.28)', lineWidth: 0.7 },
      { iso: -stepLevel, color: 'rgba(255,255,255,0.42)', lineWidth: 0.8 },
      { iso: stepLevel, color: isDark ? 'rgba(244,244,246,0.20)' : 'rgba(24,24,27,0.18)', lineWidth: 0.8 },
      { iso: stepLevel * 2, color: isDark ? 'rgba(244,244,246,0.12)' : 'rgba(24,24,27,0.12)', lineWidth: 0.7 },
      { iso: 0.0, color: inkColor, lineWidth: 2.0 },
    ];

    const sx = w / (res - 1);
    const sy = h / (res - 1);

    for (const lv of levels) {
      ctx.beginPath();
      ctx.strokeStyle = lv.color;
      ctx.lineWidth = lv.lineWidth;

      for (let iy = 0; iy < res - 1; iy++) {
        for (let ix = 0; ix < res - 1; ix++) {
          const v00 = grid[4 + iy * res + ix] - lv.iso;
          const v10 = grid[4 + iy * res + (ix + 1)] - lv.iso;
          const v11 = grid[4 + (iy + 1) * res + (ix + 1)] - lv.iso;
          const v01 = grid[4 + (iy + 1) * res + ix] - lv.iso;

          const b0 = v00 <= 0 ? 1 : 0;
          const b1 = v10 <= 0 ? 2 : 0;
          const b2 = v11 <= 0 ? 4 : 0;
          const b3 = v01 <= 0 ? 8 : 0;
          const code = b0 | b1 | b2 | b3;
          if (code === 0 || code === 15) continue;

          const interp = (a: number, b: number) => {
            const denom = a - b;
            return Math.abs(denom) > 1e-12 ? Math.max(0, Math.min(1, a / denom)) : 0.5;
          };

          const pts: Array<[number, number]> = [];
          if ((b0 !== 0) !== (b1 !== 0)) pts.push([(ix + interp(v00, v10)) * sx, h - iy * sy]);
          if ((b1 !== 0) !== (b2 !== 0)) pts.push([(ix + 1) * sx, h - (iy + interp(v10, v11)) * sy]);
          if ((b2 !== 0) !== (b3 !== 0)) pts.push([(ix + 1 - interp(v11, v01)) * sx, h - (iy + 1) * sy]);
          if ((b3 !== 0) !== (b0 !== 0)) pts.push([ix * sx, h - (iy + 1 - interp(v01, v00)) * sy]);

          if (pts.length >= 2) {
            ctx.moveTo(pts[0][0], pts[0][1]);
            ctx.lineTo(pts[1][0], pts[1][1]);
            if (pts.length === 4) {
              ctx.moveTo(pts[2][0], pts[2][1]);
              ctx.lineTo(pts[3][0], pts[3][1]);
            }
          }
        }
      }
      ctx.stroke();
    }
  }

  private handleCanvasHover(e: MouseEvent): void {
    const grid = this.lastGrid;
    if (!grid || grid.length < 20) return;
    const rect = this.canvas.getBoundingClientRect();
    const uNorm = Math.max(0, Math.min(1, (e.clientX - rect.left) / Math.max(1, rect.width)));
    const vNorm = Math.max(0, Math.min(1, 1 - (e.clientY - rect.top) / Math.max(1, rect.height)));

    const res = Math.round(grid[0]);
    const hu = grid[1];
    const hv = grid[2];
    const ix = Math.min(res - 1, Math.max(0, Math.round(uNorm * (res - 1))));
    const iy = Math.min(res - 1, Math.max(0, Math.round(vNorm * (res - 1))));
    const val = grid[4 + iy * res + ix];
    const u = (uNorm * 2 - 1) * hu;
    const v = (vNorm * 2 - 1) * hv;
    this.readoutEl.textContent = `u=${u.toFixed(1)} v=${v.toFixed(1)} mm | F=${val.toFixed(3)}`;
  }

  private async downloadSection(format: 'svg' | 'dxf'): Promise<void> {
    const text = await this.bridge.exportCDMLSectionVector({
      format,
      origin: [this.activeOrigin.x, this.activeOrigin.y, this.activeOrigin.z],
      normal: [this.activeNormal.x, this.activeNormal.y, this.activeNormal.z],
      hatchSpacing: this.hatchSpacing,
      hatchAngle: this.hatchAngle,
      background: this.includeBg,
    });
    if (!text) return;
    const mime = format === 'svg' ? 'image/svg+xml' : 'application/dxf';
    this.onTriggerDownload(`opencad-section.${format}`, text, mime);
  }
}
