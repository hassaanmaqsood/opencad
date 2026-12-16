/**
 * @file bytecode_preview.ts
 * Opt-in interactive GPU bytecode raymarching preview (WebGL2 GLSL 300 ES)
 * consuming Zig's packed 64-byte `GpuTapeHeader` ("OCTP") + 8-byte `RegClause[]`.
 *
 * Three.js WebGLRenderer remains the default viewport renderer for Playwright / SwiftShader
 * reliability; this preview activates strictly when toggled via the Studio dock.
 */

import * as THREE from 'three';

export interface ParsedGpuTape {
  clauseCount: number;
  regCount: number;
  outputReg: number;
  lAlg: number;
  bboxMin: [number, number, number];
  bboxMax: [number, number, number];
  clausesU32: Uint32Array;
}

export const GPU_TAPE_MAGIC = 0x4f435450; // "OCTP"

/**
 * Safari/WebKit rejects SharedArrayBuffer-backed ArrayBufferViews in WebGL buffer/texture uploads.
 * Returns a standalone unshared TypedArray copy whenever backed by SharedArrayBuffer.
 */
export function ensureUnsharedUint32Array(src: Uint32Array): Uint32Array<ArrayBuffer> {
  if (typeof SharedArrayBuffer !== 'undefined' && src.buffer instanceof SharedArrayBuffer) {
    return new Uint32Array(src);
  }
  return new Uint32Array(src.buffer as ArrayBuffer, src.byteOffset, src.length);
}

export function parseGpuRegTape(blob: Uint8Array): ParsedGpuTape | null {
  if (!blob || blob.byteLength < 64) return null;
  const dv = new DataView(blob.buffer, blob.byteOffset, blob.byteLength);
  const magic = dv.getUint32(0, true);
  if (magic !== GPU_TAPE_MAGIC) return null;

  const clauseCount = dv.getUint32(8, true);
  const regCount = dv.getUint32(12, true);
  const outputReg = dv.getUint32(16, true);
  const lAlg = Math.max(1e-3, dv.getFloat32(20, true));
  const bboxMin: [number, number, number] = [dv.getFloat32(32, true), dv.getFloat32(36, true), dv.getFloat32(40, true)];
  const bboxMax: [number, number, number] = [dv.getFloat32(48, true), dv.getFloat32(52, true), dv.getFloat32(56, true)];

  if (clauseCount === 0 || blob.byteLength < 64 + clauseCount * 8) return null;
  const clausesU32 = new Uint32Array(clauseCount * 2);
  for (let i = 0; i < clauseCount * 2; i++) {
    clausesU32[i] = dv.getUint32(64 + i * 4, true);
  }
  return {
    clauseCount,
    regCount,
    outputReg,
    lAlg,
    bboxMin,
    bboxMax,
    clausesU32,
  };
}

const VERT_SRC = `#version 300 es
precision highp float;
out vec2 vUv;
void main() {
  vec2 pos = vec2(float((gl_VertexID & 1) * 4 - 1), float(((gl_VertexID >> 1) & 1) * 4 - 1));
  vUv = pos * 0.5 + 0.5;
  gl_Position = vec4(pos, 0.0, 1.0);
}`;

