#pragma once

#include <stdint.h>

enum JoyEvent : uint8_t {
  JOY_EVT_NONE = 0,
  JOY_EVT_SHORT_CLICK,
  JOY_EVT_DOUBLE_CLICK,
  JOY_EVT_HOLD_START,
  JOY_EVT_HOLD_RELEASE,
  JOY_EVT_SHIFT_CLICK
};

struct JoyState {
  float    x          = 0.0f;  /* cubic-curved [-1..+1], +right */
  float    y          = 0.0f;  /* cubic-curved [-1..+1], +up */
  float    raw_x      = 0.0f;  /* normalized linear [-1..+1] */
  float    raw_y      = 0.0f;  /* normalized linear [-1..+1] */
  float    raw_r      = 0.0f;  /* radial throw [0..1] */
  float    mag        = 0.0f;  /* cubic radial throw [0..1] */
  int8_t   dir8       = -1;    /* -1=center, 0=U, 1=UR, 2=R, 3=DR, 4=D, 5=DL, 6=L, 7=UL */
  int8_t   held_dir8  = -1;    /* sector captured at HOLD_RELEASE */
  bool     sw_down    = false;
  bool     hold_active = false;
  bool     shift_down = false;
  JoyEvent event      = JOY_EVT_NONE;
};

class JoyInput {
public:
  void begin(int vrx_pin, int vry_pin, int sw_pin, int shift_pin = -1,
             bool invert_x = false, bool invert_y = false,
             float deadzone = 0.14f, uint32_t hold_ms = 220UL, uint32_t dblclick_ms = 260UL);

  void calibrate();

  /* Reads hardware ADC/GPIO on Arduino, or uses injected test values on host. */
  JoyState update(uint32_t now_ms);

  /* Host simulation injection helper. */
  void injectState(float raw_x, float raw_y, bool sw_down, bool shift_down = false);

  uint32_t lastActivityMs() const { return _last_activity_ms; }
  float centerX() const { return _cx; }
  float centerY() const { return _cy; }

private:
  int      _vrx_pin   = 0;
  int      _vry_pin   = 1;
  int      _sw_pin    = 10;
  int      _shift_pin = -1;
  bool     _inv_x     = false;
  bool     _inv_y     = false;
  float    _deadzone  = 0.14f;
  uint32_t _hold_ms   = 220UL;
  uint32_t _dbl_ms    = 260UL;

  float    _cx        = 2048.0f;
  float    _cy        = 2048.0f;
  bool     _has_inj   = false;
  float    _inj_x     = 0.0f;
  float    _inj_y     = 0.0f;
  bool     _inj_sw    = false;
  bool     _inj_shift = false;

  bool     _raw_sw_prev     = false;
  uint32_t _sw_debounce_ms  = 0;
  bool     _sw_debounced    = false;
  bool     _prev_debounced  = false;
  uint32_t _press_ms        = 0;
  bool     _hold_active     = false;
  bool     _pending_click   = false;
  uint32_t _pending_ms      = 0;
  bool     _shift_prev      = false;
  uint32_t _last_activity_ms = 0;

  static int8_t classifyDir8(float rx, float ry, float r);
};
