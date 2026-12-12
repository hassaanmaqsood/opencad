#ifndef OPENCAD_OC_STREAM_H
#define OPENCAD_OC_STREAM_H

#include "oc_math.h"
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
  OC_EDGE_BOUNDARY = 0,
  OC_EDGE_CREASE   = 1,
  OC_EDGE_SEAM     = 2
} oc_edge_kind_t;

/* Callback sinks: return false to stop early, true to continue streaming. */
typedef bool (*oc_tri_sink_fn)(oc_vec3_t v0, oc_vec3_t v1, oc_vec3_t v2,
                               oc_topo_id_t face_id, void *user);
typedef bool (*oc_edge_sink_fn)(oc_vec3_t a, oc_vec3_t b,
                                oc_edge_kind_t kind, void *user);
typedef bool (*oc_byte_sink_fn)(const uint8_t *data, size_t len, void *user);

/* Zero-buffer analytical B-Rep streamers (usable on 2 KB AVR targets). */
uint32_t oc_stream_box(oc_vec3_t center, oc_vec3_t size, oc_topo_id_t base_face_id,
                       oc_tri_sink_fn sink, void *user);

uint32_t oc_stream_cylinder(oc_vec3_t base_center, float radius, float height,
                            int segs, oc_topo_id_t base_face_id,
                            oc_tri_sink_fn sink, void *user);

uint32_t oc_stream_sphere(oc_vec3_t center, float radius, int stacks, int slices,
                          oc_topo_id_t face_id, oc_tri_sink_fn sink, void *user);

uint32_t oc_stream_extruded_polygon(const oc_vec2_t *pts, int count,
                                    float z0, float z1, oc_topo_id_t base_face_id,
                                    oc_tri_sink_fn sink, void *user);

bool oc_stream_stl_header(uint32_t tri_count, const char *label_80,
                          oc_byte_sink_fn sink, void *user);

bool oc_stream_stl_triangle(oc_vec3_t v0, oc_vec3_t v1, oc_vec3_t v2,
                            uint16_t attr, oc_byte_sink_fn sink, void *user);

#ifdef __cplusplus
}
#endif

#endif /* OPENCAD_OC_STREAM_H */
