#include "opencad/oc_sdf.h"

static inline float oc_clampf(float v, float lo, float hi) {
  return (v < lo) ? lo : ((v > hi) ? hi : v);
}

float oc_sdf_polygon2d(float px, float py, const oc_vec2_t *pts, int count) {
  float min_d2 = 1e30f;
  int wn = 0;
  int i;
  float d;

  if (!pts || count < 3) return 1e6f;

  for (i = 0; i < count; i++) {
    int j = (i + 1) % count;
    float ax = pts[i].x, ay = pts[i].y;
    float bx = pts[j].x, by = pts[j].y;
    float ex = bx - ax, ey = by - ay;
    float wx = px - ax, wy = py - ay;
    float e2 = ex * ex + ey * ey;
    float t  = (e2 > 1e-12f) ? oc_clampf((wx * ex + wy * ey) / e2, 0.0f, 1.0f) : 0.0f;
    float dx = wx - ex * t, dy = wy - ey * t;
    float d2 = dx * dx + dy * dy;
    if (d2 < min_d2) min_d2 = d2;

    if (ay <= py) {
      if (by > py && (ex * wy - ey * wx) > 0.0f) wn++;
    } else {
      if (by <= py && (ex * wy - ey * wx) < 0.0f) wn--;
    }
  }

  d = sqrtf(min_d2);
  return (wn != 0) ? -d : d;
}

oc_vec3_t oc_sdf_normal(oc_sdf_fn fn, void *user, oc_vec3_t p, float eps) {
  float e, gx, gy, gz;
  if (!fn) return oc_v3(0.0f, 0.0f, 1.0f);
  e = (eps > 1e-6f) ? eps : 1e-3f;
  gx = fn(oc_v3(p.x + e, p.y, p.z), user) - fn(oc_v3(p.x - e, p.y, p.z), user);
  gy = fn(oc_v3(p.x, p.y + e, p.z), user) - fn(oc_v3(p.x, p.y - e, p.z), user);
  gz = fn(oc_v3(p.x, p.y, p.z + e), user) - fn(oc_v3(p.x, p.y, p.z - e), user);
  return oc_v3_normalize(oc_v3(gx, gy, gz));
}

bool oc_sdf_raycast_lipschitz(oc_sdf_fn fn, void *user, oc_vec3_t origin, oc_vec3_t dir,
                              float t_max, int max_steps, float eps, float l_alg,
                              float *out_t, oc_vec3_t *out_hit) {
  oc_vec3_t d_norm;
  float t = 0.0f;
  float prev_t = 0.0f;
  float tol, min_step, inv_l;
  int step;

  if (!fn || t_max <= 0.0f || max_steps <= 0) return false;
  d_norm = oc_v3_normalize(dir);
  tol = (eps > 1e-6f) ? eps : 1e-3f;
  min_step = tol * 0.5f;
  inv_l = 1.0f / ((l_alg > 1.0f) ? l_alg : 1.0f);

  for (step = 0; step < max_steps && t <= t_max; step++) {
    oc_vec3_t p = oc_v3_add(origin, oc_v3_scale(d_norm, t));
    float d = fn(p, user);
    if (fabsf(d) <= tol) {
      if (out_t) *out_t = t;
      if (out_hit) *out_hit = p;
      return true;
    }
    if (d < 0.0f) {
      float lo = prev_t, hi = t;
      int bi;
      for (bi = 0; bi < 8; bi++) {
        float mid = 0.5f * (lo + hi);
        oc_vec3_t pm = oc_v3_add(origin, oc_v3_scale(d_norm, mid));
        if (fn(pm, user) > 0.0f) lo = mid;
        else hi = mid;
      }
      t = 0.5f * (lo + hi);
      if (out_t) *out_t = t;
      if (out_hit) *out_hit = oc_v3_add(origin, oc_v3_scale(d_norm, t));
      return true;
    }
    prev_t = t;
    {
      float step_d = d * inv_l;
      t += (step_d > min_step) ? step_d : min_step;
    }
  }
  return false;
}

bool oc_sdf_raycast(oc_sdf_fn fn, void *user, oc_vec3_t origin, oc_vec3_t dir,
                    float t_max, int max_steps, float eps,
                    float *out_t, oc_vec3_t *out_hit) {
  return oc_sdf_raycast_lipschitz(fn, user, origin, dir, t_max, max_steps, eps, 2.0f, out_t, out_hit);
}
