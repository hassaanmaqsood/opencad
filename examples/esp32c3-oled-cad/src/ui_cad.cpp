#include "ui_cad.hpp"
#include "board_config.h"
#include <math.h>
#include <stdio.h>
#include <string.h>

static inline float clampf(float v, float lo, float hi) {
  return (v < lo) ? lo : ((v > hi) ? hi : v);
}

static void renderTileAdapter(uint16_t tx, uint16_t ty, uint16_t w, uint16_t h,
                              const eng_t1_tile_t *tile, void *ctx) {
  struct AdapterCtx {
    Ssd1306Oled *oled;
    int x_off, y_off, flat_shade;
  };
  AdapterCtx *ac = (AdapterCtx *)ctx;
  ac->oled->blitA3drTile(tx, ty, w, h, tile, ac->x_off, ac->y_off, ac->flat_shade);
}

void CadUiController::init() {
  scene.initDefaultScene();
  screen      = SCR_CAM;
  cam_mode    = CAM_ORB;
  view_snap   = VIEW_ISO;
  flat_shade  = false;
  show_hidden = false;
  auto_orbit  = true;
  yaw         = 0.62f;
  pitch       = 0.56f;
  pan_x       = 0.0f;
  pan_y       = 0.0f;
  zoom        = 1.0f;
  _lod_dirty  = false;
  rebuildMesh();
}

bool CadUiController::rebuildMesh() {
  if (!scene.evaluate(solid)) return false;
  return solid.exportToA3dr(&mesh, 38.0f, true);
}

void CadUiController::setToast(const char *msg, uint32_t now_ms, uint32_t duration_ms) {
  snprintf(_toast, sizeof(_toast), "%s", msg ? msg : "");
  _toast_until_ms = now_ms + duration_ms;
}

void CadUiController::toggleHiddenEdges() { show_hidden = !show_hidden; }
void CadUiController::toggleFlatShade()   { flat_shade  = !flat_shade;  }
void CadUiController::toggleAutoOrbit()   { auto_orbit  = !auto_orbit;  }

void CadUiController::resetCamera() {
  pan_x = 0.0f;
  pan_y = 0.0f;
  zoom  = 1.0f;
  snapView(VIEW_ISO);
}

void CadUiController::snapView(ViewSnap v) {
  view_snap = v;
  switch (v) {
    case VIEW_ISO: yaw = 0.65f; pitch = 0.56f; break;
    case VIEW_TOP: yaw = 0.00f; pitch = 1.56f; break;
    case VIEW_FRT: yaw = 0.00f; pitch = 0.00f; break;
    case VIEW_RGT: yaw = 1.570796f; pitch = 0.00f; break;
  }
}

eng_mat4_t CadUiController::buildRotMatrix() const {
  eng_mat4_t rx = eng_mat4_rot_x(pitch);
  eng_mat4_t ry = eng_mat4_rot_y(yaw);
  return eng_mat4_mul(&rx, &ry);
}

eng_mat4_t CadUiController::buildMvpMatrix(int view_w, int view_h) const {
  eng_mat4_t rot    = buildRotMatrix();
  float aspect      = (float)view_w / (float)(view_h > 0 ? view_h : 1);
  float half_h      = 1.28f / (zoom > 0.1f ? zoom : 0.1f);
  float cx          = -pan_x;
  float cy          = -pan_y;
  eng_mat4_t ortho  = eng_mat4_ortho(cx - aspect * half_h, cx + aspect * half_h,
                                     cy - half_h, cy + half_h, -6.0f, 6.0f);
  return eng_mat4_mul(&ortho, &rot);
}

void CadUiController::projectPoint3D(const oc::Vec3 &world_p, const eng_mat4_t &mvp,
                                     int x_off, int y_off, int vw, int vh,
                                     int &sx, int &sy) const {
  oc::Vec3 np = (world_p - scene.norm_center) * scene.norm_scale;
  eng_vec3_t gp = eng_mat4_mul_point(&mvp, eng_vec3(eng_from_float(np.x),
                                                    eng_from_float(np.y),
                                                    eng_from_float(np.z)));
  int half_w = vw / 2;
  int half_h = vh / 2;
  sx = x_off + half_w + (int)(((int64_t)gp.x * half_w) >> 16);
  sy = y_off + half_h - (int)(((int64_t)gp.y * half_h) >> 16);
}

