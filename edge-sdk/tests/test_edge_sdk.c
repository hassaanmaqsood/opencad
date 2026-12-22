#include "opencad_edge.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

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

static void test_tape_and_lipschitz(void) {
  static oc_solid_t s;
  oc_tape_t t;
  oc_aabb_t dom = oc_aabb_make(oc_v3(-8.0f, -8.0f, -8.0f), oc_v3(8.0f, 8.0f, 8.0f));
  float l_alg, hit_t = 0.0f;
  oc_vec3_t hit_pt = oc_v3(0.0f, 0.0f, 0.0f);
  oc_iv_t iv_out;

  /* Sphere radius 5: (x^2 + y^2 + z^2) - 25 or sqrt(x^2+y^2+z^2) - 5.0 */
  oc_tape_init(&t);
  assert(oc_tape_push(&t, OC_TOP_VAR_X, 0, 0, 0, 0.0f));
  assert(oc_tape_push(&t, OC_TOP_VAR_Y, 1, 0, 0, 0.0f));
  assert(oc_tape_push(&t, OC_TOP_VAR_Z, 2, 0, 0, 0.0f));
  assert(oc_tape_push(&t, OC_TOP_SQR,   3, 0, 0, 0.0f));
  assert(oc_tape_push(&t, OC_TOP_SQR,   4, 1, 0, 0.0f));
  assert(oc_tape_push(&t, OC_TOP_SQR,   5, 2, 0, 0.0f));
  assert(oc_tape_push(&t, OC_TOP_ADD,   6, 3, 4, 0.0f));
  assert(oc_tape_push(&t, OC_TOP_ADD,   7, 6, 5, 0.0f));
  assert(oc_tape_push(&t, OC_TOP_SQRT,  8, 7, 0, 0.0f));
  assert(oc_tape_push(&t, OC_TOP_CONST, 9, 0, 0, 5.0f));
  assert(oc_tape_push(&t, OC_TOP_SUB,  10, 8, 9, 0.0f));

  assert(fabsf(oc_tape_eval(&t, oc_v3(5.0f, 0.0f, 0.0f))) < 1e-4f);
  assert(oc_tape_eval(&t, oc_v3(0.0f, 0.0f, 0.0f)) < -4.9f);

  iv_out = oc_tape_eval_iv(&t, oc_iv(6.0f, 8.0f), oc_iv(-1.0f, 1.0f), oc_iv(-1.0f, 1.0f));
  assert(iv_out.lo > 0.5f);

  l_alg = oc_tape_lipschitz(&t, dom);
  assert(l_alg >= 1.0f);

  assert(oc_sdf_raycast_lipschitz(csg_probe_sdf, NULL,
                                  oc_v3(25.0f, 0.0f, 0.0f), oc_v3(-1.0f, 0.0f, 0.0f),
                                  30.0f, 64, 1e-3f, 2.5f, &hit_t, &hit_pt));
  assert(fabsf(hit_t - 15.0f) < 0.05f);

  oc_solid_clear(&s);
  assert(oc_surfacenets_extract_tape(&s, &t, dom, 8, 300u));
  assert(s.tri_count > 50u);
  assert(oc_solid_count_open_edges(&s) == 0u);

  /* Decode packed 64-byte OCTP header + 8-byte RegClause (r0 = x, r1 = 3.0, r2 = r0 - r1) */
  {
    uint8_t blob[64 + 3 * 8];
    oc_tape_t decoded;
    uint32_t f3_bits = 0x40400000u; /* 3.0f IEEE-754 */
    memset(blob, 0, sizeof(blob));
    /* Header: magic=0x4F435450, version=1, clause_count=3, reg_count=3, out_reg=2, l_alg=1.0f */
    blob[0] = 0x50; blob[1] = 0x54; blob[2] = 0x43; blob[3] = 0x4Fu;
    blob[4] = 1; blob[8] = 3; blob[12] = 3; blob[16] = 2;
    blob[23] = 0x3Fu; blob[22] = 0x80u;
    /* Clause 0: Var x -> r0 */
    blob[64 + 0] = 0x02; blob[64 + 1] = 0; blob[64 + 4] = 0;
    /* Clause 1: Const 3.0f -> r1 */
    blob[72 + 0] = 0x01; blob[72 + 1] = 1;
    blob[72 + 4] = (uint8_t)(f3_bits & 0xFFu);
    blob[72 + 5] = (uint8_t)((f3_bits >> 8) & 0xFFu);
    blob[72 + 6] = (uint8_t)((f3_bits >> 16) & 0xFFu);
    blob[72 + 7] = (uint8_t)((f3_bits >> 24) & 0xFFu);
    /* Clause 2: Sub r2 = r0 - r1 */
    blob[80 + 0] = 0x11; blob[80 + 1] = 2; blob[80 + 2] = 0; blob[80 + 3] = 1;
    assert(oc_tape_from_gpu_blob(&decoded, blob, sizeof(blob)));
    assert(fabsf(oc_tape_eval(&decoded, oc_v3(5.0f, 0.0f, 0.0f)) - 2.0f) < 1e-5f);
  }
}

