/**
 * @file export_bar.ts
 * Zero-re-eval Export Bar pinned at the bottom of the 3D viewport (hidden in `?embed=true`).
 * All buttons read directly from the active SDK `exports` snapshot.
 */

export type ExportBarAction = 'step' | 'stl' | 'png' | 'svg' | 'dxf' | 'section' | 'cutaway';

export class ExportBar {
  private rootEl: HTMLElement;
  private massEl: HTMLElement;

  constructor(container: HTMLElement, onAction: (action: ExportBarAction) => void) {
    this.rootEl = document.createElement('div');
    this.rootEl.id = 'export-bar';
    this.rootEl.className = 'export-bar';
    this.rootEl.setAttribute('data-testid', 'export-bar');
    this.rootEl.innerHTML = `
      <div class="export-bar-buttons">
        <button type="button" class="export-chip" data-export="step" data-testid="export-bar-step">STEP</button>
        <button type="button" class="export-chip" data-export="stl" data-testid="export-bar-stl">STL</button>
        <button type="button" class="export-chip" data-export="png" data-testid="export-bar-png">PNG</button>
        <button type="button" class="export-chip" data-export="svg" data-testid="export-bar-svg">SVG</button>
        <button type="button" class="export-chip" data-export="dxf" data-testid="export-bar-dxf">DXF</button>
        <button type="button" class="export-chip" data-export="section" data-testid="export-bar-section">2D Section</button>
        <button type="button" class="export-chip" data-export="cutaway" data-testid="export-bar-cutaway">Cutaway</button>
      </div>
      <div class="export-bar-mass" data-testid="export-bar-mass" id="export-bar-mass">Mass: —</div>
    `;
    container.appendChild(this.rootEl);
    this.massEl = this.rootEl.querySelector('#export-bar-mass') as HTMLElement;

    this.rootEl.querySelectorAll('[data-export]').forEach((btn) => {
      btn.addEventListener('click', () => {
        const action = btn.getAttribute('data-export') as ExportBarAction;
        if (action) onAction(action);
      });
    });
  }

  public setMass(massG: number | null | undefined, materialName?: string | null): void {
    if (typeof massG === 'number' && Number.isFinite(massG)) {
      const mat = materialName ? ` (${materialName})` : '';
      this.massEl.textContent = `Mass: ${massG.toFixed(1)} g${mat}`;
    } else {
      this.massEl.textContent = 'Mass: —';
    }
  }

  public setHidden(hidden: boolean): void {
    this.rootEl.style.display = hidden ? 'none' : '';
  }
}