void CadUiController::drawDashedBox3D(Ssd1306Oled &oled, const oc::Aabb &box, const eng_mat4_t &mvp,
                                      int x_off, int y_off, int vw, int vh, int period) const {
  oc::Vec3 c[8] = {
    { box.min.x, box.min.y, box.min.z }, { box.max.x, box.min.y, box.min.z },
    { box.min.x, box.max.y, box.min.z }, { box.max.x, box.max.y, box.min.z },
    { box.min.x, box.min.y, box.max.z }, { box.max.x, box.min.y, box.max.z },
    { box.min.x, box.max.y, box.max.z }, { box.max.x, box.max.y, box.max.z },
  };
  int sx[8], sy[8];
  for (int i = 0; i < 8; i++) projectPoint3D(c[i], mvp, x_off, y_off, vw, vh, sx[i], sy[i]);

  static const uint8_t edges[12][2] = {
    {0,1}, {2,3}, {4,5}, {6,7},
    {0,2}, {1,3}, {4,6}, {5,7},
    {0,4}, {1,5}, {2,6}, {3,7}
  };
  for (int e = 0; e < 12; e++) {
    int a = edges[e][0], b = edges[e][1];
    if (period <= 1) oled.drawLine(sx[a], sy[a], sx[b], sy[b], true);
    else             oled.drawDashedLine(sx[a], sy[a], sx[b], sy[b], true, period);
  }
}

void CadUiController::drawActiveAxisGuide(Ssd1306Oled &oled, const eng_mat4_t &mvp,
                                          int x_off, int y_off, int vw, int vh) const {
  bool xfm_mode = (screen == SCR_XFM);
  int axis = scene.paramAxis(scene.selected, _edt_param, xfm_mode);
  if (axis < 0 || axis > 2) return;

  oc::Aabb nb = scene.nodeBounds(scene.selected);
  oc::Vec3 c  = nb.center();
  oc::Vec3 dir(axis == 0 ? 1.0f : 0.0f, axis == 1 ? 1.0f : 0.0f, axis == 2 ? 1.0f : 0.0f);
  oc::Vec3 sz = nb.size();
  float half = 0.65f * ((axis == 0 ? sz.x : (axis == 1 ? sz.y : sz.z))) + 4.0f;

  int x0, y0, x1, y1;
  projectPoint3D(c - dir * half, mvp, x_off, y_off, vw, vh, x0, y0);
  projectPoint3D(c + dir * half, mvp, x_off, y_off, vw, vh, x1, y1);
  oled.drawDashedLine(x0, y0, x1, y1, true, 4);
}

void CadUiController::drawTriad(Ssd1306Oled &oled, const eng_mat4_t &rot, int cx, int cy) const {
  const float len = 9.0f;
  eng_vec3_t axes[3] = {
    eng_vec3(ENG_ONE, 0, 0),
    eng_vec3(0, ENG_ONE, 0),
    eng_vec3(0, 0, ENG_ONE)
  };
  const char *lbl[3] = { "X", "Y", "Z" };
  for (int i = 0; i < 3; i++) {
    eng_vec3_t v = eng_mat4_mul_point(&rot, axes[i]);
    int ex = cx + (int)roundf(eng_to_float(v.x) * len);
    int ey = cy - (int)roundf(eng_to_float(v.y) * len);
    oled.drawLine(cx, cy, ex, ey, true);
    int lx = cx + (int)roundf(eng_to_float(v.x) * (len + 4.0f)) - 1;
    int ly = cy - (int)roundf(eng_to_float(v.y) * (len + 4.0f)) - 2;
    oled.drawText3x5(lx, ly, lbl[i], true);
  }
}

void CadUiController::enterEditor(bool xfm_mode) {
  scene.saveUndo();
  int p_dim = scene.paramCount(scene.selected, false);
  int p_xfm = scene.paramCount(scene.selected, true);
  if (xfm_mode && p_xfm > 0) {
    screen     = SCR_XFM;
    _edt_param = 0;
  } else if (p_dim > 0) {
    screen     = SCR_EDT;
    _edt_param = 0;
  } else {
    screen     = SCR_XFM;
    _edt_param = 0;
  }
  _lod_dirty    = false;
  _last_scrub_x = 0.0f;
}

void CadUiController::commitEditsAndReturn(UiScreen next_screen) {
  if (_lod_dirty) {
    rebuildMesh();
    _lod_dirty = false;
  }
  screen = next_screen;
}

