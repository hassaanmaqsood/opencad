/**
 * @file sdk_resolver.ts
 * URL-loaded SDK and WASM resolution with strict protocol allowlist,
 * external-origin user confirmation, and optional SRI SHA-384 check.
 */

export interface ResolvedSdkConfig {
  sdkUrl: string;
  wasmUrl: string;
  wasmSingleUrl: string;
  integrity?: string;
  externalConfirmed: boolean;
  isExternal: boolean;
  rejectedReason?: string;
}

const BLOCKED_PROTOCOLS = new Set(['javascript:', 'data:', 'blob:', 'file:', 'vbscript:']);

function isLocalHostname(hostname: string): boolean {
  return hostname === 'localhost' || hostname === '127.0.0.1' || hostname === '::1' || hostname === '[::1]';
}

function getBaseHref(): string {
  const url = new URL(window.location.href);
  url.search = '';
  url.hash = '';
  if (!url.pathname.endsWith('/')) {
    url.pathname = url.pathname.slice(0, url.pathname.lastIndexOf('/') + 1);
  }
  return url.href;
}

export function validateUrlProtocol(raw: string, label: string): { ok: true; url: URL } | { ok: false; reason: string } {
  const trimmed = raw.trim();
  if (!trimmed) return { ok: false, reason: `${label} URL is empty.` };
  const lower = trimmed.toLowerCase();
  for (const bp of BLOCKED_PROTOCOLS) {
    if (lower.startsWith(bp)) {
      return { ok: false, reason: `Blocked unsafe ${label} protocol "${bp}". Use https: or same-origin URL.` };
    }
  }
  let parsed: URL;
  try {
    parsed = new URL(trimmed, getBaseHref());
  } catch {
    return { ok: false, reason: `Invalid ${label} URL: "${trimmed}".` };
  }
  if (parsed.protocol === 'https:') return { ok: true, url: parsed };
  if (parsed.protocol === 'http:' && (parsed.origin === window.location.origin || isLocalHostname(parsed.hostname))) {
    return { ok: true, url: parsed };
  }
  return {
    ok: false,
    reason: `Blocked non-HTTPS ${label} URL "${parsed.href}". External origins must use https:.`,
  };
}

function getDefaultLocalUrls(): { sdkUrl: string; wasmUrl: string; wasmSingleUrl: string } {
  const base = getBaseHref();
  return {
    sdkUrl: new URL('./sdk/opencad.mjs', base).href,
    wasmUrl: new URL('./cad_kernel.wasm', base).href,
    wasmSingleUrl: new URL('./cad_kernel_single.wasm', base).href,
  };
}

async function verifySriSha384(url: string, expectedSri: string): Promise<{ ok: true } | { ok: false; reason: string }> {
  const trimmed = expectedSri.trim();
  if (!trimmed.startsWith('sha384-')) {
    return { ok: false, reason: `Unsupported integrity algorithm. Expected "sha384-...".` };
  }
  const resp = await fetch(url);
  if (!resp.ok) {
    return { ok: false, reason: `Could not fetch SDK for integrity check (HTTP ${resp.status}).` };
  }
  const buf = await resp.arrayBuffer();
  const digest = await crypto.subtle.digest('SHA-384', buf);
  const bytes = new Uint8Array(digest);
  let bin = '';
  for (let i = 0; i < bytes.length; i++) bin += String.fromCharCode(bytes[i]);
  const actualSri = `sha384-${btoa(bin)}`;
  if (actualSri !== trimmed) {
    return { ok: false, reason: `SHA-384 integrity mismatch. Expected ${trimmed}, got ${actualSri}.` };
  }
  return { ok: true };
}

function showBlockedBanner(reason: string): void {
  const existing = document.getElementById('sdk-security-overlay');
  if (existing) existing.remove();
  const overlay = document.createElement('div');
  overlay.id = 'sdk-security-overlay';
  overlay.className = 'sdk-security-overlay';
  overlay.setAttribute('data-testid', 'sdk-protocol-error');
  overlay.setAttribute('role', 'alertdialog');
  overlay.innerHTML = `
    <div class="sdk-security-card">
      <div class="sdk-security-title">SDK URL Blocked</div>
      <p class="sdk-security-text">${escapeHtml(reason)}</p>
      <div class="sdk-security-actions">
        <button type="button" class="lil-action-btn capture-primary-btn" id="btn-sdk-use-local" data-testid="btn-sdk-use-local">Use Local SDK</button>
      </div>
    </div>
  `;
  document.body.appendChild(overlay);
}

function escapeHtml(s: string): string {
  return s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
}

