#include "opencad/oc_scene.h"

#if OC_ENABLE_SCENE && OC_ENABLE_MESH

#include <string.h>
#if OC_ENABLE_CDML_EXPORT
#include <stdio.h>
#endif

static inline float oc_clampf_s(float v, float lo, float hi) {
  return (v < lo) ? lo : ((v > hi) ? hi : v);
}

static void init_node_defaults(oc_node_t *n, oc_node_kind_t kind, oc_bool_op_t op) {
  memset(n, 0, sizeof(*n));
  n->kind     = kind;
  n->op       = op;
  n->visible  = true;
  n->fillet_r = 2.0f;
}

void oc_scene_clear(oc_scene_t *scene) {
  if (!scene) return;
  memset(scene, 0, sizeof(*scene));
  scene->kernel_mode  = OC_KERN_HYBR;
  scene->norm_scale   = 1.0f;
  scene->world_bounds = oc_aabb_make(oc_v3(-1.0f, -1.0f, -1.0f), oc_v3(1.0f, 1.0f, 1.0f));
}

void oc_scene_init(oc_scene_t *scene) {
  oc_scene_clear(scene);
}

void oc_scene_save_undo(oc_scene_t *scene) {
  int i;
  if (!scene) return;
  for (i = 0; i < scene->node_count; i++) {
    scene->undo_snap.nodes[i] = scene->nodes[i];
  }
  scene->undo_snap.node_count  = scene->node_count;
  scene->undo_snap.selected    = scene->selected;
  scene->undo_snap.kernel_mode = scene->kernel_mode;
  scene->undo_snap.valid       = true;
}

bool oc_scene_undo(oc_scene_t *scene) {
  int i;
  if (!scene || !scene->undo_snap.valid) return false;
  for (i = 0; i < scene->undo_snap.node_count; i++) {
    scene->nodes[i] = scene->undo_snap.nodes[i];
  }
  scene->node_count  = scene->undo_snap.node_count;
  scene->selected    = scene->undo_snap.selected;
  scene->kernel_mode = scene->undo_snap.kernel_mode;
  scene->undo_snap.valid = false;
  return true;
}

static int push_node(oc_scene_t *scene, const oc_node_t *n) {
  int idx;
  if (!scene || scene->node_count >= OC_MAX_NODES) return -1;
  oc_scene_save_undo(scene);
  idx = scene->node_count;
  scene->nodes[scene->node_count++] = *n;
  scene->selected = idx;
  return idx;
}

int oc_scene_add_box(oc_scene_t *scene, oc_vec3_t center, oc_vec3_t size, oc_bool_op_t op) {
  oc_node_t n;
  init_node_defaults(&n, OC_NODE_BOX, op);
  n.tx = center.x; n.ty = center.y; n.tz = center.z;
  n.p0 = size.x;   n.p1 = size.y;   n.p2 = size.z;
  return push_node(scene, &n);
}

int oc_scene_add_cylinder(oc_scene_t *scene, oc_vec3_t center, float radius, float height,
                          int segs, oc_bool_op_t op) {
  oc_node_t n;
  init_node_defaults(&n, OC_NODE_CYL, op);
  n.tx = center.x; n.ty = center.y; n.tz = center.z;
  n.p0 = radius;   n.p1 = height;   n.p2 = (float)segs;
  return push_node(scene, &n);
}

int oc_scene_add_sphere(oc_scene_t *scene, oc_vec3_t center, float radius, oc_bool_op_t op) {
  oc_node_t n;
  init_node_defaults(&n, OC_NODE_SPH, op);
  n.tx = center.x; n.ty = center.y; n.tz = center.z;
  n.p0 = radius;
  return push_node(scene, &n);
}

int oc_scene_add_torus(oc_scene_t *scene, oc_vec3_t center, float major_r, float minor_r,
                       oc_bool_op_t op) {
  oc_node_t n;
  init_node_defaults(&n, OC_NODE_TOR, op);
  n.tx = center.x; n.ty = center.y; n.tz = center.z;
  n.p0 = major_r;  n.p1 = minor_r;
  return push_node(scene, &n);
}

int oc_scene_add_tpms(oc_scene_t *scene, oc_vec3_t center, float cell_w, float wall_t,
                      float box_half_ext, oc_bool_op_t op) {
  oc_node_t n;
  init_node_defaults(&n, OC_NODE_TPMS, op);
  n.tx = center.x; n.ty = center.y; n.tz = center.z;
  n.p0 = cell_w;   n.p1 = wall_t;   n.p2 = box_half_ext;
  return push_node(scene, &n);
}

