#ifndef OPENCAD_OC_SCENE_H
#define OPENCAD_OC_SCENE_H

#include "oc_surfacenets.h"

#if OC_ENABLE_SCENE && OC_ENABLE_MESH

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
  OC_NODE_BOX = 0,
  OC_NODE_CYL = 1,
  OC_NODE_SPH = 2,
  OC_NODE_TOR = 3,
  OC_NODE_TPMS = 4,
  OC_NODE_SKETCH = 5
} oc_node_kind_t;

typedef enum {
  OC_OP_UNION  = 0,
  OC_OP_DIFF   = 1,
  OC_OP_INT    = 2,
  OC_OP_FILLET = 3
} oc_bool_op_t;

typedef enum {
  OC_KERN_HYBR = 0,
  OC_KERN_BREP = 1,
  OC_KERN_IMPL = 2
} oc_kernel_mode_t;

typedef struct {
  oc_node_kind_t kind;
  oc_bool_op_t   op;
  bool           visible;
  float          tx;
  float          ty;
  float          tz;
  float          p0;
  float          p1;
  float          p2;
  float          fillet_r;
  oc_vec2_t      pts[12];
  uint8_t        pt_count;
} oc_node_t;

typedef struct {
  oc_node_t        nodes[OC_MAX_NODES];
  int              node_count;
  int              selected;
  oc_kernel_mode_t kernel_mode;
  bool             valid;
} oc_scene_snapshot_t;

typedef struct {
  oc_node_t           nodes[OC_MAX_NODES];
  int                 node_count;
  int                 selected;
  oc_kernel_mode_t    kernel_mode;
  oc_vec3_t           norm_center;
  float               norm_scale;
  oc_aabb_t           world_bounds;
  oc_scene_snapshot_t undo_snap;
} oc_scene_t;

void oc_scene_init(oc_scene_t *scene);
void oc_scene_clear(oc_scene_t *scene);
void oc_scene_save_undo(oc_scene_t *scene);
bool oc_scene_undo(oc_scene_t *scene);

int  oc_scene_add_box(oc_scene_t *scene, oc_vec3_t center, oc_vec3_t size, oc_bool_op_t op);
int  oc_scene_add_cylinder(oc_scene_t *scene, oc_vec3_t center, float radius, float height, int segs, oc_bool_op_t op);
int  oc_scene_add_sphere(oc_scene_t *scene, oc_vec3_t center, float radius, oc_bool_op_t op);
int  oc_scene_add_torus(oc_scene_t *scene, oc_vec3_t center, float major_r, float minor_r, oc_bool_op_t op);
int  oc_scene_add_tpms(oc_scene_t *scene, oc_vec3_t center, float cell_w, float wall_t, float box_half_ext, oc_bool_op_t op);
int  oc_scene_add_sketch(oc_scene_t *scene, oc_vec3_t center, const oc_vec2_t *pts, int count, float height, oc_bool_op_t op);

bool oc_scene_delete(oc_scene_t *scene, int idx);
bool oc_scene_set_op(oc_scene_t *scene, int idx, oc_bool_op_t op, float fillet_r);
bool oc_scene_translate(oc_scene_t *scene, int idx, oc_vec3_t delta);

oc_aabb_t oc_scene_node_bounds(const oc_scene_t *scene, int idx);
oc_aabb_t oc_scene_bounds(const oc_scene_t *scene, bool visible_only);

float oc_scene_eval_node_sdf(const oc_node_t *node, oc_vec3_t p);
float oc_scene_eval_sdf(const oc_scene_t *scene, oc_vec3_t p);
bool  oc_scene_evaluate(oc_scene_t *scene, oc_solid_t *out);

#if OC_ENABLE_CDML_EXPORT
typedef void (*oc_text_sink_fn)(const char *chunk, void *user);
void oc_scene_export_cdml(const oc_scene_t *scene, oc_text_sink_fn emit, void *user);
#endif

#ifdef __cplusplus
}
#endif

#endif /* OC_ENABLE_SCENE && OC_ENABLE_MESH */

#endif /* OPENCAD_OC_SCENE_H */
