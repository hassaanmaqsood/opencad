#include "opencad/oc_tape.h"
#include <string.h>

static inline float oc_fmin2(float a, float b) { return (a < b) ? a : b; }
static inline float oc_fmax2(float a, float b) { return (a > b) ? a : b; }

static oc_iv_t iv_add(oc_iv_t a, oc_iv_t b) { return oc_iv(a.lo + b.lo, a.hi + b.hi); }
static oc_iv_t iv_sub(oc_iv_t a, oc_iv_t b) { return oc_iv(a.lo - b.hi, a.hi - b.lo); }

static oc_iv_t iv_mul(oc_iv_t a, oc_iv_t b) {
  float p0 = a.lo * b.lo, p1 = a.lo * b.hi, p2 = a.hi * b.lo, p3 = a.hi * b.hi;
  float lo = oc_fmin2(oc_fmin2(p0, p1), oc_fmin2(p2, p3));
  float hi = oc_fmax2(oc_fmax2(p0, p1), oc_fmax2(p2, p3));
  return oc_iv(lo, hi);
}

static oc_iv_t iv_sqr(oc_iv_t a) {
  float lo2 = a.lo * a.lo, hi2 = a.hi * a.hi;
  float mn = (a.lo <= 0.0f && a.hi >= 0.0f) ? 0.0f : oc_fmin2(lo2, hi2);
  float mx = oc_fmax2(lo2, hi2);
  return oc_iv(mn, mx);
}

static oc_iv_t iv_abs(oc_iv_t a) {
  float mn = (a.lo <= 0.0f && a.hi >= 0.0f) ? 0.0f : oc_fmin2(fabsf(a.lo), fabsf(a.hi));
  float mx = oc_fmax2(fabsf(a.lo), fabsf(a.hi));
  return oc_iv(mn, mx);
}

static oc_iv_t iv_sqrt(oc_iv_t a) {
  float lo = (a.lo > 0.0f) ? sqrtf(a.lo) : 0.0f;
  float hi = (a.hi > 0.0f) ? sqrtf(a.hi) : 0.0f;
  return oc_iv(lo, hi);
}

static oc_iv_t iv_trig_safe(oc_iv_t a, bool is_cos) {
  float w = a.hi - a.lo;
  float v0, v1, mn, mx;
  if (w >= 6.2831853f) return oc_iv(-1.0f, 1.0f);
  v0 = is_cos ? cosf(a.lo) : sinf(a.lo);
  v1 = is_cos ? cosf(a.hi) : sinf(a.hi);
  mn = oc_fmin2(v0, v1);
  mx = oc_fmax2(v0, v1);
  /* Conservative +/- radius expansion on partial periods; exact min/max for full cycles. */
  if (w > 1.5707963f) return oc_iv(-1.0f, 1.0f);
  {
    float pad = 0.5f * w * w;
    mn = oc_fmax2(-1.0f, mn - pad);
    mx = oc_fmin2(1.0f, mx + pad);
  }
  return oc_iv(mn, mx);
}

static oc_iv_t iv_r_union(oc_iv_t a, oc_iv_t b) {
  float lo = a.lo + b.lo - sqrtf(a.lo * a.lo + b.lo * b.lo);
  float hi = a.hi + b.hi - sqrtf(a.hi * a.hi + b.hi * b.hi);
  return oc_iv(lo, hi);
}

static oc_iv_t iv_r_intersect(oc_iv_t a, oc_iv_t b) {
  float lo = a.lo + b.lo + sqrtf(a.lo * a.lo + b.lo * b.lo);
  float hi = a.hi + b.hi + sqrtf(a.hi * a.hi + b.hi * b.hi);
  return oc_iv(lo, hi);
}

void oc_tape_init(oc_tape_t *t) {
  if (!t) return;
  memset(t, 0, sizeof(*t));
  t->l_alg = 1.0f;
}

bool oc_tape_push(oc_tape_t *t, uint8_t op, uint8_t out, uint8_t a, uint8_t b, float imm) {
  oc_tape_instr_t *ins;
  if (!t || t->count >= OC_TAPE_MAX_INSTRS || out >= OC_TAPE_MAX_REGS) return false;
  ins = &t->instrs[t->count++];
  ins->op = op;
  ins->out = out;
  ins->a = a;
  ins->b = b;
  ins->imm = imm;
  t->out_reg = out;
  return true;
}