int oc_scene_add_sketch(oc_scene_t *scene, oc_vec3_t center, const oc_vec2_t *pts,
                        int count, float height, oc_bool_op_t op) {
  oc_node_t n;
  int i;
  if (!pts || count < 3 || count > 12) return -1;
  init_node_defaults(&n, OC_NODE_SKETCH, op);
  n.tx = center.x; n.ty = center.y; n.tz = center.z;
  n.p0 = oc_clampf_s(height, 0.5f, 100.0f);
  n.pt_count = (uint8_t)count;
  for (i = 0; i < count; i++) {
    n.pts[i] = pts[i];
  }
  return push_node(scene, &n);
}

bool oc_scene_delete(oc_scene_t *scene, int idx) {
  int i;
  if (!scene || scene->node_count <= 1 || idx < 0 || idx >= scene->node_count) return false;
  oc_scene_save_undo(scene);
  for (i = idx; i < scene->node_count - 1; i++) {
    scene->nodes[i] = scene->nodes[i + 1];
  }
  scene->node_count--;
  if (scene->selected >= scene->node_count) scene->selected = scene->node_count - 1;
  return true;
}

bool oc_scene_set_op(oc_scene_t *scene, int idx, oc_bool_op_t op, float fillet_r) {
  if (!scene || idx < 0 || idx >= scene->node_count) return false;
  oc_scene_save_undo(scene);
  scene->nodes[idx].op       = op;
  scene->nodes[idx].fillet_r = fillet_r;
  return true;
}

bool oc_scene_translate(oc_scene_t *scene, int idx, oc_vec3_t delta) {
  if (!scene || idx < 0 || idx >= scene->node_count) return false;
  oc_scene_save_undo(scene);
  scene->nodes[idx].tx += delta.x;
  scene->nodes[idx].ty += delta.y;
  scene->nodes[idx].tz += delta.z;
  return true;
}

oc_aabb_t oc_scene_node_bounds(const oc_scene_t *scene, int idx) {
  const oc_node_t *n;
  oc_vec3_t c;
  oc_aabb_t b;
  int i;

  if (!scene || idx < 0 || idx >= scene->node_count) {
    return oc_aabb_make(oc_v3(0.0f, 0.0f, 0.0f), oc_v3(0.0f, 0.0f, 0.0f));
  }
  n = &scene->nodes[idx];
  c = oc_v3(n->tx, n->ty, n->tz);

  switch (n->kind) {
    case OC_NODE_BOX:
      return oc_aabb_make(oc_v3_sub(c, oc_v3(n->p0 * 0.5f, n->p1 * 0.5f, n->p2 * 0.5f)),
                          oc_v3_add(c, oc_v3(n->p0 * 0.5f, n->p1 * 0.5f, n->p2 * 0.5f)));
    case OC_NODE_CYL:
      return oc_aabb_make(oc_v3_sub(c, oc_v3(n->p0, n->p0, n->p1 * 0.5f)),
                          oc_v3_add(c, oc_v3(n->p0, n->p0, n->p1 * 0.5f)));
    case OC_NODE_SPH:
      return oc_aabb_make(oc_v3_sub(c, oc_v3(n->p0, n->p0, n->p0)),
                          oc_v3_add(c, oc_v3(n->p0, n->p0, n->p0)));
    case OC_NODE_TOR: {
      float rxy = n->p0 + n->p1;
      return oc_aabb_make(oc_v3_sub(c, oc_v3(rxy, rxy, n->p1)),
                          oc_v3_add(c, oc_v3(rxy, rxy, n->p1)));
    }
    case OC_NODE_TPMS:
      return oc_aabb_make(oc_v3_sub(c, oc_v3(n->p2, n->p2, n->p2)),
                          oc_v3_add(c, oc_v3(n->p2, n->p2, n->p2)));
    case OC_NODE_SKETCH:
      if (n->pt_count == 0) return oc_aabb_make(c, c);
      b = oc_aabb_empty();
      for (i = 0; i < (int)n->pt_count; i++) {
        oc_aabb_expand(&b, oc_v3(n->tx + n->pts[i].x, n->ty + n->pts[i].y, n->tz - n->p0 * 0.5f));
        oc_aabb_expand(&b, oc_v3(n->tx + n->pts[i].x, n->ty + n->pts[i].y, n->tz + n->p0 * 0.5f));
      }
      return b;
  }
  return oc_aabb_make(c, c);
}

