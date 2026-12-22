#ifndef A3DR_ENG_MATH_H
#define A3DR_ENG_MATH_H

#include "eng_config.h"
#include <stdint.h>
#if defined(ENG_FREESTANDING)
  extern float sqrtf(float);
  extern float tanf(float);
  extern float sinf(float);
  extern float cosf(float);
#else
  #include <math.h>
#endif

#ifdef __cplusplus
extern "C" {
#endif

#if defined(ENG_TIER_0)
  typedef int16_t  eng_real_t;    /* Q8.8 */
  typedef uint8_t  eng_idx_t;
#elif defined(ENG_TIER_1)
  typedef int32_t  eng_real_t;    /* Q16.16 */
  typedef uint16_t eng_idx_t;
#else
  typedef float    eng_real_t;
  typedef uint32_t eng_idx_t;
#endif

#if defined(ENG_TIER_0) || defined(ENG_TIER_1)
  #define ENG_FIXED 1
  #define ENG_ONE   ((eng_real_t)(1 << ENG_FRAC_BITS))
#else
  #define ENG_FIXED 0
  #define ENG_ONE   ((eng_real_t)1.0f)
#endif

typedef struct { eng_real_t x, y, z; } eng_vec3_t;
typedef struct { eng_real_t m[16]; } eng_mat4_t;

static inline eng_real_t eng_mul(eng_real_t a, eng_real_t b) {
#if ENG_FIXED
  int64_t r = (int64_t)a * (int64_t)b;
  return (eng_real_t)(r >> ENG_FRAC_BITS);
#else
  return a * b;
#endif
}

static inline eng_real_t eng_div(eng_real_t a, eng_real_t b) {
#if ENG_FIXED
  if (b == 0) return 0;
  int64_t r = ((int64_t)a << ENG_FRAC_BITS) / b;
  return (eng_real_t)r;
#else
  return b != 0.0f ? a / b : 0.0f;
#endif
}

static inline eng_real_t eng_from_float(float f) {
#if ENG_FIXED
  return (eng_real_t)(f * (float)ENG_ONE);
#else
  return (eng_real_t)f;
#endif
}

static inline float eng_to_float(eng_real_t v) {
#if ENG_FIXED
  return (float)v / (float)ENG_ONE;
#else
  return (float)v;
#endif
}

static inline eng_vec3_t eng_vec3(eng_real_t x, eng_real_t y, eng_real_t z) {
  eng_vec3_t v; v.x = x; v.y = y; v.z = z; return v;
}

static inline eng_vec3_t eng_sub(eng_vec3_t a, eng_vec3_t b) {
  return eng_vec3(a.x - b.x, a.y - b.y, a.z - b.z);
}

static inline eng_vec3_t eng_add(eng_vec3_t a, eng_vec3_t b) {
  return eng_vec3(a.x + b.x, a.y + b.y, a.z + b.z);
}

static inline eng_vec3_t eng_cross(eng_vec3_t a, eng_vec3_t b) {
  return eng_vec3(
    eng_mul(a.y, b.z) - eng_mul(a.z, b.y),
    eng_mul(a.z, b.x) - eng_mul(a.x, b.z),
    eng_mul(a.x, b.y) - eng_mul(a.y, b.x)
  );
}

static inline eng_real_t eng_dot(eng_vec3_t a, eng_vec3_t b) {
  return eng_mul(a.x, b.x) + eng_mul(a.y, b.y) + eng_mul(a.z, b.z);
}

static inline eng_real_t eng_sqrt(eng_real_t v) {
#if ENG_FIXED
  if (v <= 0) return 0;
  int64_t a = (int64_t)v << ENG_FRAC_BITS;
  int64_t x = a, y = (x + 1) >> 1;
  while (y < x) { x = y; y = (x + a / x) >> 1; }
  return (eng_real_t)x;
#else
  return v > 0.0f ? sqrtf(v) : 0.0f;
#endif
}

static inline eng_vec3_t eng_normalize(eng_vec3_t v) {
  eng_real_t len = eng_sqrt(eng_dot(v, v));
  if (len == 0) return v;
  return eng_vec3(eng_div(v.x, len), eng_div(v.y, len), eng_div(v.z, len));
}

static inline eng_mat4_t eng_mat4_identity(void) {
  eng_mat4_t r;
  for (int i = 0; i < 16; i++) r.m[i] = 0;
  r.m[0] = r.m[5] = r.m[10] = r.m[15] = ENG_ONE;
  return r;
}

static inline eng_vec3_t eng_mat4_mul_point(const eng_mat4_t *m, eng_vec3_t p) {
  eng_vec3_t r;
  r.x = eng_mul(m->m[0], p.x) + eng_mul(m->m[1], p.y) + eng_mul(m->m[2], p.z) + m->m[3];
  r.y = eng_mul(m->m[4], p.x) + eng_mul(m->m[5], p.y) + eng_mul(m->m[6], p.z) + m->m[7];
  r.z = eng_mul(m->m[8], p.x) + eng_mul(m->m[9], p.y) + eng_mul(m->m[10], p.z) + m->m[11];
  return r;
}

static inline eng_mat4_t eng_mat4_mul(const eng_mat4_t *a, const eng_mat4_t *b) {
  eng_mat4_t r;
  for (int row = 0; row < 4; row++) {
    for (int col = 0; col < 4; col++) {
      eng_real_t s = 0;
      for (int k = 0; k < 4; k++)
        s += eng_mul(a->m[row * 4 + k], b->m[k * 4 + col]);
      r.m[row * 4 + col] = s;
    }
  }
  return r;
}

static inline eng_mat4_t eng_mat4_rot_x(float rad) {
  eng_mat4_t m = eng_mat4_identity();
  eng_real_t c = eng_from_float(cosf(rad));
  eng_real_t s = eng_from_float(sinf(rad));
  m.m[5]  =  c; m.m[6]  = -s;
  m.m[9]  =  s; m.m[10] =  c;
  return m;
}

static inline eng_mat4_t eng_mat4_rot_y(float rad) {
  eng_mat4_t m = eng_mat4_identity();
  eng_real_t c = eng_from_float(cosf(rad));
  eng_real_t s = eng_from_float(sinf(rad));
  m.m[0]  =  c; m.m[2]  =  s;
  m.m[8]  = -s; m.m[10] =  c;
  return m;
}

static inline eng_mat4_t eng_mat4_rot_z(float rad) {
  eng_mat4_t m = eng_mat4_identity();
  eng_real_t c = eng_from_float(cosf(rad));
  eng_real_t s = eng_from_float(sinf(rad));
  m.m[0] =  c; m.m[1] = -s;
  m.m[4] =  s; m.m[5] =  c;
  return m;
}

static inline eng_mat4_t eng_mat4_translate(float tx, float ty, float tz) {
  eng_mat4_t m = eng_mat4_identity();
  m.m[3]  = eng_from_float(tx);
  m.m[7]  = eng_from_float(ty);
  m.m[11] = eng_from_float(tz);
  return m;
}

static inline eng_mat4_t eng_mat4_scale(float sx, float sy, float sz) {
  eng_mat4_t m = eng_mat4_identity();
  m.m[0]  = eng_from_float(sx);
  m.m[5]  = eng_from_float(sy);
  m.m[10] = eng_from_float(sz);
  return m;
}

static inline eng_mat4_t eng_mat4_ortho(float l, float r, float b, float t, float n, float f) {
  eng_mat4_t m = eng_mat4_identity();
  m.m[0]  = eng_from_float(2.0f / (r - l));
  m.m[3]  = eng_from_float(-(r + l) / (r - l));
  m.m[5]  = eng_from_float(2.0f / (t - b));
  m.m[7]  = eng_from_float(-(t + b) / (t - b));
  m.m[10] = eng_from_float(-2.0f / (f - n));
  m.m[11] = eng_from_float(-(f + n) / (f - n));
  return m;
}

static inline eng_mat4_t eng_mat4_perspective(float fovy, float aspect, float n, float f) {
  eng_mat4_t m = eng_mat4_identity();
  float tanHalf = tanf(fovy * 0.5f);
  for (int i = 0; i < 16; i++) m.m[i] = 0;
  m.m[0]  = eng_from_float(1.0f / (aspect * tanHalf));
  m.m[5]  = eng_from_float(1.0f / tanHalf);
  m.m[10] = eng_from_float(-(f + n) / (f - n));
  m.m[11] = eng_from_float(-(2.0f * f * n) / (f - n));
  m.m[14] = eng_from_float(-1.0f);
  return m;
}

#ifdef __cplusplus
}
#endif

#endif /* A3DR_ENG_MATH_H */
