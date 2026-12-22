#!/usr/bin/env node
/**
 * Bundles `packages/core-sdk/src/index.ts` into a standalone ESM URL target at
 * `web-app/public/sdk/opencad.mjs` plus its Subresource Integrity hash file.
 */
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const rootDir = path.resolve(__dirname, '..');
const outDir = path.resolve(rootDir, 'web-app/public/sdk');
const outFile = path.join(outDir, 'opencad.mjs');
const sriFile = path.join(outDir, 'opencad.mjs.sha384');

const candidates = [
  path.resolve(rootDir, 'node_modules/.bin/esbuild'),
  path.resolve(rootDir, 'web-app/node_modules/.bin/esbuild'),
];
const esbuildBin = candidates.find((p) => fs.existsSync(p));
if (!esbuildBin) {
  throw new Error('Could not find esbuild binary in node_modules/.bin or web-app/node_modules/.bin');
}

fs.mkdirSync(outDir, { recursive: true });
execFileSync(
  esbuildBin,
  [
    path.resolve(rootDir, 'packages/core-sdk/src/index.ts'),
    '--bundle',
    '--format=esm',
    '--target=es2022',
    '--outfile=' + outFile,
    '--minify',
  ],
  { cwd: rootDir, stdio: 'inherit' }
);

const bytes = fs.readFileSync(outFile);
const hash = crypto.createHash('sha384').update(bytes).digest('base64');
const sri = `sha384-${hash}`;
fs.writeFileSync(sriFile, sri + '\n', 'utf8');
console.log(`[sync:studio-sdk] Wrote ${path.relative(rootDir, outFile)} (${bytes.length} B) | ${sri}`);