oc_aabb_t oc_scene_bounds(const oc_scene_t *scene, bool visible_only) {
  oc_aabb_t total = oc_aabb_empty();
  bool any = false;
  int i;
  if (!scene) return oc_aabb_make(oc_v3(-1.0f, -1.0f, -1.0f), oc_v3(1.0f, 1.0f, 1.0f));
  for (i = 0; i < scene->node_count; i++) {
    oc_aabb_t nb;
    if (visible_only && !scene->nodes[i].visible) continue;
    nb = oc_scene_node_bounds(scene, i);
    oc_aabb_expand(&total, nb.min);
    oc_aabb_expand(&total, nb.max);
    any = true;
  }
  if (!any) return oc_aabb_make(oc_v3(-1.0f, -1.0f, -1.0f), oc_v3(1.0f, 1.0f, 1.0f));
  return total;
}

float oc_scene_eval_node_sdf(const oc_node_t *n, oc_vec3_t p) {
  oc_vec3_t q;
  if (!n) return 1e6f;
  q = oc_v3(p.x - n->tx, p.y - n->ty, p.z - n->tz);

  switch (n->kind) {
    case OC_NODE_BOX:
      return oc_sdf_box(q, oc_v3(n->p0 * 0.5f, n->p1 * 0.5f, n->p2 * 0.5f));
    case OC_NODE_CYL:
      return oc_sdf_cylinder(q, n->p0, n->p1 * 0.5f);
    case OC_NODE_SPH:
      return oc_sdf_sphere(q, n->p0);
    case OC_NODE_TOR:
      return oc_sdf_torus(q, n->p0, n->p1);
    case OC_NODE_TPMS: {
      float w     = 6.283185307f / ((n->p0 > 2.0f) ? n->p0 : 2.0f);
      float g     = oc_sdf_gyroid(q, w);
      float d_lat = oc_abs_smooth(g, 0.02f) - 0.5f * w * n->p1;
      float d_box = oc_sdf_box(q, oc_v3(n->p2, n->p2, n->p2));
      return oc_r_intersect(d_lat, d_box);
    }
    case OC_NODE_SKETCH: {
      float d2 = oc_sdf_polygon2d(q.x, q.y, n->pts, (int)n->pt_count);
      float dz = fabsf(q.z) - n->p0 * 0.5f;
      float ox = (d2 > 0.0f) ? d2 : 0.0f;
      float oz = (dz > 0.0f) ? dz : 0.0f;
      float mx = (d2 > dz) ? d2 : dz;
      return sqrtf(ox * ox + oz * oz) + ((mx < 0.0f) ? mx : 0.0f);
    }
  }
  return 1e6f;
}

float oc_scene_eval_sdf(const oc_scene_t *scene, oc_vec3_t p) {
  float acc = 0.0f;
  bool has = false;
  int i;

  if (!scene) return 1.0f;
  for (i = 0; i < scene->node_count; i++) {
    const oc_node_t *n = &scene->nodes[i];
    float d;
    if (!n->visible) continue;
    d = oc_scene_eval_node_sdf(n, p);
    if (!has) {
      acc = d;
      has = true;
      continue;
    }
    switch (n->op) {
      case OC_OP_UNION:  acc = oc_r_union(acc, d); break;
      case OC_OP_DIFF:   acc = oc_r_subtract(acc, d); break;
      case OC_OP_INT:    acc = oc_r_intersect(acc, d); break;
      case OC_OP_FILLET: acc = oc_r_smooth_union(acc, d, n->fillet_r); break;
    }
  }
  return has ? acc : 1.0f;
}

static float scene_sdf_cb(oc_vec3_t p, void *user) {
  return oc_scene_eval_sdf((const oc_scene_t *)user, p);
}