const FRAG_SRC = `#version 300 es
precision highp float;
precision highp int;
precision highp usampler2D;

in vec2 vUv;
out vec4 fragColor;

uniform usampler2D uTapeTex;
uniform int uClauseCount;
uniform int uOutputReg;
uniform float uLAlg;
uniform vec3 uBboxMin;
uniform vec3 uBboxMax;
uniform vec3 uCamPos;
uniform vec3 uCamRight;
uniform vec3 uCamUp;
uniform vec3 uCamFwd;
uniform float uTanHalfFov;
uniform float uAspect;

float evalTape(vec3 p) {
  float regs[32];
  for (int i = 0; i < 32; i++) regs[i] = 0.0;

  int n = min(uClauseCount, 256);
  for (int i = 0; i < 256; i++) {
    if (i >= n) break;
    uvec4 w = texelFetch(uTapeTex, ivec2(i, 0), 0);
    uint op = w.x & 0xFFu;
    int dst = int((w.x >> 8u) & 0x1Fu);
    int s0 = int((w.x >> 16u) & 0x1Fu);
    int s1 = int((w.x >> 24u) & 0x1Fu);
    uint imm = w.y;

    float a = regs[s0];
    float b = regs[s1];
    float res = 0.0;
    if (op == 0x01u) {
      res = uintBitsToFloat(imm);
    } else if (op == 0x02u) {
      res = (imm == 0u) ? p.x : ((imm == 1u) ? p.y : p.z);
    } else if (op == 0x03u) {
      res = a;
    } else if (op == 0x04u) {
      res = -a;
    } else if (op == 0x10u) {
      res = a + b;
    } else if (op == 0x11u) {
      res = a - b;
    } else if (op == 0x12u) {
      res = a * b;
    } else if (op == 0x13u) {
      res = (abs(b) > 1e-12) ? (a / b) : 0.0;
    } else if (op == 0x14u) {
      res = pow(max(abs(a), 1e-6), b);
    } else if (op == 0x15u) {
      res = a * a;
    } else if (op == 0x20u) {
      res = sin(a);
    } else if (op == 0x21u) {
      res = cos(a);
    } else if (op == 0x22u) {
      res = exp(clamp(a, -30.0, 30.0));
    } else if (op == 0x23u) {
      res = log(max(a, 1e-12));
    } else if (op == 0x24u) {
      res = sqrt(max(a, 0.0));
    } else if (op == 0x25u) {
      res = sqrt(a * a + b * b);
    } else if (op == 0x26u) {
      res = abs(a);
    } else if (op == 0x30u) {
      res = a + b - sqrt(a * a + b * b);
    } else if (op == 0x31u) {
      res = a + b + sqrt(a * a + b * b);
    } else if (op == 0x3Bu) {
      res = min(a, b);
    } else if (op == 0x3Cu) {
      res = max(a, b);
    }
    regs[dst] = res;
  }
  return regs[clamp(uOutputReg, 0, 31)];
}

vec2 intersectBox(vec3 ro, vec3 rd, vec3 bmin, vec3 bmax) {
  vec3 invRd = 1.0 / (rd + vec3(1e-12));
  vec3 t0 = (bmin - ro) * invRd;
  vec3 t1 = (bmax - ro) * invRd;
  vec3 tsm = min(t0, t1);
  vec3 tbg = max(t0, t1);
  return vec2(max(max(tsm.x, tsm.y), tsm.z), min(min(tbg.x, tbg.y), tbg.z));
}

void main() {
  vec2 ndc = vUv * 2.0 - 1.0;
  vec3 rd = normalize(uCamFwd + ndc.x * uAspect * uTanHalfFov * uCamRight + ndc.y * uTanHalfFov * uCamUp);

  vec3 ctr = 0.5 * (uBboxMin + uBboxMax);
  vec2 hitBox = intersectBox(uCamPos, rd, uBboxMin - ctr, uBboxMax - ctr);
  if (hitBox.x > hitBox.y || hitBox.y < 0.0) {
    discard;
  }

  float t = max(0.0, hitBox.x);
  float tEnd = hitBox.y;
  float invL = 1.0 / max(1.0, uLAlg);
  bool hit = false;
  float prevT = t;
  float eps = max(1e-3, length(uBboxMax - uBboxMin) * 0.0005);

  for (int i = 0; i < 96; i++) {
    if (t > tEnd) break;
    float d = evalTape(uCamPos + rd * t + ctr);
    if (abs(d) <= eps) {
      hit = true;
      break;
    }
    if (d < 0.0) {
      float lo = prevT, hi = t;
      for (int bi = 0; bi < 5; bi++) {
        float mid = 0.5 * (lo + hi);
        if (evalTape(uCamPos + rd * mid + ctr) > 0.0) lo = mid;
        else hi = mid;
      }
      t = 0.5 * (lo + hi);
      hit = true;
      break;
    }
    prevT = t;
    t += max(eps, d * invL);
  }

  if (!hit) discard;

  vec3 hp = uCamPos + rd * t + ctr;
  float h = eps * 2.0;
  vec3 n = normalize(vec3(
    evalTape(hp + vec3(h, 0.0, 0.0)) - evalTape(hp - vec3(h, 0.0, 0.0)),
    evalTape(hp + vec3(0.0, h, 0.0)) - evalTape(hp - vec3(0.0, h, 0.0)),
    evalTape(hp + vec3(0.0, 0.0, h)) - evalTape(hp - vec3(0.0, 0.0, h))
  ));
  vec3 keyDir = normalize(vec3(0.45, 0.65, 0.61));
  float diff = clamp(dot(n, keyDir), 0.0, 1.0);
  vec3 col = mix(vec3(0.14, 0.19, 0.27), vec3(0.75, 0.85, 0.96), 0.28 + 0.72 * diff);
  fragColor = vec4(col, 1.0);
}`;

export class BytecodePreviewRenderer {
  public canvas: HTMLCanvasElement;
  private gl: WebGL2RenderingContext | null = null;
  private program: WebGLProgram | null = null;
  private vao: WebGLVertexArrayObject | null = null;
  private tex: WebGLTexture | null = null;
  private tape: ParsedGpuTape | null = null;
  private enabled = false;

  constructor(container: HTMLElement) {
    this.canvas = document.createElement('canvas');
    this.canvas.id = 'bytecode-preview-canvas';
    this.canvas.className = 'cad-canvas';
    this.canvas.setAttribute('data-testid', 'bytecode-preview-canvas');
    this.canvas.style.position = 'absolute';
    this.canvas.style.inset = '0';
    this.canvas.style.width = '100%';
    this.canvas.style.height = '100%';
    this.canvas.style.pointerEvents = 'none';
    this.canvas.style.display = 'none';
    this.canvas.style.zIndex = '2';
    container.appendChild(this.canvas);
  }

