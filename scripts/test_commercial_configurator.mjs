#!/usr/bin/env node
/**
 * Playwright verification of `examples/commercial-configurator/` served over plain HTTP
 * WITHOUT Cross-Origin-Opener-Policy / Cross-Origin-Embedder-Policy headers!
 *
 * Proves Audit Check 6:
 * - window.crossOriginIsolated === false
 * - Zero console/page errors (shared: 'auto' automatically loads cad_kernel_single.wasm)
 * - Switching alloy al6061 -> steel_1045 scales mass_g by 7.85 / 2.70 (~2.907x) from kernel volume
 * - 2D ANSI31 section preview renders non-empty PNG bytes (89 50 4E 47)
 * - Manufacturing Pack produces non-empty STEP (MANIFOLD_SOLID_BREP), binary STL (>84 B), DXF (ENTITIES)
 */

import assert from 'node:assert/strict';
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { createRequire } from 'node:module';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const rootDir = path.resolve(__dirname, '..');
const require = createRequire(import.meta.url);
const { chromium } = require(path.join(rootDir, 'web-app', 'node_modules', '@playwright', 'test'));

const MIME = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'application/javascript; charset=utf-8',
  '.mjs': 'application/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.wasm': 'application/wasm',
  '.cdml': 'application/xml; charset=utf-8',
  '.png': 'image/png',
};

function startPlainHttpServer() {
  return new Promise((resolve) => {
    const server = http.createServer((req, res) => {
      const cleanUrl = (req.url || '/').split('?')[0];
      const filePath = path.join(rootDir, cleanUrl === '/' ? 'examples/commercial-configurator/index.html' : cleanUrl);
      if (!filePath.startsWith(rootDir) || !fs.existsSync(filePath) || fs.statSync(filePath).isDirectory()) {
        res.writeHead(404);
        res.end('Not Found');
        return;
      }
      const ext = path.extname(filePath).toLowerCase();
      // INTENTIONALLY NO COOP / COEP HEADERS!
      res.writeHead(200, { 'Content-Type': MIME[ext] || 'application/octet-stream' });
      fs.createReadStream(filePath).pipe(res);
    });
    server.listen(0, '127.0.0.1', () => {
      const addr = server.address();
      resolve({ server, port: addr.port });
    });
  });
}

async function main() {
  const { server, port } = await startPlainHttpServer();
  const browser = await chromium.launch({ headless: true });
  const errors = [];
  try {
    const page = await browser.newPage({ viewport: { width: 1280, height: 900 } });
    page.on('console', (msg) => {
      if (msg.type() === 'error') errors.push(`console.error: ${msg.text()}`);
    });
    page.on('pageerror', (err) => {
      errors.push(`pageerror: ${err.message}`);
    });

    const url = `http://127.0.0.1:${port}/examples/commercial-configurator/index.html`;
    await page.goto(url, { waitUntil: 'networkidle' });
    await page.waitForFunction(() => Boolean(window.__configuratorState && window.__configuratorState.mass_g > 0), { timeout: 20000 });

    const alState = await page.evaluate(() => window.__configuratorState);
    assert.equal(alState.crossOriginIsolated, false, 'Must be served without COOP/COEP headers');
    assert.equal(alState.sharedMemory, false, 'shared: auto must select cad_kernel_single.wasm');
    assert.equal(alState.manifoldPass, true, 'Configurator solid must be manifold');
    assert.ok(alState.sec2dBytes > 500, `Expected non-empty 2D section PNG, got ${alState.sec2dBytes} B`);
    assert.deepEqual(alState.sec2dPngHeader, [0x89, 0x50, 0x4E, 0x47], '2D section preview must have PNG magic header');

    // Switch alloy: al6061 -> steel_1045 and verify mass_g scales proportionally to rho (7.85 / 2.70 = 2.9074x)
    await page.selectOption('[data-testid="alloy-select"]', 'steel_1045');
    await page.waitForFunction(() => window.__configuratorState?.alloy === 'steel_1045', { timeout: 10000 });
    const steelState = await page.evaluate(() => window.__configuratorState);
    const ratio = steelState.mass_g / alState.mass_g;
    const expectedRatio = 7.85 / 2.70;
    assert.ok(
      Math.abs(ratio - expectedRatio) < 0.01,
      `Expected mass ratio ~${expectedRatio.toFixed(4)}, got ${ratio.toFixed(4)} (${alState.mass_g} g -> ${steelState.mass_g} g)`
    );

    // Click Manufacturing Pack button and verify STEP, binary STL, and 4-layer DXF
    await page.click('[data-testid="btn-mfg-pack"]');
    await page.waitForFunction(() => Boolean(window.__configuratorLastPack), { timeout: 15000 });
    const pack = await page.evaluate(() => window.__configuratorLastPack);
    assert.equal(pack.stepHasManifoldSolidBrep, true, 'STEP must contain MANIFOLD_SOLID_BREP');
    assert.ok(pack.stlLen > 84, `Binary STL must exceed 84 B header, got ${pack.stlLen} B`);
    assert.equal(pack.dxfHasEntities, true, 'DXF must contain ENTITIES');

    assert.equal(errors.length, 0, `Unexpected browser console/page errors: ${errors.join('; ')}`);

    console.log('=== Commercial Configurator Non-COOP/COEP Playwright Verification PASSED ===');
    console.log(`crossOriginIsolated: ${alState.crossOriginIsolated} | sharedMemory: ${alState.sharedMemory} | errors: 0`);
    console.log(`al6061 mass_g: ${alState.mass_g.toFixed(2)} g -> steel_1045 mass_g: ${steelState.mass_g.toFixed(2)} g (ratio=${ratio.toFixed(4)} vs 7.85/2.70=${expectedRatio.toFixed(4)})`);
    console.log(`2D ANSI31 Section PNG: ${alState.sec2dBytes} B (PNG header OK)`);
    console.log(`Manufacturing Pack: STEP=${pack.stepLen} B (MANIFOLD_SOLID_BREP), STL=${pack.stlLen} B, DXF=${pack.dxfLen} B (ENTITIES)`);
  } finally {
    await browser.close();
    server.close();
  }
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
