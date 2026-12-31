#pragma once

#include "opencad_edge.hpp"
#include "eng_core.h"

namespace oc {

struct Vec3 {
  float x, y, z;
  constexpr Vec3() : x(0.0f), y(0.0f), z(0.0f) {}
  constexpr Vec3(float x_, float y_, float z_) : x(x_), y(y_), z(z_) {}
  constexpr Vec3(oc_vec3_t o) : x(o.x), y(o.y), z(o.z) {}
  operator oc_vec3_t() const { return oc_v3(x, y, z); }
  Vec3 operator+(const Vec3 &o) const { return Vec3(x + o.x, y + o.y, z + o.z); }
  Vec3 operator-(const Vec3 &o) const { return Vec3(x - o.x, y - o.y, z - o.z); }
  Vec3 operator*(float s) const { return Vec3(x * s, y * s, z * s); }
};

struct Aabb {
  Vec3 min;
  Vec3 max;
  constexpr Aabb() : min(1e30f, 1e30f, 1e30f), max(-1e30f, -1e30f, -1e30f) {}
  constexpr Aabb(oc_aabb_t b) : min(b.min), max(b.max) {}
  Vec3 center() const {
    return Vec3(0.5f * (min.x + max.x), 0.5f * (min.y + max.y), 0.5f * (min.z + max.z));
  }
  Vec3 size() const {
    return Vec3(max.x - min.x, max.y - min.y, max.z - min.z);
  }
};

using NodeKind = oc_node_kind_t;
constexpr NodeKind NODE_BOX    = OC_NODE_BOX;
constexpr NodeKind NODE_CYL    = OC_NODE_CYL;
constexpr NodeKind NODE_SPH    = OC_NODE_SPH;
constexpr NodeKind NODE_TOR    = OC_NODE_TOR;
constexpr NodeKind NODE_TPMS   = OC_NODE_TPMS;
constexpr NodeKind NODE_SKETCH = OC_NODE_SKETCH;

using BoolOp = oc_bool_op_t;
constexpr BoolOp OP_UNION  = OC_OP_UNION;
constexpr BoolOp OP_DIFF   = OC_OP_DIFF;
constexpr BoolOp OP_INT    = OC_OP_INT;
constexpr BoolOp OP_FILLET = OC_OP_FILLET;

using KernelMode = oc_kernel_mode_t;
constexpr KernelMode KERN_HYBR = OC_KERN_HYBR;
constexpr KernelMode KERN_BREP = OC_KERN_BREP;
constexpr KernelMode KERN_IMPL = OC_KERN_IMPL;

/* Extends packages/edge-sdk oc::Solid with zero-copy export into 1-bit a3drlib eng_mesh_t. */
class EdgeSolid : public Solid {
public:
  uint32_t countOpenEdges() const { return openEdges(); }

  bool exportToA3dr(eng_mesh_t *out, float crease_angle_deg = 38.0f, bool normalize_unit_cube = true) const {
    if (!out || raw.vert_count == 0 || raw.tri_count == 0) return false;
    eng_mesh_init(out);

    Vec3 ctr(0.0f, 0.0f, 0.0f);
    float scl = 1.0f;
    if (normalize_unit_cube) {
      Aabb b(bounds());
      ctr = b.center();
      Vec3 sz = b.size();
      float max_dim = sz.x > sz.y ? sz.x : sz.y;
      if (sz.z > max_dim) max_dim = sz.z;
      if (max_dim > 1e-6f) scl = 1.80f / max_dim;
    }

    for (uint16_t i = 0; i < raw.vert_count; i++) {
      Vec3 p = (Vec3(raw.verts[i]) - ctr) * scl;
      if (eng_mesh_add_vert(out, eng_vec3(eng_from_float(p.x),
                                          eng_from_float(p.y),
                                          eng_from_float(p.z))) != 0) {
        return false;
      }
    }

    for (uint16_t i = 0; i < raw.tri_count; i++) {
      if (eng_mesh_add_tri(out, raw.tris[i].a, raw.tris[i].b, raw.tris[i].c) != 0) {
        return false;
      }
    }

    if (eng_mesh_build_topology(out, crease_angle_deg) != 0) return false;
    eng_mesh_tag_face_seams(out, raw.tri_face_ids);
    return true;
  }
};

/* Thin C++17 UI adapter backed directly by packages/edge-sdk oc_scene_t (zero duplicate geometry). */
class SceneDocument {
public:
  static constexpr int kMaxNodes = OC_MAX_NODES;

