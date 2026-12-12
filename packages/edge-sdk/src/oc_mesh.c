#include "opencad/oc_mesh.h"

#if OC_ENABLE_MESH

#include <string.h>

#define OC_PI 3.14159265358979323846f

void oc_solid_clear(oc_solid_t *s) {
  if (!s) return;
  s->vert_count = 0;
  s->tri_count = 0;
}

int oc_solid_add_vert(oc_solid_t *s, oc_vec3_t p) {
  int idx;
  if (!s || s->vert_count >= OC_MAX_VERTS) return -1;
  idx = (int)s->vert_count;
  s->verts[s->vert_count++] = p;
  return idx;
}

bool oc_solid_add_tri(oc_solid_t *s, uint16_t a, uint16_t b, uint16_t c, oc_topo_id_t face_id) {
  if (!s || s->tri_count >= OC_MAX_TRIS) return false;
  if (a == b || b == c || c == a) return false;
  if (a >= s->vert_count || b >= s->vert_count || c >= s->vert_count) return false;
  s->tris[s->tri_count].a = a;
  s->tris[s->tri_count].b = b;
  s->tris[s->tri_count].c = c;
  s->tri_face_ids[s->tri_count] = face_id;
  s->tri_count++;
  return true;
}

oc_aabb_t oc_solid_bounds(const oc_solid_t *s) {
  oc_aabb_t b = oc_aabb_empty();
  uint16_t i;
  if (!s || s->vert_count == 0) {
    return oc_aabb_make(oc_v3(0.0f, 0.0f, 0.0f), oc_v3(0.0f, 0.0f, 0.0f));
  }
  for (i = 0; i < s->vert_count; i++) {
    oc_aabb_expand(&b, s->verts[i]);
  }
  return b;
}

float oc_solid_volume(const oc_solid_t *s) {
  float vol6 = 0.0f;
  uint16_t i;
  if (!s) return 0.0f;
  for (i = 0; i < s->tri_count; i++) {
    oc_vec3_t p0 = s->verts[s->tris[i].a];
    oc_vec3_t p1 = s->verts[s->tris[i].b];
    oc_vec3_t p2 = s->verts[s->tris[i].c];
    vol6 += p0.x * (p1.y * p2.z - p1.z * p2.y) +
            p0.y * (p1.z * p2.x - p1.x * p2.z) +
            p0.z * (p1.x * p2.y - p1.y * p2.x);
  }
  return vol6 / 6.0f;
}

/* Shared static edge hash table (zero stack, zero heap, single BSS block). */
#define OC_EDGE_HT_MASK (OC_EDGE_HT_SIZE - 1u)
static uint32_t s_ht_key[OC_EDGE_HT_SIZE];
static uint16_t s_ht_gen[OC_EDGE_HT_SIZE];
static uint16_t s_ht_t0[OC_EDGE_HT_SIZE];
static uint16_t s_ht_t1[OC_EDGE_HT_SIZE];
static uint8_t  s_ht_cnt[OC_EDGE_HT_SIZE];
static uint16_t s_ht_cur_gen = 0;

static void ht_begin_frame(void) {
  s_ht_cur_gen++;
  if (s_ht_cur_gen == 0) {
    memset(s_ht_gen, 0, sizeof(s_ht_gen));
    s_ht_cur_gen = 1;
  }
}

static void ht_insert_edge(uint16_t u, uint16_t v, uint16_t tri_idx) {
  uint16_t lo = (u < v) ? u : v;
  uint16_t hi = (u < v) ? v : u;
  uint32_t key = ((uint32_t)lo << 16) | (uint32_t)hi;
  uint32_t h = key ^ (key >> 16);
  uint32_t slot;
  uint32_t probes = 0;

  h *= 0x7feb352du;
  h ^= h >> 15;
  slot = h & OC_EDGE_HT_MASK;

  while (s_ht_gen[slot] == s_ht_cur_gen && probes < OC_EDGE_HT_SIZE) {
    if (s_ht_key[slot] == key) {
      if (s_ht_cnt[slot] == 1) s_ht_t1[slot] = tri_idx;
      if (s_ht_cnt[slot] < 255) s_ht_cnt[slot]++;
      return;
    }
    slot = (slot + 1u) & OC_EDGE_HT_MASK;
    probes++;
  }
  if (probes >= OC_EDGE_HT_SIZE) return;

  s_ht_gen[slot] = s_ht_cur_gen;
  s_ht_key[slot] = key;
  s_ht_t0[slot]  = tri_idx;
  s_ht_t1[slot]  = tri_idx;
  s_ht_cnt[slot] = 1;
}