void CadUiController::handleRadialRelease(int8_t dir8, uint32_t now_ms) {
  if (dir8 < 0) {
    screen = SCR_CAM;
    return;
  }

  if (screen == SCR_RADIAL_MAIN) {
    switch (dir8) {
      case 0: screen = SCR_RADIAL_ADD;  return; /* UP: +ADD */
      case 2: screen = SCR_RADIAL_OPS;  return; /* RIGHT: OPS */
      case 4: _del_hold_start = 0; screen = SCR_TREE; return; /* DOWN: TREE */
      case 6: enterEditor(true);        return; /* LEFT: XFM */
      case 7: /* UL: UNDO */
        if (scene.undo()) {
          rebuildMesh();
          setToast("UNDONE", now_ms);
        } else {
          setToast("NO UNDO", now_ms);
        }
        screen = SCR_CAM;
        return;
      case 1: screen = SCR_RADIAL_KERN; return; /* UR: KERN */
      case 5: /* DL: VIEW reset */
        resetCamera();
        setToast("VIEW FIT", now_ms);
        screen = SCR_CAM;
        return;
      case 3: /* DR: SAVE CDML */
        _cdml_requested = true;
        setToast("CDML SAVED", now_ms);
        screen = SCR_CAM;
        return;
    }
  } else if (screen == SCR_RADIAL_ADD) {
    oc::NodeKind k = oc::NODE_BOX;
    if (dir8 == 0) k = oc::NODE_BOX;
    else if (dir8 == 1 || dir8 == 2) k = oc::NODE_CYL;
    else if (dir8 == 3) k = oc::NODE_SPH;
    else if (dir8 == 4) {
      _skt_count     = 0;
      _skt_cx        = 0.0f;
      _skt_cy        = 0.0f;
      _skt_menu_open = false;
      screen         = SCR_SKT;
      return;
    }
    else if (dir8 == 5 || dir8 == 6) k = oc::NODE_TOR;
    else if (dir8 == 7) k = oc::NODE_TPMS;

    if (scene.addNode(k) >= 0) {
      rebuildMesh();
      setToast("ADDED", now_ms);
    } else {
      setToast("TREE FULL", now_ms);
    }
    screen = SCR_CAM;
  } else if (screen == SCR_RADIAL_OPS) {
    if      (dir8 == 0) scene.setSelectedOp(oc::OP_UNION);
    else if (dir8 == 2) scene.setSelectedOp(oc::OP_DIFF);
    else if (dir8 == 4) scene.setSelectedOp(oc::OP_INT);
    else if (dir8 == 6) scene.setSelectedOp(oc::OP_FILLET);
    rebuildMesh();
    screen = SCR_CAM;
  } else if (screen == SCR_RADIAL_KERN) {
    if      (dir8 == 0) { scene.cycleKernelMode(); rebuildMesh(); setToast(scene.kernelTag(), now_ms); }
    else if (dir8 == 2) { toggleHiddenEdges(); setToast(show_hidden ? "HID:ON" : "HID:OFF", now_ms); }
    else if (dir8 == 4) { toggleFlatShade();   setToast(flat_shade ? "SHD:ON" : "OUTLINE", now_ms); }
    else if (dir8 == 6) { toggleAutoOrbit();   setToast(auto_orbit ? "ORB:AUTO" : "ORB:MAN", now_ms); }
    screen = SCR_CAM;
  }
}

