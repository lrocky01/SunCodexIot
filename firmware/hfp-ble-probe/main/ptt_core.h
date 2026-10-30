#pragma once
#include <stdbool.h>
#include <stdint.h>

enum { PTT_IDLE, PTT_REQUESTED, PTT_RECORDING, PTT_ENDING, PTT_ERROR };
typedef struct {
    uint32_t session, sequence;
    uint8_t phase;
    bool held;
    uint64_t deadline_ms, lease_ms;
} ptt_state_t;
void ptt_begin(ptt_state_t *s, uint64_t now);
void ptt_release(ptt_state_t *s);
bool ptt_ready(ptt_state_t *s, uint32_t session, uint64_t now);
bool ptt_lease(ptt_state_t *s, uint32_t session, uint64_t now);
void ptt_fail(ptt_state_t *s);
void ptt_tick(ptt_state_t *s, uint64_t now, bool link, bool mic, bool joy_ready);
