#include "opencad/oc_stream.h"
#include <string.h>

#define OC_TWO_PI 6.28318530717958647692f
#define OC_PI     3.14159265358979323846f

static inline void put_le16(uint8_t *dst, uint16_t v) {
  dst[0] = (uint8_t)(v & 0xFFu);
  dst[1] = (uint8_t)((v >> 8) & 0xFFu);
}

static inline void put_le32(uint8_t *dst, uint32_t v) {
  dst[0] = (uint8_t)(v & 0xFFu);
  dst[1] = (uint8_t)((v >> 8) & 0xFFu);
  dst[2] = (uint8_t)((v >> 16) & 0xFFu);
  dst[3] = (uint8_t)((v >> 24) & 0xFFu);
}

static inline void put_f32(uint8_t *dst, float f) {
  uint32_t u = 0;
  memcpy(&u, &f, 4);
  put_le32(dst, u);
}

uint32_t oc_stream_box(oc_vec3_t center, oc_vec3_t size, oc_topo_id_t base_face_id,
                       oc_tri_sink_fn sink, void *user) {
  float hx = size.x * 0.5f, hy = size.y * 0.5f, hz = size.z * 0.5f;
  oc_vec3_t v[8];
  static const uint8_t faces[12][4] = {
    {0, 3, 2, 0}, {0, 2, 1, 0}, /* -Z */
    {4, 5, 6, 1}, {4, 6, 7, 1}, /* +Z */
    {0, 1, 5, 2}, {0, 5, 4, 2}, /* -Y */
    {1, 2, 6, 3}, {1, 6, 5, 3}, /* +X */
    {2, 3, 7, 4}, {2, 7, 6, 4}, /* +Y */
    {3, 0, 4, 5}, {3, 4, 7, 5}  /* -X */
  };
  uint32_t emitted = 0;
  int i;

  if (!sink) return 0;

  v[0] = oc_v3(center.x - hx, center.y - hy, center.z - hz);
  v[1] = oc_v3(center.x + hx, center.y - hy, center.z - hz);
  v[2] = oc_v3(center.x + hx, center.y + hy, center.z - hz);
  v[3] = oc_v3(center.x - hx, center.y + hy, center.z - hz);
  v[4] = oc_v3(center.x - hx, center.y - hy, center.z + hz);
  v[5] = oc_v3(center.x + hx, center.y - hy, center.z + hz);
  v[6] = oc_v3(center.x + hx, center.y + hy, center.z + hz);
  v[7] = oc_v3(center.x - hx, center.y + hy, center.z + hz);

  for (i = 0; i < 12; i++) {
    if (!sink(v[faces[i][0]], v[faces[i][1]], v[faces[i][2]],
              base_face_id + (oc_topo_id_t)faces[i][3], user)) {
      return emitted;
    }
    emitted++;
  }
  return emitted;
}

uint32_t oc_stream_cylinder(oc_vec3_t base_center, float radius, float height,
                            int segs, oc_topo_id_t base_face_id,
                            oc_tri_sink_fn sink, void *user) {
  oc_vec3_t bc, tc;
  uint32_t emitted = 0;
  int i;

  if (!sink || segs < 3 || radius <= 0.0f) return 0;

  bc = base_center;
  tc = oc_v3(base_center.x, base_center.y, base_center.z + height);

  for (i = 0; i < segs; i++) {
    int j = (i + 1) % segs;
    float a0 = (OC_TWO_PI * (float)i) / (float)segs;
    float a1 = (OC_TWO_PI * (float)j) / (float)segs;
    oc_vec3_t b0 = oc_v3(base_center.x + radius * cosf(a0),
                         base_center.y + radius * sinf(a0),
                         base_center.z);
    oc_vec3_t b1 = oc_v3(base_center.x + radius * cosf(a1),
                         base_center.y + radius * sinf(a1),
                         base_center.z);
    oc_vec3_t t0 = oc_v3(b0.x, b0.y, base_center.z + height);
    oc_vec3_t t1 = oc_v3(b1.x, b1.y, base_center.z + height);

    if (!sink(bc, b1, b0, base_face_id + 0u, user)) return emitted;
    emitted++;
    if (!sink(tc, t0, t1, base_face_id + 1u, user)) return emitted;
    emitted++;
    if (!sink(b0, b1, t1, base_face_id + 2u, user)) return emitted;
    emitted++;
    if (!sink(b0, t1, t0, base_face_id + 2u, user)) return emitted;
    emitted++;
  }
  return emitted;
}