  oc_scene_t         raw;
  oc_node_t         *nodes       = raw.nodes;
  int               &node_count  = raw.node_count;
  int               &selected    = raw.selected;
  oc_kernel_mode_t  &kernel_mode = raw.kernel_mode;
  oc_vec3_t         &norm_center = raw.norm_center;
  float             &norm_scale  = raw.norm_scale;

  SceneDocument() { oc_scene_init(&raw); }

  void initDefaultScene() {
    oc_scene_init(&raw);
    oc_scene_add_box(&raw, oc_v3(0.0f, 0.0f, -4.0f), oc_v3(24.0f, 18.0f, 8.0f), OC_OP_UNION);
    oc_scene_add_cylinder(&raw, oc_v3(0.0f, 0.0f, 7.0f), 6.0f, 14.0f, 12, OC_OP_UNION);
    raw.undo_snap.valid = false;
    raw.selected = 1;
  }

  void saveUndo() { oc_scene_save_undo(&raw); }
  bool undo() { return oc_scene_undo(&raw); }
  bool hasUndo() const { return raw.undo_snap.valid; }

  int addNode(NodeKind kind) {
    switch (kind) {
      case OC_NODE_BOX:
        return oc_scene_add_box(&raw, oc_v3(4.0f, 0.0f, 4.0f), oc_v3(14.0f, 12.0f, 8.0f), OC_OP_UNION);
      case OC_NODE_CYL:
        return oc_scene_add_cylinder(&raw, oc_v3(0.0f, 0.0f, 4.0f), 5.0f, 12.0f, 12, OC_OP_UNION);
      case OC_NODE_SPH:
        return oc_scene_add_sphere(&raw, oc_v3(0.0f, 0.0f, 6.0f), 7.0f, OC_OP_UNION);
      case OC_NODE_TOR:
        return oc_scene_add_torus(&raw, oc_v3(0.0f, 0.0f, 6.0f), 9.0f, 2.8f, OC_OP_UNION);
      case OC_NODE_TPMS:
        return oc_scene_add_tpms(&raw, oc_v3(0.0f, 0.0f, 4.0f), 14.0f, 2.0f, 10.0f, OC_OP_UNION);
      case OC_NODE_SKETCH: {
        static const oc_vec2_t kDefaultPoly[4] = { {-8, -6}, {8, -6}, {6, 6}, {-8, 6} };
        return oc_scene_add_sketch(&raw, oc_v3(0.0f, 0.0f, 4.0f), kDefaultPoly, 4, 8.0f, OC_OP_UNION);
      }
      default:
        return -1;
    }
  }

  int addSketchNode(const float (*pts)[2], int count, float hgt) {
    if (!pts || count < 3 || count > 12) return -1;
    oc_vec2_t vpts[12];
    for (int i = 0; i < count; i++) vpts[i] = oc_v2(pts[i][0], pts[i][1]);
    return oc_scene_add_sketch(&raw, oc_v3(0.0f, 0.0f, 0.0f), vpts, count, hgt, OC_OP_UNION);
  }

  bool deleteSelected() { return oc_scene_delete(&raw, raw.selected); }
  void setSelectedOp(BoolOp op) { oc_scene_set_op(&raw, raw.selected, op, 2.0f); }
  void cycleKernelMode() { raw.kernel_mode = (oc_kernel_mode_t)(((int)raw.kernel_mode + 1) % 3); }

  const char *nodeKindTag(int idx) const {
    if (idx < 0 || idx >= raw.node_count) return "NONE";
    switch (raw.nodes[idx].kind) {
      case OC_NODE_BOX:    return "BOX";
      case OC_NODE_CYL:    return "CYL";
      case OC_NODE_SPH:    return "SPH";
      case OC_NODE_TOR:    return "TOR";
      case OC_NODE_TPMS:   return "TPMS";
      case OC_NODE_SKETCH: return "SKT";
      default:             return "UNK";
    }
  }

  const char *opTag(BoolOp op) const {
    switch (op) {
      case OC_OP_UNION:  return "U";
      case OC_OP_DIFF:   return "-";
      case OC_OP_INT:    return "^";
      case OC_OP_FILLET: return "F";
      default:           return "?";
    }
  }

  const char *kernelTag() const {
    switch (raw.kernel_mode) {
      case OC_KERN_HYBR: return "HYBR";
      case OC_KERN_BREP: return "BREP";
      case OC_KERN_IMPL: return "IMPL";
      default:           return "HYBR";
    }
  }