static void populate_edge_table(const oc_solid_t *s) {
  uint16_t i;
  ht_begin_frame();
  for (i = 0; i < s->tri_count; i++) {
    oc_tri_t t = s->tris[i];
    ht_insert_edge(t.a, t.b, i);
    ht_insert_edge(t.b, t.c, i);
    ht_insert_edge(t.c, t.a, i);
  }
}

uint32_t oc_solid_count_open_edges(const oc_solid_t *s) {
  uint32_t open_e = 0;
  uint32_t i;
  if (!s) return 0;
  populate_edge_table(s);
  for (i = 0; i < OC_EDGE_HT_SIZE; i++) {
    if (s_ht_gen[i] == s_ht_cur_gen && s_ht_cnt[i] == 1) open_e++;
  }
  return open_e;
}

uint32_t oc_solid_stream_tris(const oc_solid_t *s, oc_tri_sink_fn sink, void *user) {
  uint32_t emitted = 0;
  uint16_t i;
  if (!s || !sink) return 0;
  for (i = 0; i < s->tri_count; i++) {
    oc_tri_t t = s->tris[i];
    if (!sink(s->verts[t.a], s->verts[t.b], s->verts[t.c], s->tri_face_ids[i], user)) {
      return emitted;
    }
    emitted++;
  }
  return emitted;
}

static oc_vec3_t tri_normal(const oc_solid_t *s, uint16_t tid) {
  oc_tri_t t = s->tris[tid];
  oc_vec3_t ab = oc_v3_sub(s->verts[t.b], s->verts[t.a]);
  oc_vec3_t ac = oc_v3_sub(s->verts[t.c], s->verts[t.a]);
  return oc_v3_normalize(oc_v3_cross(ab, ac));
}

uint32_t oc_solid_stream_feature_edges(const oc_solid_t *s, float crease_angle_deg,
                                        oc_edge_sink_fn sink, void *user) {
  float cos_thresh;
  uint32_t emitted = 0;
  uint32_t i;

  if (!s || !sink) return 0;
  cos_thresh = cosf(crease_angle_deg * (OC_PI / 180.0f));
  populate_edge_table(s);

  for (i = 0; i < OC_EDGE_HT_SIZE; i++) {
    uint16_t u, v;
    oc_edge_kind_t kind;
    bool keep = false;

    if (s_ht_gen[i] != s_ht_cur_gen) continue;
    u = (uint16_t)(s_ht_key[i] >> 16);
    v = (uint16_t)(s_ht_key[i] & 0xFFFFu);

    if (s_ht_cnt[i] == 1) {
      kind = OC_EDGE_BOUNDARY;
      keep = true;
    } else if (s_ht_cnt[i] > 2) {
      kind = OC_EDGE_BOUNDARY;
      keep = true;
    } else {
      uint16_t t0 = s_ht_t0[i];
      uint16_t t1 = s_ht_t1[i];
      if (s->tri_face_ids[t0] != s->tri_face_ids[t1]) {
        kind = OC_EDGE_SEAM;
        keep = true;
      } else {
        oc_vec3_t n0 = tri_normal(s, t0);
        oc_vec3_t n1 = tri_normal(s, t1);
        if (oc_v3_dot(n0, n1) <= cos_thresh) {
          kind = OC_EDGE_CREASE;
          keep = true;
        }
      }
    }

    if (keep) {
      if (!sink(s->verts[u], s->verts[v], kind, user)) return emitted;
      emitted++;
    }
  }
  return emitted;
}

typedef struct {
  oc_byte_sink_fn byte_sink;
  void           *user;
  bool            ok;
} stl_pipe_t;

static bool stl_tri_forward(oc_vec3_t v0, oc_vec3_t v1, oc_vec3_t v2,
                            oc_topo_id_t face_id, void *user) {
  stl_pipe_t *p = (stl_pipe_t *)user;
  (void)face_id;
  if (!oc_stream_stl_triangle(v0, v1, v2, 0, p->byte_sink, p->user)) {
    p->ok = false;
    return false;
  }
  return true;
}

