/**
 * @file surface_probe.ts
 * Differential Surface & Topology Probe overlay.
 * Hidden on initial load until the user clicks a face or edge.
 * Shows world (x,y,z), normal (nx,ny,nz), curvatures (k_min, k_max, k_gauss, k_mean),
 * and 192-bit TopoId with 1-click Copy `from_id(...)` and Copy Predicate buttons.
 */

export interface DifferentialProbeData {
  kind: 'face' | 'edge';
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

export class SurfaceProbePanel {
  private rootEl: HTMLElement;
  private bodyEl: HTMLDivElement;
  private feedbackEl: HTMLSpanElement;
  private current: DifferentialProbeData | null = null;
  private onInsertSnippet: (snippet: string) => void;

  constructor(container: HTMLElement, onInsertSnippet: (snippet: string) => void) {
    this.onInsertSnippet = onInsertSnippet;
    this.rootEl = document.createElement('aside');
    this.rootEl.id = 'surface-probe-panel';
    this.rootEl.className = 'surface-probe-panel';
    this.rootEl.setAttribute('data-testid', 'surface-probe');
    this.rootEl.style.display = 'none';
    this.rootEl.innerHTML = `
      <div class="probe-header">
        <span class="probe-title">Surface &amp; Topology Probe</span>
        <button type="button" id="probe-close-btn" class="panel-close-btn" aria-label="Close Surface Probe">&#x2715;</button>
      </div>
      <div class="probe-body" id="probe-body"></div>
      <div class="probe-actions">
        <button type="button" id="btn-copy-from-id" class="lil-action-btn" data-testid="btn-copy-from-id">Copy from_id(...)</button>
        <button type="button" id="btn-copy-predicate" class="lil-action-btn" data-testid="btn-copy-predicate">Copy Predicate</button>
        <span id="probe-feedback" class="probe-feedback"></span>
      </div>
    `;
    container.appendChild(this.rootEl);

    this.bodyEl = this.rootEl.querySelector('#probe-body') as HTMLDivElement;
    this.feedbackEl = this.rootEl.querySelector('#probe-feedback') as HTMLSpanElement;

    this.rootEl.querySelector('#probe-close-btn')?.addEventListener('click', () => this.hide());
    this.rootEl.querySelector('#btn-copy-from-id')?.addEventListener('click', () => this.copyAction('from_id'));
    this.rootEl.querySelector('#btn-copy-predicate')?.addEventListener('click', () => this.copyAction('predicate'));
  }

  public show(data: DifferentialProbeData): void {
    this.current = data;
    this.rootEl.style.display = 'flex';
    this.feedbackEl.textContent = '';
    const fmt = (n: number) => (Number.isFinite(n) ? n.toFixed(4) : '0.0000');
    this.bodyEl.innerHTML = `
      <span class="probe-k">Entity</span><span class="probe-v">${data.kind.toUpperCase()}</span>
      <span class="probe-k">Point</span><span class="probe-v">(${fmt(data.point[0])}, ${fmt(data.point[1])}, ${fmt(data.point[2])})</span>
      <span class="probe-k">Normal</span><span class="probe-v">(${fmt(data.normal[0])}, ${fmt(data.normal[1])}, ${fmt(data.normal[2])})</span>
      <span class="probe-k">k_min / k_max</span><span class="probe-v">${fmt(data.k_min)} / ${fmt(data.k_max)}</span>
      <span class="probe-k">k_gauss / k_mean</span><span class="probe-v accent">${fmt(data.k_gauss)} / ${fmt(data.k_mean)}</span>
      ${data.feature_id || data.branch_id ? `<span class="probe-k">IDs</span><span class="probe-v">${data.feature_id ?? '—'} / ${data.branch_id ?? '—'}</span>` : ''}
      <span class="probe-k">TopoId (192-bit)</span><span class="probe-v probe-hex" data-testid="probe-topoid" title="0x${data.hex192}">0x${data.hex192.slice(0, 16)}…${data.hex192.slice(-8)}</span>
    `;
  }

  public hide(): void {
    this.current = null;
    this.rootEl.style.display = 'none';
  }

  public isVisible(): boolean {
    return this.rootEl.style.display !== 'none';
  }

  private copyAction(kind: 'from_id' | 'predicate'): void {
    if (!this.current) return;
    const d = this.current;
    const text =
      kind === 'from_id'
        ? d.from_id
        : `abs(nx - (${d.normal[0].toFixed(3)})) < 0.05 && abs(ny - (${d.normal[1].toFixed(3)})) < 0.05 && abs(nz - (${d.normal[2].toFixed(3)})) < 0.05`;
    if (navigator.clipboard && typeof navigator.clipboard.writeText === 'function') {
      navigator.clipboard.writeText(text).catch(() => {});
    }
    this.onInsertSnippet(text);
    this.feedbackEl.textContent = kind === 'from_id' ? 'Inserted from_id' : 'Inserted predicate';
  }
}
