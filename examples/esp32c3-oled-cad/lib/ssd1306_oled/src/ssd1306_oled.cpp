#include "ssd1306_oled.hpp"
#include <string.h>

#ifdef ARDUINO
  #include <Wire.h>
#else
  #include <stdio.h>
#endif

/* Minimal uppercase + numeric 5x7 column-major glyphs (original hand-encoded). */
static void lookupGlyph5(char ch, uint8_t out[5]) {
  uint8_t g[5] = {0, 0, 0, 0, 0};
  if (ch >= 'a' && ch <= 'z') ch = (char)(ch - 'a' + 'A');

  switch (ch) {
    case ' ': break;
    case '0': g[0]=0x3E; g[1]=0x51; g[2]=0x49; g[3]=0x45; g[4]=0x3E; break;
    case '1': g[0]=0x00; g[1]=0x42; g[2]=0x7F; g[3]=0x40; g[4]=0x00; break;
    case '2': g[0]=0x42; g[1]=0x61; g[2]=0x51; g[3]=0x49; g[4]=0x46; break;
    case '3': g[0]=0x21; g[1]=0x41; g[2]=0x45; g[3]=0x4B; g[4]=0x31; break;
    case '4': g[0]=0x18; g[1]=0x14; g[2]=0x12; g[3]=0x7F; g[4]=0x10; break;
    case '5': g[0]=0x27; g[1]=0x45; g[2]=0x45; g[3]=0x45; g[4]=0x39; break;
    case '6': g[0]=0x3C; g[1]=0x4A; g[2]=0x49; g[3]=0x49; g[4]=0x30; break;
    case '7': g[0]=0x01; g[1]=0x71; g[2]=0x09; g[3]=0x05; g[4]=0x03; break;
    case '8': g[0]=0x36; g[1]=0x49; g[2]=0x49; g[3]=0x49; g[4]=0x36; break;
    case '9': g[0]=0x06; g[1]=0x49; g[2]=0x49; g[3]=0x29; g[4]=0x1E; break;

    case 'A': g[0]=0x7E; g[1]=0x11; g[2]=0x11; g[3]=0x11; g[4]=0x7E; break;
    case 'B': g[0]=0x7F; g[1]=0x49; g[2]=0x49; g[3]=0x49; g[4]=0x36; break;
    case 'C': g[0]=0x3E; g[1]=0x41; g[2]=0x41; g[3]=0x41; g[4]=0x22; break;
    case 'D': g[0]=0x7F; g[1]=0x41; g[2]=0x41; g[3]=0x22; g[4]=0x1C; break;
    case 'E': g[0]=0x7F; g[1]=0x49; g[2]=0x49; g[3]=0x49; g[4]=0x41; break;
    case 'F': g[0]=0x7F; g[1]=0x09; g[2]=0x09; g[3]=0x09; g[4]=0x01; break;
    case 'G': g[0]=0x3E; g[1]=0x41; g[2]=0x49; g[3]=0x49; g[4]=0x7A; break;
    case 'H': g[0]=0x7F; g[1]=0x08; g[2]=0x08; g[3]=0x08; g[4]=0x7F; break;
    case 'I': g[0]=0x00; g[1]=0x41; g[2]=0x7F; g[3]=0x41; g[4]=0x00; break;
    case 'J': g[0]=0x20; g[1]=0x40; g[2]=0x41; g[3]=0x3F; g[4]=0x01; break;
    case 'K': g[0]=0x7F; g[1]=0x08; g[2]=0x14; g[3]=0x22; g[4]=0x41; break;
    case 'L': g[0]=0x7F; g[1]=0x40; g[2]=0x40; g[3]=0x40; g[4]=0x40; break;
    case 'M': g[0]=0x7F; g[1]=0x02; g[2]=0x0C; g[3]=0x02; g[4]=0x7F; break;
    case 'N': g[0]=0x7F; g[1]=0x04; g[2]=0x08; g[3]=0x10; g[4]=0x7F; break;
    case 'O': g[0]=0x3E; g[1]=0x41; g[2]=0x41; g[3]=0x41; g[4]=0x3E; break;
    case 'P': g[0]=0x7F; g[1]=0x09; g[2]=0x09; g[3]=0x09; g[4]=0x06; break;
    case 'Q': g[0]=0x3E; g[1]=0x41; g[2]=0x51; g[3]=0x21; g[4]=0x5E; break;
    case 'R': g[0]=0x7F; g[1]=0x09; g[2]=0x19; g[3]=0x29; g[4]=0x46; break;
    case 'S': g[0]=0x46; g[1]=0x49; g[2]=0x49; g[3]=0x49; g[4]=0x31; break;
    case 'T': g[0]=0x01; g[1]=0x01; g[2]=0x7F; g[3]=0x01; g[4]=0x01; break;
    case 'U': g[0]=0x3F; g[1]=0x40; g[2]=0x40; g[3]=0x40; g[4]=0x3F; break;
    case 'V': g[0]=0x1F; g[1]=0x20; g[2]=0x40; g[3]=0x20; g[4]=0x1F; break;
    case 'W': g[0]=0x3F; g[1]=0x40; g[2]=0x38; g[3]=0x40; g[4]=0x3F; break;
    case 'X': g[0]=0x63; g[1]=0x14; g[2]=0x08; g[3]=0x14; g[4]=0x63; break;
    case 'Y': g[0]=0x07; g[1]=0x08; g[2]=0x70; g[3]=0x08; g[4]=0x07; break;
    case 'Z': g[0]=0x61; g[1]=0x51; g[2]=0x49; g[3]=0x45; g[4]=0x43; break;

    case '-': g[0]=0x08; g[1]=0x08; g[2]=0x08; g[3]=0x08; g[4]=0x08; break;
    case '+': g[0]=0x08; g[1]=0x08; g[2]=0x3E; g[3]=0x08; g[4]=0x08; break;
    case ':': g[0]=0x00; g[1]=0x36; g[2]=0x36; g[3]=0x00; g[4]=0x00; break;
    case '.': g[0]=0x00; g[1]=0x60; g[2]=0x60; g[3]=0x00; g[4]=0x00; break;
    case '/': g[0]=0x20; g[1]=0x10; g[2]=0x08; g[3]=0x04; g[4]=0x02; break;
    case '|': g[0]=0x00; g[1]=0x00; g[2]=0x7F; g[3]=0x00; g[4]=0x00; break;
    default:  g[0]=0x55; g[1]=0x2A; g[2]=0x55; g[3]=0x2A; g[4]=0x55; break;
  }
  memcpy(out, g, 5);
}