bool oc_scene_evaluate(oc_scene_t *scene, oc_solid_t *out) {
  bool any_visible = false;
  bool all_brep_union = true;
  oc_vec3_t sz;
  float max_dim, pad;
  oc_aabb_t dom;
  int i;

  if (!scene || !out) return false;
  oc_solid_clear(out);

  for (i = 0; i < scene->node_count; i++) {
    const oc_node_t *n = &scene->nodes[i];
    bool brep_kind;
    if (!n->visible) continue;
    any_visible = true;
    brep_kind = (n->kind == OC_NODE_BOX || n->kind == OC_NODE_CYL ||
                 n->kind == OC_NODE_SPH || n->kind == OC_NODE_SKETCH);
    if (!brep_kind || (i > 0 && n->op != OC_OP_UNION)) {
      all_brep_union = false;
    }
  }
  if (!any_visible) return false;

  scene->world_bounds = oc_scene_bounds(scene, true);
  scene->norm_center  = oc_aabb_center(scene->world_bounds);
  sz = oc_aabb_size(scene->world_bounds);
  max_dim = (sz.x > sz.y) ? sz.x : sz.y;
  if (sz.z > max_dim) max_dim = sz.z;
  scene->norm_scale = (max_dim > 1e-6f) ? (1.80f / max_dim) : 1.0f;

  if (scene->kernel_mode == OC_KERN_BREP ||
      (scene->kernel_mode == OC_KERN_HYBR && all_brep_union)) {
    for (i = 0; i < scene->node_count; i++) {
      const oc_node_t *n = &scene->nodes[i];
      oc_topo_id_t base_tid = (oc_topo_id_t)((i + 1) * 16);
      if (!n->visible) continue;
      if (n->kind == OC_NODE_BOX) {
        if (!oc_brep_add_box(out, oc_v3(n->tx, n->ty, n->tz),
                             oc_v3(n->p0, n->p1, n->p2), base_tid)) return false;
      } else if (n->kind == OC_NODE_CYL) {
        int segs = (int)(n->p2 + 0.5f);
        if (segs < 6) segs = 6;
        if (segs > 24) segs = 24;
        if (!oc_brep_add_cylinder(out, oc_v3(n->tx, n->ty, n->tz - n->p1 * 0.5f),
                                  n->p0, n->p1, segs, base_tid)) return false;
      } else if (n->kind == OC_NODE_SPH) {
        if (!oc_brep_add_sphere(out, oc_v3(n->tx, n->ty, n->tz), n->p0, 8, 12, base_tid)) return false;
      } else if (n->kind == OC_NODE_SKETCH && n->pt_count >= 3 && n->pt_count <= OC_MAX_POLY_PTS) {
        oc_vec2_t shifted[OC_MAX_POLY_PTS];
        int k;
        for (k = 0; k < (int)n->pt_count; k++) {
          shifted[k] = oc_v2(n->tx + n->pts[k].x, n->ty + n->pts[k].y);
        }
        if (!oc_brep_add_extruded_polygon(out, shifted, (int)n->pt_count,
                                          n->tz - n->p0 * 0.5f, n->tz + n->p0 * 0.5f, base_tid)) {
          return false;
        }
      } else if (scene->kernel_mode == OC_KERN_BREP) {
        oc_aabb_t nb = oc_scene_node_bounds(scene, i);
        if (!oc_brep_add_box(out, oc_aabb_center(nb), oc_aabb_size(nb), base_tid)) return false;
      }
    }
    return out->tri_count > 0;
  }

#if OC_ENABLE_SURFACENETS
  pad = (max_dim * 0.16f > 2.0f) ? (max_dim * 0.16f) : 2.0f;
  dom = oc_aabb_make(oc_v3_sub(scene->world_bounds.min, oc_v3(pad, pad, pad)),
                     oc_v3_add(scene->world_bounds.max, oc_v3(pad, pad, pad)));

  {
    int start_g = (OC_SURFACENETS_MAX_GRID >= 12) ? 12 : OC_SURFACENETS_MAX_GRID;
    int grids[3];
    int gi;
    grids[0] = start_g;
    grids[1] = (start_g > 6) ? (start_g - 2) : 6;
    grids[2] = (grids[1] > 4) ? (grids[1] - 2) : 4;
    for (gi = 0; gi < 3; gi++) {
      oc_solid_clear(out);
      if (oc_surfacenets_extract(out, scene_sdf_cb, scene, dom, grids[gi], 100u)) {
        return true;
      }
    }
  }
#endif
  return false;
}

