#include "opencad/oc_surfacenets.h"

#if OC_ENABLE_SURFACENETS && OC_ENABLE_MESH

#define OC_SN_MAXG OC_SURFACENETS_MAX_GRID
#define OC_SN_MAXP (OC_SN_MAXG + 1)

static float    s_grid_vals[OC_SN_MAXP * OC_SN_MAXP * OC_SN_MAXP];
static uint16_t s_cell_vert[OC_SN_MAXG * OC_SN_MAXG * OC_SN_MAXG];

static inline int v_idx(int ix, int iy, int iz, int np) {
  return (ix * np + iy) * np + iz;
}

static inline int c_idx(int ix, int iy, int iz, int n) {
  return (ix * n + iy) * n + iz;
}

static float tri_quality(oc_vec3_t a, oc_vec3_t b, oc_vec3_t c) {
  oc_vec3_t ab = oc_v3_sub(b, a);
  oc_vec3_t bc = oc_v3_sub(c, b);
  oc_vec3_t ca = oc_v3_sub(a, c);
  float area = oc_v3_norm(oc_v3_cross(ab, oc_v3_sub(c, a)));
  float l2 = oc_v3_norm_sq(ab) + oc_v3_norm_sq(bc) + oc_v3_norm_sq(ca);
  return (l2 > 1e-12f) ? (area / l2) : 0.0f;
}

static bool emit_quad(oc_solid_t *out, uint16_t c0, uint16_t c1, uint16_t c2, uint16_t c3,
                      bool flip, oc_topo_id_t face_id) {
  uint16_t r[4];
  oc_vec3_t p0, p1, p2, p3;
  float qA, q2, qB, q4;

  r[0] = c0;
  r[1] = flip ? c3 : c1;
  r[2] = c2;
  r[3] = flip ? c1 : c3;

  p0 = out->verts[r[0]];
  p1 = out->verts[r[1]];
  p2 = out->verts[r[2]];
  p3 = out->verts[r[3]];

  qA = tri_quality(p0, p1, p2);
  q2 = tri_quality(p0, p2, p3);
  if (q2 < qA) qA = q2;

  qB = tri_quality(p0, p1, p3);
  q4 = tri_quality(p1, p2, p3);
  if (q4 < qB) qB = q4;

  if (qB > qA) {
    if (!oc_solid_add_tri(out, r[0], r[1], r[3], face_id)) return false;
    if (!oc_solid_add_tri(out, r[1], r[2], r[3], face_id)) return false;
  } else {
    if (!oc_solid_add_tri(out, r[0], r[1], r[2], face_id)) return false;
    if (!oc_solid_add_tri(out, r[0], r[2], r[3], face_id)) return false;
  }
  return true;
}

