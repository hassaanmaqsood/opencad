#pragma once

#include <stdint.h>
#include "eng_tier1.h"

class Ssd1306Oled {
public:
  static constexpr int kWidth  = 128;
  static constexpr int kHeight = 64;
  static constexpr int kPages  = 8;

  uint8_t fb[kWidth * kPages];

  Ssd1306Oled();

  void clear(bool on = false);
  void setPixel(int x, int y, bool on);
  bool getPixel(int x, int y) const;

  void drawHLine(int x, int y, int w, bool on);
  void drawVLine(int x, int y, int h, bool on);
  void drawLine(int x0, int y0, int x1, int y1, bool on = true);
  void drawDashedLine(int x0, int y0, int x1, int y1, bool on = true, int period = 4);
  void drawCircle(int cx, int cy, int r, bool on = true);
  void drawRect(int x, int y, int w, int h, bool on, bool fill = false);

  void drawText5x7(int x, int y, const char *str, bool on = true);
  void drawText3x5(int x, int y, const char *str, bool on = true);
  void drawBadge3x5(int x, int y, const char *str, bool inverted = true);
  void drawPanel(int x, int y, int w, int h);

  /* Adapter for a3drlib eng_t1_render_frame_ex() with x_offset/y_offset viewport placement. */
  void blitA3drTile(uint16_t tx, uint16_t ty, uint16_t w, uint16_t h,
                    const eng_t1_tile_t *tile, int x_offset, int y_offset, int flat_shade);

#ifdef ARDUINO
  bool begin(int sda_pin, int scl_pin, uint8_t i2c_addr = 0x3C, uint32_t clock_hz = 400000UL);
  void display();
#else
  bool savePgm(const char *path) const;
  void printAscii() const;
#endif

private:
  uint8_t _addr = 0x3C;
#ifdef ARDUINO
  void sendCmd(uint8_t c);
#endif
};
