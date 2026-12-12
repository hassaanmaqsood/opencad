/*
 * OpenCAD Edge SDK — Example 01: Zero-Heap SDF Collision & Streaming on AVR / TINY Profile
 * Works directly in C/C++ without CDML on 8-bit AVR (2 KB SRAM), ATtiny, Cortex-M0, ESP32, RISC-V.
 */
#define OC_PROFILE 1 /* Force OC_PROFILE_TINY (auto-enabled on __AVR__) */
#include <opencad_edge.h>

static float bracket_sdf(oc_vec3_t p, void *user) {
  (void)user;
  /* Box (20 x 14 x 8 mm) minus a central through-bore cylinder (radius 4 mm) */
  float body = oc_sdf_box(p, oc_v3(10.0f, 7.0f, 4.0f));
  float bore = oc_sdf_cylinder(p, 4.0f, 5.0f);
  return oc_r_subtract(body, bore);
}

static bool count_tri_sink(oc_vec3_t v0, oc_vec3_t v1, oc_vec3_t v2,
                           oc_topo_id_t face_id, void *user) {
  (void)v0; (void)v1; (void)v2; (void)face_id;
  uint32_t *cnt = (uint32_t *)user;
  (*cnt)++;
  return true;
}

void setup() {
  Serial.begin(115200);
  delay(200);

  /* 1. Signed-distance collision / clearance check & surface normal */
  oc_vec3_t probe = oc_v3(0.0f, 0.0f, 0.0f);
  float d_center = bracket_sdf(probe, NULL); /* > 0 inside the bore hole! */
  oc_vec3_t nrm = oc_sdf_normal(bracket_sdf, NULL, oc_v3(4.0f, 0.0f, 0.0f), 0.01f);

  /* 2. Raycast against implicit CSG geometry */
  float hit_t = 0.0f;
  oc_vec3_t hit_pt = oc_v3(0.0f, 0.0f, 0.0f);
  bool hit = oc_sdf_raycast(bracket_sdf, NULL,
                            oc_v3(20.0f, 0.0f, 0.0f), oc_v3(-1.0f, 0.0f, 0.0f),
                            30.0f, 48, 1e-3f, &hit_t, &hit_pt);

  /* 3. Stream triangles directly without allocating any mesh array */
  uint32_t tris = 0;
  oc_stream_box(oc_v3(0.0f, 0.0f, 0.0f), oc_v3(20.0f, 14.0f, 8.0f), 1u, count_tri_sink, &tris);

  Serial.print("d_center="); Serial.print(d_center);
  Serial.print(" nrm.x=");   Serial.print(nrm.x);
  Serial.print(" hit=");     Serial.print(hit ? 1 : 0);
  Serial.print(" hit_t=");   Serial.print(hit_t);
  Serial.print(" stream_tris="); Serial.println(tris);
}

void loop() {
  delay(1000);
}
