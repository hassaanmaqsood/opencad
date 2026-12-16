/**
 * @module cantilever_solver
 * Computes a 3D von Mises structural stress voxel field for a cantilevered bracket
 * under a downward tip load F (using Timoshenko bending + transverse shear + notch Kt)
 * and writes it directly into OpenCAD SharedArrayBuffer 0x1F0000 using Field ABI v1 ("OCFD", dtype=f64).
 */

export const FIELD_BUFFER_OFFSET = 0x1F0000;
export const FIELD_MAGIC_OCFD = 0x4446434F;
export const FIELD_ABI_VERSION_1 = 1;
export const FIELD_DTYPE_F64 = 1;
export const FIELD_FLAG_HAS_BBOX = 1 << 0;
export const FIELD_FLAG_READY = 1 << 1;

/**
 * Computes the 3D von Mises stress field (MPa) across (gx * gy * gz) and writes
 * the 64-byte FieldSlotHeader + Float64Array payload at 0x1F0000.
 */
export function solveAndWriteVonMisesField(memory, params) {
  const {
    gx = 40,
    gy = 20,
    gz = 12,
    bbox,
    beamLen = 120.0,
    beamH = 42.0,
    flangeT = 6.0,
    ribT = 2.5,
    tipLoadN = 1500.0,
  } = params;

  const [minX, minY, minZ, maxX, maxY, maxZ] = bbox;
  const count = gx * gy * gz;
  const payloadOff = 64;
  const grid = new Float64Array(count);

  // Neutral axis / second moment of area I = ribT * flangeT^3 / 12 for top cantilever arm + L-root Kt
  const effH = flangeT;
  const I_arm = (ribT * effH * effH * effH) / 12.0;
  const yMidArm = beamH - 0.5 * effH;
  const rootX = flangeT;
  let analyticalMaxVm = 0.0;

  for (let iz = 0; iz < gz; iz++) {
    const z = minZ + ((maxZ - minZ) * iz) / (gz - 1);
    const zNorm = maxZ > minZ ? (2.0 * (z - minZ)) / (maxZ - minZ) - 1.0 : 0.0;
    const planeStressSkin = 1.0 + 0.06 * (zNorm * zNorm);

    for (let iy = 0; iy < gy; iy++) {
      const y = minY + ((maxY - minY) * iy) / (gy - 1);
      const yDist = Math.abs(y - yMidArm);

      for (let ix = 0; ix < gx; ix++) {
        const x = minX + ((maxX - minX) * ix) / (gx - 1);
        const leverArm = Math.max(0.0, beamLen - Math.max(x, rootX));
        // Root fillet stress concentration peaking near x = flange_t, inner corner
        const dxRoot = x - rootX;
        const dyCorner = y - (beamH - flangeT);
        const rNotch = Math.hypot(dxRoot, dyCorner);
        const kt = 1.0 + 0.45 * Math.exp(-(rNotch * rNotch) / 36.0);

        // Local half-depth of horizontal cantilever arm (vertical wall transfers reaction cleanly to base)
        const yLocal = y >= beamH - flangeT
          ? Math.abs(y - yMidArm)
          : Math.max(0.0, 0.5 * effH * (y / Math.max(1e-6, beamH - flangeT)));
        const momentNmm = tipLoadN * leverArm;
        const sigmaX = kt * (momentNmm * yLocal) / Math.max(1e-6, I_arm);
        const tauXy = (1.5 * tipLoadN) / Math.max(1e-6, ribT * effH);
        const vmMpa = Math.sqrt(sigmaX * sigmaX + 3.0 * tauXy * tauXy) * planeStressSkin;

        if (vmMpa > analyticalMaxVm) analyticalMaxVm = vmMpa;
        grid[(iz * gy + iy) * gx + ix] = vmMpa;
      }
    }
  }

  // Write 64-byte Field ABI v1 header + Float64Array payload zero-copy into SharedArrayBuffer
  const dv = new DataView(memory.buffer, FIELD_BUFFER_OFFSET, payloadOff);
  dv.setUint32(0x00, FIELD_MAGIC_OCFD, true);
  dv.setUint16(0x04, FIELD_ABI_VERSION_1, true);
  dv.setUint16(0x06, FIELD_DTYPE_F64, true);
  dv.setUint32(0x08, gx, true);
  dv.setUint32(0x0C, gy, true);
  dv.setUint32(0x10, gz, true);
  dv.setUint32(0x14, payloadOff, true);
  dv.setUint32(0x18, FIELD_FLAG_HAS_BBOX, true); // Not READY yet
  dv.setFloat32(0x20, minX, true);
  dv.setFloat32(0x24, minY, true);
  dv.setFloat32(0x28, minZ, true);
  dv.setFloat32(0x2C, maxX, true);
  dv.setFloat32(0x30, maxY, true);
  dv.setFloat32(0x34, maxZ, true);
  dv.setUint32(0x38, 2, true); // semantic: 2 = von Mises stress (MPa)
  dv.setUint32(0x3C, 0, true);

  const payload = new Float64Array(memory.buffer, FIELD_BUFFER_OFFSET + payloadOff, count);
  payload.set(grid);

  dv.setUint32(0x18, FIELD_FLAG_HAS_BBOX | FIELD_FLAG_READY, true);
  if (memory.buffer instanceof SharedArrayBuffer) {
    Atomics.add(new Int32Array(memory.buffer), (FIELD_BUFFER_OFFSET + 0x1C) >> 2, 1);
  } else {
    dv.setUint32(0x1C, dv.getUint32(0x1C, true) + 1, true);
  }

  return { gx, gy, gz, analyticalMaxVm, generation: dv.getUint32(0x1C, true) };
}