function promptExternalOriginConfirmation(params: {
  sdkUrl: string;
  wasmUrl: string;
  wasmSingleUrl: string;
  integrity?: string;
}): Promise<boolean> {
  return new Promise((resolve) => {
    const existing = document.getElementById('sdk-security-overlay');
    if (existing) existing.remove();

    const sdkOrigin = new URL(params.sdkUrl).origin;
    const wasmOrigin = new URL(params.wasmUrl).origin;
    const overlay = document.createElement('div');
    overlay.id = 'sdk-security-overlay';
    overlay.className = 'sdk-security-overlay';
    overlay.setAttribute('data-testid', 'external-sdk-confirm');
    overlay.setAttribute('role', 'alertdialog');
    overlay.setAttribute('aria-modal', 'true');
    overlay.innerHTML = `
      <div class="sdk-security-card">
        <div class="sdk-security-title">Confirm External SDK Load</div>
        <p class="sdk-security-text">
          This URL points outside <strong>${escapeHtml(window.location.origin)}</strong>.
          Only load external modules that you trust.
        </p>
        <div class="sdk-security-kv">
          <span>SDK Origin</span><code>${escapeHtml(sdkOrigin)}</code>
          <span>SDK URL</span><code>${escapeHtml(params.sdkUrl)}</code>
          <span>WASM Origin</span><code>${escapeHtml(wasmOrigin)}</code>
          <span>WASM URL</span><code>${escapeHtml(params.wasmUrl)}</code>
          ${params.integrity ? `<span>Integrity</span><code>${escapeHtml(params.integrity)}</code>` : ''}
        </div>
        <div class="sdk-security-actions">
          <button type="button" class="lil-action-btn" id="btn-cancel-external-sdk" data-testid="btn-cancel-external-sdk">Use Local SDK</button>
          <button type="button" class="lil-action-btn capture-primary-btn" id="btn-confirm-external-sdk" data-testid="btn-confirm-external-sdk">Load External SDK</button>
        </div>
      </div>
    `;
    document.body.appendChild(overlay);

    const cleanup = (accepted: boolean) => {
      overlay.remove();
      resolve(accepted);
    };
    overlay.querySelector('#btn-confirm-external-sdk')?.addEventListener('click', () => cleanup(true));
    overlay.querySelector('#btn-cancel-external-sdk')?.addEventListener('click', () => cleanup(false));
  });
}

export async function resolveStudioSdkConfig(search: string = window.location.search): Promise<ResolvedSdkConfig> {
  const params = new URLSearchParams(search);
  const defaults = getDefaultLocalUrls();
  const rawSdk = params.get('sdk');
  const rawWasm = params.get('wasm');
  const rawWasmSingle = params.get('wasm-single') || params.get('wasmSingle');
  const integrity = params.get('sdk-integrity')?.trim() || undefined;

  let sdkUrl = defaults.sdkUrl;
  let wasmUrl = defaults.wasmUrl;
  let wasmSingleUrl = defaults.wasmSingleUrl;

  if (rawSdk) {
    const check = validateUrlProtocol(rawSdk, 'SDK');
    if (!check.ok) {
      showBlockedBanner(check.reason);
      await new Promise<void>((resolve) => {
        document.getElementById('btn-sdk-use-local')?.addEventListener('click', () => {
          document.getElementById('sdk-security-overlay')?.remove();
          resolve();
        });
      });
      return {
        ...defaults,
        externalConfirmed: false,
        isExternal: false,
        rejectedReason: check.reason,
      };
    }
    sdkUrl = check.url.href;
  }

  if (rawWasm) {
    const check = validateUrlProtocol(rawWasm, 'WASM');
    if (!check.ok) {
      showBlockedBanner(check.reason);
      await new Promise<void>((resolve) => {
        document.getElementById('btn-sdk-use-local')?.addEventListener('click', () => {
          document.getElementById('sdk-security-overlay')?.remove();
          resolve();
        });
      });
      return {
        ...defaults,
        externalConfirmed: false,
        isExternal: false,
        rejectedReason: check.reason,
      };
    }
    wasmUrl = check.url.href;
  }

  if (rawWasmSingle) {
    const check = validateUrlProtocol(rawWasmSingle, 'WASM (Single)');
    if (check.ok) wasmSingleUrl = check.url.href;
  }

  const isExternal =
    new URL(sdkUrl).origin !== window.location.origin ||
    new URL(wasmUrl).origin !== window.location.origin ||
    new URL(wasmSingleUrl).origin !== window.location.origin;

  if (isExternal) {
    const confirmed = await promptExternalOriginConfirmation({ sdkUrl, wasmUrl, wasmSingleUrl, integrity });
    if (!confirmed) {
      return {
        ...defaults,
        externalConfirmed: false,
        isExternal: false,
      };
    }
    if (integrity) {
      const sriRes = await verifySriSha384(sdkUrl, integrity);
      if (!sriRes.ok) {
        showBlockedBanner(sriRes.reason);
        await new Promise<void>((resolve) => {
          document.getElementById('btn-sdk-use-local')?.addEventListener('click', () => {
            document.getElementById('sdk-security-overlay')?.remove();
            resolve();
          });
        });
        return {
          ...defaults,
          externalConfirmed: false,
          isExternal: false,
          rejectedReason: sriRes.reason,
        };
      }
    }
    return { sdkUrl, wasmUrl, wasmSingleUrl, integrity, externalConfirmed: true, isExternal: true };
  }

  return { sdkUrl, wasmUrl, wasmSingleUrl, integrity, externalConfirmed: false, isExternal: false };
}
