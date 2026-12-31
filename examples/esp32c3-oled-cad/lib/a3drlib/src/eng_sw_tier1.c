#include "eng_tier1.h"

#define Q16_ONE (1 << 16)
#define INK_COLOR   0x0000u
#define PAPER_COLOR 0xFFFFu
#define DEPTH_BIAS  40

void eng_t1_project(const eng_mesh_t *mesh, const eng_mat4_t *mvp,
                    uint16_t screen_w, uint16_t screen_h,
                    eng_t1_screen_vert_t *out) {
  int32_t half_w = (int32_t)screen_w / 2;
  int32_t half_h = (int32_t)screen_h / 2;
  for (uint16_t i = 0; i < mesh->vert_count; i++) {
    eng_vec3_t p = eng_mat4_mul_point(mvp, mesh->verts[i]);
    int64_t px = half_w + (((int64_t)p.x * half_w) >> 16);
    int64_t py = half_h - (((int64_t)p.y * half_h) >> 16);
    int64_t pz = ((int64_t)p.z + Q16_ONE) * 65535 / (2 * Q16_ONE);

    if (px < 0) px = 0;
    if (px > (int64_t)screen_w - 1) px = (int64_t)screen_w - 1;
    if (py < 0) py = 0;
    if (py > (int64_t)screen_h - 1) py = (int64_t)screen_h - 1;
    if (pz < 0) pz = 0;
    if (pz > 65535) pz = 65535;

    out[i].sx = (int16_t)px;
    out[i].sy = (int16_t)py;
    out[i].sz = (uint16_t)pz;
  }
}

static int edge_cross(int ax, int ay, int az, int bx, int by, int bz,
                      int y, int *out_x, int *out_z) {
  int ylo = ay < by ? ay : by;
  int yhi = ay < by ? by : ay;
  if (ylo == yhi || y < ylo || y >= yhi) return 0;
  int dy = by - ay;
  int t_num = y - ay;
  *out_x = ax + (int)(((int32_t)(bx - ax) * t_num) / dy);
  *out_z = az + (int)(((int32_t)(bz - az) * t_num) / dy);
  return 1;
}

static uint16_t shade_color(eng_vec3_t n_object, const eng_mat4_t *normal_rot) {
  eng_vec3_t n = normal_rot ? eng_mat4_mul_point(normal_rot, n_object) : n_object;
  /* Two-tone key light from upper-front-left in view space */
  int32_t ndotl = (int32_t)(((int64_t)n.x * (-19000) +
                             (int64_t)n.y * (28000) +
                             (int64_t)n.z * (56000)) >> 16);
  if (ndotl < 0) ndotl = -ndotl / 4; /* subtle back-fill so rear curves stay legible */
  int32_t ambient = Q16_ONE / 6;
  int32_t lum = ambient + ((ndotl * 5) >> 3);
  if (lum > Q16_ONE) lum = Q16_ONE;
  int32_t gray5 = (lum * 31) >> 16;
  if (gray5 < 1) gray5 = 1;
  if (gray5 > 31) gray5 = 31;
  int32_t gray6 = (lum * 63) >> 16;
  if (gray6 < 2) gray6 = 2;
  if (gray6 > 63) gray6 = 63;
  return (uint16_t)((gray5 << 11) | (gray6 << 5) | gray5);
}

/* Gap-free tile-clipped depth-tested Bresenham line rasterizer. */
static void draw_tile_edge(eng_t1_tile_t *tile,
                           int ax0, int ay0, int w, int h,
                           int x0, int y0, int z0,
                           int x1, int y1, int z1,
                           int include_hidden) {
  int minx = x0 < x1 ? x0 : x1, maxx = x0 < x1 ? x1 : x0;
  int miny = y0 < y1 ? y0 : y1, maxy = y0 < y1 ? y1 : y0;
  if (maxx < ax0 || minx > ax0 + w - 1 || maxy < ay0 || miny > ay0 + h - 1) {
    return;
  }

  int dx = x1 - x0; if (dx < 0) dx = -dx;
  int dy = y1 - y0; if (dy < 0) dy = -dy;
  int sx = x0 < x1 ? 1 : -1;
  int sy = y0 < y1 ? 1 : -1;
  int err = dx - dy;
  int steps = dx > dy ? dx : dy;
  int32_t dz = (int32_t)z1 - (int32_t)z0;

  int x = x0, y = y0;
  for (int s = 0; ; s++) {
    if (x >= ax0 && x < ax0 + w && y >= ay0 && y < ay0 + h) {
      int32_t z = (steps > 0) ? ((int32_t)z0 + (dz * s) / steps) : (int32_t)z0;
      int idx = (y - ay0) * ENG_T1_TILE + (x - ax0);
      int visible = (z <= (int32_t)tile->z[idx] + DEPTH_BIAS);
      if (visible || (include_hidden && (((x + y) & 3) < 2))) {
        tile->color[idx] = INK_COLOR;
      }
    }
    if (x == x1 && y == y1) break;
    int e2 = 2 * err;
    if (e2 > -dy) { err -= dy; x += sx; }
    if (e2 <  dx) { err += dx; y += sy; }
  }
}

