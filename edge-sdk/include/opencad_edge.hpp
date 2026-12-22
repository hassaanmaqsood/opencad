#ifndef OPENCAD_EDGE_HPP
#define OPENCAD_EDGE_HPP

#include "opencad_edge.h"

namespace oc {

inline bool initialize(const cad_kernel_config_t *cfg = nullptr) {
  return cad_kernel_init_with_config(cfg) == 0;
}

inline bool initWithConfig(const cad_kernel_config_t *cfg = nullptr) {
  return initialize(cfg);
}

inline bool clear() {
  return cad_kernel_clear() == 0;
}

inline cad_kernel_config_t effectiveConfig() {
  return cad_kernel_get_effective_config_struct();
}

inline oc_vec2_t v2(float x, float y) {
  return oc_v2(x, y);
}

inline oc_vec3_t v3(float x, float y, float z) {
  return oc_v3(x, y, z);
}

#if OC_ENABLE_MESH

class Solid {
public:
  oc_solid_t raw;

  Solid() { oc_solid_clear(&raw); }

  void clear() { oc_solid_clear(&raw); }
  int addVertex(oc_vec3_t p) { return oc_solid_add_vert(&raw, p); }
  bool addTriangle(uint16_t a, uint16_t b, uint16_t c, oc_topo_id_t face_id = 1) {
    return oc_solid_add_tri(&raw, a, b, c, face_id);
  }

  bool addBox(oc_vec3_t center, oc_vec3_t size, oc_topo_id_t base_face_id = 1) {
    return oc_brep_add_box(&raw, center, size, base_face_id);
  }
  bool addCylinder(oc_vec3_t base_center, float radius, float height, int segs = 16,
                   oc_topo_id_t base_face_id = 10) {
    return oc_brep_add_cylinder(&raw, base_center, radius, height, segs, base_face_id);
  }
  bool addSphere(oc_vec3_t center, float radius, int stacks = 10, int slices = 16,
                 oc_topo_id_t face_id = 20) {
    return oc_brep_add_sphere(&raw, center, radius, stacks, slices, face_id);
  }
  bool addExtrudedPolygon(const oc_vec2_t *pts, int count, float z0, float z1,
                          oc_topo_id_t base_face_id = 30) {
    return oc_brep_add_extruded_polygon(&raw, pts, count, z0, z1, base_face_id);
  }

  oc_aabb_t bounds() const { return oc_solid_bounds(&raw); }
  float volume() const { return oc_solid_volume(&raw); }
  uint32_t openEdges() const { return oc_solid_count_open_edges(&raw); }
  uint32_t streamTris(oc_tri_sink_fn sink, void *user) const {
    return oc_solid_stream_tris(&raw, sink, user);
  }
  uint32_t streamFeatureEdges(float crease_angle_deg, oc_edge_sink_fn sink, void *user) const {
    return oc_solid_stream_feature_edges(&raw, crease_angle_deg, sink, user);
  }
  bool streamBinaryStl(const char *label, oc_byte_sink_fn sink, void *user) const {
    return oc_solid_stream_binary_stl(&raw, label, sink, user);
  }
};

#endif /* OC_ENABLE_MESH */

#if OC_ENABLE_SCENE && OC_ENABLE_MESH

class Scene {
public:
  oc_scene_t raw;

  Scene() { oc_scene_init(&raw); }

  Scene &clear() { oc_scene_clear(&raw); return *this; }
  Scene &kernel(oc_kernel_mode_t mode) { raw.kernel_mode = mode; return *this; }

  Scene &addBox(oc_vec3_t center, oc_vec3_t size, oc_bool_op_t op = OC_OP_UNION) {
    _last = oc_scene_add_box(&raw, center, size, op);
    return *this;
  }
  Scene &addCylinder(oc_vec3_t center, float radius, float height, int segs = 12,
                     oc_bool_op_t op = OC_OP_UNION) {
    _last = oc_scene_add_cylinder(&raw, center, radius, height, segs, op);
    return *this;
  }
  Scene &addSphere(oc_vec3_t center, float radius, oc_bool_op_t op = OC_OP_UNION) {
    _last = oc_scene_add_sphere(&raw, center, radius, op);
    return *this;
  }
  Scene &addTorus(oc_vec3_t center, float major_r, float minor_r,
                  oc_bool_op_t op = OC_OP_UNION) {
    _last = oc_scene_add_torus(&raw, center, major_r, minor_r, op);
    return *this;
  }
  Scene &addTpms(oc_vec3_t center, float cell_w, float wall_t, float box_half_ext,
                 oc_bool_op_t op = OC_OP_UNION) {
    _last = oc_scene_add_tpms(&raw, center, cell_w, wall_t, box_half_ext, op);
    return *this;
  }
  Scene &addSketch(oc_vec3_t center, const oc_vec2_t *pts, int count, float height,
                   oc_bool_op_t op = OC_OP_UNION) {
    _last = oc_scene_add_sketch(&raw, center, pts, count, height, op);
    return *this;
  }

  Scene &withOp(oc_bool_op_t op, float fillet_r = 2.0f) {
    if (_last >= 0) oc_scene_set_op(&raw, _last, op, fillet_r);
    return *this;
  }
  Scene &translate(oc_vec3_t delta) {
    if (_last >= 0) oc_scene_translate(&raw, _last, delta);
    return *this;
  }

  bool evaluate(Solid &out) { return oc_scene_evaluate(&raw, &out.raw); }
  float evalSdf(oc_vec3_t p) const { return oc_scene_eval_sdf(&raw, p); }
  oc_aabb_t bounds(bool visible_only = true) const {
    return oc_scene_bounds(&raw, visible_only);
  }
  bool undo() { return oc_scene_undo(&raw); }

#if OC_ENABLE_CDML_EXPORT
  void exportCdml(oc_text_sink_fn emit, void *user) const {
    oc_scene_export_cdml(&raw, emit, user);
  }
#endif

private:
  int _last = -1;
};

#endif /* OC_ENABLE_SCENE && OC_ENABLE_MESH */

} // namespace oc

#endif /* OPENCAD_EDGE_HPP */