bool oc_solid_stream_binary_stl(const oc_solid_t *s, const char *label,
                                oc_byte_sink_fn sink, void *user) {
  stl_pipe_t pipe;
  if (!s || !sink) return false;
  if (!oc_stream_stl_header((uint32_t)s->tri_count, label, sink, user)) return false;
  pipe.byte_sink = sink;
  pipe.user = user;
  pipe.ok = true;
  oc_solid_stream_tris(s, stl_tri_forward, &pipe);
  return pipe.ok;
}

typedef struct {
  oc_solid_t *solid;
  bool        ok;
} brep_sink_ctx_t;

static bool brep_collect_tri(oc_vec3_t v0, oc_vec3_t v1, oc_vec3_t v2,
                             oc_topo_id_t face_id, void *user) {
  brep_sink_ctx_t *ctx = (brep_sink_ctx_t *)user;
  int a = oc_solid_add_vert(ctx->solid, v0);
  int b = oc_solid_add_vert(ctx->solid, v1);
  int c = oc_solid_add_vert(ctx->solid, v2);
  if (a < 0 || b < 0 || c < 0 ||
      !oc_solid_add_tri(ctx->solid, (uint16_t)a, (uint16_t)b, (uint16_t)c, face_id)) {
    ctx->ok = false;
    return false;
  }
  return true;
}

bool oc_brep_add_box(oc_solid_t *s, oc_vec3_t center, oc_vec3_t size, oc_topo_id_t base_face_id) {
  float hx = size.x * 0.5f, hy = size.y * 0.5f, hz = size.z * 0.5f;
  int v0, v1, v2, v3, v4, v5, v6, v7;
  bool ok = true;

  if (!s) return false;
  v0 = oc_solid_add_vert(s, oc_v3(center.x - hx, center.y - hy, center.z - hz));
  v1 = oc_solid_add_vert(s, oc_v3(center.x + hx, center.y - hy, center.z - hz));
  v2 = oc_solid_add_vert(s, oc_v3(center.x + hx, center.y + hy, center.z - hz));
  v3 = oc_solid_add_vert(s, oc_v3(center.x - hx, center.y + hy, center.z - hz));
  v4 = oc_solid_add_vert(s, oc_v3(center.x - hx, center.y - hy, center.z + hz));
  v5 = oc_solid_add_vert(s, oc_v3(center.x + hx, center.y - hy, center.z + hz));
  v6 = oc_solid_add_vert(s, oc_v3(center.x + hx, center.y + hy, center.z + hz));
  v7 = oc_solid_add_vert(s, oc_v3(center.x - hx, center.y + hy, center.z + hz));
  if (v0 < 0 || v7 < 0) return false;

  ok &= oc_solid_add_tri(s, (uint16_t)v0, (uint16_t)v3, (uint16_t)v2, base_face_id + 0u);
  ok &= oc_solid_add_tri(s, (uint16_t)v0, (uint16_t)v2, (uint16_t)v1, base_face_id + 0u);
  ok &= oc_solid_add_tri(s, (uint16_t)v4, (uint16_t)v5, (uint16_t)v6, base_face_id + 1u);
  ok &= oc_solid_add_tri(s, (uint16_t)v4, (uint16_t)v6, (uint16_t)v7, base_face_id + 1u);
  ok &= oc_solid_add_tri(s, (uint16_t)v0, (uint16_t)v1, (uint16_t)v5, base_face_id + 2u);
  ok &= oc_solid_add_tri(s, (uint16_t)v0, (uint16_t)v5, (uint16_t)v4, base_face_id + 2u);
  ok &= oc_solid_add_tri(s, (uint16_t)v1, (uint16_t)v2, (uint16_t)v6, base_face_id + 3u);
  ok &= oc_solid_add_tri(s, (uint16_t)v1, (uint16_t)v6, (uint16_t)v5, base_face_id + 3u);
  ok &= oc_solid_add_tri(s, (uint16_t)v2, (uint16_t)v3, (uint16_t)v7, base_face_id + 4u);
  ok &= oc_solid_add_tri(s, (uint16_t)v2, (uint16_t)v7, (uint16_t)v6, base_face_id + 4u);
  ok &= oc_solid_add_tri(s, (uint16_t)v3, (uint16_t)v0, (uint16_t)v4, base_face_id + 5u);
  ok &= oc_solid_add_tri(s, (uint16_t)v3, (uint16_t)v4, (uint16_t)v7, base_face_id + 5u);
  return ok;
}