Ssd1306Oled::Ssd1306Oled() {
  clear(false);
}

void Ssd1306Oled::clear(bool on) {
  memset(fb, on ? 0xFF : 0x00, sizeof(fb));
}

void Ssd1306Oled::setPixel(int x, int y, bool on) {
  if (x < 0 || x >= kWidth || y < 0 || y >= kHeight) return;
  uint32_t idx = (uint32_t)((y >> 3) * kWidth + x);
  uint8_t bit = (uint8_t)(1u << (y & 7));
  if (on) fb[idx] |= bit;
  else    fb[idx] &= (uint8_t)~bit;
}

bool Ssd1306Oled::getPixel(int x, int y) const {
  if (x < 0 || x >= kWidth || y < 0 || y >= kHeight) return false;
  uint32_t idx = (uint32_t)((y >> 3) * kWidth + x);
  return (fb[idx] & (1u << (y & 7))) != 0;
}

void Ssd1306Oled::drawHLine(int x, int y, int w, bool on) {
  for (int i = 0; i < w; i++) setPixel(x + i, y, on);
}

void Ssd1306Oled::drawVLine(int x, int y, int h, bool on) {
  for (int i = 0; i < h; i++) setPixel(x, y + i, on);
}

void Ssd1306Oled::drawLine(int x0, int y0, int x1, int y1, bool on) {
  int dx = x1 - x0; if (dx < 0) dx = -dx;
  int dy = y1 - y0; if (dy < 0) dy = -dy;
  int sx = x0 < x1 ? 1 : -1;
  int sy = y0 < y1 ? 1 : -1;
  int err = dx - dy;
  int x = x0, y = y0;
  for (;;) {
    setPixel(x, y, on);
    if (x == x1 && y == y1) break;
    int e2 = 2 * err;
    if (e2 > -dy) { err -= dy; x += sx; }
    if (e2 <  dx) { err += dx; y += sy; }
  }
}

