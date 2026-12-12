#ifndef OPENCAD_OC_CONFIG_H
#define OPENCAD_OC_CONFIG_H

#include <stdint.h>

#define OC_VERSION_MAJOR 1
#define OC_VERSION_MINOR 0
#define OC_VERSION_PATCH 0

#define OC_PROFILE_TINY    1
#define OC_PROFILE_COMPACT 2
#define OC_PROFILE_FULL    3

#if defined(OC_PROFILE) && (OC_PROFILE == 0)
#undef OC_PROFILE
#endif

#ifndef OC_PROFILE
  #if defined(__AVR__) || defined(__ARM_ARCH_6M__)
    #define OC_PROFILE OC_PROFILE_TINY
  #elif defined(ESP_PLATFORM) || defined(ARDUINO_ARCH_ESP32) || defined(ARDUINO_ARCH_RP2040) || defined(STM32F4) || defined(__riscv)
    #define OC_PROFILE OC_PROFILE_COMPACT
  #else
    #define OC_PROFILE OC_PROFILE_FULL
  #endif
#endif

#if OC_PROFILE == OC_PROFILE_TINY
  #ifndef OC_ENABLE_MESH
    #define OC_ENABLE_MESH 0
  #endif
  #ifndef OC_ENABLE_SURFACENETS
    #define OC_ENABLE_SURFACENETS 0
  #endif
  #ifndef OC_ENABLE_SCENE
    #define OC_ENABLE_SCENE 0
  #endif
  #ifndef OC_ENABLE_CDML_EXPORT
    #define OC_ENABLE_CDML_EXPORT 0
  #endif
  #ifndef OC_MAX_POLY_PTS
    #define OC_MAX_POLY_PTS 16
  #endif
  #ifndef OC_MAX_NODES
    #define OC_MAX_NODES 8
  #endif
#elif OC_PROFILE == OC_PROFILE_COMPACT
  #ifndef OC_ENABLE_MESH
    #define OC_ENABLE_MESH 1
  #endif
  #ifndef OC_ENABLE_SURFACENETS
    #define OC_ENABLE_SURFACENETS 1
  #endif
  #ifndef OC_ENABLE_SCENE
    #define OC_ENABLE_SCENE 1
  #endif
  #ifndef OC_ENABLE_CDML_EXPORT
    #define OC_ENABLE_CDML_EXPORT 0
  #endif
  #ifndef OC_MAX_VERTS
    #define OC_MAX_VERTS 512
  #endif
  #ifndef OC_MAX_TRIS
    #define OC_MAX_TRIS 768
  #endif
  #ifndef OC_EDGE_HT_SIZE
    #define OC_EDGE_HT_SIZE 2048u
  #endif
  #ifndef OC_SURFACENETS_MAX_GRID
    #define OC_SURFACENETS_MAX_GRID 10
  #endif
  #ifndef OC_MAX_POLY_PTS
    #define OC_MAX_POLY_PTS 32
  #endif
  #ifndef OC_MAX_NODES
    #define OC_MAX_NODES 8
  #endif
#else /* OC_PROFILE_FULL */
  #ifndef OC_ENABLE_MESH
    #define OC_ENABLE_MESH 1
  #endif
  #ifndef OC_ENABLE_SURFACENETS
    #define OC_ENABLE_SURFACENETS 1
  #endif
  #ifndef OC_ENABLE_SCENE
    #define OC_ENABLE_SCENE 1
  #endif
  #ifndef OC_ENABLE_CDML_EXPORT
    #define OC_ENABLE_CDML_EXPORT 0
  #endif
  #ifndef OC_MAX_VERTS
    #define OC_MAX_VERTS 1024
  #endif
  #ifndef OC_MAX_TRIS
    #define OC_MAX_TRIS 1600
  #endif
  #ifndef OC_EDGE_HT_SIZE
    #define OC_EDGE_HT_SIZE 4096u
  #endif
  #ifndef OC_SURFACENETS_MAX_GRID
    #define OC_SURFACENETS_MAX_GRID 14
  #endif
  #ifndef OC_MAX_POLY_PTS
    #define OC_MAX_POLY_PTS 64
  #endif
  #ifndef OC_MAX_NODES
    #define OC_MAX_NODES 8
  #endif
#endif

typedef uint32_t oc_topo_id_t;

#endif /* OPENCAD_OC_CONFIG_H */