bool oc_surfacenets_extract(oc_solid_t *out, oc_sdf_fn fn, void *user,
                            oc_aabb_t domain, int grid_n, oc_topo_id_t face_id) {
  static const uint8_t edges[12][2] = {
    {0,1}, {2,3}, {4,5}, {6,7},
    {0,2}, {1,3}, {4,6}, {5,7},
    {0,4}, {1,5}, {2,6}, {3,7}
  };
  int np, ix, iy, iz, i;
  oc_vec3_t span;
  float dx, dy, dz, cd;

  if (!out || !fn || grid_n < 4 || grid_n > OC_SN_MAXG) return false;

  np = grid_n + 1;
  span = oc_aabb_size(domain);
  dx = span.x / (float)grid_n;
  dy = span.y / (float)grid_n;
  dz = span.z / (float)grid_n;
  cd = sqrtf(dx * dx + dy * dy + dz * dz);

  for (ix = 0; ix < np; ix++) {
    float x = domain.min.x + (float)ix * dx;
    for (iy = 0; iy < np; iy++) {
      float y = domain.min.y + (float)iy * dy;
      for (iz = 0; iz < np; iz++) {
        float z = domain.min.z + (float)iz * dz;
        s_grid_vals[v_idx(ix, iy, iz, np)] = fn(oc_v3(x, y, z), user);
      }
    }
  }

  for (i = 0; i < grid_n * grid_n * grid_n; i++) {
    s_cell_vert[i] = 0xFFFFu;
  }

  for (ix = 0; ix < grid_n; ix++) {
    for (iy = 0; iy < grid_n; iy++) {
      for (iz = 0; iz < grid_n; iz++) {
        oc_vec3_t cp[8];
        float cv[8];
        bool any_pos = false, any_neg = false;
        oc_vec3_t sum = oc_v3(0.0f, 0.0f, 0.0f);
        int cnt = 0;
        int k, e, step, vid;
        oc_vec3_t dual, cmin, cmax;
        float h;

        for (k = 0; k < 8; k++) {
          int cx = ix + (k & 1);
          int cy = iy + ((k >> 1) & 1);
          int cz = iz + ((k >> 2) & 1);
          float v = s_grid_vals[v_idx(cx, cy, cz, np)];
          cp[k] = oc_v3(domain.min.x + (float)cx * dx,
                        domain.min.y + (float)cy * dy,
                        domain.min.z + (float)cz * dz);
          cv[k] = v;
          if (v > 0.0f) any_pos = true;
          else any_neg = true;
        }
        if (!(any_pos && any_neg)) continue;

        for (e = 0; e < 12; e++) {
          float fa = cv[edges[e][0]];
          float fb = cv[edges[e][1]];
          oc_vec3_t pa, pb;
          float t0 = 0.0f, t1 = 1.0f;
          int it;
          if (!((fa <= 0.0f && fb > 0.0f) || (fa > 0.0f && fb <= 0.0f))) continue;

          pa = cp[edges[e][0]];
          pb = cp[edges[e][1]];
          if (fa > 0.0f) {
            oc_vec3_t tmp = pa; pa = pb; pb = tmp;
          }
          for (it = 0; it < 5; it++) {
            float tm = 0.5f * (t0 + t1);
            oc_vec3_t pm = oc_v3_add(pa, oc_v3_scale(oc_v3_sub(pb, pa), tm));
            if (fn(pm, user) <= 0.0f) t0 = tm;
            else t1 = tm;
          }
          sum = oc_v3_add(sum, oc_v3_add(pa, oc_v3_scale(oc_v3_sub(pb, pa), 0.5f * (t0 + t1))));
          cnt++;
        }
        if (cnt == 0) continue;

        dual = oc_v3_scale(sum, 1.0f / (float)cnt);
        cmin = oc_v3_sub(cp[0], oc_v3(0.15f * dx, 0.15f * dy, 0.15f * dz));
        cmax = oc_v3_add(cp[7], oc_v3(0.15f * dx, 0.15f * dy, 0.15f * dz));
        h = 0.02f * cd;

        for (step = 0; step < 2; step++) {
          float f0 = fn(dual, user);
          float gx, gy, gz, g2, alpha, step_len;
          if (fabsf(f0) < 1e-4f * cd) break;
          gx = (fn(oc_v3_add(dual, oc_v3(h, 0.0f, 0.0f)), user) -
                fn(oc_v3_sub(dual, oc_v3(h, 0.0f, 0.0f)), user)) / (2.0f * h);
          gy = (fn(oc_v3_add(dual, oc_v3(0.0f, h, 0.0f)), user) -
                fn(oc_v3_sub(dual, oc_v3(0.0f, h, 0.0f)), user)) / (2.0f * h);
          gz = (fn(oc_v3_add(dual, oc_v3(0.0f, 0.0f, h)), user) -
                fn(oc_v3_sub(dual, oc_v3(0.0f, 0.0f, h)), user)) / (2.0f * h);
          g2 = gx * gx + gy * gy + gz * gz;
          if (g2 < 1e-12f) break;
          alpha = f0 / g2;
          step_len = fabsf(alpha) * sqrtf(g2);
          if (step_len > 0.35f * cd) alpha *= (0.35f * cd) / step_len;
          {
            oc_vec3_t cand = oc_v3_sub(dual, oc_v3(gx * alpha, gy * alpha, gz * alpha));
            if (cand.x < cmin.x) cand.x = cmin.x;
            if (cand.x > cmax.x) cand.x = cmax.x;
            if (cand.y < cmin.y) cand.y = cmin.y;
            if (cand.y > cmax.y) cand.y = cmax.y;
            if (cand.z < cmin.z) cand.z = cmin.z;
            if (cand.z > cmax.z) cand.z = cmax.z;
            if (fabsf(fn(cand, user)) <= fabsf(f0)) {
              dual = cand;
            } else {
              break;
            }
          }
        }

        vid = oc_solid_add_vert(out, dual);
        if (vid < 0) return false;
        s_cell_vert[c_idx(ix, iy, iz, grid_n)] = (uint16_t)vid;
      }
    }
  }

  for (ix = 0; ix < grid_n; ix++) {
    for (iy = 0; iy < grid_n; iy++) {
      for (iz = 0; iz < grid_n; iz++) {
        float f0 = s_grid_vals[v_idx(ix, iy, iz, np)];

        if (iy > 0 && iz > 0) {
          float fx = s_grid_vals[v_idx(ix + 1, iy, iz, np)];
          if ((f0 <= 0.0f && fx > 0.0f) || (f0 > 0.0f && fx <= 0.0f)) {
            uint16_t c0 = s_cell_vert[c_idx(ix, iy - 1, iz - 1, grid_n)];
            uint16_t c1 = s_cell_vert[c_idx(ix, iy,     iz - 1, grid_n)];
            uint16_t c2 = s_cell_vert[c_idx(ix, iy,     iz,     grid_n)];
            uint16_t c3 = s_cell_vert[c_idx(ix, iy - 1, iz,     grid_n)];
            if (c0 != 0xFFFFu && c1 != 0xFFFFu && c2 != 0xFFFFu && c3 != 0xFFFFu) {
              if (!emit_quad(out, c0, c1, c2, c3, f0 > 0.0f, face_id)) return false;
            }
          }
        }

        if (ix > 0 && iz > 0) {
          float fy = s_grid_vals[v_idx(ix, iy + 1, iz, np)];
          if ((f0 <= 0.0f && fy > 0.0f) || (f0 > 0.0f && fy <= 0.0f)) {
            uint16_t c0 = s_cell_vert[c_idx(ix - 1, iy, iz - 1, grid_n)];
            uint16_t c1 = s_cell_vert[c_idx(ix - 1, iy, iz,     grid_n)];
            uint16_t c2 = s_cell_vert[c_idx(ix,     iy, iz,     grid_n)];
            uint16_t c3 = s_cell_vert[c_idx(ix,     iy, iz - 1, grid_n)];
            if (c0 != 0xFFFFu && c1 != 0xFFFFu && c2 != 0xFFFFu && c3 != 0xFFFFu) {
              if (!emit_quad(out, c0, c1, c2, c3, f0 > 0.0f, face_id)) return false;
            }
          }
        }

        if (ix > 0 && iy > 0) {
          float fz = s_grid_vals[v_idx(ix, iy, iz + 1, np)];
          if ((f0 <= 0.0f && fz > 0.0f) || (f0 > 0.0f && fz <= 0.0f)) {
            uint16_t c0 = s_cell_vert[c_idx(ix - 1, iy - 1, iz, grid_n)];
            uint16_t c1 = s_cell_vert[c_idx(ix,     iy - 1, iz, grid_n)];
            uint16_t c2 = s_cell_vert[c_idx(ix,     iy,     iz, grid_n)];
            uint16_t c3 = s_cell_vert[c_idx(ix - 1, iy,     iz, grid_n)];
            if (c0 != 0xFFFFu && c1 != 0xFFFFu && c2 != 0xFFFFu && c3 != 0xFFFFu) {
              if (!emit_quad(out, c0, c1, c2, c3, f0 > 0.0f, face_id)) return false;
            }
          }
        }
      }
    }
  }

  return out->tri_count > 0;
}

