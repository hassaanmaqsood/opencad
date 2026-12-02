import rawConfig from '../../../opencad.config.json';

function clampNum(val: unknown, fallback: number, min: number, max: number): number {
  const n = typeof val === 'number' && Number.isFinite(val) ? val : fallback;
  return Math.min(max, Math.max(min, n));
}

const creaseNormalsAngleDeg = clampNum(rawConfig?.viewport?.crease_normals_angle_deg, 35.0, 5.0, 85.0);
const wasmInitialMemoryPages = Math.round(clampNum(rawConfig?.wasm?.initial_memory_pages, 128, 64, 512));
const wasmMaxMemoryPages = Math.round(
  clampNum(rawConfig?.wasm?.max_memory_pages, 2048, wasmInitialMemoryPages, 4096)
);

export const OPENCAD_CONFIG = {
  implicit: {
    defaultOctreeDepth: Math.round(clampNum(rawConfig?.implicit?.default_octree_depth, 5, 2, 6)),
    minOctreeDepth: Math.round(clampNum(rawConfig?.implicit?.min_octree_depth, 2, 2, 6)),
    maxOctreeDepth: Math.round(clampNum(rawConfig?.implicit?.max_octree_depth, 6, 2, 6)),
    defaultQefReg: clampNum(rawConfig?.implicit?.default_qef_reg, 1e-4, 1e-8, 1e-1),
  },
  viewport: {
    creaseNormalsAngleDeg,
    creaseNormalsAngleRad: (creaseNormalsAngleDeg * Math.PI) / 180.0,
    defaultWireframe: Boolean(rawConfig?.viewport?.default_wireframe ?? false),
  },
  wasm: {
    initialMemoryPages: wasmInitialMemoryPages,
    maxMemoryPages: wasmMaxMemoryPages,
  },
} as const;
