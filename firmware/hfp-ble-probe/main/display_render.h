#pragma once

#include <stdbool.h>
#include <stdint.h>
#include "telemetry_core.h"
#include "power_core.h"

#define PROBE_LCD_WIDTH 135
#define PROBE_LCD_HEIGHT 240

typedef struct {
    uint8_t source, hfp_service, audio, ble_flags, ptt_phase;
    bool pairing, mic_active, joy_fault;
    bool gyro_enabled, gyro_ready, calibrating;
    probe_telemetry_t codex;
    probe_power_t power;
    uint32_t now_ms;
} probe_screen_state_t;

/* RGB565 in native byte order; the panel is configured little-endian. */
bool probe_screen_render(uint16_t *pixels, int y, int rows, const probe_screen_state_t *state);