  int paramCount(int idx, bool xfm_mode) const {
    if (idx < 0 || idx >= raw.node_count) return 0;
    if (xfm_mode) return 4;
    switch (raw.nodes[idx].kind) {
      case OC_NODE_BOX:    return 3;
      case OC_NODE_CYL:    return 3;
      case OC_NODE_SPH:    return 1;
      case OC_NODE_TOR:    return 2;
      case OC_NODE_TPMS:   return 3;
      case OC_NODE_SKETCH: return 1;
      default:             return 0;
    }
  }

  const char *paramName(int idx, int p, bool xfm_mode) const {
    if (idx < 0 || idx >= raw.node_count) return "";
    if (xfm_mode) {
      static const char *names[4] = { "TX", "TY", "TZ", "FLT" };
      return (p >= 0 && p < 4) ? names[p] : "";
    }
    switch (raw.nodes[idx].kind) {
      case OC_NODE_BOX:    { static const char *a[3] = { "SX", "SY", "SZ" }; return a[p % 3]; }
      case OC_NODE_CYL:    { static const char *a[3] = { "RAD", "HGT", "SEG" }; return a[p % 3]; }
      case OC_NODE_SPH:    return "RAD";
      case OC_NODE_TOR:    return (p == 0) ? "MAJ" : "MIN";
      case OC_NODE_TPMS:   { static const char *a[3] = { "CEL", "WAL", "BOX" }; return a[p % 3]; }
      case OC_NODE_SKETCH: return "HGT";
      default:             return "";
    }
  }

  float *paramValuePtr(int idx, int p, bool xfm_mode) {
    if (idx < 0 || idx >= raw.node_count) return nullptr;
    oc_node_t &n = raw.nodes[idx];
    if (xfm_mode) {
      switch (p) {
        case 0: return &n.tx;
        case 1: return &n.ty;
        case 2: return &n.tz;
        case 3: return &n.fillet_r;
        default: return nullptr;
      }
    }
    switch (p) {
      case 0: return &n.p0;
      case 1: return &n.p1;
      case 2: return &n.p2;
      default: return nullptr;
    }
  }

  void paramRange(int idx, int p, bool xfm_mode, float &out_min, float &out_max) const {
    if (idx < 0 || idx >= raw.node_count) { out_min = 0.0f; out_max = 10.0f; return; }
    if (xfm_mode) {
      if (p == 3) { out_min = 0.2f; out_max = 8.0f; }
      else        { out_min = -30.0f; out_max = 30.0f; }
      return;
    }
    switch (raw.nodes[idx].kind) {
      case OC_NODE_BOX:    out_min = 2.0f; out_max = 45.0f; break;
      case OC_NODE_CYL:    out_min = (p == 2) ? 6.0f : 2.0f; out_max = (p == 2) ? 24.0f : 40.0f; break;
      case OC_NODE_SPH:    out_min = 2.0f; out_max = 25.0f; break;
      case OC_NODE_TOR:    out_min = (p == 0) ? 4.0f : 1.0f; out_max = (p == 0) ? 24.0f : 8.0f; break;
      case OC_NODE_TPMS:   out_min = (p == 0) ? 6.0f : ((p == 1) ? 0.5f : 4.0f); out_max = (p == 0) ? 28.0f : ((p == 1) ? 5.0f : 22.0f); break;
      case OC_NODE_SKETCH: out_min = 1.0f; out_max = 40.0f; break;
    }
  }

  int paramAxis(int idx, int p, bool xfm_mode) const {
    if (idx < 0 || idx >= raw.node_count) return -1;
    if (xfm_mode) return (p >= 0 && p <= 2) ? p : -1;
    switch (raw.nodes[idx].kind) {
      case OC_NODE_BOX:    return (p >= 0 && p <= 2) ? p : -1;
      case OC_NODE_CYL:    return (p == 1) ? 2 : 0;
      case OC_NODE_SKETCH: return 2;
      default:             return (p == 0) ? 0 : 2;
    }
  }

  Aabb nodeBounds(int idx) const { return Aabb(oc_scene_node_bounds(&raw, idx)); }
  Aabb computeAssemblyBounds(bool visible_only = true) const { return Aabb(oc_scene_bounds(&raw, visible_only)); }
  bool evaluate(EdgeSolid &out) { return oc_scene_evaluate(&raw, &out.raw); }

  void exportCdml(void (*emit)(const char *chunk)) const {
    struct Thunk {
      static void cb(const char *chunk, void *user) {
        auto fn = (void (*)(const char *))user;
        if (fn) fn(chunk);
      }
    };
    oc_scene_export_cdml(&raw, Thunk::cb, (void *)emit);
  }
};

} // namespace oc