float oc_tape_eval(const oc_tape_t *t, oc_vec3_t p) {
  float regs[OC_TAPE_MAX_REGS];
  uint16_t i;
  if (!t || t->count == 0) return 0.0f;
  memset(regs, 0, sizeof(regs));
  for (i = 0; i < t->count; i++) {
    const oc_tape_instr_t *ins = &t->instrs[i];
    float va = (ins->a < OC_TAPE_MAX_REGS) ? regs[ins->a] : 0.0f;
    float vb = (ins->b < OC_TAPE_MAX_REGS) ? regs[ins->b] : 0.0f;
    float res = 0.0f;
    switch (ins->op) {
      case OC_TOP_CONST: res = ins->imm; break;
      case OC_TOP_VAR_X: res = p.x; break;
      case OC_TOP_VAR_Y: res = p.y; break;
      case OC_TOP_VAR_Z: res = p.z; break;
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
      case OC_TOP_R_SMOOTH_UNION: {
        float k = (ins->imm > 1e-6f) ? ins->imm : 1e-6f;
        float mn = oc_fmin2(va, vb);
        res = mn - k * logf(expf(-(va - mn) / k) + expf(-(vb - mn) / k));
        break;
      }
      case OC_TOP_R_SMOOTH_INTERSECT: {
        float k = (ins->imm > 1e-6f) ? ins->imm : 1e-6f;
        float mn = oc_fmin2(-va, -vb);
        res = -(mn - k * logf(expf(-(-va - mn) / k) + expf(-(-vb - mn) / k)));
        break;
      }
      default: break;
    }
    regs[ins->out] = res;
  }
  return regs[t->out_reg];
}

oc_iv_t oc_tape_eval_iv(const oc_tape_t *t, oc_iv_t x, oc_iv_t y, oc_iv_t z) {
  oc_iv_t regs[OC_TAPE_MAX_REGS];
  uint16_t i;
  if (!t || t->count == 0) return oc_iv(0.0f, 0.0f);
  for (i = 0; i < OC_TAPE_MAX_REGS; i++) regs[i] = oc_iv(0.0f, 0.0f);
  for (i = 0; i < t->count; i++) {
    const oc_tape_instr_t *ins = &t->instrs[i];
    oc_iv_t ia = (ins->a < OC_TAPE_MAX_REGS) ? regs[ins->a] : oc_iv(0.0f, 0.0f);
    oc_iv_t ib = (ins->b < OC_TAPE_MAX_REGS) ? regs[ins->b] : oc_iv(0.0f, 0.0f);
    oc_iv_t res = oc_iv(0.0f, 0.0f);
    switch (ins->op) {
      case OC_TOP_CONST: res = oc_iv(ins->imm, ins->imm); break;
      case OC_TOP_VAR_X: res = x; break;
      case OC_TOP_VAR_Y: res = y; break;
      case OC_TOP_VAR_Z: res = z; break;
      case OC_TOP_COPY:  res = ia; break;
      case OC_TOP_NEG:   res = oc_iv(-ia.hi, -ia.lo); break;
      case OC_TOP_ABS:   res = iv_abs(ia); break;
      case OC_TOP_ABS_SMOOTH: {
        oc_iv_t e2 = oc_iv(ins->imm * ins->imm, ins->imm * ins->imm);
        res = iv_sqrt(iv_add(iv_sqr(ia), e2));
        break;
      }
      case OC_TOP_SQR:   res = iv_sqr(ia); break;
      case OC_TOP_SQRT:  res = iv_sqrt(ia); break;
      case OC_TOP_SIN:   res = iv_trig_safe(ia, false); break;
      case OC_TOP_COS:   res = iv_trig_safe(ia, true); break;
      case OC_TOP_ADD:   res = iv_add(ia, ib); break;
      case OC_TOP_SUB:   res = iv_sub(ia, ib); break;
      case OC_TOP_MUL:   res = iv_mul(ia, ib); break;
      case OC_TOP_DIV:
        if (ib.lo > 1e-9f || ib.hi < -1e-9f) {
          res = iv_mul(ia, oc_iv(1.0f / ib.hi, 1.0f / ib.lo));
        } else {
          res = oc_iv(-1e6f, 1e6f);
        }
        break;
      case OC_TOP_MIN:   res = oc_iv(oc_fmin2(ia.lo, ib.lo), oc_fmin2(ia.hi, ib.hi)); break;
      case OC_TOP_MAX:   res = oc_iv(oc_fmax2(ia.lo, ib.lo), oc_fmax2(ia.hi, ib.hi)); break;
      case OC_TOP_R_UNION:
        res = iv_r_union(ia, ib);
        break;
      case OC_TOP_R_INTERSECT:
        res = iv_r_intersect(ia, ib);
        break;
      case OC_TOP_R_SMOOTH_UNION: {
        float k = fabsf(ins->imm);
        res = oc_iv(oc_fmin2(ia.lo, ib.lo) - k * 0.6932f, oc_fmin2(ia.hi, ib.hi));
        break;
      }
      case OC_TOP_R_SMOOTH_INTERSECT: {
        float k = fabsf(ins->imm);
        res = oc_iv(oc_fmax2(ia.lo, ib.lo), oc_fmax2(ia.hi, ib.hi) + k * 0.6932f);
        break;
      }
      default: break;
    }
    regs[ins->out] = res;
  }
  return regs[t->out_reg];
}

