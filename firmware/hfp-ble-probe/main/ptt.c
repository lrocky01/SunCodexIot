#include "probe.h"
#include "ptt_core.h"
#include "esp_timer.h"
#include "esp_random.h"
#include "esp_log.h"
#include "freertos/FreeRTOS.h"
static portMUX_TYPE lock = portMUX_INITIALIZER_UNLOCKED;
static ptt_state_t state;
static uint8_t previous_phase;
static uint32_t previous_sequence;
static uint64_t record_started;
static uint64_t now_ms(void) { return esp_timer_get_time() / 1000; }
void probe_ptt_init(void) { state.session = esp_random(); }
void probe_ptt_begin(void)
{
    portENTER_CRITICAL(&lock); ptt_begin(&state, now_ms()); portEXIT_CRITICAL(&lock);
    probe_audio_set_source(SOURCE_MUTE);
}
void probe_ptt_release(void)
{
    /* Local safety never waits for BLE or Mac confirmation. */
    probe_audio_set_source(SOURCE_MUTE);
    portENTER_CRITICAL(&lock); ptt_release(&state); portEXIT_CRITICAL(&lock);
}
esp_err_t probe_ptt_command(uint8_t command, uint32_t session)
{
    bool accepted = false;
    probe_hfp_stats_t hfp = probe_hfp_stats();
    portENTER_CRITICAL(&lock);
    if (command == 0x10 && hfp.audio >= 2) accepted = ptt_ready(&state, session, now_ms());
    if (command == 0x11 && state.session == session && state.phase != PTT_IDLE) {
        ptt_fail(&state); accepted = true;
    }
    if (command == 0x12) accepted = ptt_lease(&state, session, now_ms());
    portEXIT_CRITICAL(&lock);
    return accepted ? ESP_OK : ESP_ERR_INVALID_STATE;
}
uint8_t probe_ptt_phase(void)
{
    portENTER_CRITICAL(&lock); uint8_t phase = state.phase; portEXIT_CRITICAL(&lock); return phase;
}
static void put32(uint8_t *p, uint32_t v)
{
    for (unsigned i = 0; i < 4; i++) p[i] = v >> (8 * i);
}
void probe_pack_ptt(uint8_t out[16])
{
    probe_joy_stats_t joy = probe_joy_stats();
    portENTER_CRITICAL(&lock); ptt_state_t copy = state; portEXIT_CRITICAL(&lock);
    out[0] = 1; out[1] = copy.phase; out[2] = copy.held;
    out[3] = (joy.ready ? 1 : 0) | (joy.paused ? 2 : 0) | (joy.fault ? 4 : 0);
    put32(out + 4, copy.session); put32(out + 8, copy.sequence); put32(out + 12, now_ms());
}
void probe_ptt_tick(void)
{
    probe_audio_stats_t audio = probe_audio_stats();
    probe_joy_stats_t joy = probe_joy_stats();
    bool link = (probe_ble_flags() & 7) == 7;
    portENTER_CRITICAL(&lock);
    ptt_tick(&state, now_ms(), link, audio.mic_active, joy.ready);
    if (state.phase == PTT_RECORDING && previous_phase == PTT_RECORDING &&
        now_ms() - record_started > 1000 && !audio.mic_active) ptt_fail(&state);
    uint8_t phase = state.phase; uint32_t seq = state.sequence, session = state.session;
    portEXIT_CRITICAL(&lock);
    if (phase != previous_phase) {
        if (phase == PTT_RECORDING) {
            record_started = now_ms();
            if (probe_audio_set_source(SOURCE_MIC) != ESP_OK) {
                portENTER_CRITICAL(&lock); ptt_fail(&state); portEXIT_CRITICAL(&lock);
            }
        } else if (phase != PTT_IDLE) probe_audio_set_source(SOURCE_MUTE);
        previous_phase = phase;
    }
    if (seq != previous_sequence) {
        ESP_LOGI("ptt", "session=%lu seq=%lu phase=%u", (unsigned long)session, (unsigned long)seq, phase);
        previous_sequence = seq;
    }
}
