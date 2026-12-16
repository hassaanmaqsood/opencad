import { test } from 'node:test';
import * as assert from 'node:assert';
import * as fs from 'node:fs';
import * as path from 'node:path';
import { runCli } from '../dist/cli.js';

test('OpenCAD WASM CLI runs info command without error', async () => {
  let output = '';
  const originalLog = console.log;
  console.log = (...args) => {
    output += args.join(' ') + '\n';
  };

  try {
    await runCli(['info']);
    assert.match(output, /OpenCAD Standalone Kernel SDK/);
    assert.match(output, /WASM Engine/);
    assert.match(output, /Supported Workbenches/);
  } finally {
    console.log = originalLog;
  }
});

test('OpenCAD WASM CLI emits CDML starter templates', async () => {
  let output = '';
  const originalLog = console.log;
  console.log = (...args) => {
    output += args.join(' ') + '\n';
  };

  try {
    for (const name of ['bracket', 'enclosure', 'flexure', 'gyroid']) {
      output = '';
      await runCli(['template', name]);
      assert.match(output, /<cdml version="1\.0"/);
    }
  } finally {
    console.log = originalLog;
  }
});

test('OpenCAD WASM CLI build command generates authentic WASM-backed STEP, STL, DXF, SVG, and PNG', async () => {
  const tmpDir = path.resolve(process.cwd(), './dist/test-cli-out');
  if (fs.existsSync(tmpDir)) {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }

  await runCli(['build', 'bracket', '--all', '--out-dir', tmpDir]);

  const stepPath = path.join(tmpDir, 'bracket.step');
  const stlPath = path.join(tmpDir, 'bracket.stl');
  const dxfPath = path.join(tmpDir, 'bracket.dxf');
  const svgPath = path.join(tmpDir, 'bracket.svg');
  const pngPath = path.join(tmpDir, 'bracket.png');

  assert.strictEqual(fs.existsSync(stepPath), true);
  assert.strictEqual(fs.existsSync(stlPath), true);
  assert.strictEqual(fs.existsSync(dxfPath), true);
  assert.strictEqual(fs.existsSync(svgPath), true);
  assert.strictEqual(fs.existsSync(pngPath), true);

  const stepTxt = fs.readFileSync(stepPath, 'utf8');
  assert.match(stepTxt, /ISO-10303-21/);
  assert.match(stepTxt, /ADVANCED_FACE/);

  const stlBuf = fs.readFileSync(stlPath);
  const triCount = stlBuf.readUInt32LE(80);
  assert.ok(triCount >= 12, `Expected >= 12 STL triangles, got ${triCount}`);
  assert.strictEqual(stlBuf.length, 84 + triCount * 50);

  const dxfTxt = fs.readFileSync(dxfPath, 'utf8');
  assert.match(dxfTxt, /ENTITIES/);

  const svgTxt = fs.readFileSync(svgPath, 'utf8');
  assert.match(svgTxt, /<svg/);

  const pngBuf = fs.readFileSync(pngPath);
  assert.strictEqual(pngBuf[0], 0x89);
  assert.strictEqual(pngBuf[1], 0x50);

  // Verify enclosure and gyroid starter templates compile cleanly with authentic CSG & implicit evaluation
  await runCli(['build', 'enclosure', '--stl', '--out-dir', tmpDir]);
  const encStl = fs.readFileSync(path.join(tmpDir, 'enclosure.stl'));
  assert.ok(encStl.readUInt32LE(80) >= 20, 'enclosure STL must have valid CSG triangles');

  await runCli(['build', 'gyroid', '--stl', '--out-dir', tmpDir]);
  const gyrStl = fs.readFileSync(path.join(tmpDir, 'gyroid.stl'));
  assert.ok(gyrStl.readUInt32LE(80) >= 100, 'gyroid STL must have valid hybrid implicit CSG triangles');

  fs.rmSync(tmpDir, { recursive: true, force: true });
});