float oc_tape_lipschitz(const oc_tape_t *t, oc_aabb_t domain) {
  float lips[OC_TAPE_MAX_REGS];
  oc_iv_t ivs[OC_TAPE_MAX_REGS];
  oc_iv_t ix, iy, iz;
  uint16_t i;
  if (!t || t->count == 0) return 1.0f;
  ix = oc_iv(domain.min.x, domain.max.x);
  iy = oc_iv(domain.min.y, domain.max.y);
  iz = oc_iv(domain.min.z, domain.max.z);
  for (i = 0; i < OC_TAPE_MAX_REGS; i++) {
    lips[i] = 0.0f;
    ivs[i] = oc_iv(0.0f, 0.0f);
  }
  for (i = 0; i < t->count; i++) {
    const oc_tape_instr_t *ins = &t->instrs[i];
    float la = (ins->a < OC_TAPE_MAX_REGS) ? lips[ins->a] : 0.0f;
    float lb = (ins->b < OC_TAPE_MAX_REGS) ? lips[ins->b] : 0.0f;
    oc_iv_t ia = (ins->a < OC_TAPE_MAX_REGS) ? ivs[ins->a] : oc_iv(0.0f, 0.0f);
    oc_iv_t ib = (ins->b < OC_TAPE_MAX_REGS) ? ivs[ins->b] : oc_iv(0.0f, 0.0f);
    float nl = 0.0f;
    oc_iv_t ni = oc_iv(0.0f, 0.0f);
    switch (ins->op) {
      case OC_TOP_CONST: nl = 0.0f; ni = oc_iv(ins->imm, ins->imm); break;
      case OC_TOP_VAR_X: nl = 1.0f; ni = ix; break;
      case OC_TOP_VAR_Y: nl = 1.0f; ni = iy; break;
      case OC_TOP_VAR_Z: nl = 1.0f; ni = iz; break;
      case OC_TOP_COPY:  nl = la; ni = ia; break;
      case OC_TOP_NEG:   nl = la; ni = oc_iv(-ia.hi, -ia.lo); break;
      case OC_TOP_ABS:   nl = la; ni = iv_abs(ia); break;
      case OC_TOP_ABS_SMOOTH: nl = la; ni = iv_sqrt(iv_add(iv_sqr(ia), oc_iv(ins->imm*ins->imm, ins->imm*ins->imm))); break;
      case OC_TOP_SQR:   nl = 2.0f * oc_fmax2(fabsf(ia.lo), fabsf(ia.hi)) * la; ni = iv_sqr(ia); break;
      case OC_TOP_SQRT:  nl = (ia.lo > 1e-6f) ? (la / (2.0f * sqrtf(ia.lo))) : 1e3f * la; ni = iv_sqrt(ia); break;
      case OC_TOP_SIN:   nl = la; ni = iv_trig_safe(ia, false); break;
      case OC_TOP_COS:   nl = la; ni = iv_trig_safe(ia, true); break;
      case OC_TOP_ADD:   nl = la + lb; ni = iv_add(ia, ib); break;
      case OC_TOP_SUB:   nl = la + lb; ni = iv_sub(ia, ib); break;
      case OC_TOP_MUL: {
        float ma = oc_fmax2(fabsf(ia.lo), fabsf(ia.hi));
        float mb = oc_fmax2(fabsf(ib.lo), fabsf(ib.hi));
        nl = ma * lb + mb * la;
        ni = iv_mul(ia, ib);
        break;
      }
      case OC_TOP_MIN:   nl = oc_fmax2(la, lb); ni = oc_iv(oc_fmin2(ia.lo, ib.lo), oc_fmin2(ia.hi, ib.hi)); break;
      case OC_TOP_MAX:   nl = oc_fmax2(la, lb); ni = oc_iv(oc_fmax2(ia.lo, ib.lo), oc_fmax2(ia.hi, ib.hi)); break;
      case OC_TOP_R_UNION:
        nl = la + lb + sqrtf(la * la + lb * lb);
        ni = iv_r_union(ia, ib);
        break;
      case OC_TOP_R_INTERSECT:
        nl = la + lb + sqrtf(la * la + lb * lb);
        ni = iv_r_intersect(ia, ib);
        break;
      case OC_TOP_R_SMOOTH_UNION: {
        float k = fabsf(ins->imm);
        nl = oc_fmax2(la, lb) * 1.5f;
        ni = oc_iv(oc_fmin2(ia.lo, ib.lo) - k * 0.6932f, oc_fmin2(ia.hi, ib.hi));
        break;
      }
      case OC_TOP_R_SMOOTH_INTERSECT: {
        float k = fabsf(ins->imm);
        nl = oc_fmax2(la, lb) * 1.5f;
        ni = oc_iv(oc_fmax2(ia.lo, ib.lo), oc_fmax2(ia.hi, ib.hi) + k * 0.6932f);
        break;
      }
      default: break;
    }
    lips[ins->out] = nl;
    ivs[ins->out] = ni;
  }
  return (lips[t->out_reg] > 1e-6f) ? lips[t->out_reg] : 1.0f;
}