bool CadUiController::step(const JoyState &joy, uint32_t now_ms, float dt_sec) {
  _cdml_requested = false;
  _last_joy = joy;
  if (dt_sec <= 0.0f || dt_sec > 0.25f) dt_sec = 0.033f;

  /* 2D Sketch Plane has its own tight modal grammar */
  if (screen == SCR_SKT) {
    if (_skt_menu_open) {
      if (joy.event == JOY_EVT_HOLD_RELEASE || joy.event == JOY_EVT_SHORT_CLICK) {
        int8_t d = (joy.event == JOY_EVT_HOLD_RELEASE) ? joy.held_dir8 : joy.dir8;
        _skt_menu_open = false;
        if (d == 2 || d == 0) { /* RIGHT or UP: Extrude */
          if (_skt_count >= 3 && scene.addSketchNode(_skt_pts, _skt_count, 10.0f) >= 0) {
            rebuildMesh();
            setToast("EXTRUDED", now_ms);
          }
          screen = SCR_CAM;
        } else if (d == 4) { /* DOWN: Clear */
          _skt_count = 0;
        } else if (d == 6) { /* LEFT: Exit */
          screen = SCR_CAM;
        }
      }
      return false;
    }

    _skt_cx = clampf(_skt_cx + joy.x * 22.0f * dt_sec, -18.0f, 18.0f);
    _skt_cy = clampf(_skt_cy + joy.y * 16.0f * dt_sec, -10.0f, 10.0f);
    float gx = roundf(_skt_cx);
    float gy = roundf(_skt_cy);

    if (joy.event == JOY_EVT_SHORT_CLICK) {
      if (_skt_count >= 3) {
        float dx = gx - _skt_pts[0][0];
        float dy = gy - _skt_pts[0][1];
        if (dx * dx + dy * dy <= 4.0f) {
          if (scene.addSketchNode(_skt_pts, _skt_count, 10.0f) >= 0) {
            rebuildMesh();
            setToast("SKETCH OK", now_ms);
          }
          screen = SCR_CAM;
          return false;
        }
      }
      if (_skt_count < 12) {
        _skt_pts[_skt_count][0] = gx;
        _skt_pts[_skt_count][1] = gy;
        _skt_count++;
      }
    } else if (joy.event == JOY_EVT_HOLD_START) {
      _skt_menu_open = true;
    } else if (joy.event == JOY_EVT_DOUBLE_CLICK || joy.event == JOY_EVT_SHIFT_CLICK) {
      screen = SCR_CAM;
    }
    return false;
  }

  /* Global radial marking menu triggers */
  if (screen == SCR_RADIAL_MAIN || screen == SCR_RADIAL_ADD ||
      screen == SCR_RADIAL_OPS  || screen == SCR_RADIAL_KERN) {
    if (joy.event == JOY_EVT_HOLD_RELEASE) {
      handleRadialRelease(joy.held_dir8, now_ms);
    } else if (joy.event == JOY_EVT_SHORT_CLICK && screen != SCR_RADIAL_MAIN) {
      handleRadialRelease(joy.dir8, now_ms);
    } else if (joy.event == JOY_EVT_DOUBLE_CLICK || joy.event == JOY_EVT_SHIFT_CLICK) {
      screen = SCR_CAM;
    }
    return _cdml_requested;
  }

  /* Hold SW from any active modeling/inspection view opens Chorded Marking Menu */
  if (joy.event == JOY_EVT_HOLD_START) {
    if (screen == SCR_EDT || screen == SCR_XFM) commitEditsAndReturn(SCR_RADIAL_MAIN);
    else screen = SCR_RADIAL_MAIN;
    return false;
  }

  /* Screen 1: CAM */
  if (screen == SCR_CAM) {
    if (joy.event == JOY_EVT_SHORT_CLICK) {
      cam_mode = (CamMode)(((int)cam_mode + 1) % 3);
    } else if (joy.event == JOY_EVT_DOUBLE_CLICK) {
      if (scene.hasUndo()) {
        scene.undo();
        rebuildMesh();
        setToast("UNDONE", now_ms);
      } else {
        resetCamera();
        setToast("ISO FIT", now_ms);
      }
    }

    if (joy.shift_down) {
      /* External SHIFT held -> instant temporary PAN */
      pan_x = clampf(pan_x + joy.x * 1.6f * dt_sec, -2.5f, 2.5f);
      pan_y = clampf(pan_y + joy.y * 1.6f * dt_sec, -2.5f, 2.5f);
    } else if (cam_mode == CAM_ORB) {
      if (joy.raw_r > JOY_DEADZONE) {
        yaw   += joy.x * 3.2f * dt_sec;
        pitch  = clampf(pitch - joy.y * 2.4f * dt_sec, -1.56f, 1.56f);
      } else if (auto_orbit) {
        yaw += 1.0f * dt_sec;
      }
    } else if (cam_mode == CAM_PAN) {
      pan_x = clampf(pan_x + joy.x * 1.6f * dt_sec, -2.5f, 2.5f);
      pan_y = clampf(pan_y + joy.y * 1.6f * dt_sec, -2.5f, 2.5f);
    } else if (cam_mode == CAM_ZOM) {
      zoom = clampf(zoom * (1.0f + joy.y * 1.8f * dt_sec), 0.35f, 3.6f);
      if (fabsf(joy.raw_x) > 0.82f) {
        if (_x_snap_armed) {
          int dir = (joy.raw_x > 0.0f) ? 1 : 3;
          snapView((ViewSnap)(((int)view_snap + dir) % 4));
          _x_snap_armed = false;
        }
      } else {
        _x_snap_armed = true;
      }
    }
    return false;
  }

  /* Screen 3: EDT / XFM */
  if (screen == SCR_EDT || screen == SCR_XFM) {
    bool xfm_mode = (screen == SCR_XFM);
    int pcount = scene.paramCount(scene.selected, xfm_mode);
    if (_edt_param >= pcount) _edt_param = 0;

    /* Vertical axis: step between parameters with debounce */
    if (fabsf(joy.raw_y) > 0.55f && fabsf(joy.raw_x) < 0.45f) {
      if (now_ms - _step_debounce_ms >= 180UL) {
        int dir = (joy.raw_y > 0.0f) ? -1 : 1;
        if (pcount > 0) _edt_param = (_edt_param + dir + pcount) % pcount;
        _step_debounce_ms = now_ms;
      }
    }

    /* Horizontal axis: 3-zone velocity scrubbing */
    _last_scrub_x = joy.raw_x;
    float ax = fabsf(joy.raw_x);
    if (ax > JOY_DEADZONE && fabsf(joy.raw_y) < 0.55f) {
      float *pv = scene.paramValuePtr(scene.selected, _edt_param, xfm_mode);
      if (pv) {
        float min_v, max_v;
        scene.paramRange(scene.selected, _edt_param, xfm_mode, min_v, max_v);
        float rate_mm_s = (ax < 0.50f) ? 2.5f : ((ax < 0.85f) ? 12.0f : 36.0f);
        if (_fine_lock) rate_mm_s *= 0.2f;
        float sgn = (joy.raw_x > 0.0f) ? 1.0f : -1.0f;
        *pv = clampf(*pv + sgn * rate_mm_s * dt_sec, min_v, max_v);
        _lod_dirty   = true;
        _lod_idle_ms = now_ms;
      }
    } else if (_lod_dirty && (now_ms - _lod_idle_ms >= LOD_COMMIT_MS)) {
      rebuildMesh();
      _lod_dirty = false;
    }

    if (joy.event == JOY_EVT_SHORT_CLICK) {
      commitEditsAndReturn(SCR_CAM);
    } else if (joy.event == JOY_EVT_DOUBLE_CLICK || joy.event == JOY_EVT_SHIFT_CLICK) {
      scene.undo();
      rebuildMesh();
      _lod_dirty = false;
      setToast("REVERTED", now_ms);
      screen = SCR_CAM;
    }
    return false;
  }

  /* Screen 4: TREE */
  if (screen == SCR_TREE) {
    if (fabsf(joy.raw_y) > 0.55f && fabsf(joy.raw_x) < 0.45f) {
      if (now_ms - _step_debounce_ms >= 180UL && scene.node_count > 0) {
        int dir = (joy.raw_y > 0.0f) ? -1 : 1;
        scene.selected = (scene.selected + dir + scene.node_count) % scene.node_count;
        if (scene.selected < _tree_scroll) _tree_scroll = scene.selected;
        if (scene.selected >= _tree_scroll + 4) _tree_scroll = scene.selected - 3;
        _step_debounce_ms = now_ms;
      }
    }

    if (joy.raw_x > 0.65f) {
      enterEditor(false); /* Jump straight into EDT for highlighted node */
      return false;
    }

    if (joy.raw_x < -0.65f) {
      if (_del_hold_start == 0) _del_hold_start = now_ms;
      else if (now_ms - _del_hold_start >= 500UL) {
        _del_hold_start = 0;
        if (scene.deleteSelected()) {
          rebuildMesh();
          setToast("DELETED", now_ms);
        }
      }
    } else {
      _del_hold_start = 0;
    }

    if (joy.event == JOY_EVT_SHORT_CLICK) {
      scene.saveUndo();
      scene.nodes[scene.selected].visible = !scene.nodes[scene.selected].visible;
      rebuildMesh();
    } else if (joy.event == JOY_EVT_DOUBLE_CLICK || joy.event == JOY_EVT_SHIFT_CLICK) {
      screen = SCR_CAM;
    }
    return false;
  }

  return _cdml_requested;
}

