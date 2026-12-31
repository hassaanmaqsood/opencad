#ifndef A3DR_ENG_CORE_H
#define A3DR_ENG_CORE_H

#include "eng_config.h"
#include "eng_math.h"
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
  eng_idx_t v0, v1;
  eng_idx_t tri_a, tri_b;
  uint8_t   flags;
} eng_edge_t;

#define ENG_EDGE_BOUNDARY      0x01u
#define ENG_EDGE_CREASE        0x02u
#define ENG_EDGE_BREP_EXPLICIT 0x04u
#define ENG_EDGE_SILHOUETTE    0x08u

typedef struct {
  eng_idx_t i0, i1, i2;
} eng_tri_t;

typedef struct {
  eng_vec3_t verts[ENG_MAX_VERTS];
  uint16_t   vert_count;

  eng_tri_t  tris[ENG_MAX_TRIS];
  uint16_t   tri_count;

  eng_vec3_t face_normal[ENG_MAX_TRIS];

  eng_edge_t edges[ENG_MAX_EDGES];
  uint16_t   edge_count;
} eng_mesh_t;

typedef struct {
  const eng_vec3_t *verts;
  uint32_t          vert_count;
  const eng_tri_t  *tris;
  uint32_t          tri_count;
  const eng_vec3_t *face_normal;
  const eng_edge_t *edges;
  uint32_t          edge_count;
} eng_mesh_view_t;

void eng_mesh_init(eng_mesh_t *mesh);
int  eng_mesh_add_vert(eng_mesh_t *mesh, eng_vec3_t p);
int  eng_mesh_add_tri(eng_mesh_t *mesh, eng_idx_t i0, eng_idx_t i1, eng_idx_t i2);
int  eng_mesh_build_topology(eng_mesh_t *mesh, float crease_angle_deg);
void eng_mesh_tag_face_seams(eng_mesh_t *mesh, const uint32_t *tri_face_ids);
void eng_mesh_classify_silhouettes(eng_mesh_t *mesh, eng_vec3_t cam_pos,
                                   int orthographic, eng_vec3_t ortho_view_dir);

static inline eng_mesh_view_t eng_mesh_as_view(const eng_mesh_t *m) {
  eng_mesh_view_t v;
  v.verts       = m->verts;
  v.vert_count  = m->vert_count;
  v.tris        = m->tris;
  v.tri_count   = m->tri_count;
  v.face_normal = m->face_normal;
  v.edges       = m->edges;
  v.edge_count  = m->edge_count;
  return v;
}

#ifdef __cplusplus
}
#endif

#endif /* A3DR_ENG_CORE_H */
