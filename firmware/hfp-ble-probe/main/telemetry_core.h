#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
#define PROBE_TITLE_WIDTH 119
#define PROBE_TITLE_HEIGHT 32
#define PROBE_TITLE_BYTES 476
#define PROBE_TITLE_PACKET_MAX 182

typedef struct {
    bool received, identity_received;
    uint8_t status, flags, remaining;
    uint32_t reset_at, host_at, at_ms;
    int16_t timezone_minutes;
    char short_id[9];
    uint8_t identity[16], title[PROBE_TITLE_BYTES];
    uint32_t title_revision;
    bool title_valid;
} probe_telemetry_t;

typedef struct {
    uint8_t pixels[PROBE_TITLE_BYTES], identity[16];
    uint16_t generation, offset;
    bool active;
} probe_title_transfer_t;
bool probe_title_apply(probe_telemetry_t *state, probe_title_transfer_t *transfer, const uint8_t *data, size_t len);

bool probe_telemetry_apply(probe_telemetry_t *state, const uint8_t *data, size_t len, uint32_t now_ms);
probe_telemetry_t probe_telemetry_visible(probe_telemetry_t state, uint32_t now_ms, bool connected);
/* HH:mm from the last Mac UTC sample plus monotonic uptime, including offline
 * operation during this boot. -1 means no trustworthy time has arrived. */
int probe_clock_minute(const probe_telemetry_t *state, uint32_t now_ms);