void CadUiController::renderViewport3D(Ssd1306Oled &oled, int x_off, int y_off,
                                       int vw, int vh, bool wire_proxy_only) {
  eng_mat4_t rot = buildRotMatrix();
  eng_mat4_t mvp = buildMvpMatrix(vw, vh);

  if (wire_proxy_only) {
    for (int i = 0; i < scene.node_count; i++) {
      if (!scene.nodes[i].visible) continue;
      int period = (i == scene.selected) ? 1 : 4;
      drawDashedBox3D(oled, scene.nodeBounds(i), mvp, x_off, y_off, vw, vh, period);
    }
    return;
  }

  eng_vec3_t view_obj = eng_vec3(rot.m[8], rot.m[9], rot.m[10]);
  eng_mesh_classify_silhouettes(&mesh, eng_vec3(0, 0, 0), 1, view_obj);
  eng_t1_project(&mesh, &mvp, (uint16_t)vw, (uint16_t)vh, sv);

  struct { Ssd1306Oled *oled; int x_off, y_off, flat_shade; } ctx{
    &oled, x_off, y_off, flat_shade ? 1 : 0
  };
  const uint8_t edge_mask = (uint8_t)(ENG_EDGE_BOUNDARY | ENG_EDGE_CREASE |
                                      ENG_EDGE_BREP_EXPLICIT | ENG_EDGE_SILHOUETTE);
  eng_t1_render_frame_ex(&mesh, sv, (uint16_t)vw, (uint16_t)vh,
                         &rot, flat_shade ? 1 : 0, edge_mask,
                         show_hidden ? 1 : 0, renderTileAdapter, &ctx);
}