static void test_runtime_config_abi(void) {
  cad_kernel_config_t cfg;
  cad_kernel_config_t eff;
  memset(&cfg, 0, sizeof(cfg));
  cfg.struct_size = (uint32_t)sizeof(cad_kernel_config_t);
  cfg.abi_version = CAD_KERNEL_CONFIG_ABI_VERSION;
  cfg.default_octree_depth = 99u;
  cfg.max_octree_depth = 99u;
  cfg.max_output_triangles = 999999999u;
  cfg.eval_fuel_limit = 500000u;

  assert(cad_kernel_init_with_config(&cfg) == 0);
  eff = cad_kernel_get_effective_config_struct();
  assert(eff.abi_version == CAD_KERNEL_CONFIG_ABI_VERSION);
  assert(eff.max_octree_depth == 7u);
  assert(eff.default_octree_depth == 7u);
  assert(eff.max_output_triangles == 2000000u);
  assert(eff.eval_fuel_limit == 500000u);

  /* cad_kernel_clear & oc_session_clear preserve runtime config while resetting active buffers */
  assert(cad_kernel_clear() == 0);
  eff = cad_kernel_get_effective_config_struct();
  assert(eff.eval_fuel_limit == 500000u);
#if OC_ENABLE_SCENE && OC_ENABLE_MESH
  {
    oc_scene_t sc;
    oc_solid_t sol;
    oc_scene_init(&sc);
    oc_solid_clear(&sol);
    oc_scene_add_box(&sc, oc_v3(0.0f, 0.0f, 0.0f), oc_v3(10.0f, 10.0f, 10.0f), OC_OP_UNION);
    assert(oc_scene_evaluate(&sc, &sol));
    assert(sol.tri_count > 0);
    assert(oc_session_clear(&sc, &sol) == 0);
    assert(sc.node_count == 0);
    assert(sol.tri_count == 0);
    assert(cad_kernel_get_effective_config_struct().eval_fuel_limit == 500000u);
  }
#else
  assert(oc_session_clear(NULL, NULL) == 0);
#endif

  /* Bad ABI version rejected cleanly */
  cfg.abi_version = 999u;
  assert(cad_kernel_init_with_config(&cfg) != 0);

  /* Reset to defaults with NULL */
  assert(cad_kernel_init_with_config(NULL) == 0);
}

int main(void) {
  test_runtime_config_abi();
  test_tiny_core();
#if OC_ENABLE_MESH
  test_mesh_brep();
#endif
#if OC_ENABLE_SURFACENETS && OC_ENABLE_MESH
  test_surfacenets();
  test_tape_and_lipschitz();
#endif
#if OC_ENABLE_SCENE && OC_ENABLE_MESH
  test_scene_csg();
#endif
  printf("EDGE_SDK C99 TESTS PASSED (profile=%d)\n", (int)OC_PROFILE);
  return 0;
}