void eng_t1_render_frame_ex(const eng_mesh_t *mesh, const eng_t1_screen_vert_t *sv,
                            uint16_t screen_w, uint16_t screen_h,
                            const eng_mat4_t *normal_rot, int flat_shade,
                            uint8_t edge_mask, int include_hidden,
                            eng_t1_flush_fn flush, void *ctx) {
  static eng_t1_tile_t tile;

  uint16_t cols = (uint16_t)((screen_w + ENG_T1_TILE - 1) / ENG_T1_TILE);
  uint16_t rows = (uint16_t)((screen_h + ENG_T1_TILE - 1) / ENG_T1_TILE);

  for (uint16_t ty = 0; ty < rows; ty++) {
    for (uint16_t tx = 0; tx < cols; tx++) {
      int ax0 = (int)(tx * ENG_T1_TILE);
      int ay0 = (int)(ty * ENG_T1_TILE);
      int w = (ax0 + ENG_T1_TILE <= screen_w) ? ENG_T1_TILE : (int)screen_w - ax0;
      int h = (ay0 + ENG_T1_TILE <= screen_h) ? ENG_T1_TILE : (int)screen_h - ay0;

      for (int i = 0; i < ENG_T1_TILE * ENG_T1_TILE; i++) {
        tile.color[i] = PAPER_COLOR;
        tile.z[i] = 65535;
      }

      /* 1. Z-buffer pre-pass (+ optional shaded interior fill) with per-tile AABB culling */
      for (uint16_t t = 0; t < mesh->tri_count; t++) {
        const eng_tri_t *tri = &mesh->tris[t];
        int ax = sv[tri->i0].sx, ay = sv[tri->i0].sy, az = sv[tri->i0].sz;
        int bx = sv[tri->i1].sx, by = sv[tri->i1].sy, bz = sv[tri->i1].sz;
        int cx = sv[tri->i2].sx, cy = sv[tri->i2].sy, cz = sv[tri->i2].sz;

        int minx = ax < bx ? (ax < cx ? ax : cx) : (bx < cx ? bx : cx);
        int maxx = ax > bx ? (ax > cx ? ax : cx) : (bx > cx ? bx : cx);
        if (maxx < ax0 || minx > ax0 + w - 1) continue;

        int miny = ay < by ? (ay < cy ? ay : cy) : (by < cy ? by : cy);
        int maxy = ay > by ? (ay > cy ? ay : cy) : (by > cy ? by : cy);
        if (maxy < ay0 || miny > ay0 + h - 1) continue;

        int y_start = miny > ay0 ? miny : ay0;
        int y_end   = maxy < ay0 + h - 1 ? maxy : ay0 + h - 1;
        uint16_t col = flat_shade ? shade_color(mesh->face_normal[t], normal_rot) : PAPER_COLOR;

        for (int y = y_start; y <= y_end; y++) {
          int xs[2], zs[2], n = 0, x, z;
          if (n < 2 && edge_cross(ax, ay, az, bx, by, bz, y, &x, &z)) { xs[n] = x; zs[n] = z; n++; }
          if (n < 2 && edge_cross(bx, by, bz, cx, cy, cz, y, &x, &z)) { xs[n] = x; zs[n] = z; n++; }
          if (n < 2 && edge_cross(cx, cy, cz, ax, ay, az, y, &x, &z)) { xs[n] = x; zs[n] = z; n++; }
          if (n < 2) continue;

          int x0 = xs[0], z0 = zs[0], x1 = xs[1], z1 = zs[1];
          if (x0 > x1) { int tmp = x0; x0 = x1; x1 = tmp; tmp = z0; z0 = z1; z1 = tmp; }
          int clipx0 = x0 < ax0 ? ax0 : x0;
          int clipx1 = x1 > ax0 + w - 1 ? ax0 + w - 1 : x1;
          int dx = x1 - x0;
          int ly = y - ay0;

          for (int px = clipx0; px <= clipx1; px++) {
            int zi = dx > 0 ? z0 + ((z1 - z0) * (px - x0)) / dx : z0;
            if (zi < 0) zi = 0;
            if (zi > 65535) zi = 65535;
            int idx = ly * ENG_T1_TILE + (px - ax0);
            if ((uint16_t)zi < tile.z[idx]) {
              tile.z[idx] = (uint16_t)zi;
              if (flat_shade) tile.color[idx] = col;
            }
          }
        }
      }

      /* 2. CAD edge pass (B-Rep explicit seams, creases, boundaries, silhouettes) */
      for (uint16_t e = 0; e < mesh->edge_count; e++) {
        const eng_edge_t *edg = &mesh->edges[e];
        if (!(edg->flags & edge_mask)) continue;
        draw_tile_edge(&tile, ax0, ay0, w, h,
                       sv[edg->v0].sx, sv[edg->v0].sy, sv[edg->v0].sz,
                       sv[edg->v1].sx, sv[edg->v1].sy, sv[edg->v1].sz,
                       include_hidden);
      }

      flush(tx, ty, (uint16_t)w, (uint16_t)h, &tile, ctx);
    }
  }
}

void eng_t1_render_frame(const eng_mesh_t *mesh, const eng_t1_screen_vert_t *sv,
                         uint16_t screen_w, uint16_t screen_h,
                         const eng_mat4_t *normal_rot,
                         int flat_shade, eng_t1_flush_fn flush, void *ctx) {
  eng_t1_render_frame_ex(
      mesh, sv, screen_w, screen_h, normal_rot, flat_shade,
      (uint8_t)(ENG_EDGE_BOUNDARY | ENG_EDGE_CREASE | ENG_EDGE_BREP_EXPLICIT | ENG_EDGE_SILHOUETTE),
      1, flush, ctx);
}
