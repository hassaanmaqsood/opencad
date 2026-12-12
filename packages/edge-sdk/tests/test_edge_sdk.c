#include "opencad_edge.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>

typedef struct {
  uint32_t tri_count;
  float    vol6;
} stream_stats_t;

static bool tri_stats_sink(oc_vec3_t p0, oc_vec3_t p1, oc_vec3_t p2,
                           oc_topo_id_t face_id, void *user) {
  stream_stats_t *st = (stream_stats_t *)user;
  (void)face_id;
  st->tri_count++;
  st->vol6 += p0.x * (p1.y * p2.z - p1.z * p2.y) +
              p0.y * (p1.z * p2.x - p1.x * p2.z) +
              p0.z * (p1.x * p2.y - p1.y * p2.x);
  return true;
}

static bool byte_counter_sink(const uint8_t *data, size_t len, void *user) {
  size_t *total = (size_t *)user;
  (void)data;
  *total += len;
  return true;
}

#if OC_ENABLE_MESH
typedef struct {
  uint32_t total_edges;
  uint32_t seam_edges;
  uint32_t boundary_edges;
} edge_stats_t;

static bool edge_stats_sink(oc_vec3_t a, oc_vec3_t b, oc_edge_kind_t kind, void *user) {
  edge_stats_t *es = (edge_stats_t *)user;
  (void)a; (void)b;
  es->total_edges++;
  if (kind == OC_EDGE_SEAM) es->seam_edges++;
  if (kind == OC_EDGE_BOUNDARY) es->boundary_edges++;
  return true;
}
#endif

static float csg_probe_sdf(oc_vec3_t p, void *user) {
  float box, cyl;
  (void)user;
  box = oc_sdf_box(p, oc_v3(10.0f, 10.0f, 5.0f));
  cyl = oc_sdf_cylinder(p, 4.0f, 8.0f);
  return oc_r_subtract(box, cyl);
}

#if OC_ENABLE_SURFACENETS && OC_ENABLE_MESH
#if OC_MAX_TRIS >= 1200
static float gyroid_box_sdf(oc_vec3_t p, void *user) {
  float w = 6.2831853f / 24.0f;
  float g, d_lat, d_box;
  (void)user;
  g = oc_sdf_gyroid(p, w);
  d_lat = oc_abs_smooth(g, 0.02f) - 0.5f * w * 3.0f;
  d_box = oc_sdf_box(p, oc_v3(8.0f, 8.0f, 8.0f));
  return oc_r_intersect(d_lat, d_box);
}
#endif
#endif

static void test_tiny_core(void) {
  oc_vec2_t hex[6] = {
    { 5.0f,  0.0f }, {  2.5f,  4.33f }, { -2.5f,  4.33f },
    {-5.0f,  0.0f }, { -2.5f, -4.33f }, {  2.5f, -4.33f }
  };
  float hit_t = 0.0f;
  oc_vec3_t hit_pt = oc_v3(0.0f, 0.0f, 0.0f);
  oc_vec3_t nrm;
  stream_stats_t st;
  size_t stl_bytes = 0;

  assert(csg_probe_sdf(oc_v3(0.0f, 0.0f, 0.0f), NULL) > 2.0f);
  assert(csg_probe_sdf(oc_v3(7.0f, 0.0f, 0.0f), NULL) < -1.0f);
  assert(oc_sdf_polygon2d(0.0f, 0.0f, hex, 6) < -3.0f);
  assert(oc_sdf_polygon2d(10.0f, 0.0f, hex, 6) > 4.0f);

  nrm = oc_sdf_normal(csg_probe_sdf, NULL, oc_v3(10.0f, 0.0f, 0.0f), 1e-3f);
  assert(nrm.x > 0.99f && fabsf(nrm.y) < 0.05f && fabsf(nrm.z) < 0.05f);

  assert(oc_sdf_raycast(csg_probe_sdf, NULL,
                        oc_v3(25.0f, 0.0f, 0.0f), oc_v3(-1.0f, 0.0f, 0.0f),
                        30.0f, 64, 1e-3f, &hit_t, &hit_pt));
  assert(fabsf(hit_t - 15.0f) < 0.05f);
  assert(fabsf(hit_pt.x - 10.0f) < 0.05f);

  st.tri_count = 0;
  st.vol6 = 0.0f;
  assert(oc_stream_box(oc_v3(0.0f, 0.0f, 0.0f), oc_v3(10.0f, 20.0f, 30.0f),
                       1u, tri_stats_sink, &st) == 12u);
  assert(fabsf((st.vol6 / 6.0f) - 6000.0f) < 1e-2f);

  st.tri_count = 0; st.vol6 = 0.0f;
  assert(oc_stream_cylinder(oc_v3(0.0f, 0.0f, 0.0f), 5.0f, 10.0f, 16,
                            10u, tri_stats_sink, &st) == 64u);
  assert((st.vol6 / 6.0f) > 750.0f);

  st.tri_count = 0; st.vol6 = 0.0f;
  assert(oc_stream_sphere(oc_v3(0.0f, 0.0f, 0.0f), 5.0f, 8, 12,
                          20u, tri_stats_sink, &st) > 100u);
  assert((st.vol6 / 6.0f) > 450.0f);

  st.tri_count = 0; st.vol6 = 0.0f;
  assert(oc_stream_extruded_polygon(hex, 6, -2.0f, 2.0f, 30u, tri_stats_sink, &st) == 20u);
  assert((st.vol6 / 6.0f) > 250.0f);

  assert(oc_stream_stl_header(12u, "Box", byte_counter_sink, &stl_bytes));
  assert(oc_stream_stl_triangle(oc_v3(0,0,0), oc_v3(1,0,0), oc_v3(0,1,0), 0,
                                byte_counter_sink, &stl_bytes));
  assert(stl_bytes == 84u + 50u);
}

