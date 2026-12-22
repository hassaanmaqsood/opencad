#include "opencad_edge.hpp"
#include <assert.h>
#include <stdio.h>
#include <string.h>

#if OC_ENABLE_CDML_EXPORT
typedef struct {
  char   buf[4096];
  size_t len;
} text_accum_t;

static void capture_cdml(const char *chunk, void *user) {
  text_accum_t *acc = (text_accum_t *)user;
  size_t clen = strlen(chunk);
  assert(acc->len + clen < sizeof(acc->buf));
  memcpy(acc->buf + acc->len, chunk, clen);
  acc->len += clen;
  acc->buf[acc->len] = '\0';
}
#endif

int main(void) {
  cad_kernel_config_t cfg{};
  cfg.struct_size = static_cast<uint32_t>(sizeof(cad_kernel_config_t));
  cfg.abi_version = CAD_KERNEL_CONFIG_ABI_VERSION;
  cfg.max_octree_depth = 99u;
  cfg.max_output_triangles = 999999999u;
  assert(oc::initWithConfig(&cfg));
  const cad_kernel_config_t eff = oc::effectiveConfig();
  assert(eff.max_octree_depth == 7u);
  assert(eff.max_output_triangles == 2000000u);
  assert(oc::initWithConfig(nullptr));

  static oc::Scene scene;
  static oc::Solid solid;
  oc_vec2_t tri_pts[3] = { {-6.0f, -4.0f}, {6.0f, -4.0f}, {0.0f, 6.0f} };

  /* Pure B-Rep union fast path */
  scene.clear()
       .addBox(oc::v3(0.0f, 0.0f, -4.0f), oc::v3(20.0f, 16.0f, 8.0f), OC_OP_UNION)
       .addCylinder(oc::v3(0.0f, 0.0f, 5.0f), 4.0f, 10.0f, 16, OC_OP_UNION);
  assert(scene.evaluate(solid));
  assert(solid.openEdges() == 0u);
  assert(solid.volume() > 3000.0f);

  /* Hybrid CSG diff + sketch path */
  scene.addSketch(oc::v3(0.0f, 0.0f, 0.0f), tri_pts, 3, 12.0f, OC_OP_DIFF)
       .translate(oc::v3(1.0f, 0.0f, 0.0f));
  assert(scene.evaluate(solid));
  assert(solid.openEdges() == 0u);
  assert(scene.evalSdf(oc::v3(0.0f, 0.0f, -4.0f)) > 0.0f);

#if OC_ENABLE_CDML_EXPORT
  text_accum_t xml;
  xml.len = 0;
  xml.buf[0] = '\0';
  scene.exportCdml(capture_cdml, &xml);
  assert(strstr(xml.buf, "<cdml") != NULL);
  assert(strstr(xml.buf, "r_subtract(") != NULL);
#endif

  printf("EDGE_SDK C++17 TESTS PASSED (V=%u T=%u openE=%u)\n",
         (unsigned)solid.raw.vert_count,
         (unsigned)solid.raw.tri_count,
         (unsigned)solid.openEdges());
  return 0;
}
