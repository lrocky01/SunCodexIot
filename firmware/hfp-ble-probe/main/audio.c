#include "probe.h"
#include "audio_core.h"
#include "standby.h"
#include <string.h>
#include "driver/gpio.h"
#include "driver/i2s_pdm.h"
#include "esp_hf_client_api.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"

static portMUX_TYPE lock = portMUX_INITIALIZER_UNLOCKED;
static probe_audio_stats_t stats;
static probe_source_t requested;
static bool link_active;
static unsigned rate = 16000;
static uint32_t tone_phase;
static pcm_ring_t ring;
static pcm_filter_t filter;
static i2s_chan_handle_t mic;
static bool mic_enabled;
static const char *TAG = "audio_mux";

static uint32_t outgoing(uint8_t *buffer, uint32_t size)
{
    memset(buffer, 0, size);
    portENTER_CRITICAL(&lock);
    if (link_active && stats.source == SOURCE_TONE) {
        pcm_tone_write(buffer, size, rate, &tone_phase);
    } else if (link_active && (stats.source == SOURCE_MIC || ring.count)) {
        size_t read = pcm_ring_read(&ring, buffer, size / 2);
        if (stats.source == SOURCE_MIC && read < size / 2) stats.underruns++;
    }
    portEXIT_CRITICAL(&lock);
    return size;
}

static void incoming(const uint8_t *buffer, uint32_t size)
{
    (void)buffer; (void)size; /* No speaker and no loopback. */
}

esp_err_t probe_audio_set_source(probe_source_t source)
{
    if (source!=SOURCE_MUTE && probe_standby_requested()) return ESP_ERR_INVALID_STATE;
    if (source != SOURCE_MIC && source != SOURCE_MUTE && source != SOURCE_TONE) return ESP_ERR_INVALID_ARG;
    portENTER_CRITICAL(&lock);
    if (source == SOURCE_MIC && !link_active) {
        portEXIT_CRITICAL(&lock);
        return ESP_ERR_INVALID_STATE;
    }
    requested = source;
    portEXIT_CRITICAL(&lock);
    return ESP_OK; /* Hardware switching happens only in capture_task. */
}

void probe_audio_set_link(bool connected, unsigned sample_rate)
{
    portENTER_CRITICAL(&lock);
    if (!connected || sample_rate != rate) {
        pcm_ring_clear(&ring);
        if (requested == SOURCE_MIC) requested = SOURCE_MUTE;
    }
    link_active = connected;
    rate = sample_rate;
    tone_phase = 0;
    portEXIT_CRITICAL(&lock);
}

probe_audio_stats_t probe_audio_stats(void)
{
    portENTER_CRITICAL(&lock);
    probe_audio_stats_t copy = stats;
    portEXIT_CRITICAL(&lock);
    return copy;
}

static void stop_mic(void)
{
    if (mic) {
        if (mic_enabled) ESP_ERROR_CHECK(i2s_channel_disable(mic));
        ESP_ERROR_CHECK(i2s_del_channel(mic));
        mic = NULL; mic_enabled = false;
    }
    /* Detach push-pull PDM before releasing SCL or attaching I2C. */
    gpio_reset_pin(GPIO_NUM_0);
    gpio_set_direction(GPIO_NUM_0, GPIO_MODE_INPUT);
    portENTER_CRITICAL(&lock);
    stats.mic_active = false; stats.peak = 0;
    stats.source = SOURCE_MUTE;
    portEXIT_CRITICAL(&lock);
    probe_joy_resume();
}

static esp_err_t start_mic(void)
{
    esp_err_t err = probe_joy_pause();
    if (err != ESP_OK) return err;
    i2s_chan_config_t channel = I2S_CHANNEL_DEFAULT_CONFIG(I2S_NUM_0, I2S_ROLE_MASTER);
    channel.dma_desc_num = 4; channel.dma_frame_num = 160;
    err = i2s_new_channel(&channel, NULL, &mic);
    if (err != ESP_OK) return err;
    i2s_pdm_rx_config_t pdm = {
        .clk_cfg = I2S_PDM_RX_CLK_DEFAULT_CONFIG(16000),
        .slot_cfg = I2S_PDM_RX_SLOT_DEFAULT_CONFIG(I2S_DATA_BIT_WIDTH_16BIT, I2S_SLOT_MODE_MONO),
        .gpio_cfg = {.clk = GPIO_NUM_0, .din = GPIO_NUM_34},
    };
    /* SPM1423 SELECT is grounded; matches the M5 all-right microphone example. */
    pdm.slot_cfg.slot_mask = I2S_PDM_SLOT_RIGHT;
    err = i2s_channel_init_pdm_rx_mode(mic, &pdm);
    if (err != ESP_OK) return err;
    gpio_set_drive_capability(GPIO_NUM_0, GPIO_DRIVE_CAP_0);
    err = i2s_channel_enable(mic);
    if (err != ESP_OK) return err;
    mic_enabled = true;
    pcm_filter_reset(&filter);
    portENTER_CRITICAL(&lock);
    pcm_ring_clear(&ring); stats.mic_active = true; stats.source = SOURCE_MIC; stats.peak = 0;
    portEXIT_CRITICAL(&lock);
    ESP_LOGI(TAG, "RECORDING PDM16k GPIO0/34; SCL26 LOW; JoyC paused");
    return ESP_OK;
}

