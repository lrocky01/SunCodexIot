#pragma once
#include <stdbool.h>
#include <stdint.h>

typedef struct {
    bool valid, charging, external_power;
    uint8_t percent;
    uint16_t millivolts, charge_raw, discharge_raw;
    uint32_t filtered_voltage_q8, at_ms;
} probe_power_t;

/* AXP192 00h/01h status and 78h..7dh ADC bytes. Read errors retain a
 * recent reading briefly; absent batteries and invalid ADC values do not. */
bool probe_power_sample(probe_power_t *state, const uint8_t status[2], const uint8_t adc[6], bool read_ok, uint32_t now_ms);
probe_power_t probe_power_visible(probe_power_t state, uint32_t now_ms);

#define PROBE_BACKLIGHT_MV 2600U
/* Use the accepted dim brightness from boot, including motion and recording. */
unsigned probe_backlight_target(uint32_t now_ms,uint32_t last_activity_ms,bool busy);

/* Match the existing Mac cursor dead zones; ADC jitter must not wake the screen. */
bool probe_motion_active(int8_t x,int8_t y,int8_t gx,int8_t gy,bool center_down);