  public isEnabled(): boolean {
    return this.enabled;
  }

  public hasTape(): boolean {
    return this.tape !== null;
  }

  public setEnabled(flag: boolean): void {
    this.enabled = flag;
    this.canvas.style.display = flag ? 'block' : 'none';
  }

  public loadTapeBlob(blob: Uint8Array | null): boolean {
    this.tape = blob ? parseGpuRegTape(blob) : null;
    if (!this.tape) return false;
    if (!this.ensureGl()) return false;
    const gl = this.gl!;
    const u32 = ensureUnsharedUint32Array(this.tape.clausesU32);
    gl.bindTexture(gl.TEXTURE_2D, this.tex);
    gl.texImage2D(
      gl.TEXTURE_2D,
      0,
      gl.RG32UI,
      this.tape.clauseCount,
      1,
      0,
      gl.RG_INTEGER,
      gl.UNSIGNED_INT,
      u32
    );
    gl.bindTexture(gl.TEXTURE_2D, null);
    return true;
  }

  private ensureGl(): boolean {
    if (this.gl && this.program) return true;
    const gl = this.canvas.getContext('webgl2', { alpha: true, antialias: false, preserveDrawingBuffer: true });
    if (!gl) return false;

    const compile = (type: number, src: string): WebGLShader | null => {
      const sh = gl.createShader(type);
      if (!sh) return null;
      gl.shaderSource(sh, src);
      gl.compileShader(sh);
      if (!gl.getShaderParameter(sh, gl.COMPILE_STATUS)) {
        gl.deleteShader(sh);
        return null;
      }
      return sh;
    };

    const vs = compile(gl.VERTEX_SHADER, VERT_SRC);
    const fs = compile(gl.FRAGMENT_SHADER, FRAG_SRC);
    if (!vs || !fs) return false;

    const prog = gl.createProgram();
    if (!prog) return false;
    gl.attachShader(prog, vs);
    gl.attachShader(prog, fs);
    gl.linkProgram(prog);
    gl.deleteShader(vs);
    gl.deleteShader(fs);
    if (!gl.getProgramParameter(prog, gl.LINK_STATUS)) {
      gl.deleteProgram(prog);
      return false;
    }

    const vao = gl.createVertexArray();
    const tex = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_2D, tex);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    gl.bindTexture(gl.TEXTURE_2D, null);

    this.gl = gl;
    this.program = prog;
    this.vao = vao;
    this.tex = tex;
    return true;
  }

  public render(camera: THREE.PerspectiveCamera, width: number, height: number): void {
    if (!this.enabled || !this.tape || !this.ensureGl()) return;
    const gl = this.gl!;
    const w = Math.max(64, Math.floor(width * 0.5));
    const h = Math.max(64, Math.floor(height * 0.5));
    if (this.canvas.width !== w || this.canvas.height !== h) {
      this.canvas.width = w;
      this.canvas.height = h;
    }

    gl.viewport(0, 0, w, h);
    gl.clearColor(0, 0, 0, 0);
    gl.clear(gl.COLOR_BUFFER_BIT);

    gl.useProgram(this.program);
    gl.bindVertexArray(this.vao);
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, this.tex);

    const fwd = new THREE.Vector3();
    camera.getWorldDirection(fwd).normalize();
    const right = new THREE.Vector3().crossVectors(fwd, camera.up).normalize();
    const up = new THREE.Vector3().crossVectors(right, fwd).normalize();

    const loc = (name: string) => gl.getUniformLocation(this.program!, name);
    gl.uniform1i(loc('uTapeTex'), 0);
    gl.uniform1i(loc('uClauseCount'), this.tape.clauseCount);
    gl.uniform1i(loc('uOutputReg'), this.tape.outputReg);
    gl.uniform1f(loc('uLAlg'), this.tape.lAlg);
    gl.uniform3fv(loc('uBboxMin'), this.tape.bboxMin);
    gl.uniform3fv(loc('uBboxMax'), this.tape.bboxMax);
    gl.uniform3f(loc('uCamPos'), camera.position.x, camera.position.y, camera.position.z);
    gl.uniform3f(loc('uCamRight'), right.x, right.y, right.z);
    gl.uniform3f(loc('uCamUp'), up.x, up.y, up.z);
    gl.uniform3f(loc('uCamFwd'), fwd.x, fwd.y, fwd.z);
    gl.uniform1f(loc('uTanHalfFov'), Math.tan(THREE.MathUtils.degToRad(camera.fov * 0.5)));
    gl.uniform1f(loc('uAspect'), w / Math.max(1, h));

    gl.drawArrays(gl.TRIANGLES, 0, 3);
    gl.bindVertexArray(null);
  }

  public dispose(): void {
    if (this.gl) {
      if (this.tex) this.gl.deleteTexture(this.tex);
      if (this.vao) this.gl.deleteVertexArray(this.vao);
      if (this.program) this.gl.deleteProgram(this.program);
    }
    this.canvas.remove();
  }
}
