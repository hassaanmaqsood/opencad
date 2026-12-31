#pragma once

/* HW-466AB ESP32-C3 SuperMini (ESP32-C3FH4) + 0.96" I2C SSD1306 128x64 OLED + KY-023 Joystick
 *
 * IMPORTANT 3.3V HARDWARE WARNING:
 *   Power the KY-023 module from 3V3 (NEVER 5V)! ESP32-C3 GPIO pins are strictly 3.3V and NOT
 *   5V-tolerant. Wire VRx/VRy ONLY to ADC1 pins (GPIO0, GPIO1, GPIO3, GPIO4) -- never GPIO5 (ADC2)
 *   or GPIO2 (boot strap).
 */

#define OLED_WIDTH       128
#define OLED_HEIGHT      64

/* Default user wiring: Pin 8 = SDA, Pin 9 = SCL (overridable via build flags). */
#ifndef OLED_SDA_PIN
#define OLED_SDA_PIN     8
#endif

#ifndef OLED_SCL_PIN
#define OLED_SCL_PIN     9
#endif

#ifndef OLED_I2C_ADDR
#define OLED_I2C_ADDR    0x3C
#endif

#ifndef OLED_I2C_HZ
#define OLED_I2C_HZ      400000UL
#endif

/* KY-023 Dual-Axis Analog Joystick defaults (ADC1 + GPIO10 INPUT_PULLUP) */
#ifndef JOY_VRX_PIN
#define JOY_VRX_PIN      0   /* ADC1_CH0 */
#endif

#ifndef JOY_VRY_PIN
#define JOY_VRY_PIN      1   /* ADC1_CH1 */
#endif

#ifndef JOY_SW_PIN
#define JOY_SW_PIN       10  /* Free digital GPIO, active-LOW INPUT_PULLUP */
#endif

#ifndef BTN_SHIFT_PIN
#define BTN_SHIFT_PIN    -1  /* Optional dedicated BACK/SHIFT switch (e.g. GPIO3 or GPIO4) */
#endif

#ifndef JOY_INVERT_X
#define JOY_INVERT_X     0
#endif

#ifndef JOY_INVERT_Y
#define JOY_INVERT_Y     0
#endif

#define JOY_DEADZONE     0.14f
#define JOY_HOLD_MS      220UL
#define JOY_DBLCLICK_MS  260UL
#define LOD_COMMIT_MS    140UL
