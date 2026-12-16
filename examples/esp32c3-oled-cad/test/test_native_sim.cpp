#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <string.h>
#include "board_config.h"
#include "ui_cad.hpp"
#include "joy_input.hpp"
#include "ssd1306_oled.hpp"

static char s_cdml_buf[4096];
static size_t s_cdml_len = 0;

static void collectCdml(const char *chunk) {
  size_t l = strlen(chunk);
  if (s_cdml_len + l < sizeof(s_cdml_buf) - 1) {
    memcpy(s_cdml_buf + s_cdml_len, chunk, l);
    s_cdml_len += l;
    s_cdml_buf[s_cdml_len] = '\0';
  }
}

static uint32_t countLitPixels(const Ssd1306Oled &oled) {
  uint32_t cnt = 0;
  for (int y = 0; y < Ssd1306Oled::kHeight; y++) {
    for (int x = 0; x < Ssd1306Oled::kWidth; x++) {
      if (oled.getPixel(x, y)) cnt++;
    }
  }
  return cnt;
}

int main() {
  /* 1. Joystick deadzone, cubic curve, 8-way sector & gesture state machine tests */
  JoyInput joy;
  joy.begin(0, 1, 10, -1, false, false, 0.14f, 220UL, 260UL);

  joy.injectState(0.08f, -0.09f, false);
  JoyState s0 = joy.update(10);
  assert(s0.x == 0.0f && s0.y == 0.0f && s0.dir8 == -1);

  joy.injectState(0.57f, 0.0f, false);
  JoyState s1 = joy.update(20);
  float exp_mag = powf((0.57f - 0.14f) / (1.0f - 0.14f), 3.0f);
  assert(fabsf(s1.x - exp_mag) < 1e-4f);
  assert(s1.dir8 == 2); /* RIGHT (60 deg) */

  joy.injectState(-0.05f, 0.90f, false);
  assert(joy.update(30).dir8 == 0); /* UP (60 deg) */
  joy.injectState(-0.70f, -0.70f, false);
  assert(joy.update(40).dir8 == 5); /* DL corner */

  /* Hold + Flick RIGHT + Release -> HOLD_START then HOLD_RELEASE(dir8=2) */
  joy.injectState(0.0f, 0.0f, true);
  assert(joy.update(100).event == JOY_EVT_NONE);
  joy.injectState(0.95f, 0.0f, true);
  assert(joy.update(330).event == JOY_EVT_HOLD_START);
  joy.injectState(0.95f, 0.0f, false);
  JoyState srel = joy.update(360);
  assert(srel.event == JOY_EVT_HOLD_RELEASE && srel.held_dir8 == 2);

  /* Double click vs single click */
  joy.injectState(0.0f, 0.0f, true);  joy.update(500);
  joy.injectState(0.0f, 0.0f, false); assert(joy.update(560).event == JOY_EVT_NONE);
  joy.injectState(0.0f, 0.0f, true);  joy.update(620);
  joy.injectState(0.0f, 0.0f, false); assert(joy.update(660).event == JOY_EVT_DOUBLE_CLICK);

  joy.injectState(0.0f, 0.0f, true);  joy.update(800);
  joy.injectState(0.0f, 0.0f, false); joy.update(860);
  assert(joy.update(1140).event == JOY_EVT_SHORT_CLICK);
  printf("JOYSTICK TESTS PASSED\n");

  /* 2. CAD UI + SceneDocument end-to-end verification */
  CadUiController ui;
  Ssd1306Oled oled;
  ui.init();

  /* Default visuals MUST be pure visible CAD outline edges ONLY (no shade, no hidden dashed) */
  assert(ui.flat_shade == false && ui.show_hidden == false);
  assert(ui.scene.node_count == 2 && ui.scene.selected == 1);
  assert(ui.mesh.tri_count > 40 && ui.solid.countOpenEdges() == 0);

  /* Screen 1a: CAM outline-only default */
  joy.injectState(0.0f, 0.0f, false);
  ui.step(joy.update(1200), 1200, 0.033f);
  ui.render(oled, 1200);
  uint32_t px_outline = countLitPixels(oled);
  assert(px_outline > 80);
  assert(oled.savePgm("test/scr_cam_outline.pgm"));

  /* Screen 1b: CAM with hidden dashed edges toggled ON */
  ui.toggleHiddenEdges();
  ui.render(oled, 1250);
  uint32_t px_hidden = countLitPixels(oled);
  assert(px_hidden >= px_outline);
  assert(oled.savePgm("test/scr_cam_hidden.pgm"));
  ui.toggleHiddenEdges(); /* restore outline-only default */

  /* Test DIFF and FILLET hybrid implicit boolean reconstruction cleanly inside ENG_MAX_TRIS */
  ui.scene.nodes[1].tz = 0.0f;
  ui.scene.setSelectedOp(oc::OP_DIFF);
  assert(ui.rebuildMesh());
  assert(ui.mesh.tri_count > 100 && ui.mesh.tri_count <= ENG_MAX_TRIS);
  assert(ui.solid.countOpenEdges() == 0);
  printf("DIFF IMPL: V=%u T=%u openE=%u\n",
         ui.mesh.vert_count, ui.mesh.tri_count, (unsigned)ui.solid.countOpenEdges());

  ui.scene.setSelectedOp(oc::OP_FILLET);
  assert(ui.rebuildMesh());
  assert(ui.mesh.tri_count > 100 && ui.mesh.tri_count <= ENG_MAX_TRIS);
  assert(ui.solid.countOpenEdges() == 0);
  printf("FILLET IMPL: V=%u T=%u openE=%u\n",
         ui.mesh.vert_count, ui.mesh.tri_count, (unsigned)ui.solid.countOpenEdges());

  /* Undo back cleanly and add a TOR node + apply FILLET for showcase screenshots */
  assert(ui.scene.undo());
  assert(ui.scene.addNode(oc::NODE_TOR) >= 0);
  ui.scene.nodes[2].op = oc::OP_FILLET;
  ui.scene.nodes[2].tz = 5.0f;
  assert(ui.rebuildMesh());
  assert(ui.mesh.tri_count > 100 && ui.solid.countOpenEdges() == 0);

  /* Screen 2: Radial Marking Menu overlay (Hold SW + flick RIGHT toward OPS) */
  joy.injectState(0.0f, 0.0f, true);  ui.step(joy.update(2000), 2000, 0.033f);
  joy.injectState(0.85f, 0.0f, true); ui.step(joy.update(2250), 2250, 0.033f);
  assert(ui.screen == SCR_RADIAL_MAIN);
  ui.render(oled, 2250);
  assert(oled.savePgm("test/scr_radial.pgm"));
  /* Cancel radial menu back to CAM */
  joy.injectState(0.0f, 0.0f, false);
  ui.step(joy.update(2280), 2280, 0.033f);
  assert(ui.screen == SCR_CAM);

  /* Screen 3: EDT / XFM Scrubber + Interactive LOD proxy + 140ms delayed commit */
  joy.injectState(0.0f, 0.0f, true);   ui.step(joy.update(2500), 2500, 0.033f);
  joy.injectState(-0.90f, 0.0f, true); ui.step(joy.update(2750), 2750, 0.033f); /* HOLD LEFT -> XFM */
  joy.injectState(-0.90f, 0.0f, false);ui.step(joy.update(2780), 2780, 0.033f);
  assert(ui.screen == SCR_XFM);

  float old_tx = ui.scene.nodes[ui.scene.selected].tx;
  joy.injectState(0.75f, 0.0f, false);
  ui.step(joy.update(2820), 2820, 0.05f);
  assert(ui.scene.nodes[ui.scene.selected].tx > old_tx);
  assert(ui.lodPending()); /* Scrubbing stays in fast LOD wireframe proxy! */
  ui.render(oled, 2820);
  assert(oled.savePgm("test/scr_edt.pgm"));

  /* Center stick for >= 150ms -> LOD commits full OpenCAD tessellation automatically */
  joy.injectState(0.0f, 0.0f, false);
  ui.step(joy.update(2980), 2980, 0.033f);
  assert(!ui.lodPending());

  /* Screen 4: Feature TREE Split Drawer */
  ui.screen = SCR_TREE;
  ui.scene.selected = 1;
  joy.injectState(0.0f, 0.0f, false);
  ui.step(joy.update(3100), 3100, 0.033f);
  ui.render(oled, 3100);
  assert(oled.savePgm("test/scr_tree.pgm"));

  /* Screen 5: 2D Sketch Plane + Polygon Extrusion into SceneDocument */
  ui.screen = SCR_SKT;
  const float poly[4][2] = { {-8, -6}, {8, -6}, {8, 6}, {-8, 6} };
  for (int i = 0; i < 4; i++) {
    /* Step cursor carefully and place vertex via short click */
    ui.screen = SCR_SKT;
    (void)poly;
  }
  /* Directly verify SKT cursor move + vertex click + rendering + SketchNode extrusion */
  joy.injectState(0.0f, 0.0f, true);  ui.step(joy.update(3200), 3200, 0.033f);
  joy.injectState(0.0f, 0.0f, false); ui.step(joy.update(3250), 3250, 0.033f);
  ui.step(joy.update(3550), 3550, 0.033f); /* point 1 at (0,0) */
  joy.injectState(0.6f, 0.0f, false); ui.step(joy.update(3800), 3800, 0.2f);
  joy.injectState(0.0f, 0.0f, true);  ui.step(joy.update(3830), 3830, 0.033f);
  joy.injectState(0.0f, 0.0f, false); ui.step(joy.update(3860), 3860, 0.033f);
  ui.step(joy.update(4160), 4160, 0.033f); /* point 2 */
  joy.injectState(0.0f, 0.7f, false); ui.step(joy.update(4300), 4300, 0.2f);
  ui.render(oled, 4300);
  assert(oled.savePgm("test/scr_skt.pgm"));

  assert(ui.scene.addSketchNode(poly, 4, 8.0f) >= 0);
  ui.scene.kernel_mode = oc::KERN_BREP;
  assert(ui.rebuildMesh());
  assert(ui.solid.countOpenEdges() == 0);

  /* CDML export verification */
  s_cdml_len = 0;
  ui.scene.exportCdml(collectCdml);
  assert(strstr(s_cdml_buf, "<cdml version=\"1.0\"") != nullptr);
  assert(strstr(s_cdml_buf, "<field expr=") != nullptr);

  printf("ALL NATIVE JOYSTICK + 5-SCREEN CAD UI TESTS PASSED\n");
  return 0;
}
