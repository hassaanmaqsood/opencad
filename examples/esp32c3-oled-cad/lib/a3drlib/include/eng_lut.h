#ifndef A3DR_ENG_LUT_H
#define A3DR_ENG_LUT_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Quarter-wave sine table (64 entries, 0..90 deg) in exact Q8.8 (peak = 256). */
#if defined(__AVR__)
  #include <avr/pgmspace.h>
  #define ENG_LUT_ATTR PROGMEM
  #define ENG_LUT_READ(arr, i) ((int16_t)pgm_read_word(&(arr)[i]))
#else
  #define ENG_LUT_ATTR
  #define ENG_LUT_READ(arr, i) ((arr)[i])
#endif

static const int16_t eng_sin_q88_quarter[64] ENG_LUT_ATTR = {
    0,   6,  13,  19,  25,  31,  38,  44,
   50,  56,  62,  68,  74,  80,  86,  92,
   98, 104, 109, 115, 121, 126, 132, 137,
  142, 147, 152, 157, 162, 167, 172, 177,
  181, 185, 190, 194, 198, 202, 206, 209,
  213, 216, 220, 223, 226, 229, 231, 234,
  237, 239, 241, 243, 245, 247, 248, 250,
  251, 252, 253, 254, 255, 255, 256, 256,
};

static inline int16_t eng_sin_q88(uint8_t a) {
  uint8_t quad = a >> 6;
  uint8_t idx  = a & 0x3F;
  int16_t v;
  switch (quad) {
    case 0:  v =  ENG_LUT_READ(eng_sin_q88_quarter, idx); break;
    case 1:  v =  ENG_LUT_READ(eng_sin_q88_quarter, 63 - idx); break;
    case 2:  v = -ENG_LUT_READ(eng_sin_q88_quarter, idx); break;
    default: v = -ENG_LUT_READ(eng_sin_q88_quarter, 63 - idx); break;
  }
  return v;
}

static inline int16_t eng_cos_q88(uint8_t a) {
  return eng_sin_q88((uint8_t)(a + 64));
}

#ifdef __cplusplus
}
#endif

#endif /* A3DR_ENG_LUT_H */
