#ifndef A3DR_ENG_TIER1_H
#define A3DR_ENG_TIER1_H

#include <stdint.h>
#include "eng_config.h"
#include "eng_math.h"
#include "eng_core.h"

#ifdef __cplusplus
extern "C" {
#endif

#define ENG_T1_TILE 32

typedef struct { int16_t sx, sy; uint16_t sz; } eng_t1_screen_vert_t;

typedef struct {
  uint16_t color[ENG_T1_TILE * ENG_T1_TILE]; /* RGB565 / shade */
  uint16_t z[ENG_T1_TILE * ENG_T1_TILE];     /* linear depth, 0=near 65535=far */
} eng_t1_tile_t;

typedef void (*eng_t1_flush_fn)(uint16_t tile_x, uint16_t tile_y,
                                uint16_t w, uint16_t h,
                                const eng_t1_tile_t *tile, void *ctx);

void eng_t1_project(const eng_mesh_t *mesh, const eng_mat4_t *mvp,
                    uint16_t screen_w, uint16_t screen_h,
                    eng_t1_screen_vert_t *out);

/* Extended Tier-1 tiled renderer with explicit edge-class bitmask and hidden dashed toggle. */
void eng_t1_render_frame_ex(const eng_mesh_t *mesh, const eng_t1_screen_vert_t *sv,
                            uint16_t screen_w, uint16_t screen_h,
                            const eng_mat4_t *normal_rot, int flat_shade,
                            uint8_t edge_mask, int include_hidden,
                            eng_t1_flush_fn flush, void *ctx);

void eng_t1_render_frame(const eng_mesh_t *mesh, const eng_t1_screen_vert_t *sv,
                         uint16_t screen_w, uint16_t screen_h,
                         const eng_mat4_t *normal_rot,
                         int flat_shade, eng_t1_flush_fn flush, void *ctx);

#ifdef __cplusplus
}
#endif

#endif /* A3DR_ENG_TIER1_H */