void Ssd1306Oled::drawDashedLine(int x0, int y0, int x1, int y1, bool on, int period) {
  if (period < 2) period = 2;
  int half = period / 2;
  int dx = x1 - x0; if (dx < 0) dx = -dx;
  int dy = y1 - y0; if (dy < 0) dy = -dy;
  int sx = x0 < x1 ? 1 : -1;
  int sy = y0 < y1 ? 1 : -1;
  int err = dx - dy;
  int x = x0, y = y0;
  for (int step = 0;; step++) {
    if ((step % period) < half) setPixel(x, y, on);
    if (x == x1 && y == y1) break;
    int e2 = 2 * err;
    if (e2 > -dy) { err -= dy; x += sx; }
    if (e2 <  dx) { err += dx; y += sy; }
  }
}

void Ssd1306Oled::drawCircle(int cx, int cy, int r, bool on) {
  if (r <= 0) { setPixel(cx, cy, on); return; }
  int x = r, y = 0, err = 1 - r;
  while (x >= y) {
    setPixel(cx + x, cy + y, on); setPixel(cx + y, cy + x, on);
    setPixel(cx - y, cy + x, on); setPixel(cx - x, cy + y, on);
    setPixel(cx - x, cy - y, on); setPixel(cx - y, cy - x, on);
    setPixel(cx + y, cy - x, on); setPixel(cx + x, cy - y, on);
    y++;
    if (err < 0) err += 2 * y + 1;
    else { x--; err += 2 * (y - x + 1); }
  }
}

void Ssd1306Oled::drawRect(int x, int y, int w, int h, bool on, bool fill) {
  if (w <= 0 || h <= 0) return;
  if (fill) {
    for (int j = 0; j < h; j++) drawHLine(x, y + j, w, on);
  } else {
    drawHLine(x, y, w, on);
    drawHLine(x, y + h - 1, w, on);
    drawVLine(x, y, h, on);
    drawVLine(x + w - 1, y, h, on);
  }
}

static void lookupGlyph3x5(char ch, uint8_t out[3]) {
  uint8_t g[3] = {0, 0, 0};
  if (ch >= 'a' && ch <= 'z') ch = (char)(ch - 'a' + 'A');
  switch (ch) {
    case ' ': break;
    case '0': g[0]=0x1F; g[1]=0x11; g[2]=0x1F; break;
    case '1': g[0]=0x12; g[1]=0x1F; g[2]=0x10; break;
    case '2': g[0]=0x1D; g[1]=0x15; g[2]=0x17; break;
    case '3': g[0]=0x15; g[1]=0x15; g[2]=0x1F; break;
    case '4': g[0]=0x07; g[1]=0x04; g[2]=0x1F; break;
    case '5': g[0]=0x17; g[1]=0x15; g[2]=0x1D; break;
    case '6': g[0]=0x1F; g[1]=0x15; g[2]=0x1D; break;
    case '7': g[0]=0x01; g[1]=0x01; g[2]=0x1F; break;
    case '8': g[0]=0x1F; g[1]=0x15; g[2]=0x1F; break;
    case '9': g[0]=0x17; g[1]=0x15; g[2]=0x1F; break;

    case 'A': g[0]=0x1E; g[1]=0x05; g[2]=0x1E; break;
    case 'B': g[0]=0x1F; g[1]=0x15; g[2]=0x0A; break;
    case 'C': g[0]=0x1F; g[1]=0x11; g[2]=0x11; break;
    case 'D': g[0]=0x1F; g[1]=0x11; g[2]=0x0E; break;
    case 'E': g[0]=0x1F; g[1]=0x15; g[2]=0x11; break;
    case 'F': g[0]=0x1F; g[1]=0x05; g[2]=0x01; break;
    case 'G': g[0]=0x1F; g[1]=0x11; g[2]=0x1D; break;
    case 'H': g[0]=0x1F; g[1]=0x04; g[2]=0x1F; break;
    case 'I': g[0]=0x11; g[1]=0x1F; g[2]=0x11; break;
    case 'J': g[0]=0x08; g[1]=0x10; g[2]=0x0F; break;
    case 'K': g[0]=0x1F; g[1]=0x04; g[2]=0x1B; break;
    case 'L': g[0]=0x1F; g[1]=0x10; g[2]=0x10; break;
    case 'M': g[0]=0x1F; g[1]=0x06; g[2]=0x1F; break;
    case 'N': g[0]=0x1F; g[1]=0x01; g[2]=0x1E; break;
    case 'O': g[0]=0x1F; g[1]=0x11; g[2]=0x1F; break;
    case 'P': g[0]=0x1F; g[1]=0x05; g[2]=0x07; break;
    case 'Q': g[0]=0x0E; g[1]=0x19; g[2]=0x1E; break;
    case 'R': g[0]=0x1F; g[1]=0x0D; g[2]=0x16; break;
    case 'S': g[0]=0x17; g[1]=0x15; g[2]=0x1D; break;
    case 'T': g[0]=0x01; g[1]=0x1F; g[2]=0x01; break;
    case 'U': g[0]=0x1F; g[1]=0x10; g[2]=0x1F; break;
    case 'V': g[0]=0x0F; g[1]=0x10; g[2]=0x0F; break;
    case 'W': g[0]=0x1F; g[1]=0x0C; g[2]=0x1F; break;
    case 'X': g[0]=0x1B; g[1]=0x04; g[2]=0x1B; break;
    case 'Y': g[0]=0x07; g[1]=0x1C; g[2]=0x07; break;
    case 'Z': g[0]=0x19; g[1]=0x15; g[2]=0x13; break;

    case '-': g[0]=0x04; g[1]=0x04; g[2]=0x04; break;
    case '+': g[0]=0x04; g[1]=0x0E; g[2]=0x04; break;
    case '*': g[0]=0x15; g[1]=0x0E; g[2]=0x15; break;
    case '.': g[0]=0x00; g[1]=0x10; g[2]=0x00; break;
    case ':': g[0]=0x00; g[1]=0x0A; g[2]=0x00; break;
    case '/': g[0]=0x18; g[1]=0x04; g[2]=0x03; break;
    case '#': g[0]=0x1F; g[1]=0x0A; g[2]=0x1F; break;
    case '>': g[0]=0x11; g[1]=0x0A; g[2]=0x04; break;
    case '<': g[0]=0x04; g[1]=0x0A; g[2]=0x11; break;
    case '^': g[0]=0x04; g[1]=0x02; g[2]=0x04; break;
    case '(': g[0]=0x0E; g[1]=0x11; g[2]=0x00; break;
    case ')': g[0]=0x00; g[1]=0x11; g[2]=0x0E; break;
    case '[': g[0]=0x1F; g[1]=0x11; g[2]=0x00; break;
    case ']': g[0]=0x00; g[1]=0x11; g[2]=0x1F; break;
    case '=': g[0]=0x0A; g[1]=0x0A; g[2]=0x0A; break;
    case '|': g[0]=0x00; g[1]=0x1F; g[2]=0x00; break;
    default:  g[0]=0x15; g[1]=0x0A; g[2]=0x15; break;
  }
  memcpy(out, g, 3);
}