typedef struct {
  const oc_tape_t *tape;
} oc_tape_cb_ctx_t;

static float oc_tape_sdf_cb(oc_vec3_t p, void *user) {
  const oc_tape_cb_ctx_t *ctx = (const oc_tape_cb_ctx_t *)user;
  return oc_tape_eval(ctx->tape, p);
}

/* 1D axis-dependence mask: bits 0=X, 1=Y, 2=Z. Nodes depending solely on X or Y
 * (e.g. w*x, sin(w*x), cos(w*y)) are hoisted into O(N) 1D LUTs instead of O(N^3) trig calls. */
static float s_hoist_x[OC_TAPE_MAX_REGS][OC_SN_MAXP];
static float s_hoist_y[OC_TAPE_MAX_REGS][OC_SN_MAXP];
static uint8_t s_reg_dep[OC_TAPE_MAX_REGS];

static bool is_unary_op(uint8_t op) {
  return op == OC_TOP_COPY || op == OC_TOP_NEG || op == OC_TOP_ABS ||
         op == OC_TOP_ABS_SMOOTH || op == OC_TOP_SQR || op == OC_TOP_SQRT ||
         op == OC_TOP_SIN || op == OC_TOP_COS;
}

static float eval_unary_scalar(uint8_t op, float va, float imm) {
  switch (op) {
    case OC_TOP_COPY: return va;
    case OC_TOP_NEG:  return -va;
    case OC_TOP_ABS:  return fabsf(va);
    case OC_TOP_ABS_SMOOTH: return sqrtf(va * va + imm * imm);
    case OC_TOP_SQR:  return va * va;
    case OC_TOP_SQRT: return (va > 0.0f) ? sqrtf(va) : 0.0f;
    case OC_TOP_SIN:  return sinf(va);
    case OC_TOP_COS:  return cosf(va);
    default: return va;
  }
}

