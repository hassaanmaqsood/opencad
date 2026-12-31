#ifndef A3DR_ENG_CONFIG_H
#define A3DR_ENG_CONFIG_H

/* ---------------------------------------------------------------------
 * a3drlib tier selection (OpenCAD Edge adapted)
 *
 *   TIER_0  Arduino Uno class    : 2 KB SRAM,  8/16-bit MCU, no FPU
 *   TIER_1  ESP32-C3 class       : 400 KB SRAM, 32-bit RISC-V, Q16.16 fixed
 *   TIER_2  RPi5 / mobile GPU    : float32
 *   TIER_3  Desktop / WebGPU     : float32, double in HLR
 * ------------------------------------------------------------------- */
#if !defined(ENG_TIER_0) && !defined(ENG_TIER_1) && !defined(ENG_TIER_2) && !defined(ENG_TIER_3)
  #define ENG_TIER_1
#endif

#include <stdint.h>

#define ENG_NONE 0xFFFFu

#if defined(ENG_TIER_0)
  #define ENG_FRAC_BITS 8     /* Q8.8  */
#elif defined(ENG_TIER_1)
  #define ENG_FRAC_BITS 16    /* Q16.16 */
#endif

#if defined(ENG_TIER_0)
  #define ENG_MAX_SRAM_BYTES   1200u
  #define ENG_MAX_FLASH_BYTES  12000u
#elif defined(ENG_TIER_1)
  #define ENG_MAX_SRAM_BYTES   131072u
#endif

#ifndef ENG_MAX_VERTS
  #if defined(ENG_TIER_0)
    #define ENG_MAX_VERTS 64
  #elif defined(ENG_TIER_1)
    #define ENG_MAX_VERTS 1024
  #else
    #define ENG_MAX_VERTS 65536
  #endif
#endif

#ifndef ENG_MAX_TRIS
  #if defined(ENG_TIER_0)
    #define ENG_MAX_TRIS 48
  #elif defined(ENG_TIER_1)
    #define ENG_MAX_TRIS 1600
  #else
    #define ENG_MAX_TRIS 131072
  #endif
#endif

#ifndef ENG_MAX_EDGES
  #define ENG_MAX_EDGES ((ENG_MAX_TRIS * 3) / 2 + 128)
#endif

#endif /* A3DR_ENG_CONFIG_H */