uint32_t oc_stream_sphere(oc_vec3_t center, float radius, int stacks, int slices,
                          oc_topo_id_t face_id, oc_tri_sink_fn sink, void *user) {
  uint32_t emitted = 0;
  int st, sl;

  if (!sink || stacks < 3 || slices < 4 || radius <= 0.0f) return 0;

  for (st = 0; st < stacks; st++) {
    float p0 = -0.5f * OC_PI + (OC_PI * (float)st) / (float)stacks;
    float p1 = -0.5f * OC_PI + (OC_PI * (float)(st + 1)) / (float)stacks;
    float r0 = radius * cosf(p0), z0 = center.z + radius * sinf(p0);
    float r1 = radius * cosf(p1), z1 = center.z + radius * sinf(p1);

    for (sl = 0; sl < slices; sl++) {
      int next_sl = (sl + 1) % slices;
      float t0 = (OC_TWO_PI * (float)sl) / (float)slices;
      float t1 = (OC_TWO_PI * (float)next_sl) / (float)slices;

      oc_vec3_t v00 = oc_v3(center.x + r0 * cosf(t0), center.y + r0 * sinf(t0), z0);
      oc_vec3_t v01 = oc_v3(center.x + r0 * cosf(t1), center.y + r0 * sinf(t1), z0);
      oc_vec3_t v10 = oc_v3(center.x + r1 * cosf(t0), center.y + r1 * sinf(t0), z1);
      oc_vec3_t v11 = oc_v3(center.x + r1 * cosf(t1), center.y + r1 * sinf(t1), z1);

      if (st == 0) {
        oc_vec3_t south = oc_v3(center.x, center.y, center.z - radius);
        if (!sink(south, v11, v10, face_id, user)) return emitted;
        emitted++;
      } else if (st == stacks - 1) {
        oc_vec3_t north = oc_v3(center.x, center.y, center.z + radius);
        if (!sink(v00, v01, north, face_id, user)) return emitted;
        emitted++;
      } else {
        if (!sink(v00, v01, v11, face_id, user)) return emitted;
        emitted++;
        if (!sink(v00, v11, v10, face_id, user)) return emitted;
        emitted++;
      }
    }
  }
  return emitted;
}

static float tri2d_cross(float ax, float ay, float bx, float by, float cx, float cy) {
  return (bx - ax) * (cy - ay) - (by - ay) * (cx - ax);
}

static bool point_in_tri2d(float px, float py, float ax, float ay,
                           float bx, float by, float cx, float cy) {
  float c1 = tri2d_cross(ax, ay, bx, by, px, py);
  float c2 = tri2d_cross(bx, by, cx, cy, px, py);
  float c3 = tri2d_cross(cx, cy, ax, ay, px, py);
  return (c1 >= -1e-6f && c2 >= -1e-6f && c3 >= -1e-6f);
}