void Ssd1306Oled::drawText5x7(int x, int y, const char *str, bool on) {
  if (!str) return;
  int cx = x;
  while (*str) {
    uint8_t cols[5];
    lookupGlyph5(*str++, cols);
    for (int i = 0; i < 5; i++) {
      uint8_t col = cols[i];
      for (int b = 0; b < 7; b++) {
        if (col & (1u << b)) setPixel(cx + i, y + b, on);
      }
    }
    cx += 6;
  }
}

void Ssd1306Oled::drawText3x5(int x, int y, const char *str, bool on) {
  if (!str) return;
  int cx = x;
  while (*str) {
    uint8_t cols[3];
    lookupGlyph3x5(*str++, cols);
    for (int i = 0; i < 3; i++) {
      uint8_t col = cols[i];
      for (int b = 0; b < 5; b++) {
        if (col & (1u << b)) setPixel(cx + i, y + b, on);
      }
    }
    cx += 4;
  }
}

void Ssd1306Oled::drawBadge3x5(int x, int y, const char *str, bool inverted) {
  if (!str) return;
  int len = (int)strlen(str);
  int w = len * 4 + 1;
  int h = 7;
  if (inverted) {
    drawRect(x, y, w, h, true, true);
    drawText3x5(x + 1, y + 1, str, false);
  } else {
    drawRect(x, y, w, h, false, true);
    drawText3x5(x + 1, y + 1, str, true);
  }
}

void Ssd1306Oled::drawPanel(int x, int y, int w, int h) {
  drawRect(x, y, w, h, false, true);
  drawRect(x, y, w, h, true, false);
}