void CadUiController::renderCamHud(Ssd1306Oled &oled, const eng_mat4_t &rot) {
  const char *cam_tag = (cam_mode == CAM_ORB) ? "ORB" : (cam_mode == CAM_PAN ? "PAN" : "ZOM");
  oled.drawBadge3x5(1, 1, cam_tag, true);

  char crumb[32];
  snprintf(crumb, sizeof(crumb), "#%d:%s", scene.selected + 1, scene.nodeKindTag(scene.selected));
  oled.drawText3x5(16, 2, crumb, true);

  for (int i = 0; i < 3; i++) {
    int dx = 2 + i * 5;
    if (i == (int)cam_mode) oled.drawRect(dx, 9, 2, 2, true, true);
    else                    oled.setPixel(dx, 10, true);
  }

  char right_top[24];
  snprintf(right_top, sizeof(right_top), "%uT", (unsigned)mesh.tri_count);
  oled.drawText3x5(OLED_WIDTH - (int)strlen(right_top) * 4 - 1, 1, right_top, true);

  char fps_txt[24];
  snprintf(fps_txt, sizeof(fps_txt), "%dF", (int)(fps + 0.5f));
  oled.drawText3x5(OLED_WIDTH - (int)strlen(fps_txt) * 4 - 1, 8, fps_txt, true);

  drawTriad(oled, rot, 11, 51);

  if (cam_mode == CAM_ZOM) {
    static const char *vtags[4] = { "ISO", "TOP", "FRT", "RGT" };
    oled.drawText3x5(1, 35, vtags[(int)view_snap], true);
  }

  const char *nxt = (cam_mode == CAM_ORB) ? "[O]PAN" : (cam_mode == CAM_PAN ? "[O]ZOM" : "[O]ORB");
  oled.drawText3x5(103, 52, nxt, true);
  oled.drawText3x5(103, 58, "* MENU", true);
}

void CadUiController::renderRadialMenu(Ssd1306Oled &oled, const JoyState &joy) {
  int8_t active = joy.dir8;

  /* Crosshair stems */
  oled.drawVLine(64, 14, 10, true);
  oled.drawVLine(64, 40, 10, true);
  oled.drawHLine(37, 32, 18, true);
  oled.drawHLine(73, 32, 18, true);

  /* Center hub + analog throw dot */
  oled.drawPanel(58, 26, 13, 13);
  oled.drawCircle(64, 32, 5, true);
  int jx = 64 + (int)roundf(joy.raw_x * 4.0f);
  int jy = 32 - (int)roundf(joy.raw_y * 4.0f);
  oled.drawRect(jx - 1, jy - 1, 3, 3, true, true);

  const char *c_up = "+ADD", *c_rt = "OPS", *c_dn = "TREE", *c_lt = "XFM";
  const char *ul = "UNDO", *ur = "KERN", *dl = "VIEW", *dr = "SAVE";
  if (screen == SCR_RADIAL_ADD) {
    c_up = "BOX"; c_rt = "CYL"; c_dn = "SKT"; c_lt = "TOR";
    ul = "TPMS"; ur = "CYL"; dl = "TOR"; dr = "SPH";
  } else if (screen == SCR_RADIAL_OPS) {
    c_up = "UNIN"; c_rt = "DIFF"; c_dn = "INT"; c_lt = "FILT";
    ul = ""; ur = ""; dl = ""; dr = "";
  } else if (screen == SCR_RADIAL_KERN) {
    c_up = scene.kernelTag();
    c_rt = show_hidden ? "HID1" : "HID0";
    c_dn = flat_shade ? "SHD1" : "SHD0";
    c_lt = auto_orbit ? "ORB1" : "ORB0";
    ul = ""; ur = ""; dl = ""; dr = "";
  }

  auto boxItem = [&](int x, int y, const char *txt, int8_t sec) {
    if (!txt || !txt[0]) return;
    int bw = (int)strlen(txt) * 4 + 3;
    int bh = 9;
    bool sel = (active == sec);
    oled.drawRect(x - 1, y - 1, bw, bh, sel, true);
    if (!sel) {
      oled.drawRect(x - 1, y - 1, bw, bh, true, false);
    }
    oled.drawText3x5(x + 1, y + 1, txt, !sel);
  };

  boxItem(54, 4,  c_up, 0);
  boxItem(95, 29, c_rt, 2);
  boxItem(54, 53, c_dn, 4);
  boxItem(14, 29, c_lt, 6);

  boxItem(2,   2,  ul, 7);
  boxItem(107, 2,  ur, 1);
  boxItem(2,   54, dl, 5);
  boxItem(107, 54, dr, 3);
}

