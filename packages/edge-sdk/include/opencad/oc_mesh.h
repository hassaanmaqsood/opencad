#ifndef OPENCAD_OC_MESH_H
#define OPENCAD_OC_MESH_H

#include "oc_stream.h"

#if OC_ENABLE_MESH

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
  uint16_t a;
  uint16_t b;
  uint16_t c;
} oc_tri_t;

typedef struct {
  oc_vec3_t    verts[OC_MAX_VERTS];
  uint16_t     vert_count;
  oc_tri_t     tris[OC_MAX_TRIS];
  oc_topo_id_t tri_face_ids[OC_MAX_TRIS];
  uint16_t     tri_count;
} oc_solid_t;

void     oc_solid_clear(oc_solid_t *s);
int      oc_solid_add_vert(oc_solid_t *s, oc_vec3_t p);
bool     oc_solid_add_tri(oc_solid_t *s, uint16_t a, uint16_t b, uint16_t c, oc_topo_id_t face_id);

oc_aabb_t oc_solid_bounds(const oc_solid_t *s);
float     oc_solid_volume(const oc_solid_t *s);
uint32_t  oc_solid_count_open_edges(const oc_solid_t *s);

uint32_t  oc_solid_stream_tris(const oc_solid_t *s, oc_tri_sink_fn sink, void *user);
uint32_t  oc_solid_stream_feature_edges(const oc_solid_t *s, float crease_angle_deg,
                                        oc_edge_sink_fn sink, void *user);
bool      oc_solid_stream_binary_stl(const oc_solid_t *s, const char *label,
                                       oc_byte_sink_fn sink, void *user);

bool oc_brep_add_box(oc_solid_t *s, oc_vec3_t center, oc_vec3_t size, oc_topo_id_t base_face_id);
bool oc_brep_add_cylinder(oc_solid_t *s, oc_vec3_t base_center, float radius, float height,
                          int segs, oc_topo_id_t base_face_id);
bool oc_brep_add_sphere(oc_solid_t *s, oc_vec3_t center, float radius, int stacks, int slices,
                        oc_topo_id_t face_id);
bool oc_brep_add_extruded_polygon(oc_solid_t *s, const oc_vec2_t *pts, int count,
                                  float z0, float z1, oc_topo_id_t base_face_id);

#ifdef __cplusplus
}
#endif

#endif /* OC_ENABLE_MESH */

#endif /* OPENCAD_OC_MESH_H */