uint32_t oc_stream_extruded_polygon(const oc_vec2_t *pts, int count,
                                    float z0, float z1, oc_topo_id_t base_face_id,
                                    oc_tri_sink_fn sink, void *user) {
  float area2 = 0.0f;
  bool flip;
  float px[OC_MAX_POLY_PTS];
  float py[OC_MAX_POLY_PTS];
  int active[OC_MAX_POLY_PTS];
  uint32_t emitted = 0;
  int i, k, n, guard = 0;

  if (!sink || !pts || count < 3 || count > OC_MAX_POLY_PTS) return 0;

  for (i = 0; i < count; i++) {
    int j = (i + 1) % count;
    area2 += pts[i].x * pts[j].y - pts[j].x * pts[i].y;
  }
  flip = (area2 < 0.0f);

  for (k = 0; k < count; k++) {
    int src = flip ? (count - 1 - k) : k;
    px[k] = pts[src].x;
    py[k] = pts[src].y;
    active[k] = k;
  }

  for (i = 0; i < count; i++) {
    int j = (i + 1) % count;
    oc_topo_id_t wall_id = base_face_id + 2u + (oc_topo_id_t)i;
    oc_vec3_t b0 = oc_v3(px[i], py[i], z0);
    oc_vec3_t b1 = oc_v3(px[j], py[j], z0);
    oc_vec3_t t0 = oc_v3(px[i], py[i], z1);
    oc_vec3_t t1 = oc_v3(px[j], py[j], z1);

    if (!sink(b0, b1, t1, wall_id, user)) return emitted;
    emitted++;
    if (!sink(b0, t1, t0, wall_id, user)) return emitted;
    emitted++;
  }

  n = count;
  while (n > 3 && guard++ < count * count) {
    bool clipped = false;
    for (i = 0; i < n; i++) {
      int ip = active[(i + n - 1) % n];
      int ic = active[i];
      int inx = active[(i + 1) % n];
      bool contains_other = false;

      if (tri2d_cross(px[ip], py[ip], px[ic], py[ic], px[inx], py[inx]) <= 1e-7f) {
        continue;
      }

      for (k = 0; k < n; k++) {
        int idx = active[k];
        if (idx == ip || idx == ic || idx == inx) continue;
        if (point_in_tri2d(px[idx], py[idx], px[ip], py[ip], px[ic], py[ic], px[inx], py[inx])) {
          contains_other = true;
          break;
        }
      }
      if (contains_other) continue;

      if (!sink(oc_v3(px[ip], py[ip], z0), oc_v3(px[inx], py[inx], z0),
                oc_v3(px[ic], py[ic], z0), base_face_id + 0u, user)) {
        return emitted;
      }
      emitted++;
      if (!sink(oc_v3(px[ip], py[ip], z1), oc_v3(px[ic], py[ic], z1),
                oc_v3(px[inx], py[inx], z1), base_face_id + 1u, user)) {
        return emitted;
      }
      emitted++;

      for (k = i; k < n - 1; k++) active[k] = active[k + 1];
      n--;
      clipped = true;
      break;
    }
    if (!clipped) return emitted;
  }

  if (n == 3) {
    int a = active[0], b = active[1], c = active[2];
    if (!sink(oc_v3(px[a], py[a], z0), oc_v3(px[c], py[c], z0),
              oc_v3(px[b], py[b], z0), base_face_id + 0u, user)) {
      return emitted;
    }
    emitted++;
    if (!sink(oc_v3(px[a], py[a], z1), oc_v3(px[b], py[b], z1),
              oc_v3(px[c], py[c], z1), base_face_id + 1u, user)) {
      return emitted;
    }
    emitted++;
  }

  return emitted;
}

bool oc_stream_stl_header(uint32_t tri_count, const char *label_80,
                          oc_byte_sink_fn sink, void *user) {
  uint8_t hdr[84];
  size_t i;

  if (!sink) return false;
  memset(hdr, ' ', 80);
  if (label_80) {
    for (i = 0; i < 80 && label_80[i] != '\0'; i++) {
      hdr[i] = (uint8_t)label_80[i];
    }
  } else {
    const char *def = "OpenCAD Edge Binary STL";
    memcpy(hdr, def, strlen(def));
  }
  put_le32(&hdr[80], tri_count);
  return sink(hdr, sizeof(hdr), user);
}

bool oc_stream_stl_triangle(oc_vec3_t v0, oc_vec3_t v1, oc_vec3_t v2,
                            uint16_t attr, oc_byte_sink_fn sink, void *user) {
  uint8_t rec[50];
  oc_vec3_t n;

  if (!sink) return false;
  n = oc_v3_normalize(oc_v3_cross(oc_v3_sub(v1, v0), oc_v3_sub(v2, v0)));

  put_f32(&rec[0], n.x);   put_f32(&rec[4], n.y);   put_f32(&rec[8], n.z);
  put_f32(&rec[12], v0.x); put_f32(&rec[16], v0.y); put_f32(&rec[20], v0.z);
  put_f32(&rec[24], v1.x); put_f32(&rec[28], v1.y); put_f32(&rec[32], v1.z);
  put_f32(&rec[36], v2.x); put_f32(&rec[40], v2.y); put_f32(&rec[44], v2.z);
  put_le16(&rec[48], attr);
  return sink(rec, sizeof(rec), user);
}