void CadUiController::renderScrubBar(Ssd1306Oled &oled, bool xfm_mode) {
  int pcount = scene.paramCount(scene.selected, xfm_mode);
  if (pcount <= 0) return;

  oled.drawRect(0, 48, 128, 16, false, true);
  oled.drawHLine(0, 48, 128, true);

  const char *pname = scene.paramName(scene.selected, _edt_param, xfm_mode);
  float *pval = scene.paramValuePtr(scene.selected, _edt_param, xfm_mode);
  float val = pval ? *pval : 0.0f;

  oled.drawBadge3x5(2, 50, pname, true);

  char buf[40];
  snprintf(buf, sizeof(buf), "%.1f", val);
  oled.drawText3x5(22, 51, buf, true);

  /* Live velocity meter <===*===> */
  oled.drawHLine(52, 53, 44, true);
  oled.drawVLine(74, 51, 5, true);
  int mdot = 74 + (int)roundf(_last_scrub_x * 19.0f);
  oled.drawRect(mdot - 1, 51, 3, 5, true, true);

  snprintf(buf, sizeof(buf), "%d/%d", _edt_param + 1, pcount);
  oled.drawText3x5(111, 51, buf, true);

  /* Next parameter preview on second row */
  int nxt = (_edt_param + 1) % pcount;
  const char *nname = scene.paramName(scene.selected, nxt, xfm_mode);
  float *nval = scene.paramValuePtr(scene.selected, nxt, xfm_mode);
  snprintf(buf, sizeof(buf), "V %-3s %.1fMM", nname, nval ? *nval : 0.0f);
  oled.drawText3x5(2, 58, buf, true);
  oled.drawText3x5(96, 58, _lod_dirty ? "LOD.." : "[O]OK", true);
}

void CadUiController::renderTreeScreen(Ssd1306Oled &oled, const eng_mat4_t &mvp, uint32_t now_ms) {
  /* Right 82x64 3D pane */
  renderViewport3D(oled, 46, 0, 82, 64, false);
  drawDashedBox3D(oled, scene.nodeBounds(scene.selected), mvp, 46, 0, 82, 64, 4);

  /* Left 46x64 Feature Tree drawer */
  oled.drawRect(0, 0, 46, 64, false, true);
  oled.drawVLine(45, 0, 64, true);
  oled.drawText3x5(2, 1, "TREE", true);
  oled.drawHLine(0, 7, 45, true);

  for (int row = 0; row < 4; row++) {
    int idx = _tree_scroll + row;
    if (idx >= scene.node_count) break;
    int ry = 10 + row * 9;
    char line[32];
    snprintf(line, sizeof(line), "%d%s%s", idx + 1,
             scene.opTag(scene.nodes[idx].op), scene.nodeKindTag(idx));
    if (!scene.nodes[idx].visible) {
      strcat(line, "*");
    }
    if (idx == scene.selected) {
      oled.drawRect(1, ry - 1, 43, 7, true, true);
      oled.drawText3x5(2, ry, line, false);
    } else {
      oled.drawText3x5(2, ry, line, true);
    }
  }

  oled.drawHLine(0, 48, 45, true);
  oled.drawText3x5(2, 50, "<DEL >EDT", true);
  if (_del_hold_start > 0) {
    int prog = (int)(((now_ms - _del_hold_start) * 40UL) / 500UL);
    if (prog > 40) prog = 40;
    oled.drawRect(2, 57, prog, 4, true, true);
  } else {
    oled.drawText3x5(2, 57, "[O]VIS", true);
  }

  oled.drawBadge3x5(48, 1, scene.kernelTag(), true);
  char tcnt[24];
  snprintf(tcnt, sizeof(tcnt), "%uT", (unsigned)mesh.tri_count);
  oled.drawText3x5(127 - (int)strlen(tcnt) * 4, 2, tcnt, true);
  oled.drawText3x5(86, 58, "* MENU", true);
}

