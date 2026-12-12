#include "opencad_edge.hpp"
#include <stdio.h>

static bool count_edge(oc_vec3_t a, oc_vec3_t b, oc_edge_kind_t kind, void *user) {
  (void)a; (void)b; (void)kind;
  uint32_t *cnt = (uint32_t *)user;
  (*cnt)++;
  return true;
}

static bool count_stl_bytes(const uint8_t *data, size_t len, void *user) {
  (void)data;
  size_t *total = (size_t *)user;
  *total += len;
  return true;
}

int main(void) {
  static oc::Scene scene;
  static oc::Solid solid;

  /* Code-first parametric CSG bracket (no CDML, no heap, no display dependencies). */
  scene.clear()
       .addBox(oc::v3(0.0f, 0.0f, 0.0f), oc::v3(24.0f, 18.0f, 8.0f), OC_OP_UNION)
       .addCylinder(oc::v3(0.0f, 0.0f, 0.0f), 5.0f, 12.0f, 16, OC_OP_DIFF)
       .addTorus(oc::v3(0.0f, 0.0f, 4.0f), 6.5f, 1.4f, OC_OP_FILLET);

  if (!scene.evaluate(solid)) {
    printf("Evaluation failed\n");
    return 1;
  }

  uint32_t open_e = solid.openEdges();
  uint32_t feat_e = 0;
  solid.streamFeatureEdges(38.0f, count_edge, &feat_e);

  size_t stl_bytes = 0;
  solid.streamBinaryStl("OpenCAD Edge Bracket", count_stl_bytes, &stl_bytes);

  printf("Bracket evaluated: V=%u T=%u openE=%u featE=%u vol=%.2f mm^3 stl_bytes=%zu\n",
         (unsigned)solid.raw.vert_count,
         (unsigned)solid.raw.tri_count,
         (unsigned)open_e,
         (unsigned)feat_e,
         solid.volume(),
         stl_bytes);

  return (open_e == 0 && solid.raw.tri_count > 0) ? 0 : 2;
}
