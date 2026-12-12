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
          dual = oc_v3_sub(dual, oc_v3(gx * alpha, gy * alpha, gz * alpha));
          if (dual.x < cmin.x) dual.x = cmin.x;
          if (dual.x > cmax.x) dual.x = cmax.x;
          if (dual.y < cmin.y) dual.y = cmin.y;
          if (dual.y > cmax.y) dual.y = cmax.y;
          if (dual.z < cmin.z) dual.z = cmin.z;
          if (dual.z > cmax.z) dual.z = cmax.z;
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
