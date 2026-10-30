#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include "esp_err.h"
#include "telemetry_core.h"

#define PROBE_NAME "StickC-Codex-Probe"
#define PROBE_VERSION "0.10.1-dev1"
#define PROBE_STATUS_SIZE 20
#define PROBE_FLAG_TONE_ONLY (1U << 5)
#define PROBE_FLAG_MUX (1U << 6)
#define PROBE_FLAG_JOY_FAULT (1U << 7)

typedef enum { SOURCE_MUTE = 0, SOURCE_MIC = 1, SOURCE_TONE = 2 } probe_source_t;
typedef struct {
    probe_source_t source;
    bool mic_active;
    uint16_t peak;
    uint32_t underruns;
    uint32_t dropped_samples;
    uint32_t read_errors;
} probe_audio_stats_t;
typedef struct { uint8_t service, audio; } probe_hfp_stats_t;
typedef struct {
    bool ready, paused, fault;
    int16_t x, y;
    uint8_t button;
    uint32_t polls, errors, resumes;
} probe_joy_stats_t;

/* All hardware functions below are owned by the capture task. */
esp_err_t probe_joy_init(void);
esp_err_t probe_joy_pause(void);
esp_err_t probe_joy_resume(void);
void probe_joy_poll(void);
probe_joy_stats_t probe_joy_stats(void);

esp_err_t probe_audio_init(void);
esp_err_t probe_audio_set_source(probe_source_t source);
void probe_audio_set_link(bool connected, unsigned rate);
probe_audio_stats_t probe_audio_stats(void);

esp_err_t probe_hfp_init(void);
probe_hfp_stats_t probe_hfp_stats(void);
esp_err_t probe_hfp_request_audio(bool connect);
esp_err_t probe_hfp_connect(const uint8_t address[6]);
void probe_hfp_set_pairing(bool allowed);

esp_err_t probe_ble_init(void);
void probe_ble_publish(void);
uint8_t probe_ble_flags(void);
typedef struct { uint32_t submitted, no_credit, failed; uint16_t interval, credits; } probe_input_tx_stats_t;
probe_input_tx_stats_t probe_ble_input_tx_stats(void);
void probe_pack_status(uint8_t out[PROBE_STATUS_SIZE], uint32_t seq);
esp_err_t probe_command(uint8_t command);
bool probe_pairing_allowed(void);
void probe_open_pairing(void);
esp_err_t probe_display_init(void);
/* Read-only cached ADC diagnostic, no I2C in Bluetooth callbacks. */
void probe_power_pack(uint8_t out[20]);
/* Physical activity only; never changes input actions. */
void probe_display_activity(void);
/* Update displayed telemetry without counting it as physical activity. */
void probe_display_refresh(void);
esp_err_t probe_telemetry_command(const uint8_t *data, size_t len);
probe_telemetry_t probe_telemetry_state(void);

void probe_ptt_init(void);
void probe_ptt_begin(void);
void probe_ptt_release(void);
void probe_ptt_tick(void);
uint8_t probe_ptt_phase(void);
esp_err_t probe_ptt_command(uint8_t command, uint32_t session);
void probe_pack_ptt(uint8_t out[16]);
void probe_ble_publish_ptt(void);

typedef struct { bool gyro_enabled, imu_ready, gyro_calibrated, joy_calibrated; } probe_controller_stats_t;
typedef struct {
    bool valid;
    uint32_t at_ms;
    float rates[3], gravity[3], bias[3];
} probe_motion_sample_t;
probe_motion_sample_t probe_controller_motion(void);
unsigned probe_controller_fine_speed(void);
esp_err_t probe_controller_set_fine_speed(unsigned percent);
esp_err_t probe_imu_init(void);
esp_err_t probe_imu_read(float gyro[3], float gravity[3]);
void probe_controller_init(void);
void probe_controller_tick(void);
void probe_controller_set_a(bool down);
void probe_controller_action(uint8_t code);
void probe_controller_toggle_gyro(void);
probe_controller_stats_t probe_controller_stats(void);
void probe_controller_pack(uint8_t out[20]);
esp_err_t probe_controller_ack(uint32_t id);
void probe_ble_publish_input(void);