void Ssd1306Oled::blitA3drTile(uint16_t tx, uint16_t ty, uint16_t w, uint16_t h,
                               const eng_t1_tile_t *tile, int x_offset, int y_offset, int flat_shade) {
  static const uint8_t bayer4[4][4] = {
    {  0,  8,  2, 10 },
    { 12,  4, 14,  6 },
    {  3, 11,  1,  9 },
    { 15,  7, 13,  5 }
  };

  int base_x = (int)(tx * ENG_T1_TILE) + x_offset;
  int base_y = (int)(ty * ENG_T1_TILE) + y_offset;

  for (uint16_t ly = 0; ly < h; ly++) {
    int sy = base_y + (int)ly;
    if (sy < 0 || sy >= kHeight) continue;
    for (uint16_t lx = 0; lx < w; lx++) {
      int sx = base_x + (int)lx;
      if (sx < 0 || sx >= kWidth) continue;

      uint16_t c = tile->color[ly * ENG_T1_TILE + lx];
      if (c == 0xFFFFu) {
        setPixel(sx, sy, false);
      } else if (c == 0x0000u) {
        /* Crisp 1-bit CAD edge ink (boundary, crease, B-Rep seam, silhouette, dashed hidden). */
        setPixel(sx, sy, true);
      } else if (flat_shade) {
        uint8_t g6 = (uint8_t)((c >> 5) & 0x3Fu);
        uint8_t thresh = (uint8_t)(1u + ((uint16_t)g6 * 10u) / 63u);
        bool lit = bayer4[sy & 3][sx & 3] < thresh;
        setPixel(sx, sy, lit);
      }
    }
  }
}

#ifdef ARDUINO

void Ssd1306Oled::sendCmd(uint8_t c) {
  Wire.beginTransmission(_addr);
  Wire.write((uint8_t)0x00);
  Wire.write(c);
  Wire.endTransmission();
}

bool Ssd1306Oled::begin(int sda_pin, int scl_pin, uint8_t i2c_addr, uint32_t clock_hz) {
  _addr = i2c_addr;
  Wire.begin(sda_pin, scl_pin);
  Wire.setClock(clock_hz);

  static const uint8_t init_seq[] = {
    0xAE,       /* Display OFF */
    0xD5, 0x80, /* Clock divide / oscillator */
    0xA8, 0x3F, /* Multiplex 1/64 */
    0xD3, 0x00, /* Display offset = 0 */
    0x40,       /* Start line = 0 */
    0x8D, 0x14, /* Enable internal charge pump */
    0x20, 0x00, /* Horizontal addressing mode */
    0xA1,       /* Segment remap */
    0xC8,       /* COM scan dec */
    0xDA, 0x12, /* COM pins config */
    0x81, 0xCF, /* Contrast */
    0xD9, 0xF1, /* Precharge period */
    0xDB, 0x40, /* VCOMH deselect level */
    0xA4,       /* Resume from GDDRAM */
    0xA6,       /* Normal display */
    0xAF        /* Display ON */
  };
  for (size_t i = 0; i < sizeof(init_seq); i++) sendCmd(init_seq[i]);
  clear(false);
  display();
  return true;
}

void Ssd1306Oled::display() {
  for (uint8_t page = 0; page < kPages; page++) {
    sendCmd((uint8_t)(0xB0u + page));
    sendCmd(0x00);
    sendCmd(0x10);

    const uint8_t *src = &fb[page * kWidth];
    /* Chunked 32-byte bursts stay comfortably within Wire TX buffer limits. */
    for (int off = 0; off < kWidth; off += 32) {
      Wire.beginTransmission(_addr);
      Wire.write((uint8_t)0x40);
      Wire.write(&src[off], 32);
      Wire.endTransmission();
    }
  }
}

#else

bool Ssd1306Oled::savePgm(const char *path) const {
  FILE *fp = fopen(path, "wb");
  if (!fp) return false;
  fprintf(fp, "P5\n%d %d\n255\n", kWidth, kHeight);
  for (int y = 0; y < kHeight; y++) {
    for (int x = 0; x < kWidth; x++) {
      uint8_t px = getPixel(x, y) ? 255 : 0;
      fputc(px, fp);
    }
  }
  fclose(fp);
  return true;
}

void Ssd1306Oled::printAscii() const {
  for (int y = 0; y < kHeight; y += 2) {
    for (int x = 0; x < kWidth; x++) {
      bool top = getPixel(x, y);
      bool bot = getPixel(x, y + 1);
      putchar((top && bot) ? '#' : (top ? '^' : (bot ? '_' : ' ')));
    }
    putchar('\n');
  }
}

#endif
