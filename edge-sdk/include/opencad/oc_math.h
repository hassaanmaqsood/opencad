#ifndef OPENCAD_OC_MATH_H
#define OPENCAD_OC_MATH_H

#include "oc_config.h"
#include <math.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
  float x;
  float y;
} oc_vec2_t;

typedef struct {
  float x;
  float y;
  float z;
} oc_vec3_t;

typedef struct {
  oc_vec3_t min;
  oc_vec3_t max;
} oc_aabb_t;

static inline oc_vec2_t oc_v2(float x, float y) {
  oc_vec2_t r;
  r.x = x; r.y = y;
  return r;
}

static inline oc_vec3_t oc_v3(float x, float y, float z) {
  oc_vec3_t r;
  r.x = x; r.y = y; r.z = z;
  return r;
}

static inline oc_vec3_t oc_v3_add(oc_vec3_t a, oc_vec3_t b) {
  return oc_v3(a.x + b.x, a.y + b.y, a.z + b.z);
}

static inline oc_vec3_t oc_v3_sub(oc_vec3_t a, oc_vec3_t b) {
  return oc_v3(a.x - b.x, a.y - b.y, a.z - b.z);
}

static inline oc_vec3_t oc_v3_scale(oc_vec3_t v, float s) {
  return oc_v3(v.x * s, v.y * s, v.z * s);
}

static inline float oc_v3_dot(oc_vec3_t a, oc_vec3_t b) {
  return a.x * b.x + a.y * b.y + a.z * b.z;
}

static inline oc_vec3_t oc_v3_cross(oc_vec3_t a, oc_vec3_t b) {
  return oc_v3(a.y * b.z - a.z * b.y,
               a.z * b.x - a.x * b.z,
               a.x * b.y - a.y * b.x);
}

static inline float oc_v3_norm_sq(oc_vec3_t v) {
  return v.x * v.x + v.y * v.y + v.z * v.z;
}

static inline float oc_v3_norm(oc_vec3_t v) {
  return sqrtf(oc_v3_norm_sq(v));
}

static inline oc_vec3_t oc_v3_normalize(oc_vec3_t v) {
  float n = oc_v3_norm(v);
  return (n > 1e-12f) ? oc_v3(v.x / n, v.y / n, v.z / n) : oc_v3(0.0f, 0.0f, 1.0f);
}

static inline oc_aabb_t oc_aabb_empty(void) {
  oc_aabb_t b;
  b.min = oc_v3(1e30f, 1e30f, 1e30f);
  b.max = oc_v3(-1e30f, -1e30f, -1e30f);
  return b;
}

static inline oc_aabb_t oc_aabb_make(oc_vec3_t mn, oc_vec3_t mx) {
  oc_aabb_t b;
  b.min = mn;
  b.max = mx;
  return b;
}

static inline void oc_aabb_expand(oc_aabb_t *b, oc_vec3_t p) {
  if (p.x < b->min.x) b->min.x = p.x;
  if (p.y < b->min.y) b->min.y = p.y;
  if (p.z < b->min.z) b->min.z = p.z;
  if (p.x > b->max.x) b->max.x = p.x;
  if (p.y > b->max.y) b->max.y = p.y;
  if (p.z > b->max.z) b->max.z = p.z;
}

static inline oc_vec3_t oc_aabb_center(oc_aabb_t b) {
  return oc_v3_scale(oc_v3_add(b.min, b.max), 0.5f);
}

static inline oc_vec3_t oc_aabb_size(oc_aabb_t b) {
  return oc_v3_sub(b.max, b.min);
}

#ifdef __cplusplus
}
#endif

#endif /* OPENCAD_OC_MATH_H */
