#ifndef OPENCAD_OC_SURFACENETS_H
#define OPENCAD_OC_SURFACENETS_H

#include "oc_sdf.h"
#include "oc_mesh.h"
#include "oc_tape.h"

#if OC_ENABLE_SURFACENETS && OC_ENABLE_MESH

#ifdef __cplusplus
extern "C" {
#endif

bool oc_surfacenets_extract(oc_solid_t *out, oc_sdf_fn fn, void *user,
                            oc_aabb_t domain, int grid_n, oc_topo_id_t face_id);
bool oc_surfacenets_extract_tape(oc_solid_t *out, const oc_tape_t *tape,
                                 oc_aabb_t domain, int grid_n, oc_topo_id_t face_id);

#ifdef __cplusplus
}
#endif

#endif /* OC_ENABLE_SURFACENETS && OC_ENABLE_MESH */

#endif /* OPENCAD_OC_SURFACENETS_H */
