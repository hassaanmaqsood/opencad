#ifndef OPENCAD_OC_SDF_H
#define OPENCAD_OC_SDF_H

#include "oc_math.h"

#ifdef __cplusplus
extern "C" {
#endif

static inline float oc_abs_smooth(float x, float eps) {
  return sqrtf(x * x + eps * eps);
}

/* Rvachev R-function boolean operators (preserve exact C^1 / C^0 zero sets). */
static inline float oc_r_union(float a, float b) {
  return a + b - sqrtf(a * a + b * b);
}

static inline float oc_r_intersect(float a, float b) {
  return a + b + sqrtf(a * a + b * b);
}

static inline float oc_r_subtract(float a, float b) {
  return oc_r_intersect(a, -b);
}

/* Associative C-infinity Log-Sum-Exp smooth union. */
static inline float oc_r_smooth_union(float a, float b, float k) {
  float mn, term;
  if (k <= 1e-6f) return (a < b) ? a : b;
  mn = (a < b) ? a : b;
  term = expf(-(a - mn) / k) + expf(-(b - mn) / k);
  return mn - k * logf(term);
}

static inline float oc_r_smooth_intersect(float a, float b, float k) {
  return -oc_r_smooth_union(-a, -b, k);
}

static inline float oc_sdf_sphere(oc_vec3_t p, float r) {
  return oc_v3_norm(p) - r;
}

static inline float oc_sdf_box(oc_vec3_t p, oc_vec3_t half_extents) {
  float dx = fabsf(p.x) - half_extents.x;
  float dy = fabsf(p.y) - half_extents.y;
  float dz = fabsf(p.z) - half_extents.z;
  float ox = (dx > 0.0f) ? dx : 0.0f;
  float oy = (dy > 0.0f) ? dy : 0.0f;
  float oz = (dz > 0.0f) ? dz : 0.0f;
  float outside = sqrtf(ox * ox + oy * oy + oz * oz);
  float mxy = (dx > dy) ? dx : dy;
  float mxyz = (mxy > dz) ? mxy : dz;
  return outside + ((mxyz < 0.0f) ? mxyz : 0.0f);
}

static inline float oc_sdf_cylinder(oc_vec3_t p, float r, float half_h) {
  float dr = sqrtf(p.x * p.x + p.y * p.y) - r;
  float dz = fabsf(p.z) - half_h;
  float ox = (dr > 0.0f) ? dr : 0.0f;
  float oz = (dz > 0.0f) ? dz : 0.0f;
  float m = (dr > dz) ? dr : dz;
  return sqrtf(ox * ox + oz * oz) + ((m < 0.0f) ? m : 0.0f);
}

static inline float oc_sdf_torus(oc_vec3_t p, float major_r, float minor_r) {
  float qx = sqrtf(p.x * p.x + p.y * p.y) - major_r;
  return sqrtf(qx * qx + p.z * p.z) - minor_r;
}

static inline float oc_sdf_gyroid(oc_vec3_t p, float w) {
  float wx = w * p.x, wy = w * p.y, wz = w * p.z;
  return sinf(wx) * cosf(wy) + sinf(wy) * cosf(wz) + sinf(wz) * cosf(wx);
}

static inline float oc_sdf_schwarz_p(oc_vec3_t p, float w) {
  return cosf(w * p.x) + cosf(w * p.y) + cosf(w * p.z);
}

typedef float (*oc_sdf_fn)(oc_vec3_t p, void *user);

float oc_sdf_polygon2d(float px, float py, const oc_vec2_t *pts, int count);
oc_vec3_t oc_sdf_normal(oc_sdf_fn fn, void *user, oc_vec3_t p, float eps);
bool oc_sdf_raycast(oc_sdf_fn fn, void *user, oc_vec3_t origin, oc_vec3_t dir,
                    float t_max, int max_steps, float eps,
                    float *out_t, oc_vec3_t *out_hit);
bool oc_sdf_raycast_lipschitz(oc_sdf_fn fn, void *user, oc_vec3_t origin, oc_vec3_t dir,
                              float t_max, int max_steps, float eps, float l_alg,
                              float *out_t, oc_vec3_t *out_hit);

#ifdef __cplusplus
}
#endif

#endif /* OPENCAD_OC_SDF_H */