#if OC_ENABLE_CDML_EXPORT
void oc_scene_export_cdml(const oc_scene_t *scene, oc_text_sink_fn emit, void *user) {
  char buf[280];
  char expr_cur[192];
  char next_expr[192];
  bool first = true;
  int i;

  if (!scene || !emit) return;
  emit("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n", user);
  emit("<cdml version=\"1.0\" units=\"mm\">\n  <body>\n    <implicit id=\"edge_model\">\n", user);
  snprintf(buf, sizeof(buf),
           "      <domain xmin=\"%.2f\" xmax=\"%.2f\" ymin=\"%.2f\" ymax=\"%.2f\" zmin=\"%.2f\" zmax=\"%.2f\"/>\n",
           scene->world_bounds.min.x - 2.0f, scene->world_bounds.max.x + 2.0f,
           scene->world_bounds.min.y - 2.0f, scene->world_bounds.max.y + 2.0f,
           scene->world_bounds.min.z - 2.0f, scene->world_bounds.max.z + 2.0f);
  emit(buf, user);

  for (i = 0; i < scene->node_count; i++) {
    const oc_node_t *n = &scene->nodes[i];
    if (!n->visible) continue;
    if (n->kind == OC_NODE_BOX) {
      snprintf(buf, sizeof(buf),
               "      <def name=\"n%d\" expr=\"r_intersect(abs_smooth(x-(%.2f),1e-3)-%.2f,r_intersect(abs_smooth(y-(%.2f),1e-3)-%.2f,abs_smooth(z-(%.2f),1e-3)-%.2f))\"/>\n",
               i, n->tx, n->p0 * 0.5f, n->ty, n->p1 * 0.5f, n->tz, n->p2 * 0.5f);
    } else if (n->kind == OC_NODE_CYL) {
      snprintf(buf, sizeof(buf),
               "      <def name=\"n%d\" expr=\"r_intersect(sqrt((x-(%.2f))^2+(y-(%.2f))^2+1e-4)-%.2f,abs_smooth(z-(%.2f),1e-3)-%.2f)\"/>\n",
               i, n->tx, n->ty, n->p0, n->tz, n->p1 * 0.5f);
    } else if (n->kind == OC_NODE_SPH) {
      snprintf(buf, sizeof(buf),
               "      <def name=\"n%d\" expr=\"sqrt((x-(%.2f))^2+(y-(%.2f))^2+(z-(%.2f))^2+1e-4)-%.2f\"/>\n",
               i, n->tx, n->ty, n->tz, n->p0);
    } else if (n->kind == OC_NODE_TOR) {
      snprintf(buf, sizeof(buf),
               "      <def name=\"n%d\" expr=\"sqrt((sqrt((x-(%.2f))^2+(y-(%.2f))^2+1e-4)-%.2f)^2+(z-(%.2f))^2+1e-4)-%.2f\"/>\n",
               i, n->tx, n->ty, n->p0, n->tz, n->p1);
    } else if (n->kind == OC_NODE_TPMS) {
      float w = 6.2831853f / ((n->p0 > 2.0f) ? n->p0 : 2.0f);
      snprintf(buf, sizeof(buf),
               "      <def name=\"n%d\" expr=\"abs_smooth(sin(%.4f*x)*cos(%.4f*y)+sin(%.4f*y)*cos(%.4f*z)+sin(%.4f*z)*cos(%.4f*x),0.02)-%.4f\"/>\n",
               i, w, w, w, w, w, w, 0.5f * w * n->p1);
    } else {
      snprintf(buf, sizeof(buf),
               "      <def name=\"n%d\" expr=\"abs_smooth(z-(%.2f),1e-3)-%.2f\"/>\n",
               i, n->tz, n->p0 * 0.5f);
    }
    emit(buf, user);
  }

  expr_cur[0] = '\0';
  for (i = 0; i < scene->node_count; i++) {
    const oc_node_t *n = &scene->nodes[i];
    if (!n->visible) continue;
    if (first) {
      snprintf(expr_cur, sizeof(expr_cur), "n%d", i);
      first = false;
      continue;
    }
    if (n->op == OC_OP_DIFF) {
      snprintf(next_expr, sizeof(next_expr), "r_subtract(%.150s,n%d)", expr_cur, i);
    } else if (n->op == OC_OP_INT) {
      snprintf(next_expr, sizeof(next_expr), "r_intersect(%.150s,n%d)", expr_cur, i);
    } else if (n->op == OC_OP_FILLET) {
      snprintf(next_expr, sizeof(next_expr), "r_smooth_union(%.150s,n%d,%.2f)", expr_cur, i, n->fillet_r);
    } else {
      snprintf(next_expr, sizeof(next_expr), "r_union(%.150s,n%d)", expr_cur, i);
    }
    strncpy(expr_cur, next_expr, sizeof(expr_cur) - 1);
    expr_cur[sizeof(expr_cur) - 1] = '\0';
  }
  if (first) strcpy(expr_cur, "n0");

  snprintf(buf, sizeof(buf), "      <field expr=\"%s\"/>\n    </implicit>\n  </body>\n", expr_cur);
  emit(buf, user);
  emit("  <exports>\n    <tessellate target=\"edge_model\"/>\n  </exports>\n</cdml>\n", user);
}
#endif

#else
typedef int oc_scene_disabled_tu_t;
#endif /* OC_ENABLE_SCENE && OC_ENABLE_MESH */
