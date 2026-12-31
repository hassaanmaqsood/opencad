#include <stdio.h>
#include <stdint.h>
#include "board_config.h"
#include "ui_cad.hpp"
#include "joy_input.hpp"
#include "ssd1306_oled.hpp"

static JoyInput        g_joy;
static CadUiController g_ui;
static Ssd1306Oled     g_oled;

#ifdef ARDUINO
#include <Arduino.h>

static uint32_t g_last_frame_us = 0;

static void emitSerialChunk(const char *chunk) {
  Serial.print(chunk);
}

static void printTelemetry() {
  Serial.printf("[opencad-edge] Kern=%s Nodes=%d Sel=#%d:%s V=%u T=%u E=%u openE=%lu Hid=%d Shd=%d\n",
                g_ui.scene.kernelTag(),
                g_ui.scene.node_count,
                g_ui.scene.selected + 1,
                g_ui.scene.nodeKindTag(g_ui.scene.selected),
                (unsigned)g_ui.mesh.vert_count,
                (unsigned)g_ui.mesh.tri_count,
                (unsigned)g_ui.mesh.edge_count,
                (unsigned long)g_ui.solid.countOpenEdges(),
                g_ui.show_hidden ? 1 : 0,
                g_ui.flat_shade  ? 1 : 0);
}

void setup() {
  Serial.begin(115200);
  delay(250);
  Serial.println("\n=== OpenCAD Edge | ESP32-C3 + KY-023 Joystick + a3drlib Tier-1 ===");
  Serial.printf("OLED I2C: SDA=GPIO%d SCL=GPIO%d Addr=0x%02X\n",
                OLED_SDA_PIN, OLED_SCL_PIN, OLED_I2C_ADDR);
  Serial.printf("KY-023: VRx=GPIO%d VRy=GPIO%d SW=GPIO%d (3.3V ONLY!)\n",
                JOY_VRX_PIN, JOY_VRY_PIN, JOY_SW_PIN);
  Serial.println("Serial keys: [h]=hidden [s]=shade [m]=kernel [t]=tree [o]=auto-orbit [r]=reset [e]=export CDML");

  g_oled.begin(OLED_SDA_PIN, OLED_SCL_PIN, OLED_I2C_ADDR, OLED_I2C_HZ);
  g_joy.begin(JOY_VRX_PIN, JOY_VRY_PIN, JOY_SW_PIN, BTN_SHIFT_PIN,
              JOY_INVERT_X != 0, JOY_INVERT_Y != 0,
              JOY_DEADZONE, JOY_HOLD_MS, JOY_DBLCLICK_MS);
  g_ui.init();
  printTelemetry();
  g_last_frame_us = micros();
}

void loop() {
  uint32_t now_ms = millis();
  uint32_t now_us = micros();
  uint32_t dt_us  = now_us - g_last_frame_us;
  g_last_frame_us = now_us;
  float dt_sec = (dt_us > 0) ? ((float)dt_us * 1e-6f) : 0.033f;
  if (dt_us > 0) {
    float inst_fps = 1000000.0f / (float)dt_us;
    g_ui.fps = (g_ui.fps <= 0.1f) ? inst_fps : (0.85f * g_ui.fps + 0.15f * inst_fps);
  }

  while (Serial.available() > 0) {
    int c = Serial.read();
    if (c == 'h' || c == 'H') {
      g_ui.toggleHiddenEdges();
      g_ui.setToast(g_ui.show_hidden ? "HID:ON" : "HID:OFF", now_ms);
      printTelemetry();
    } else if (c == 's' || c == 'S') {
      g_ui.toggleFlatShade();
      g_ui.setToast(g_ui.flat_shade ? "SHD:ON" : "OUTLINE", now_ms);
      printTelemetry();
    } else if (c == 'm' || c == 'M') {
      g_ui.scene.cycleKernelMode();
      g_ui.rebuildMesh();
      g_ui.setToast(g_ui.scene.kernelTag(), now_ms);
      printTelemetry();
    } else if (c == 'o' || c == 'O' || c == 'p' || c == 'P') {
      g_ui.toggleAutoOrbit();
      g_ui.setToast(g_ui.auto_orbit ? "ORB:AUTO" : "ORB:MAN", now_ms);
    } else if (c == 't' || c == 'T') {
      g_ui.screen = (g_ui.screen == SCR_TREE) ? SCR_CAM : SCR_TREE;
    } else if (c == 'r' || c == 'R') {
      g_ui.resetCamera();
    } else if (c == 'e' || c == 'E') {
      g_ui.scene.exportCdml(emitSerialChunk);
      g_ui.setToast("CDML SAVED", now_ms);
    }
  }

  JoyState js = g_joy.update(now_ms);
  if (g_ui.step(js, now_ms, dt_sec)) {
    g_ui.scene.exportCdml(emitSerialChunk);
  }

  g_ui.render(g_oled, now_ms);
  g_oled.display();
}

#else

int main() {
  g_joy.begin(0, 1, 10, -1, false, false, JOY_DEADZONE, JOY_HOLD_MS, JOY_DBLCLICK_MS);
  g_ui.init();
  JoyState js = g_joy.update(100);
  g_ui.step(js, 100, 0.033f);
  g_ui.render(g_oled, 100);
  printf("Native CAD UI smoke OK: Kern=%s Nodes=%d V=%u T=%u openE=%u\n",
         g_ui.scene.kernelTag(), g_ui.scene.node_count,
         (unsigned)g_ui.mesh.vert_count, (unsigned)g_ui.mesh.tri_count,
         (unsigned)g_ui.solid.countOpenEdges());
  return 0;
}

#endif