bool oc_surfacenets_extract_tape(oc_solid_t *out, const oc_tape_t *tape,
                                 oc_aabb_t domain, int grid_n, oc_topo_id_t face_id) {
  static const uint8_t edges[12][2] = {
    {0,1}, {2,3}, {4,5}, {6,7},
    {0,2}, {1,3}, {4,6}, {5,7},
    {0,4}, {1,5}, {2,6}, {3,7}
  };
  int np, ix, iy, iz, i, bx, by, bz;
  oc_vec3_t span;
  float dx, dy, dz, cd;
  int step_b = 2;
  oc_tape_cb_ctx_t ctx;

  if (!out || !tape || tape->count == 0 || grid_n < 4 || grid_n > OC_SN_MAXG) return false;

  ctx.tape = tape;
  np = grid_n + 1;
  span = oc_aabb_size(domain);
  dx = span.x / (float)grid_n;
  dy = span.y / (float)grid_n;
  dz = span.z / (float)grid_n;
  cd = sqrtf(dx * dx + dy * dy + dz * dz);

  /* Analyze axis dependence + hoist purely X-only and Y-only subexpressions (sin(w*x), cos(w*y), etc.). */
  for (i = 0; i < OC_TAPE_MAX_REGS; i++) s_reg_dep[i] = 0u;
  for (i = 0; i < (int)tape->count; i++) {
    const oc_tape_instr_t *ins = &tape->instrs[i];
    uint8_t d = 0u;
    if (ins->op == OC_TOP_VAR_X) d = 1u;
    else if (ins->op == OC_TOP_VAR_Y) d = 2u;
    else if (ins->op == OC_TOP_VAR_Z) d = 4u;
    else if (ins->op == OC_TOP_CONST) d = 0u;
    else if (is_unary_op(ins->op)) d = s_reg_dep[ins->a];
    else d = (uint8_t)(s_reg_dep[ins->a] | s_reg_dep[ins->b]);
    s_reg_dep[ins->out] = d;

    if ((d & ~1u) == 0u) {
      int k;
      for (k = 0; k < np; k++) {
        float x = domain.min.x + (float)k * dx;
        float va = (ins->a < OC_TAPE_MAX_REGS) ? s_hoist_x[ins->a][k] : 0.0f;
        float vb = (ins->b < OC_TAPE_MAX_REGS) ? s_hoist_x[ins->b][k] : 0.0f;
        float v = 0.0f;
        if (ins->op == OC_TOP_VAR_X) v = x;
        else if (ins->op == OC_TOP_CONST) v = ins->imm;
        else if (is_unary_op(ins->op)) v = eval_unary_scalar(ins->op, va, ins->imm);
        else if (ins->op == OC_TOP_ADD) v = va + vb;
        else if (ins->op == OC_TOP_SUB) v = va - vb;
        else if (ins->op == OC_TOP_MUL) v = va * vb;
        else if (ins->op == OC_TOP_DIV) v = (fabsf(vb) > 1e-12f) ? (va / vb) : 0.0f;
        s_hoist_x[ins->out][k] = v;
      }
    } else if ((d & ~2u) == 0u) {
      int k;
      for (k = 0; k < np; k++) {
        float y = domain.min.y + (float)k * dy;
        float va = (ins->a < OC_TAPE_MAX_REGS) ? s_hoist_y[ins->a][k] : 0.0f;
        float vb = (ins->b < OC_TAPE_MAX_REGS) ? s_hoist_y[ins->b][k] : 0.0f;
        float v = 0.0f;
        if (ins->op == OC_TOP_VAR_Y) v = y;
        else if (ins->op == OC_TOP_CONST) v = ins->imm;
        else if (is_unary_op(ins->op)) v = eval_unary_scalar(ins->op, va, ins->imm);
        else if (ins->op == OC_TOP_ADD) v = va + vb;
        else if (ins->op == OC_TOP_SUB) v = va - vb;
        else if (ins->op == OC_TOP_MUL) v = va * vb;
        else if (ins->op == OC_TOP_DIV) v = (fabsf(vb) > 1e-12f) ? (va / vb) : 0.0f;
        s_hoist_y[ins->out][k] = v;
      }
    }
  }

  for (i = 0; i < np * np * np; i++) s_grid_vals[i] = 1.0f;

  /* 2x2x2 coarse macro-block interval skipping: prune sterile exterior/interior blocks in O(1). */
  for (bx = 0; bx < grid_n; bx += step_b) {
    int bx1 = (bx + step_b < grid_n) ? (bx + step_b) : grid_n;
    oc_iv_t x_iv = oc_iv(domain.min.x + (float)bx * dx, domain.min.x + (float)bx1 * dx);
    for (by = 0; by < grid_n; by += step_b) {
      int by1 = (by + step_b < grid_n) ? (by + step_b) : grid_n;
      oc_iv_t y_iv = oc_iv(domain.min.y + (float)by * dy, domain.min.y + (float)by1 * dy);
      for (bz = 0; bz < grid_n; bz += step_b) {
        int bz1 = (bz + step_b < grid_n) ? (bz + step_b) : grid_n;
        oc_iv_t z_iv = oc_iv(domain.min.z + (float)bz * dz, domain.min.z + (float)bz1 * dz);
        oc_iv_t biv = oc_tape_eval_iv(tape, x_iv, y_iv, z_iv);
        if (biv.lo > 0.0f || biv.hi < 0.0f) {
          float fill = (biv.lo > 0.0f) ? biv.lo : biv.hi;
          for (ix = bx; ix <= bx1; ix++) {
            for (iy = by; iy <= by1; iy++) {
              for (iz = bz; iz <= bz1; iz++) {
                s_grid_vals[v_idx(ix, iy, iz, np)] = fill;
              }
            }
          }
          continue;
        }
        for (ix = bx; ix <= bx1; ix++) {
          float x = domain.min.x + (float)ix * dx;
          for (iy = by; iy <= by1; iy++) {
            float y = domain.min.y + (float)iy * dy;
            for (iz = bz; iz <= bz1; iz++) {
              float z = domain.min.z + (float)iz * dz;
              float regs[OC_TAPE_MAX_REGS];
              int ti;
              for (ti = 0; ti < (int)tape->count; ti++) {
                const oc_tape_instr_t *ins = &tape->instrs[ti];
                if ((s_reg_dep[ins->out] & ~1u) == 0u) {
                  regs[ins->out] = s_hoist_x[ins->out][ix];
                  continue;
                }
                if ((s_reg_dep[ins->out] & ~2u) == 0u) {
                  regs[ins->out] = s_hoist_y[ins->out][iy];
                  continue;
                }
                {
                  float va = (ins->a < OC_TAPE_MAX_REGS) ? regs[ins->a] : 0.0f;
                  float vb = (ins->b < OC_TAPE_MAX_REGS) ? regs[ins->b] : 0.0f;
                  float res = 0.0f;
                  switch (ins->op) {
                    case OC_TOP_CONST: res = ins->imm; break;
                    case OC_TOP_VAR_X: res = x; break;
                    case OC_TOP_VAR_Y: res = y; break;
                    case OC_TOP_VAR_Z: res = z; break;
                    case OC_TOP_COPY:  res = va; break;
                    case OC_TOP_NEG:   res = -va; break;
                    case OC_TOP_ABS:   res = fabsf(va); break;
                    case OC_TOP_ABS_SMOOTH: res = sqrtf(va * va + ins->imm * ins->imm); break;
                    case OC_TOP_SQR:   res = va * va; break;
                    case OC_TOP_SQRT:  res = (va > 0.0f) ? sqrtf(va) : 0.0f; break;
                    case OC_TOP_SIN:   res = sinf(va); break;
                    case OC_TOP_COS:   res = cosf(va); break;
                    case OC_TOP_ADD:   res = va + vb; break;
                    case OC_TOP_SUB:   res = va - vb; break;
                    case OC_TOP_MUL:   res = va * vb; break;
                    case OC_TOP_DIV:   res = (fabsf(vb) > 1e-12f) ? (va / vb) : 0.0f; break;
                    case OC_TOP_MIN:   res = (va < vb) ? va : vb; break;
                    case OC_TOP_MAX:   res = (va > vb) ? va : vb; break;
                    case OC_TOP_R_UNION: res = va + vb - sqrtf(va * va + vb * vb); break;
                    case OC_TOP_R_INTERSECT: res = va + vb + sqrtf(va * va + vb * vb); break;
                    default: break;
                  }
                  regs[ins->out] = res;
                }
              }
              s_grid_vals[v_idx(ix, iy, iz, np)] = regs[tape->out_reg];
            }
          }
        }
      }
    }
  }

  for (i = 0; i < grid_n * grid_n * grid_n; i++) s_cell_vert[i] = 0xFFFFu;

  for (ix = 0; ix < grid_n; ix++) {
    for (iy = 0; iy < grid_n; iy++) {
      for (iz = 0; iz < grid_n; iz++) {
        oc_vec3_t cp[8];
        float cv[8];
        bool any_pos = false, any_neg = false;
        oc_vec3_t sum = oc_v3(0.0f, 0.0f, 0.0f);
        int cnt = 0, k, e, step, vid;
        oc_vec3_t dual, cmin, cmax;
        float h;

        for (k = 0; k < 8; k++) {
          int cx = ix + (k & 1);
          int cy = iy + ((k >> 1) & 1);
          int cz = iz + ((k >> 2) & 1);
          float v = s_grid_vals[v_idx(cx, cy, cz, np)];
          cp[k] = oc_v3(domain.min.x + (float)cx * dx,
                        domain.min.y + (float)cy * dy,
                        domain.min.z + (float)cz * dz);
          cv[k] = v;
          if (v > 0.0f) any_pos = true;
          else any_neg = true;
        }
        if (!(any_pos && any_neg)) continue;

        for (e = 0; e < 12; e++) {
          float fa = cv[edges[e][0]], fb = cv[edges[e][1]];
          oc_vec3_t pa, pb;
          float t0 = 0.0f, t1 = 1.0f;
          int it;
          if (!((fa <= 0.0f && fb > 0.0f) || (fa > 0.0f && fb <= 0.0f))) continue;
          pa = cp[edges[e][0]];
          pb = cp[edges[e][1]];
          if (fa > 0.0f) { oc_vec3_t tmp = pa; pa = pb; pb = tmp; }
          for (it = 0; it < 5; it++) {
            float tm = 0.5f * (t0 + t1);
            oc_vec3_t pm = oc_v3_add(pa, oc_v3_scale(oc_v3_sub(pb, pa), tm));
            if (oc_tape_eval(tape, pm) <= 0.0f) t0 = tm;
            else t1 = tm;
          }
          sum = oc_v3_add(sum, oc_v3_add(pa, oc_v3_scale(oc_v3_sub(pb, pa), 0.5f * (t0 + t1))));
          cnt++;
        }
        if (cnt == 0) continue;

        dual = oc_v3_scale(sum, 1.0f / (float)cnt);
        cmin = oc_v3_sub(cp[0], oc_v3(0.15f * dx, 0.15f * dy, 0.15f * dz));
        cmax = oc_v3_add(cp[7], oc_v3(0.15f * dx, 0.15f * dy, 0.15f * dz));
        h = 0.02f * cd;
        for (step = 0; step < 3; step++) {
          float f0 = oc_tape_eval(tape, dual);
          float gx, gy, gz, g2, alpha, step_len;
          if (fabsf(f0) < 1e-4f * cd) break;
          gx = (oc_tape_sdf_cb(oc_v3_add(dual, oc_v3(h, 0.0f, 0.0f)), &ctx) -
                oc_tape_sdf_cb(oc_v3_sub(dual, oc_v3(h, 0.0f, 0.0f)), &ctx)) / (2.0f * h);
          gy = (oc_tape_sdf_cb(oc_v3_add(dual, oc_v3(0.0f, h, 0.0f)), &ctx) -
                oc_tape_sdf_cb(oc_v3_sub(dual, oc_v3(0.0f, h, 0.0f)), &ctx)) / (2.0f * h);
          gz = (oc_tape_sdf_cb(oc_v3_add(dual, oc_v3(0.0f, 0.0f, h)), &ctx) -
                oc_tape_sdf_cb(oc_v3_sub(dual, oc_v3(0.0f, 0.0f, h)), &ctx)) / (2.0f * h);
          g2 = gx * gx + gy * gy + gz * gz;
          if (g2 < 1e-12f) break;
          alpha = f0 / g2;
          step_len = fabsf(alpha) * sqrtf(g2);
          if (step_len > 0.35f * cd) alpha *= (0.35f * cd) / step_len;
          {
            oc_vec3_t cand = oc_v3_sub(dual, oc_v3(gx * alpha, gy * alpha, gz * alpha));
            if (cand.x < cmin.x) cand.x = cmin.x;
            if (cand.x > cmax.x) cand.x = cmax.x;
            if (cand.y < cmin.y) cand.y = cmin.y;
            if (cand.y > cmax.y) cand.y = cmax.y;
            if (cand.z < cmin.z) cand.z = cmin.z;
            if (cand.z > cmax.z) cand.z = cmax.z;
            if (fabsf(oc_tape_eval(tape, cand)) <= fabsf(f0)) dual = cand;
            else break;
          }
        }
        vid = oc_solid_add_vert(out, dual);
        if (vid < 0) return false;
        s_cell_vert[c_idx(ix, iy, iz, grid_n)] = (uint16_t)vid;
      }
    }
  }

  for (ix = 0; ix < grid_n; ix++) {
    for (iy = 0; iy < grid_n; iy++) {
      for (iz = 0; iz < grid_n; iz++) {
        float f0 = s_grid_vals[v_idx(ix, iy, iz, np)];
        if (iy > 0 && iz > 0) {
          float fx = s_grid_vals[v_idx(ix + 1, iy, iz, np)];
          if ((f0 <= 0.0f && fx > 0.0f) || (f0 > 0.0f && fx <= 0.0f)) {
            uint16_t c0 = s_cell_vert[c_idx(ix, iy - 1, iz - 1, grid_n)];
            uint16_t c1 = s_cell_vert[c_idx(ix, iy,     iz - 1, grid_n)];
            uint16_t c2 = s_cell_vert[c_idx(ix, iy,     iz,     grid_n)];
            uint16_t c3 = s_cell_vert[c_idx(ix, iy - 1, iz,     grid_n)];
            if (c0 != 0xFFFFu && c1 != 0xFFFFu && c2 != 0xFFFFu && c3 != 0xFFFFu) {
              if (!emit_quad(out, c0, c1, c2, c3, f0 > 0.0f, face_id)) return false;
            }
          }
        }
        if (ix > 0 && iz > 0) {
          float fy = s_grid_vals[v_idx(ix, iy + 1, iz, np)];
          if ((f0 <= 0.0f && fy > 0.0f) || (f0 > 0.0f && fy <= 0.0f)) {
            uint16_t c0 = s_cell_vert[c_idx(ix - 1, iy, iz - 1, grid_n)];
            uint16_t c1 = s_cell_vert[c_idx(ix - 1, iy, iz,     grid_n)];
            uint16_t c2 = s_cell_vert[c_idx(ix,     iy, iz,     grid_n)];
            uint16_t c3 = s_cell_vert[c_idx(ix,     iy, iz - 1, grid_n)];
            if (c0 != 0xFFFFu && c1 != 0xFFFFu && c2 != 0xFFFFu && c3 != 0xFFFFu) {
              if (!emit_quad(out, c0, c1, c2, c3, f0 > 0.0f, face_id)) return false;
            }
          }
        }
        if (ix > 0 && iy > 0) {
          float fz = s_grid_vals[v_idx(ix, iy, iz + 1, np)];
          if ((f0 <= 0.0f && fz > 0.0f) || (f0 > 0.0f && fz <= 0.0f)) {
            uint16_t c0 = s_cell_vert[c_idx(ix - 1, iy - 1, iz, grid_n)];
            uint16_t c1 = s_cell_vert[c_idx(ix,     iy - 1, iz, grid_n)];
            uint16_t c2 = s_cell_vert[c_idx(ix,     iy,     iz, grid_n)];
            uint16_t c3 = s_cell_vert[c_idx(ix - 1, iy,     iz, grid_n)];
            if (c0 != 0xFFFFu && c1 != 0xFFFFu && c2 != 0xFFFFu && c3 != 0xFFFFu) {
              if (!emit_quad(out, c0, c1, c2, c3, f0 > 0.0f, face_id)) return false;
            }
          }
        }
      }
    }
  }
  return out->tri_count > 0;
}

#else
typedef int oc_surfacenets_disabled_tu_t;
#endif /* OC_ENABLE_SURFACENETS && OC_ENABLE_MESH */