bool oc_brep_add_cylinder(oc_solid_t *s, oc_vec3_t base_center, float radius, float height,
                          int segs, oc_topo_id_t base_face_id) {
  int bc, tc, i;
  uint16_t b_ring[64], t_ring[64];
  const float two_pi = 6.28318530717958647692f;

  if (!s || segs < 6 || segs > 64 || radius <= 0.0f) return false;
  bc = oc_solid_add_vert(s, base_center);
  tc = oc_solid_add_vert(s, oc_v3(base_center.x, base_center.y, base_center.z + height));
  if (bc < 0 || tc < 0) return false;

  for (i = 0; i < segs; i++) {
    float a = (two_pi * (float)i) / (float)segs;
    float x = base_center.x + radius * cosf(a);
    float y = base_center.y + radius * sinf(a);
    int vb = oc_solid_add_vert(s, oc_v3(x, y, base_center.z));
    int vt = oc_solid_add_vert(s, oc_v3(x, y, base_center.z + height));
    if (vb < 0 || vt < 0) return false;
    b_ring[i] = (uint16_t)vb;
    t_ring[i] = (uint16_t)vt;
  }

  for (i = 0; i < segs; i++) {
    int j = (i + 1) % segs;
    if (!oc_solid_add_tri(s, (uint16_t)bc, b_ring[j], b_ring[i], base_face_id + 0u)) return false;
    if (!oc_solid_add_tri(s, (uint16_t)tc, t_ring[i], t_ring[j], base_face_id + 1u)) return false;
    if (!oc_solid_add_tri(s, b_ring[i], b_ring[j], t_ring[j], base_face_id + 2u)) return false;
    if (!oc_solid_add_tri(s, b_ring[i], t_ring[j], t_ring[i], base_face_id + 2u)) return false;
  }
  return true;
}

bool oc_brep_add_sphere(oc_solid_t *s, oc_vec3_t center, float radius, int stacks, int slices,
                        oc_topo_id_t face_id) {
  int south, north, st, sl;
  uint16_t ring[64];
  uint16_t prev[64];

  if (!s || stacks < 3 || slices < 4 || slices > 64 || radius <= 0.0f) return false;

  south = oc_solid_add_vert(s, oc_v3(center.x, center.y, center.z - radius));
  if (south < 0) return false;

  for (st = 1; st < stacks; st++) {
    float phi = -0.5f * OC_PI + (OC_PI * (float)st) / (float)stacks;
    float r = radius * cosf(phi);
    float z = center.z + radius * sinf(phi);

    for (sl = 0; sl < slices; sl++) {
      float th = (2.0f * OC_PI * (float)sl) / (float)slices;
      int v = oc_solid_add_vert(s, oc_v3(center.x + r * cosf(th), center.y + r * sinf(th), z));
      if (v < 0) return false;
      ring[sl] = (uint16_t)v;
    }

    if (st == 1) {
      for (sl = 0; sl < slices; sl++) {
        int nsl = (sl + 1) % slices;
        if (!oc_solid_add_tri(s, (uint16_t)south, ring[nsl], ring[sl], face_id)) return false;
      }
    } else {
      for (sl = 0; sl < slices; sl++) {
        int nsl = (sl + 1) % slices;
        if (!oc_solid_add_tri(s, prev[sl], prev[nsl], ring[nsl], face_id)) return false;
        if (!oc_solid_add_tri(s, prev[sl], ring[nsl], ring[sl], face_id)) return false;
      }
    }
    memcpy(prev, ring, (size_t)slices * sizeof(uint16_t));
  }

  north = oc_solid_add_vert(s, oc_v3(center.x, center.y, center.z + radius));
  if (north < 0) return false;
  for (sl = 0; sl < slices; sl++) {
    int nsl = (sl + 1) % slices;
    if (!oc_solid_add_tri(s, prev[sl], prev[nsl], (uint16_t)north, face_id)) return false;
  }
  return true;
}

