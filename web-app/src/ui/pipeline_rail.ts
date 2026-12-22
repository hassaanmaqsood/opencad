/**
 * @file pipeline_rail.ts
 * Passive zero-box top hairline strip displaying the 4-stage SDK pipeline:
 *   INIT -> CDML -> EXPORTS -> CLEAR
 * along with run time (ms), memory mode (SAB / Single), eval count, and budget status.
 */

export type PipelineStage = 'INIT' | 'CDML' | 'EXPORTS' | 'CLEAR';

export interface PipelineRailState {
  stage: PipelineStage;
  elapsedMs?: number;
  memoryMode?: 'SAB' | 'Single';
  evalCount?: number;
  fuelUsed?: number;
  fuelLimit?: number;
  triangleCount?: number;
  maxOutputTriangles?: number;
  budgetClamped?: boolean;
}

export class PipelineRail {
  private rootEl: HTMLElement;
  private stageEls: Record<PipelineStage, HTMLElement>;
  private timingEl: HTMLElement;
  private memEl: HTMLElement;
  private evalEl: HTMLElement;
  private budgetEl: HTMLElement;

  constructor(mount: HTMLElement) {
    this.rootEl = document.createElement('header');
    this.rootEl.id = 'pipeline-rail';
    this.rootEl.className = 'pipeline-rail';
    this.rootEl.setAttribute('data-testid', 'pipeline-rail');
    this.rootEl.innerHTML = `
      <div class="pipeline-stages" aria-label="SDK Pipeline Stages">
        <span class="pipe-step" data-stage="INIT">INIT</span>
        <span class="pipe-arrow" aria-hidden="true">→</span>
        <span class="pipe-step" data-stage="CDML">CDML</span>
        <span class="pipe-arrow" aria-hidden="true">→</span>
        <span class="pipe-step" data-stage="EXPORTS">EXPORTS</span>
        <span class="pipe-arrow" aria-hidden="true">→</span>
        <span class="pipe-step" data-stage="CLEAR">CLEAR</span>
      </div>
      <div class="pipeline-stats">
        <span class="pipe-stat" id="pipe-timing" data-testid="pipeline-timing">0 ms</span>
        <span class="pipe-sep">·</span>
        <span class="pipe-stat pipe-mem" id="pipe-mem-mode" data-testid="pipeline-mem-mode">Single</span>
        <span class="pipe-sep">·</span>
        <span class="pipe-stat" id="pipe-eval-count" data-testid="pipeline-eval-count">evals: 0</span>
        <span class="pipe-sep pipe-hide-sm">·</span>
        <span class="pipe-stat pipe-hide-sm" id="pipe-budget" data-testid="pipeline-budget">Fuel 0%</span>
      </div>
    `;
    mount.prepend(this.rootEl);

    this.stageEls = {
      INIT: this.rootEl.querySelector('[data-stage="INIT"]') as HTMLElement,
      CDML: this.rootEl.querySelector('[data-stage="CDML"]') as HTMLElement,
      EXPORTS: this.rootEl.querySelector('[data-stage="EXPORTS"]') as HTMLElement,
      CLEAR: this.rootEl.querySelector('[data-stage="CLEAR"]') as HTMLElement,
    };
    this.timingEl = this.rootEl.querySelector('#pipe-timing') as HTMLElement;
    this.memEl = this.rootEl.querySelector('#pipe-mem-mode') as HTMLElement;
    this.evalEl = this.rootEl.querySelector('#pipe-eval-count') as HTMLElement;
    this.budgetEl = this.rootEl.querySelector('#pipe-budget') as HTMLElement;
  }

  public update(state: PipelineRailState): void {
    for (const [key, el] of Object.entries(this.stageEls)) {
      el.classList.toggle('active', key === state.stage);
    }
    if (state.elapsedMs !== undefined) {
      this.timingEl.textContent = `${state.elapsedMs.toFixed(1)} ms`;
    }
    if (state.memoryMode) {
      this.memEl.textContent = state.memoryMode;
      this.memEl.classList.toggle('is-sab', state.memoryMode === 'SAB');
    }
    if (state.evalCount !== undefined) {
      this.evalEl.textContent = `evals: ${state.evalCount}`;
    }
    if (state.fuelLimit !== undefined && state.fuelLimit > 0) {
      const pct = Math.min(100, Math.round(((state.fuelUsed ?? 0) / state.fuelLimit) * 100));
      const triPart =
        state.triangleCount !== undefined && state.maxOutputTriangles
          ? ` · Tri ${state.triangleCount}/${state.maxOutputTriangles}`
          : '';
      this.budgetEl.textContent = `${state.budgetClamped ? 'Clamped · ' : ''}Fuel ${pct}%${triPart}`;
      this.budgetEl.classList.toggle('is-warn', Boolean(state.budgetClamped || pct >= 85));
    }
  }

  public setHidden(hidden: boolean): void {
    this.rootEl.style.display = hidden ? 'none' : '';
  }
}
