#ifndef OPENCAD_OC_TAPE_H
#define OPENCAD_OC_TAPE_H

#include "oc_math.h"
#include "oc_config.h"
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

#ifndef OC_TAPE_MAX_INSTRS
  #define OC_TAPE_MAX_INSTRS 128
#endif
#ifndef OC_TAPE_MAX_REGS
  #define OC_TAPE_MAX_REGS 32
#endif

typedef enum {
  OC_TOP_NOP = 0,
  OC_TOP_CONST = 1,
  OC_TOP_VAR_X = 2,
  OC_TOP_VAR_Y = 3,
  OC_TOP_VAR_Z = 4,
  OC_TOP_COPY = 5,
  OC_TOP_NEG = 6,
  OC_TOP_ABS = 7,
  OC_TOP_ABS_SMOOTH = 8,
  OC_TOP_SQR = 9,
  OC_TOP_SQRT = 10,
  OC_TOP_SIN = 11,
  OC_TOP_COS = 12,
  OC_TOP_ADD = 13,
  OC_TOP_SUB = 14,
  OC_TOP_MUL = 15,
  OC_TOP_DIV = 16,
  OC_TOP_MIN = 17,
  OC_TOP_MAX = 18,
  OC_TOP_R_UNION = 19,
  OC_TOP_R_INTERSECT = 20,
  OC_TOP_R_SMOOTH_UNION = 21,
  OC_TOP_R_SMOOTH_INTERSECT = 22
} oc_tape_op_t;

typedef struct {
  float lo;
  float hi;
} oc_iv_t;

static inline oc_iv_t oc_iv(float lo, float hi) {
  oc_iv_t r;
  r.lo = (lo <= hi) ? lo : hi;
  r.hi = (lo <= hi) ? hi : lo;
  return r;
}

typedef struct {
  uint8_t  op;
  uint8_t  out;
  uint8_t  a;
  uint8_t  b;
  float    imm;
} oc_tape_instr_t;

typedef struct {
  oc_tape_instr_t instrs[OC_TAPE_MAX_INSTRS];
  uint16_t        count;
  uint8_t         out_reg;
  float           l_alg;
} oc_tape_t;

void    oc_tape_init(oc_tape_t *t);
bool    oc_tape_push(oc_tape_t *t, uint8_t op, uint8_t out, uint8_t a, uint8_t b, float imm);
float   oc_tape_eval(const oc_tape_t *t, oc_vec3_t p);
oc_iv_t oc_tape_eval_iv(const oc_tape_t *t, oc_iv_t x, oc_iv_t y, oc_iv_t z);
float   oc_tape_lipschitz(const oc_tape_t *t, oc_aabb_t domain);
bool    oc_tape_from_gpu_blob(oc_tape_t *t, const uint8_t *blob, size_t len);

#ifdef __cplusplus
}
#endif

#endif /* OPENCAD_OC_TAPE_H */