static float tri2d_cross_m(float ax, float ay, float bx, float by, float cx, float cy) {
  return (bx - ax) * (cy - ay) - (by - ay) * (cx - ax);
}

static bool point_in_tri2d_m(float px, float py, float ax, float ay,
                             float bx, float by, float cx, float cy) {
  float c1 = tri2d_cross_m(ax, ay, bx, by, px, py);
  float c2 = tri2d_cross_m(bx, by, cx, cy, px, py);
  float c3 = tri2d_cross_m(cx, cy, ax, ay, px, py);
  return (c1 >= -1e-6f && c2 >= -1e-6f && c3 >= -1e-6f);
}

bool oc_brep_add_extruded_polygon(oc_solid_t *s, const oc_vec2_t *pts, int count,
                                  float z0, float z1, oc_topo_id_t base_face_id) {
  float area2 = 0.0f;
  bool flip;
  uint16_t bot[OC_MAX_POLY_PTS], top[OC_MAX_POLY_PTS];
  float px[OC_MAX_POLY_PTS], py[OC_MAX_POLY_PTS];
  int active[OC_MAX_POLY_PTS];
  int i, k, n, guard = 0;
  brep_sink_ctx_t unused_ctx;
  (void)unused_ctx;
  (void)brep_collect_tri;

  if (!s || !pts || count < 3 || count > OC_MAX_POLY_PTS) return false;

  for (i = 0; i < count; i++) {
    int j = (i + 1) % count;
    area2 += pts[i].x * pts[j].y - pts[j].x * pts[i].y;
  }
  flip = (area2 < 0.0f);

  for (k = 0; k < count; k++) {
    int src = flip ? (count - 1 - k) : k;
    int vb, vt;
    px[k] = pts[src].x;
    py[k] = pts[src].y;
    vb = oc_solid_add_vert(s, oc_v3(px[k], py[k], z0));
    vt = oc_solid_add_vert(s, oc_v3(px[k], py[k], z1));
    if (vb < 0 || vt < 0) return false;
    bot[k] = (uint16_t)vb;
    top[k] = (uint16_t)vt;
    active[k] = k;
  }

  for (i = 0; i < count; i++) {
    int j = (i + 1) % count;
    oc_topo_id_t wall_id = base_face_id + 2u + (oc_topo_id_t)i;
    if (!oc_solid_add_tri(s, bot[i], bot[j], top[j], wall_id)) return false;
    if (!oc_solid_add_tri(s, bot[i], top[j], top[i], wall_id)) return false;
  }

  n = count;
  while (n > 3 && guard++ < count * count) {
    bool clipped = false;
    for (i = 0; i < n; i++) {
      int ip = active[(i + n - 1) % n];
      int ic = active[i];
      int inx = active[(i + 1) % n];
      bool contains_other = false;

      if (tri2d_cross_m(px[ip], py[ip], px[ic], py[ic], px[inx], py[inx]) <= 1e-7f) {
        continue;
      }

      for (k = 0; k < n; k++) {
        int idx = active[k];
        if (idx == ip || idx == ic || idx == inx) continue;
        if (point_in_tri2d_m(px[idx], py[idx], px[ip], py[ip], px[ic], py[ic], px[inx], py[inx])) {
          contains_other = true;
          break;
        }
      }
      if (contains_other) continue;

      if (!oc_solid_add_tri(s, bot[ip], bot[inx], bot[ic], base_face_id + 0u)) return false;
      if (!oc_solid_add_tri(s, top[ip], top[ic], top[inx], base_face_id + 1u)) return false;

      for (k = i; k < n - 1; k++) active[k] = active[k + 1];
      n--;
      clipped = true;
      break;
    }
    if (!clipped) return false;
  }

  if (n == 3) {
    int a = active[0], b = active[1], c = active[2];
    if (!oc_solid_add_tri(s, bot[a], bot[c], bot[b], base_face_id + 0u)) return false;
    if (!oc_solid_add_tri(s, top[a], top[b], top[c], base_face_id + 1u)) return false;
  }
  return true;
}

#else
typedef int oc_mesh_disabled_tu_t;
#endif /* OC_ENABLE_MESH */