void CadUiController::renderSketchScreen(Ssd1306Oled &oled, const JoyState &joy) {
  oled.drawBadge3x5(1, 1, "SKT", true);
  char hdr[40];
  snprintf(hdr, sizeof(hdr), "X:%3d Y:%3d", (int)roundf(_skt_cx), (int)roundf(_skt_cy));
  oled.drawText3x5(76, 2, hdr, true);
  oled.drawHLine(0, 8, 128, true);

  /* Grid dots every 2 mm inside [-20..+20] x [-10..+10] -> [0..127] x [9..55] */
  auto toSx = [](float x) -> int { return 64 + (int)roundf(x * 3.0f); };
  auto toSy = [](float y) -> int { return 32 - (int)roundf(y * 2.0f); };

  for (int gx = -18; gx <= 18; gx += 4) {
    for (int gy = -8; gy <= 8; gy += 4) {
      oled.setPixel(toSx((float)gx), toSy((float)gy), true);
    }
  }

  for (int i = 0; i < _skt_count; i++) {
    int x0 = toSx(_skt_pts[i][0]), y0 = toSy(_skt_pts[i][1]);
    oled.drawRect(x0 - 1, y0 - 1, 3, 3, true, true);
    if (i > 0) {
      oled.drawLine(toSx(_skt_pts[i - 1][0]), toSy(_skt_pts[i - 1][1]), x0, y0, true);
    }
  }

  float cgx = roundf(_skt_cx), cgy = roundf(_skt_cy);
  int cx = toSx(cgx), cy = toSy(cgy);
  if (_skt_count > 0) {
    oled.drawDashedLine(toSx(_skt_pts[_skt_count - 1][0]),
                        toSy(_skt_pts[_skt_count - 1][1]), cx, cy, true, 4);
  }
  oled.drawHLine(cx - 2, cy, 5, true);
  oled.drawVLine(cx, cy - 2, 5, true);

  oled.drawHLine(0, 56, 128, true);
  if (_skt_menu_open) {
    oled.drawBadge3x5(2, 58, ">EXT", joy.dir8 == 2 || joy.dir8 == 0);
    oled.drawBadge3x5(26, 58, "VCLR", joy.dir8 == 4);
    oled.drawBadge3x5(50, 58, "<ESC", joy.dir8 == 6);
  } else {
    oled.drawBadge3x5(2, 58, "LIN", true);
    oled.drawText3x5(20, 58, "EXT", true);
    snprintf(hdr, sizeof(hdr), "P:%d [O]PT *MNU", _skt_count);
    oled.drawText3x5(66, 58, hdr, true);
  }
}

void CadUiController::render(Ssd1306Oled &oled, uint32_t now_ms) {
  oled.clear(false);

  eng_mat4_t rot = buildRotMatrix();

  if (screen == SCR_SKT) {
    renderSketchScreen(oled, _last_joy);
  } else if (screen == SCR_TREE) {
    eng_mat4_t mvp_tree = buildMvpMatrix(82, 64);
    renderTreeScreen(oled, mvp_tree, now_ms);
  } else if (screen == SCR_EDT || screen == SCR_XFM) {
    renderViewport3D(oled, 0, 0, 128, 48, _lod_dirty);
    eng_mat4_t mvp_edt = buildMvpMatrix(128, 48);
    drawActiveAxisGuide(oled, mvp_edt, 0, 0, 128, 48);
    oled.drawBadge3x5(1, 1, (screen == SCR_XFM) ? "XFM" : "EDT", true);
    char hdr[32];
    snprintf(hdr, sizeof(hdr), "#%d:%s", scene.selected + 1, scene.nodeKindTag(scene.selected));
    oled.drawText3x5(16, 2, hdr, true);
    renderScrubBar(oled, screen == SCR_XFM);
  } else {
    renderViewport3D(oled, 0, 0, 128, 64, false);
    if (screen == SCR_CAM) {
      renderCamHud(oled, rot);
    } else {
      renderRadialMenu(oled, _last_joy);
    }
  }

  if (_toast[0] != '\0' && (int32_t)(_toast_until_ms - now_ms) > 0) {
    oled.drawBadge3x5(40, 11, _toast, true);
  } else {
    _toast[0] = '\0';
  }
}