static void capture_task(void *arg)
{
    (void)arg;
    if (probe_joy_init() != ESP_OK) ESP_LOGE(TAG, "JoyC unavailable; mic remains gated");
    int16_t raw[160], filtered[160];
    int64_t started = 0;
    unsigned warmup = 0, consecutive_errors = 0;
    bool ble_was_connected = false;
    bool parked=false;
    for (;;) {
        if (probe_standby_requested()) {
            if (!parked) {
                if (mic) stop_mic();
                probe_audio_set_source(SOURCE_MUTE);
                portENTER_CRITICAL(&lock);pcm_ring_clear(&ring);stats.source=SOURCE_MUTE;portEXIT_CRITICAL(&lock);
                probe_standby_capture_ready(probe_joy_sleep()==ESP_OK);
                parked=true;
            }
            vTaskDelay(pdMS_TO_TICKS(20));continue;
        }
        if (parked) { probe_joy_resume();parked=false; }
        portENTER_CRITICAL(&lock);
        probe_source_t desired = requested;
        bool active = link_active;
        unsigned sample_rate = rate;
        portEXIT_CRITICAL(&lock);
        bool ble_connected = (probe_ble_flags() & 1) != 0;
        if (mic && (!active || (ble_was_connected && !ble_connected) ||
                    esp_timer_get_time() - started >= 60000000)) {
            ESP_LOGW(TAG, "mic stopped: link lost or 60s limit");
            probe_audio_set_source(SOURCE_MUTE); desired = SOURCE_MUTE;
        }
        ble_was_connected = ble_connected;
        if (desired != SOURCE_MIC && mic) {
            stop_mic(); /* Pending PCM drains independently while JoyC resumes. */
            ESP_LOGI(TAG, "REC_END JoyC resumed; queued PCM tail drains over HFP");
        }
        if (desired == SOURCE_MIC && !mic) {
            started = esp_timer_get_time(); warmup = 4; consecutive_errors = 0;
            esp_err_t err = active ? start_mic() : ESP_ERR_INVALID_STATE;
            if (err != ESP_OK) {
                ESP_LOGE(TAG, "prepare failed: %s; restoring", esp_err_to_name(err));
                stop_mic(); probe_audio_set_source(SOURCE_MUTE);
                vTaskDelay(pdMS_TO_TICKS(10)); continue;
            }
        }
        if (mic) {
            size_t bytes = 0;
            esp_err_t err = i2s_channel_read(mic, raw, sizeof(raw), &bytes, 20);
            if (err != ESP_OK || bytes == 0) {
                portENTER_CRITICAL(&lock); stats.read_errors++; portEXIT_CRITICAL(&lock);
                if (++consecutive_errors >= 3) probe_audio_set_source(SOURCE_MUTE);
                continue;
            }
            consecutive_errors = 0;
            if (warmup) { warmup--; continue; }
            if (gpio_get_level(GPIO_NUM_26) != 0) {
                ESP_LOGE(TAG, "SCL parking lost; stopping PDM");
                probe_audio_set_source(SOURCE_MUTE); continue;
            }
            size_t count = pcm_filter_process(&filter, raw, bytes / 2, filtered, sample_rate);
            uint16_t peak = 0;
            for (size_t i = 0; i < count; i++) {
                unsigned magnitude = filtered[i] < 0 ? -(int)filtered[i] : filtered[i];
                if (magnitude > peak) peak = magnitude;
            }
            portENTER_CRITICAL(&lock);
            size_t written = pcm_ring_write(&ring, filtered, count);
            stats.peak = peak;
            stats.dropped_samples += count - written;
            if (written != count) requested = SOURCE_MUTE;
            portEXIT_CRITICAL(&lock);
        } else {
            portENTER_CRITICAL(&lock);
            stats.source = desired; stats.peak = desired == SOURCE_TONE ? 6000 : 0;
            if (desired == SOURCE_TONE) pcm_ring_clear(&ring);
            portEXIT_CRITICAL(&lock);
            probe_joy_poll();
            vTaskDelay(pdMS_TO_TICKS(20));
        }
    }
}

static void audio_task(void *arg)
{
    (void)arg;
    for (;;) {
        if (probe_standby_gate(STANDBY_AUDIO)) {
            vTaskDelay(pdMS_TO_TICKS(10));continue;
        }
        portENTER_CRITICAL(&lock);
        bool active = link_active;
        portEXIT_CRITICAL(&lock);
        if (active) esp_hf_client_outgoing_data_ready();
        vTaskDelay(pdMS_TO_TICKS(10));
    }
}

esp_err_t probe_audio_init(void)
{
    esp_err_t err = esp_hf_client_register_data_callback(incoming, outgoing);
    if (err != ESP_OK) return err;
    if (xTaskCreate(capture_task, "capture_mux", 5120, NULL, 4, NULL) != pdPASS) return ESP_ERR_NO_MEM;
    if (xTaskCreate(audio_task, "hfp_audio", 3072, NULL, 5, NULL) != pdPASS) return ESP_ERR_NO_MEM;
    return ESP_OK;
}
