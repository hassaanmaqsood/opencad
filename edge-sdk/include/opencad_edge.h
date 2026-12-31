#ifndef OPENCAD_EDGE_H
#define OPENCAD_EDGE_H

#include "opencad/oc_config.h"
#include "opencad/oc_math.h"
#include "opencad/oc_sdf.h"
#include "opencad/oc_tape.h"
#include "opencad/oc_stream.h"

#if OC_ENABLE_MESH
  #include "opencad/oc_mesh.h"
#endif

#if OC_ENABLE_SURFACENETS && OC_ENABLE_MESH
  #include "opencad/oc_surfacenets.h"
#endif

#if OC_ENABLE_SCENE && OC_ENABLE_MESH
  #include "opencad/oc_scene.h"
#endif

/**
 * Canonical session clear helper: zeroes optional active scene and solid buffers
 * and invokes cad_kernel_clear() while preserving runtime configuration.
 */
static inline int oc_session_clear(
#if OC_ENABLE_SCENE && OC_ENABLE_MESH
    oc_scene_t *scene,
#else
    void *scene,
#endif
#if OC_ENABLE_MESH
    oc_solid_t *solid
#else
    void *solid
#endif
) {
#if OC_ENABLE_SCENE && OC_ENABLE_MESH
  if (scene) oc_scene_clear(scene);
#else
  (void)scene;
#endif
#if OC_ENABLE_MESH
  if (solid) oc_solid_clear(solid);
#else
  (void)solid;
#endif
  return cad_kernel_clear();
}

#endif /* OPENCAD_EDGE_H */
