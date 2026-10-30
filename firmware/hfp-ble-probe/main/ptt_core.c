#include "ptt_core.h"
static void phase(ptt_state_t *s, uint8_t value)
{
    if (s->phase != value) { s->phase = value; s->sequence++; }
}
void ptt_begin(ptt_state_t *s, uint64_t now)
{
    if (s->held || s->phase != PTT_IDLE) return;
    s->held = true; s->session++; s->sequence++;
    s->deadline_ms = now + 5000;
    phase(s, PTT_REQUESTED);
}
void ptt_release(ptt_state_t *s)
{
    if (!s->held) return;
    s->held = false; s->sequence++;
    phase(s, PTT_ENDING);
}
bool ptt_ready(ptt_state_t *s, uint32_t session, uint64_t now)
{
    if (session != s->session || !s->held || s->phase != PTT_REQUESTED || now >= s->deadline_ms) return false;
    s->lease_ms = now + 3000; s->deadline_ms = now + 60000;
    phase(s, PTT_RECORDING); return true;
}
bool ptt_lease(ptt_state_t *s, uint32_t session, uint64_t now)
{
    if (session != s->session || s->phase != PTT_RECORDING || now >= s->lease_ms) return false;
    s->lease_ms = now + 3000; return true;
}
void ptt_fail(ptt_state_t *s) { phase(s, s->held ? PTT_ERROR : PTT_ENDING); }
void ptt_tick(ptt_state_t *s, uint64_t now, bool link, bool mic, bool joy_ready)
{
    if ((s->phase == PTT_REQUESTED && (!link || now >= s->deadline_ms)) ||
        (s->phase == PTT_RECORDING && (!link || now >= s->deadline_ms || now >= s->lease_ms))) ptt_fail(s);
    if (s->phase == PTT_ENDING && !mic && joy_ready) phase(s, PTT_IDLE);
}