#if OC_ENABLE_MESH
static void test_mesh_brep(void) {
  static oc_solid_t s;
  edge_stats_t es;
  size_t stl_bytes = 0;
  oc_vec2_t l_shape[6] = {
    {0.0f, 0.0f}, {10.0f, 0.0f}, {10.0f, 4.0f},
    {4.0f, 4.0f}, {4.0f, 10.0f}, {0.0f, 10.0f}
  };

  oc_solid_clear(&s);
  assert(oc_brep_add_box(&s, oc_v3(0.0f, 0.0f, 0.0f), oc_v3(10.0f, 10.0f, 10.0f), 1u));
  assert(s.tri_count == 12u);
  assert(oc_solid_count_open_edges(&s) == 0u);
  assert(fabsf(oc_solid_volume(&s) - 1000.0f) < 1e-2f);

  es.total_edges = 0; es.seam_edges = 0; es.boundary_edges = 0;
  oc_solid_stream_feature_edges(&s, 38.0f, edge_stats_sink, &es);
  assert(es.total_edges == 12u && es.seam_edges == 12u && es.boundary_edges == 0u);

  assert(oc_solid_stream_binary_stl(&s, "Box", byte_counter_sink, &stl_bytes));
  assert(stl_bytes == 84u + 50u * 12u);

  oc_solid_clear(&s);
  assert(oc_brep_add_extruded_polygon(&s, l_shape, 6, 0.0f, 5.0f, 40u));
  assert(oc_solid_count_open_edges(&s) == 0u);
  assert(fabsf(oc_solid_volume(&s) - 320.0f) < 1e-1f);
}
#endif

#if OC_ENABLE_SURFACENETS && OC_ENABLE_MESH
static void test_surfacenets(void) {
  static oc_solid_t s;
  oc_aabb_t dom = oc_aabb_make(oc_v3(-12.0f, -12.0f, -12.0f),
                               oc_v3(12.0f, 12.0f, 12.0f));
  oc_solid_clear(&s);
  assert(oc_surfacenets_extract(&s, csg_probe_sdf, NULL, dom, 8, 200u));
  assert(s.tri_count > 50u);
  assert(oc_solid_count_open_edges(&s) == 0u);

#if OC_MAX_TRIS >= 1200
  oc_solid_clear(&s);
  dom = oc_aabb_make(oc_v3(-10.0f, -10.0f, -10.0f),
                     oc_v3(10.0f, 10.0f, 10.0f));
  assert(oc_surfacenets_extract(&s, gyroid_box_sdf, NULL, dom, 8, 201u));
  assert(s.tri_count > 50u);
  assert(oc_solid_count_open_edges(&s) == 0u);
#endif
}
#endif

#if OC_ENABLE_SCENE && OC_ENABLE_MESH
static void test_scene_csg(void) {
  static oc_scene_t scene;
  static oc_solid_t solid;

  oc_scene_init(&scene);
  assert(oc_scene_add_box(&scene, oc_v3(0.0f, 0.0f, 0.0f), oc_v3(20.0f, 16.0f, 8.0f), OC_OP_UNION) == 0);
  assert(oc_scene_add_cylinder(&scene, oc_v3(0.0f, 0.0f, 0.0f), 4.0f, 12.0f, 12, OC_OP_DIFF) == 1);
  assert(oc_scene_evaluate(&scene, &solid));
  assert(solid.tri_count > 40u);
  assert(oc_solid_count_open_edges(&solid) == 0u);

  oc_scene_set_op(&scene, 1, OC_OP_FILLET, 2.0f);
  assert(oc_scene_evaluate(&scene, &solid));
  assert(oc_solid_count_open_edges(&solid) == 0u);
  assert(oc_scene_undo(&scene));
  assert(scene.nodes[1].op == OC_OP_DIFF);
}
#endif

int main(void) {
  test_tiny_core();
#if OC_ENABLE_MESH
  test_mesh_brep();
#endif
#if OC_ENABLE_SURFACENETS && OC_ENABLE_MESH
  test_surfacenets();
#endif
#if OC_ENABLE_SCENE && OC_ENABLE_MESH
  test_scene_csg();
#endif
  printf("EDGE_SDK C99 TESTS PASSED (profile=%d)\n", (int)OC_PROFILE);
  return 0;
}
