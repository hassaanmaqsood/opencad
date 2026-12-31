# OpenCAD Edge (`opencad-edge`)

Zero-heap embedded C++17 CAD engine (**B-Rep**, **Implicit R-function CSG**, **2D Sketch-to-Extrude**, and **CDML v1.0 Export**) running natively on an **HW-466AB ESP32-C3 SuperMini (`ESP32-C3FH4`)** with a **0.96" 128×64 I2C SSD1306 OLED** and a **KY-023 dual-axis analog joystick**.

By default, models render as **crisp Z-occluded CAD outline edges** (boundary, sharp crease, B-Rep face seams, and live view silhouettes), with dashed hidden edges and `4×4` Bayer shading available on toggle.

---

## Hardware & Pinout

> **3.3 V WARNING:** Power the KY-023 joystick from **`3V3`** — **NEVER `5V`**. ESP32-C3 GPIO pins are strictly `3.3 V` and not 5 V-tolerant. Use `ADC1` pins (`GPIO0`, `GPIO1`, `GPIO3`, `GPIO4`) for analog wipers; avoid `GPIO5` (ADC2) and `GPIO2` (boot strap).

| Component | Pin | ESP32-C3 SuperMini | Notes |
|---|---|---|---|
| **SSD1306 OLED** | `VCC` / `GND` | `3V3` / `GND` | 3.3 V power |
| **SSD1306 OLED** | `SDA` | `GPIO8` | Default user wiring (`-DOLED_SDA_PIN=...`) |
| **SSD1306 OLED** | `SCL` | `GPIO9` | Default user wiring (`-DOLED_SCL_PIN=...`) |
| **KY-023 Joystick** | `+5V` (VCC) / `GND` | **`3V3`** / `GND` | Must connect to `3V3` |
| **KY-023 Joystick** | `VRx` | `GPIO0` (`ADC1_CH0`) | Auto-calibrated on boot |
| **KY-023 Joystick** | `VRy` | `GPIO1` (`ADC1_CH1`) | Auto-calibrated on boot |
| **KY-023 Joystick** | `SW` | `GPIO10` | `INPUT_PULLUP`, active-LOW |
| *Optional Switch* | `SHIFT / BACK` | `GPIO3` or `GPIO4` | Set `-DBTN_SHIFT_PIN=3` to hold-to-Pan |

---

## 4-Gesture CAD Grammar

| Gesture | Behavior |
|---|---|
| **Free Stick (`VRx`/`VRy`)** | Cubic-curved analog Orbit / Pan / Zoom, 3-zone parameter velocity scrubbing, or 2D grid sketch cursor |
| **Short Click (`SW < 220 ms`)** | Cycles Camera sub-mode (`[ORB] → [PAN] → [ZOM]`), toggles node visibility in `TREE`, places point in `SKT`, or commits `EDT` |
| **Hold `SW` + Flick + Release** | Opens the 8-way **Chorded Marking Menu** over the frozen 3D mesh; release on any sector to execute |
| **Double Click `SW`** | Undoes last scene edit or exits back to `CAM` |

---

## 5-Screen Modal Interface

1. **`CAM` (Full-Bleed `128×64` Viewport):** Top-left `[ORB]`/`[PAN]`/`[ZOM]` badge + active node breadcrumb (`#2:CYL`), live 3D orientation triad, tri/FPS telemetry, and X-flick orthographic view snaps (`ISO → TOP → FRT → RGT`) while in `[ZOM]`.
2. **Chorded Marking Menu (`Hold SW`):**
   - **Cardinals (60° sectors):** `UP` `+ADD` (`BOX`/`CYL`/`SPH`/`TOR`/`SKT`/`TPMS`), `RIGHT` `OPS` (`UNION`/`DIFF`/`INT`/`FILLET`), `DOWN` `TREE`, `LEFT` `XFM`.
   - **Corners:** `UL` `UNDO`, `UR` `KERN` (`HYBR`/`BREP`/`IMPL`, Hidden Edges `HID0`/`HID1`, Bayer Shading `SHD0`/`SHD1`, Auto-Orbit), `DL` `VIEW` reset, `DR` `SAVE` (streams CDML v1.0 XML to Serial).
3. **`EDT` / `XFM` (Live Parameter Scrubber + Interactive LOD):** Scroll parameters with `Y`, scrub values across 3 velocity zones (`±0.1`, `±1.0`, `±5.0`) with `X` while rendering a fast wireframe proxy + 1px dashed axis guide; full OpenCAD tessellation commits automatically `140 ms` after returning stick to center.
4. **`TREE` (Split `46×64` Drawer + `82×64` Preview):** Browse nodes, press `RIGHT` to edit dimensions, hold `LEFT` (`0.5 s`) to delete, or short-click to toggle visibility with dotted wireframe highlight.
5. **`SKT` (2D Grid Sketcher):** Place snapped `1 mm` vertices on the `XY` plane and extrude closed polygons directly into parametric B-Rep `NODE_SKETCH` features.

---

## Serial Mirror Commands (`115200 baud`)

- `h`: Toggle dashed hidden edges
- `s`: Toggle Bayer `4×4` shading vs outline-only HLR
- `m`: Cycle kernel (`HYBR` / `BREP` / `IMPL`)
- `t`: Toggle Feature Tree (`TREE`)
- `o` / `p`: Toggle idle auto-orbit
- `r`: Reset camera to `ISO`
- `e`: Dump current scene as CDML v1.0 XML

---

## Build, Simulate & Flash

```bash
# Compile ESP32-C3 SuperMini firmware
pio run -e esp32c3_supermini

# Flash over USB-CDC
pio run -e esp32c3_supermini -t upload --upload-port /dev/ttyACM0

# Run native C++ simulation tests
pio run -e native
```
