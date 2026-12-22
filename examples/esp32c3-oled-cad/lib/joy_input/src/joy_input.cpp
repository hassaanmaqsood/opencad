#include "joy_input.hpp"
#include <math.h>

#ifdef ARDUINO
  #include <Arduino.h>
#endif

static inline float clampf(float v, float lo, float hi) {
  return (v < lo) ? lo : ((v > hi) ? hi : v);
}

void JoyInput::begin(int vrx_pin, int vry_pin, int sw_pin, int shift_pin,
                     bool invert_x, bool invert_y,
                     float deadzone, uint32_t hold_ms, uint32_t dblclick_ms) {
  _vrx_pin   = vrx_pin;
  _vry_pin   = vry_pin;
  _sw_pin    = sw_pin;
  _shift_pin = shift_pin;
  _inv_x     = invert_x;
  _inv_y     = invert_y;
  _deadzone  = deadzone;
  _hold_ms   = hold_ms;
  _dbl_ms    = dblclick_ms;

#ifdef ARDUINO
  analogReadResolution(12);
  analogSetAttenuation(ADC_11db);
  pinMode(_vrx_pin, INPUT);
  pinMode(_vry_pin, INPUT);
  pinMode(_sw_pin, INPUT_PULLUP);
  if (_shift_pin >= 0) pinMode(_shift_pin, INPUT_PULLUP);
  calibrate();
#else
  _cx = 2048.0f;
  _cy = 2048.0f;
#endif
}

void JoyInput::calibrate() {
#ifdef ARDUINO
  uint32_t sx = 0, sy = 0;
  for (int i = 0; i < 16; i++) {
    sx += (uint32_t)analogRead(_vrx_pin);
    sy += (uint32_t)analogRead(_vry_pin);
    delay(2);
  }
  _cx = (float)sx / 16.0f;
  _cy = (float)sy / 16.0f;
#endif
}

void JoyInput::injectState(float raw_x, float raw_y, bool sw_down, bool shift_down) {
  _has_inj   = true;
  _inj_x     = clampf(raw_x, -1.0f, 1.0f);
  _inj_y     = clampf(raw_y, -1.0f, 1.0f);
  _inj_sw    = sw_down;
  _inj_shift = shift_down;
}

int8_t JoyInput::classifyDir8(float rx, float ry, float r) {
  if (r < 0.40f) return -1;
  float deg = atan2f(rx, ry) * 57.2957795f; /* 0 = +Y (UP), +90 = +X (RIGHT) */
  if (deg < 0.0f) deg += 360.0f;

  /* 60-deg cardinal sectors, 30-deg corner diagonal sectors */
  if (deg >= 330.0f || deg < 30.0f) return 0; /* UP */
  if (deg <  60.0f) return 1;                 /* UR */
  if (deg < 120.0f) return 2;                 /* RIGHT */
  if (deg < 150.0f) return 3;                 /* DR */
  if (deg < 210.0f) return 4;                 /* DOWN */
  if (deg < 240.0f) return 5;                 /* DL */
  if (deg < 300.0f) return 6;                 /* LEFT */
  return 7;                                   /* UL */
}

JoyState JoyInput::update(uint32_t now_ms) {
  JoyState st;

  float rx = 0.0f, ry = 0.0f;
  bool sw_raw = false, sh_raw = false;

  if (_has_inj) {
    rx     = _inj_x;
    ry     = _inj_y;
    sw_raw = _inj_sw;
    sh_raw = _inj_shift;
  } else {
#ifdef ARDUINO
    int ax = analogRead(_vrx_pin);
    int ay = analogRead(_vry_pin);
    float pos_span_x = (4095.0f - _cx > 128.0f) ? (4095.0f - _cx) : 2048.0f;
    float neg_span_x = (_cx > 128.0f) ? _cx : 2048.0f;
    float pos_span_y = (4095.0f - _cy > 128.0f) ? (4095.0f - _cy) : 2048.0f;
    float neg_span_y = (_cy > 128.0f) ? _cy : 2048.0f;

    float dx = (float)ax - _cx;
    float dy = (float)ay - _cy;
    rx = clampf(dx / (dx >= 0.0f ? pos_span_x : neg_span_x), -1.0f, 1.0f);
    ry = clampf(dy / (dy >= 0.0f ? pos_span_y : neg_span_y), -1.0f, 1.0f);
    sw_raw = (digitalRead(_sw_pin) == LOW);
    if (_shift_pin >= 0) sh_raw = (digitalRead(_shift_pin) == LOW);
#endif
  }

  if (_inv_x) rx = -rx;
  if (_inv_y) ry = -ry;

  float r = sqrtf(rx * rx + ry * ry);
  float r_clamped = clampf(r, 0.0f, 1.0f);

  st.raw_x = rx;
  st.raw_y = ry;
  st.raw_r = r_clamped;
  st.dir8  = classifyDir8(rx, ry, r_clamped);

  if (r_clamped > _deadzone && r > 1e-6f) {
    float norm_r = (r_clamped - _deadzone) / (1.0f - _deadzone);
    float cub    = norm_r * norm_r * norm_r;
    st.mag = cub;
    st.x   = (rx / r) * cub;
    st.y   = (ry / r) * cub;
    _last_activity_ms = now_ms;
  }

  /* Debounce SW (20 ms) unless running host-injected synchronous steps */
  if (_has_inj) {
    _sw_debounced = sw_raw;
  } else {
    if (sw_raw != _raw_sw_prev) {
      _raw_sw_prev    = sw_raw;
      _sw_debounce_ms = now_ms;
    } else if (now_ms - _sw_debounce_ms >= 20UL) {
      _sw_debounced = sw_raw;
    }
  }

  bool now_down = _sw_debounced;

  if (now_down && !_prev_debounced) {
    _press_ms         = now_ms;
    _hold_active      = false;
    _last_activity_ms = now_ms;
  } else if (now_down && _prev_debounced) {
    if (!_hold_active && (now_ms - _press_ms >= _hold_ms)) {
      _hold_active   = true;
      _pending_click = false;
      st.event       = JOY_EVT_HOLD_START;
      _last_activity_ms = now_ms;
    }
  } else if (!now_down && _prev_debounced) {
    _last_activity_ms = now_ms;
    if (_hold_active) {
      _hold_active = false;
      st.held_dir8 = st.dir8;
      st.event     = JOY_EVT_HOLD_RELEASE;
    } else {
      if (_pending_click && (now_ms - _pending_ms <= _dbl_ms)) {
        _pending_click = false;
        st.event       = JOY_EVT_DOUBLE_CLICK;
      } else {
        _pending_click = true;
        _pending_ms    = now_ms;
      }
    }
  } else if (!now_down && _pending_click && (now_ms - _pending_ms > _dbl_ms)) {
    _pending_click = false;
    st.event       = JOY_EVT_SHORT_CLICK;
  }
  _prev_debounced = now_down;

  if (sh_raw && !_shift_prev) {
    _last_activity_ms = now_ms;
    if (st.event == JOY_EVT_NONE) st.event = JOY_EVT_SHIFT_CLICK;
  }
  _shift_prev = sh_raw;

  st.sw_down     = now_down;
  st.hold_active = _hold_active;
  st.shift_down  = sh_raw;
  return st;
}
