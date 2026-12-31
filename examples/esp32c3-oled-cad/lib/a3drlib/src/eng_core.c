#include "eng_core.h"
#if defined(ENG_FREESTANDING)
  extern float cosf(float);
#else
  #include <math.h>
#endif

void eng_mesh_init(eng_mesh_t *mesh) {
  mesh->vert_count = 0;
  mesh->tri_count  = 0;
  mesh->edge_count = 0;
}

int eng_mesh_add_vert(eng_mesh_t *mesh, eng_vec3_t p) {
  if (mesh->vert_count >= ENG_MAX_VERTS) return -1;
  mesh->verts[mesh->vert_count++] = p;
  return 0;
}

int eng_mesh_add_tri(eng_mesh_t *mesh, eng_idx_t i0, eng_idx_t i1, eng_idx_t i2) {
  if (mesh->tri_count >= ENG_MAX_TRIS) return -1;
  eng_tri_t *t = &mesh->tris[mesh->tri_count];
  t->i0 = i0; t->i1 = i1; t->i2 = i2;
  mesh->tri_count++;
  return 0;
}

static eng_vec3_t tri_face_normal(const eng_mesh_t *mesh, const eng_tri_t *t) {
  eng_vec3_t a = mesh->verts[t->i0];
  eng_vec3_t b = mesh->verts[t->i1];
  eng_vec3_t c = mesh->verts[t->i2];
  eng_vec3_t e1 = eng_sub(b, a);
  eng_vec3_t e2 = eng_sub(c, a);
  return eng_normalize(eng_cross(e1, e2));
}

#if defined(ENG_TIER_1) || defined(ENG_TIER_2) || defined(ENG_TIER_3)
  #if defined(ENG_TIER_1)
    #define ENG_EDGE_HT_BITS 12 /* 4096 slots (~16 KB static) */
  #else
    #define ENG_EDGE_HT_BITS 19
  #endif
  #define ENG_EDGE_HT_SIZE (1u << ENG_EDGE_HT_BITS)
  #define ENG_EDGE_HT_MASK (ENG_EDGE_HT_SIZE - 1u)
  static uint16_t g_edge_ht_gen[ENG_EDGE_HT_SIZE];
  static uint16_t g_edge_ht_idx[ENG_EDGE_HT_SIZE];
  static uint16_t g_edge_ht_cur_gen = 0;

  static inline uint32_t edge_pair_hash(eng_idx_t a, eng_idx_t b) {
    uint32_t k = ((uint32_t)a << 16) ^ (uint32_t)b;
    k ^= k >> 16;
    k *= 0x7feb352du;
    k ^= k >> 15;
    k *= 0x846ca68bu;
    k ^= k >> 16;
    return k & ENG_EDGE_HT_MASK;
  }

  static void edge_ht_reset(void) {
    g_edge_ht_cur_gen++;
    if (g_edge_ht_cur_gen == 0) {
      for (uint32_t i = 0; i < ENG_EDGE_HT_SIZE; i++) g_edge_ht_gen[i] = 0;
      g_edge_ht_cur_gen = 1;
    }
  }

  static int find_reverse_edge(const eng_mesh_t *mesh, eng_idx_t a, eng_idx_t b) {
    uint32_t slot = edge_pair_hash(b, a);
    while (g_edge_ht_gen[slot] == g_edge_ht_cur_gen) {
      uint16_t ei = g_edge_ht_idx[slot];
      const eng_edge_t *e = &mesh->edges[ei];
      if (e->v0 == b && e->v1 == a) return (int)ei;
      slot = (slot + 1u) & ENG_EDGE_HT_MASK;
    }
    return -1;
  }

  static void edge_ht_insert(eng_idx_t a, eng_idx_t b, uint16_t ei) {
    uint32_t slot = edge_pair_hash(a, b);
    while (g_edge_ht_gen[slot] == g_edge_ht_cur_gen) {
      slot = (slot + 1u) & ENG_EDGE_HT_MASK;
    }
    g_edge_ht_gen[slot] = g_edge_ht_cur_gen;
    g_edge_ht_idx[slot] = ei;
  }