static inline uint32_t read_u32_le(const uint8_t *p) {
  return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static inline float read_f32_le(const uint8_t *p) {
  uint32_t u = read_u32_le(p);
  float f = 0.0f;
  memcpy(&f, &u, sizeof(f));
  return f;
}

bool oc_tape_from_gpu_blob(oc_tape_t *t, const uint8_t *blob, size_t len) {
  uint32_t magic, clause_count, reg_count, out_reg, i;
  size_t clauses_off;
  if (!t || !blob || len < 64u) return false;
  magic = read_u32_le(blob);
  if (magic != 0x4F435450u) return false; /* CAD_GPU_TAPE_MAGIC ("OCTP") */
  clause_count = read_u32_le(blob + 8);
  reg_count = read_u32_le(blob + 12);
  out_reg = read_u32_le(blob + 16);
  if (clause_count == 0 || clause_count > OC_TAPE_MAX_INSTRS ||
      reg_count > OC_TAPE_MAX_REGS || out_reg >= OC_TAPE_MAX_REGS) return false;
  clauses_off = 64u;
  if (len < clauses_off + (size_t)clause_count * 8u) return false;

  oc_tape_init(t);
  t->l_alg = read_f32_le(blob + 20);
  if (!(t->l_alg > 0.0f)) t->l_alg = 1.0f;

  for (i = 0; i < clause_count; i++) {
    const uint8_t *c = blob + clauses_off + (size_t)i * 8u;
    uint8_t op = c[0], out = c[1], a = c[2], b = c[3];
    uint32_t imm = read_u32_le(c + 4);
    float f_imm = (op == 0x01) ? read_f32_le(c + 4) : 0.0f;
    uint8_t mapped = OC_TOP_NOP;
    switch (op) {
      case 0x02: mapped = (imm == 0u) ? OC_TOP_VAR_X : ((imm == 1u) ? OC_TOP_VAR_Y : OC_TOP_VAR_Z); break;
      case 0x01: mapped = OC_TOP_CONST; break;
      case 0x03: mapped = OC_TOP_COPY; break;
      case 0x04: mapped = OC_TOP_NEG; break;
      case 0x10: mapped = OC_TOP_ADD; break;
      case 0x11: mapped = OC_TOP_SUB; break;
      case 0x12: mapped = OC_TOP_MUL; break;
      case 0x13: mapped = OC_TOP_DIV; break;
      case 0x15: mapped = OC_TOP_SQR; break;
      case 0x20: mapped = OC_TOP_SIN; break;
      case 0x21: mapped = OC_TOP_COS; break;
      case 0x24: mapped = OC_TOP_SQRT; break;
      case 0x25: mapped = OC_TOP_ABS_SMOOTH; break;
      case 0x26: mapped = OC_TOP_ABS; break;
      case 0x30: mapped = OC_TOP_R_UNION; break;
      case 0x31: mapped = OC_TOP_R_INTERSECT; break;
      case 0x3B: mapped = OC_TOP_MIN; break;
      case 0x3C: mapped = OC_TOP_MAX; break;
      default: return false;
    }
    if (!oc_tape_push(t, mapped, out, a, b, f_imm)) return false;
  }
  t->out_reg = (uint8_t)out_reg;
  return true;
}
