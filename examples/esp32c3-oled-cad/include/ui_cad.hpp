#pragma once

#include "ui_scene_adapter.hpp"
#include "eng_tier1.h"
#include "ssd1306_oled.hpp"
#include "joy_input.hpp"

enum UiScreen : uint8_t {
  SCR_CAM = 0,
  SCR_RADIAL_MAIN,
  SCR_RADIAL_ADD,
  SCR_RADIAL_OPS,
  SCR_RADIAL_KERN,
  SCR_EDT,
  SCR_XFM,
  SCR_TREE,
  SCR_SKT
};

enum CamMode : uint8_t {
  CAM_ORB = 0,
  CAM_PAN,
  CAM_ZOM
};

enum ViewSnap : uint8_t {
  VIEW_ISO = 0,
  VIEW_TOP,
  VIEW_FRT,
  VIEW_RGT
};

class CadUiController {
public:
  oc::SceneDocument   scene;
  oc::EdgeSolid       solid;
  eng_mesh_t          mesh;
  eng_t1_screen_vert_t sv[ENG_MAX_VERTS];

  UiScreen screen      = SCR_CAM;
  CamMode  cam_mode    = CAM_ORB;
  ViewSnap view_snap   = VIEW_ISO;

  /* Visual defaults: pure Z-occluded visible CAD edge outlines matching ./tmp/rendered/ */
  bool     flat_shade  = false;
  bool     show_hidden = false;
  bool     auto_orbit  = true;

  /* Camera orientation & framing */
  float    yaw         = 0.62f;
  float    pitch       = 0.56f;
  float    pan_x       = 0.0f;
  float    pan_y       = 0.0f;
  float    zoom        = 1.0f;
  float    fps         = 30.0f;

  void init();
  bool rebuildMesh();

  /* Advances state machine by one tick using JoyState; returns true if CDML export requested. */
  bool step(const JoyState &joy, uint32_t now_ms, float dt_sec);

  /* Serial helper actions */
  void toggleHiddenEdges();
  void toggleFlatShade();
  void toggleAutoOrbit();
  void resetCamera();

  /* Renders the active screen + 3D model into the 128x64 OLED framebuffer. */
  void render(Ssd1306Oled &oled, uint32_t now_ms);

  /* Exposed state for host tests */
  bool lodPending() const { return _lod_dirty; }
  int  editParamIndex() const { return _edt_param; }
  void setToast(const char *msg, uint32_t now_ms, uint32_t duration_ms = 1400UL);

private:
  /* Radial & step debouncing */
  bool     _x_snap_armed    = true;
  uint32_t _step_debounce_ms = 0;
  uint32_t _del_hold_start  = 0;
  int      _tree_scroll     = 0;

  /* Scrubber & Interactive LOD */
  int      _edt_param       = 0;
  bool     _lod_dirty       = false;
  uint32_t _lod_idle_ms     = 0;
  bool     _fine_lock       = false;
  float    _last_scrub_x    = 0.0f;

  /* 2D Sketch Plane state */
  float    _skt_cx          = 0.0f;
  float    _skt_cy          = 0.0f;
  float    _skt_pts[12][2]  = {};
  int      _skt_count       = 0;
  bool     _skt_menu_open   = false;

  /* Status toast + CDML save signal */
  char     _toast[20]       = "";
  uint32_t _toast_until_ms  = 0;
  bool     _cdml_requested  = false;

  void snapView(ViewSnap v);
  eng_mat4_t buildRotMatrix() const;
  eng_mat4_t buildMvpMatrix(int view_w, int view_h) const;

  void projectPoint3D(const oc::Vec3 &world_p, const eng_mat4_t &mvp,
                      int x_off, int y_off, int vw, int vh,
                      int &sx, int &sy) const;
  void drawDashedBox3D(Ssd1306Oled &oled, const oc::Aabb &box, const eng_mat4_t &mvp,
                       int x_off, int y_off, int vw, int vh, int period) const;
  void drawActiveAxisGuide(Ssd1306Oled &oled, const eng_mat4_t &mvp,
                           int x_off, int y_off, int vw, int vh) const;
  void drawTriad(Ssd1306Oled &oled, const eng_mat4_t &rot, int cx, int cy) const;

  void renderViewport3D(Ssd1306Oled &oled, int x_off, int y_off, int vw, int vh,
                        bool wire_proxy_only);
  void renderCamHud(Ssd1306Oled &oled, const eng_mat4_t &rot);
  void renderRadialMenu(Ssd1306Oled &oled, const JoyState &joy);
  void renderScrubBar(Ssd1306Oled &oled, bool xfm_mode);
  void renderTreeScreen(Ssd1306Oled &oled, const eng_mat4_t &mvp, uint32_t now_ms);
  void renderSketchScreen(Ssd1306Oled &oled, const JoyState &joy);

  void enterEditor(bool xfm_mode);
  void commitEditsAndReturn(UiScreen next_screen);
  void handleRadialRelease(int8_t dir8, uint32_t now_ms);

  JoyState _last_joy;
};
