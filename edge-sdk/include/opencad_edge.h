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

#endif /* OPENCAD_EDGE_H */