#else
  static void edge_ht_reset(void) {}
  static void edge_ht_insert(eng_idx_t a, eng_idx_t b, uint16_t ei) { (void)a; (void)b; (void)ei; }
  static int find_reverse_edge(const eng_mesh_t *mesh, eng_idx_t a, eng_idx_t b) {
    for (uint16_t i = 0; i < mesh->edge_count; i++) {
      const eng_edge_t *e = &mesh->edges[i];
      if (e->v0 == b && e->v1 == a) return (int)i;
    }
    return -1;
  }
#endif

int eng_mesh_build_topology(eng_mesh_t *mesh, float crease_angle_deg) {
  mesh->edge_count = 0;
  edge_ht_reset();

  for (uint16_t t = 0; t < mesh->tri_count; t++) {
    mesh->face_normal[t] = tri_face_normal(mesh, &mesh->tris[t]);
  }

  for (uint16_t t = 0; t < mesh->tri_count; t++) {
    const eng_tri_t *tri = &mesh->tris[t];
    eng_idx_t pairs[3][2] = {
      { tri->i0, tri->i1 },
      { tri->i1, tri->i2 },
      { tri->i2, tri->i0 },
    };
    for (int k = 0; k < 3; k++) {
      eng_idx_t a = pairs[k][0], b = pairs[k][1];
      int rev = find_reverse_edge(mesh, a, b);
      if (rev >= 0) {
        mesh->edges[rev].tri_b = t;
        mesh->edges[rev].flags &= (uint8_t)~ENG_EDGE_BOUNDARY;
      } else {
        if (mesh->edge_count >= ENG_MAX_EDGES) return -1;
        uint16_t ei = mesh->edge_count;
        eng_edge_t *e = &mesh->edges[mesh->edge_count++];
        e->v0 = a; e->v1 = b;
        e->tri_a = t; e->tri_b = (eng_idx_t)ENG_NONE;
        e->flags = ENG_EDGE_BOUNDARY;
        edge_ht_insert(a, b, ei);
      }
    }
  }

  float cos_thresh = cosf(crease_angle_deg * (float)(3.14159265358979323846 / 180.0));
  for (uint16_t i = 0; i < mesh->edge_count; i++) {
    eng_edge_t *e = &mesh->edges[i];
    if (e->flags & ENG_EDGE_BOUNDARY) continue;
    eng_vec3_t na = mesh->face_normal[e->tri_a];
    eng_vec3_t nb = mesh->face_normal[e->tri_b];
    float d = eng_to_float(eng_dot(na, nb));
    if (d < cos_thresh) e->flags |= ENG_EDGE_CREASE;
  }
  return 0;
}

void eng_mesh_tag_face_seams(eng_mesh_t *mesh, const uint32_t *tri_face_ids) {
  if (!tri_face_ids) return;
  for (uint16_t i = 0; i < mesh->edge_count; i++) {
    eng_edge_t *e = &mesh->edges[i];
    if (e->flags & ENG_EDGE_BOUNDARY) continue;
    if (tri_face_ids[e->tri_a] != tri_face_ids[e->tri_b]) {
      e->flags |= ENG_EDGE_BREP_EXPLICIT;
    }
  }
}

void eng_mesh_classify_silhouettes(eng_mesh_t *mesh, eng_vec3_t cam_pos,
                                   int orthographic, eng_vec3_t ortho_view_dir) {
  for (uint16_t i = 0; i < mesh->edge_count; i++) {
    eng_edge_t *e = &mesh->edges[i];
    e->flags &= (uint8_t)~ENG_EDGE_SILHOUETTE;

    if (e->flags & ENG_EDGE_BOUNDARY) continue;
    if (e->flags & ENG_EDGE_CREASE) continue;

    eng_vec3_t na = mesh->face_normal[e->tri_a];
    eng_vec3_t nb = mesh->face_normal[e->tri_b];

    eng_vec3_t view = orthographic ? ortho_view_dir : eng_sub(cam_pos, mesh->verts[e->v0]);
    int front_a = eng_to_float(eng_dot(na, view)) > 0.0f;
    int front_b = eng_to_float(eng_dot(nb, view)) > 0.0f;
    if (front_a != front_b) e->flags |= ENG_EDGE_SILHOUETTE;
  }
}
